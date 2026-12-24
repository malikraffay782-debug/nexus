import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../files/workspace_paths.dart';
import '../files/workspace_file_service.dart';
import '../scene/scene_capture_actions.dart';
import '../scene/scene_capture_dialog.dart';
import '../scene/scene_code_bridge.dart';
import '../scene/scene_edit_controller.dart';
import '../scene/scene_gl_controller.dart';
import '../scene/scene_gl_stats.dart';
import '../scene/scene_gl_sync_scheduler.dart';
import '../scene/scene_mesh_cache.dart';
import '../scene/scene_mesh_gpu.dart';
import '../scene/scene_model.dart';
import '../scene/scene_play_controller.dart';
import '../scene/scene_play_state.dart';
import '../scene/scene_project.dart';
import '../scene/scene_service.dart';
import '../scene/scene_sprite_cache.dart';
import 'bridge_diagnostics.dart';
import 'scene_file_strip.dart';
import 'scene_mcp_console.dart';
import 'scene_phone_inspector.dart';
import 'scene_points_pad.dart';
import 'scene_node_list.dart';
import 'scene_node_properties.dart';
import 'scene_stage.dart';
import 'scene_stage_toolbar.dart';

/// Scene tab: list/create scenes + sized nodes (drag, rename, resize).
///
/// File IO / play loop live here. Node mutations live in [SceneEditController].
class WorkspaceSceneTab extends StatefulWidget {
  const WorkspaceSceneTab({
    super.key,
    required this.projectPath,
    this.onDirtyChanged,
    this.bridge,
    this.diagnostics,
    this.initialRenderMode = 'gpu',
  });

  final String projectPath;

  /// Notifies parent when scene dirty flag flips (leave-guard / PopScope).
  final ValueChanged<bool>? onDirtyChanged;
  final SceneBridgeController? bridge;
  final BridgeDiagnosticsStore? diagnostics;
  final String initialRenderMode;

  @override
  State<WorkspaceSceneTab> createState() => _WorkspaceSceneTabState();
}

class _WorkspaceSceneTabState extends State<WorkspaceSceneTab>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late SceneService _service;
  late final SceneEditController _edit;
  List<String> _files = [];
  String? _selected;
  String? _error;
  bool _loading = true;
  bool _saving = false;
  bool _consoleOpen = false;

  /// Play preview (ticker / steer / Soft↔NDC) — see [ScenePlayController].
  late final ScenePlayController _play;
  late SceneSpriteCache _sprites;
  late SceneMeshCache _meshes;
  List<String> _assetImages = const [];

  /// Custom mesh ids from `assets/meshes/{id}.json` (not built-ins).
  List<String> _assetMeshes = const [];

  /// Native GLES preview — default OFF for 2 GB phones.
  bool _gpuEnabled = false;

  /// Native draw-stats snapshot for the mode-chip tooltip (null on CPU
  /// modes or when the native build reports no stats). Read-only debug.
  GlDrawStats? _gpuStats;
  SceneGlController? _gl;
  int? _gpuTextureId;
  int _gpuGen = 0;

  /// Cap channel traffic during play (~30 fps). Edit syncs stay immediate.
  int _lastGpuSyncMs = 0;
  static const int _gpuSyncMinIntervalMs = 33;
  final SceneGlSyncScheduler _gpuSyncScheduler = SceneGlSyncScheduler();

  /// Skip MethodChannel when play/edit did not change what the GPU draws.
  int _lastGpuContentKey = 0;
  int _lastGpuEditRevision = -1;
  bool _gpuForceNextSync = false;

  /// Cached merge — do not allocate Listenable.merge every build (2 GB).
  late final Listenable _editPlayListenable;

  bool get _playing => _play.playing;
  SceneDoc? get _doc => _edit.doc;
  bool get _dirty => _edit.dirty;

  void _bindMeshCache(SceneMeshCache meshes) {
    _meshes = meshes;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _edit = SceneEditController()..addListener(_onEdit);
    _play = ScenePlayController(this)..addListener(_onPlay);
    if (widget.initialRenderMode == 'ndc') {
      _play.setProjectMode(SceneProjectMode.ndc);
    }
    _editPlayListenable = Listenable.merge([_edit, _play]);
    _sprites = SceneSpriteCache(widget.projectPath);
    _sprites.addListener(_onSprites);
    _bindMeshCache(SceneMeshCache(widget.projectPath)..addListener(_onMeshes));
    // Play ticks drive the GPU preview: the CPU painter listens to playTime
    // directly, so the GLES sync needs the same hook. dispose() removes it.
    _play.playTime.addListener(_onPlayTick);
    _service = SceneService(widget.projectPath);
    widget.bridge?.addListener(_onBridge);
    widget.bridge?.bindSceneEditor(_edit);
    _reload();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final gl = _gl;
    if (gl == null) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      unawaited(gl.pause());
    } else if (state == AppLifecycleState.resumed) {
      unawaited(gl.resume());
      unawaited(_syncGpu());
    }
  }

  @override
  void didUpdateWidget(covariant WorkspaceSceneTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bridge != widget.bridge) {
      oldWidget.bridge?.removeListener(_onBridge);
      oldWidget.bridge?.unbindSceneEditor(_edit);
      widget.bridge?.addListener(_onBridge);
      widget.bridge?.bindSceneEditor(_edit);
    }
    if (oldWidget.projectPath != widget.projectPath) {
      _sprites.removeListener(_onSprites);
      _sprites.dispose();
      _sprites = SceneSpriteCache(widget.projectPath);
      _sprites.addListener(_onSprites);
      _meshes.removeListener(_onMeshes);
      _meshes.dispose();
      _bindMeshCache(
          SceneMeshCache(widget.projectPath)..addListener(_onMeshes));
      // Project switched without disposing this State — rebind service + reload.
      _play.stop();
      _teardownGpu();
      _gpuAutoStarted = false;
      _service = SceneService(widget.projectPath);
      _selected = null;
      // Project switch: queued requests belong to the old project.
      widget.bridge?.advanceEpoch();
      _edit.bindDoc(null);
      _reload();
    }
  }

  void _onEdit() {
    widget.onDirtyChanged?.call(_edit.dirty);
    if (_edit.revision != _lastGpuEditRevision) {
      _lastGpuEditRevision = _edit.revision;
      // Undo/redo can restore a document whose hash matches an earlier frame.
      // Do not let the content-key optimization suppress that visual resync.
      _gpuForceNextSync = true;
    }
    // A tool line can arrive before the asynchronous scene load completes.
    // Flush it once a document is bound; executeTool clears the queue first,
    // so its own notification cannot recurse into another flush.
    if (_doc != null) widget.bridge?.flushToolRequests();
    // Rebuilds for selection / dirty / node list come from ListenableBuilder
    // on [_edit] in build() — not a full setState here (2 GB budget).
    unawaited(_syncGpu());
  }

  int _lastBridgeWriteMs = 0;
  bool _bridgeDirReady = false;

  Future<void> _onBridge() async {
    final b = widget.bridge;
    if (b == null) return;
    // JSON tool lines edit the bound document/history; legacy lines retain
    // their original play-controller path below.
    b.flushToolRequests();
    final cmds = b.drain();
    if (cmds.isEmpty) return;
    if (!_playing && _doc != null) {
      await _togglePlay();
    }
    for (final c in cmds) {
      _play.applyBridgeCommand(c);
    }
    _writeBridgeSnapshot(force: true);
  }

  void _writeBridgeSnapshot({bool force = false}) {
    final doc = _doc;
    final ps = _play.playState;
    if (doc == null || ps == null || !_playing) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - _lastBridgeWriteMs < 200) return;
    _lastBridgeWriteMs = now;
    final dir = Directory('${widget.projectPath}/.nexus');
    final ensureDir = _bridgeDirReady
        ? Future<void>.value()
        : dir.create(recursive: true).then((_) {
            _bridgeDirReady = true;
          });
    unawaited(
      ensureDir.then((_) {
        final file = File('${dir.path}/scene_state.json');
        return file.writeAsString(jsonEncode(ps.toBridgeSnapshot(doc)));
      }).catchError((Object _) => File('')),
    );
  }

  void _onPlay() {
    // playTime ValueNotifier drives the stage painter; start/stop and mode
    // chrome rebuild via ListenableBuilder on [_play]. GPU sync stays throttled.
    // Never throttle the post-stop sync (caller uses throttle: false when idle).
    unawaited(_syncGpu(throttle: _playing));
    _writeBridgeSnapshot();
  }

  void _onSprites() {
    if (mounted) setState(() {});
  }

  void _onMeshes() {
    if (mounted) setState(() {});
    unawaited(
      _uploadCustomMeshesForDoc(_doc, force: true).catchError((Object e) {
        // A native MESH rejection must use the existing CPU fallback rather
        // than becoming an unhandled error in the mesh-cache callback.
        if (mounted) _gpuFailed(SceneGlController.describeError(e));
      }),
    );
  }

  /// Push custom meshes to GLES: prefer JSON solid, else wire→thin quads.
  ///
  /// [force] re-sends assets after `assets/meshes/` changed; otherwise meshes
  /// already on the GL context are skipped, so the play loop does not re-upload
  /// every VBO ~30x/s (2 GB channel + GC budget).
  Future<void> _uploadCustomMeshesForDoc(SceneDoc? doc,
      {bool force = false}) async {
    final gl = _gl;
    if (gl == null || doc == null || !_gpuEnabled) return;
    for (final n in doc.nodes) {
      final id = SceneMeshCache.customId(n.mesh);
      if (id.isEmpty) continue;
      if (!force && gl.isMeshUploaded(id)) continue;
      final asset = _meshes.asset(id);
      if (asset == null) continue;
      if (asset.hasSolid) {
        await gl.uploadCustomMesh(id, asset.vertices!, asset.indices!);
        continue;
      }
      if (asset.edges.isEmpty) continue;
      final gpu = SceneMeshGpu.fromEdges(asset.edges);
      if (gpu == null) continue;
      await gl.uploadCustomMesh(id, gpu.vertices, gpu.indices);
    }
  }

  /// Kick off size-capped decodes for every sprite path in [doc].
  void _preferSprites(SceneDoc? doc) {
    if (doc == null) return;
    for (final n in doc.nodes) {
      if (n.sprite.isNotEmpty) _sprites.prefer(n.sprite);
    }
  }

  /// Prefetch custom mesh JSON wires referenced by the scene.
  void _preferMeshes(SceneDoc? doc) {
    if (doc == null) return;
    for (final n in doc.nodes) {
      if (n.mesh.isNotEmpty) _meshes.prefer(n.mesh);
    }
  }

  Future<void> _refreshAssetImages() async {
    try {
      final files = WorkspaceFileService(widget.projectPath);
      final list = await files.listAssetImages();
      if (!mounted) return;
      setState(() => _assetImages = list);
    } catch (_) {
      if (!mounted) return;
      setState(() => _assetImages = const []);
    }
  }

  Future<void> _refreshAssetMeshes() async {
    try {
      final files = WorkspaceFileService(widget.projectPath);
      final list = await files.listAssetMeshes();
      if (!mounted) return;
      setState(() => _assetMeshes = list);
    } catch (_) {
      if (!mounted) return;
      setState(() => _assetMeshes = const []);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.onDirtyChanged?.call(false);
    _edit.removeListener(_onEdit);
    _edit.dispose();
    _sprites.removeListener(_onSprites);
    _sprites.dispose();
    _meshes.removeListener(_onMeshes);
    _meshes.dispose();
    widget.bridge?.unbindSceneEditor(_edit);
    widget.bridge?.removeListener(_onBridge);
    _play.removeListener(_onPlay);
    _play.playTime.removeListener(_onPlayTick);
    _play.dispose();
    _gl?.dispose();
    _gl = null;
    super.dispose();
  }

  void _teardownGpu() {
    _gpuGen++;
    _gl?.dispose();
    _gl = null;
    _gpuEnabled = false;
    _gpuTextureId = null;
    _gpuStats = null;
    _lastGpuContentKey = 0;
    _gpuForceNextSync = true;
  }

  /// Cheap fingerprint of what the packer would upload (poses + camera + looks).
  int _gpuContentKey(SceneDoc doc, ScenePlayState play) {
    var h = doc.nodes.length;
    h = 0x1fffffff & (h * 31 + doc.width);
    h = 0x1fffffff & (h * 31 + doc.height);
    // While playing the camera follows the Player and honours the selected
    // camera, so the mode and the pick are part of what gets uploaded.
    h = 0x1fffffff & (h * 31 + _sprites.epoch);
    h = 0x1fffffff & (h * 31 + (_playing ? 1 : 0));
    if (_playing) {
      final collected = play.collectedIds.toList()..sort();
      for (final id in collected) {
        h = 0x1fffffff & (h * 31 + id.hashCode);
      }
    }
    final camPref = _playing ? _preferredPlayCameraId(doc) : null;
    h = 0x1fffffff & (h * 31 + (camPref?.hashCode ?? 0));
    if (_playing) {
      // Play-mode orbit / pinch-zoom moves the camera without touching a node.
      h = 0x1fffffff & (h * 31 + _play.camYawOffset.hashCode);
      h = 0x1fffffff & (h * 31 + _play.camPitchOffset.hashCode);
      h = 0x1fffffff & (h * 31 + _play.camZoomOffset.hashCode);
    }
    for (final n in doc.nodes) {
      h = 0x1fffffff & (h * 31 + n.id.hashCode);
      if (n.isCamera) {
        h = 0x1fffffff & (h * 31 + n.x.hashCode);
        h = 0x1fffffff & (h * 31 + n.y.hashCode);
        h = 0x1fffffff & (h * 31 + n.z.hashCode);
        // The lens and the eye (x + w/2, y + h/2) also shape the frame.
        h = 0x1fffffff & (h * 31 + n.w.hashCode);
        h = 0x1fffffff & (h * 31 + n.h.hashCode);
        h = 0x1fffffff & (h * 31 + n.fov.hashCode);
        h = 0x1fffffff & (h * 31 + n.near.hashCode);
        h = 0x1fffffff & (h * 31 + n.far.hashCode);
        h = 0x1fffffff & (h * 31 + n.rx.hashCode);
        h = 0x1fffffff & (h * 31 + n.ry.hashCode);
        h = 0x1fffffff & (h * 31 + n.rz.hashCode);
        continue;
      }
      final off = play.runtimeOffset(n);
      h = 0x1fffffff & (h * 31 + (n.x + off.dx).hashCode);
      h = 0x1fffffff & (h * 31 + (n.y + off.dy).hashCode);
      h = 0x1fffffff & (h * 31 + play.worldZ(n).hashCode);
      h = 0x1fffffff & (h * 31 + n.w.hashCode);
      h = 0x1fffffff & (h * 31 + n.h.hashCode);
      h = 0x1fffffff & (h * 31 + n.zDepth.hashCode);
      h = 0x1fffffff & (h * 31 + n.rx.hashCode);
      h = 0x1fffffff & (h * 31 + n.ry.hashCode);
      h = 0x1fffffff & (h * 31 + n.rz.hashCode);
      h = 0x1fffffff & (h * 31 + n.color);
      h = 0x1fffffff & (h * 31 + n.mesh.hashCode);
      h = 0x1fffffff & (h * 31 + n.sprite.hashCode);
    }
    // Scene-level key light + ambient: lighting-only edits must re-sync so the
    // GPU preview receives setLight (the CPU painter shades from the same fields).
    h = 0x1fffffff & (h * 31 + doc.lightX.hashCode);
    h = 0x1fffffff & (h * 31 + doc.lightY.hashCode);
    h = 0x1fffffff & (h * 31 + doc.lightZ.hashCode);
    h = 0x1fffffff & (h * 31 + doc.ambient.hashCode);
    return h;
  }

  bool _gpuStarting = false;
  bool _gpuAutoStarted = false;

  /// GPU preview failed (native error / no plugin): drop back to the CPU
  /// preview and tell the user, instead of a blank texture or an error loop.
  void _gpuFailed(String reason) {
    _gpuStarting = false;
    _teardownGpu();
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text('GPU preview unavailable: $reason (using CPU)')),
    );
  }

  /// Screenshot of the active GPU preview: native draws one fresh frame,
  /// writes a PNG into the app cache, and replies with its absolute path.
  /// Both outcomes are one snackbar — saved path or failure reason.
  Future<void> _captureScreenshot({bool transparent = false}) async {
    final gl = _gl;
    if (gl == null) return;
    try {
      // 2× offscreen pbuffer for a crisper export; native falls back to 1×
      // (plain file name) when the device cannot, so the dialog label only
      // claims 2× when the path really carries `@2x`.
      final path = await gl.captureFrame(transparent: transparent, scale: 2);
      if (!mounted) return;
      await showCaptureResultDialog(
        context,
        fileName: path.split('/').last,
        transparent: transparent,
        onShare: () => _shareCapture(path),
        onSave: () => _saveCaptureToGallery(path),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content:
              Text('Screenshot failed: ${SceneGlController.describeError(e)}'),
        ),
      );
    }
  }

  /// Share sheet for a finished screenshot; errors get their own snackbar
  /// because the chooser itself is the success feedback.
  Future<void> _shareCapture(String path) async {
    try {
      await SceneCaptureActions.shareCapture(path);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text('Share failed: ${SceneGlController.describeError(e)}'),
        ),
      );
    }
  }

  /// Direct gallery write (MediaStore, Android 10+); the snackbar reports
  /// the outcome either way.
  Future<void> _saveCaptureToGallery(String path) async {
    try {
      await SceneCaptureActions.saveCaptureToGallery(path);
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('Saved to gallery')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text('Save failed: ${SceneGlController.describeError(e)}'),
        ),
      );
    }
  }

  /// Soft / NDC / GPU pick from the stage toolbar.
  ///
  /// Soft and NDC are CPU paths: they drop a running GPU preview first so the
  /// toolbar never claims two renderers at once. GPU keeps the current CPU
  /// projection underneath as the fallback (see [_gpuFailed]).
  Future<void> _selectMode(SceneStageMode mode) async {
    if (mode == SceneStageMode.gpu) {
      if (!_gpuEnabled) await _enableGpu();
      return;
    }
    final want = mode == SceneStageMode.ndc
        ? SceneProjectMode.ndc
        : SceneProjectMode.soft;
    if (_gpuEnabled || _gpuStarting) {
      // Invalidate a pending initialize too: a stop request may complete while
      // gl.initialize is still awaiting the native texture allocation.
      _teardownGpu();
      _gpuStarting = false;
      if (mounted) setState(() {});
    }
    // Notifies the stage painter; no-op when the mode did not change.
    _play.setProjectMode(want);
  }

  Future<void> _enableGpu() async {
    final doc = _doc;
    if (doc == null || _gpuStarting) return;
    final gen = ++_gpuGen;
    _gpuStarting = true;
    final gl = SceneGlController();
    try {
      final size = SceneGlController.textureSizeFor(doc);
      await gl.initialize(width: size.width, height: size.height);
      if (!mounted || gen != _gpuGen) {
        gl.dispose();
        return;
      }
      _gl = gl;
      setState(() {
        _gpuEnabled = true;
        _gpuTextureId = gl.textureId;
      });
      await _syncGpu();
      // EGL / shader setup runs on the native render thread: surface a failure
      // instead of leaving a blank texture over the working CPU preview.
      final err = await gl.startupError();
      if (err != null && identical(_gl, gl)) _gpuFailed(err);
      if (err == null && identical(_gl, gl)) {
        // Debug-only snapshot for the stage-mode tooltip. drawStats() never
        // throws; a null (old native build / channel error) keeps the
        // tooltip exactly as it was.
        final stats = await gl.drawStats();
        if (identical(_gl, gl) && mounted) {
          setState(() => _gpuStats = stats);
        }
      }
    } catch (e) {
      gl.dispose();
      if (gen == _gpuGen) {
        _gpuFailed(SceneGlController.describeError(e));
      }
    } finally {
      if (gen == _gpuGen) _gpuStarting = false;
    }
  }

  /// Camera node id for play follow, or null → first camera in the doc.
  /// Never pass the scene *file* name ([_selected]) — that is not a node id.
  String? _preferredPlayCameraId(SceneDoc doc) {
    final id = _edit.selectedNodeId;
    if (id == null || id.isEmpty) return null;
    for (final n in doc.nodes) {
      if (n.id == id && n.isCamera) return id;
    }
    return null;
  }

  void _onPlayTick() {
    if (!mounted || !_gpuEnabled || _play.playTime.value <= 0) return;
    _syncGpu();
  }

  Future<void> _syncGpu({bool throttle = false}) =>
      _gpuSyncScheduler.schedule(() => _syncGpuOnce(throttle: throttle));

  Future<void> _syncGpuOnce({required bool throttle}) async {
    final gl = _gl;
    final doc = _doc;
    if (gl == null || doc == null || !_gpuEnabled) return;
    if (throttle) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - _lastGpuSyncMs < _gpuSyncMinIntervalMs) return;
      _lastGpuSyncMs = now;
    }
    final playState = _play.playState ?? ScenePlayState.fromDoc(doc);
    final key = _gpuContentKey(doc, playState);
    final force = _gpuForceNextSync;
    if (key == _lastGpuContentKey && !force) return;
    try {
      await _uploadCustomMeshesForDoc(doc);
      await gl.syncScene(
        doc,
        playState,
        follow: _playing,
        cameraId: _preferredPlayCameraId(doc),
        sprites: _sprites,
        // Play-mode orbit: the CPU painter applies these, so the GPU preview
        // must receive the same offsets or the two previews disagree.
        yawOffset: _play.camYawOffset,
        pitchOffset: _play.camPitchOffset,
        zoomOffset: _play.camZoomOffset,
      );
      if (identical(_gl, gl) && mounted) {
        _lastGpuContentKey = key;
        _gpuForceNextSync = false;
      }
    } catch (e) {
      // A late failure from an old renderer must not tear down its replacement.
      if (identical(_gl, gl) && mounted) {
        _gpuFailed(SceneGlController.describeError(e));
      }
    }
  }

  void _stopPlayLoop({bool rebuild = false}) {
    final was = _play.playing;
    _play.stop();
    if (rebuild && was && mounted) setState(() {});
  }

  Future<void> _togglePlay() async {
    if (_doc == null) return;
    if (_play.playing) {
      _play.toggle();
      if (mounted) setState(() {});
      return;
    }
    final sel = _selected;
    _play.bindCheckpointStore(_service, sel);
    PlayCheckpoint? ckpt;
    if (sel != null && sel.isNotEmpty) {
      ckpt = await _service.loadPlayCheckpoint(sel);
    }
    if (!mounted) return;
    final nowPlaying = _play.toggle(_doc, ckpt);
    if (nowPlaying) _edit.setEditPointIndex(null);
    if (mounted) setState(() {});
    if (nowPlaying) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _play.playing) _play.focusNode.requestFocus();
      });
    }
  }

  /// Monotonic load generation: every `_select`/`_reload` takes a new one,
  /// and a continuation only applies its result (setState, unlock, bindDoc)
  /// while it still owns the latest generation. A superseded load therefore
  /// can never bind its stale document over a newer selection.
  int _loadGeneration = 0;

  Future<void> _reload() async {
    // Real file IO below can resume after this State was disposed (scene
    // create / reload in flight): never call setState after dispose.
    if (!mounted) return;
    final load = ++_loadGeneration;
    // Gate tool mutations for the whole load: applying them to the outgoing
    // document would be silently wiped by the bindDoc below.
    _edit.mutationLocked = true;
    try {
      setState(() {
        _loading = true;
        _error = null;
      });
      final list = await _service.listScenes();
      if (load != _loadGeneration || !mounted) return;
      String? sel = _selected;
      SceneDoc? doc = _doc;
      if (list.isEmpty) {
        sel = null;
        doc = null;
      } else if (sel == null || !list.contains(sel)) {
        sel = list.first;
        doc = await _service.load(sel);
      } else {
        doc = await _service.load(sel);
      }
      if (load != _loadGeneration || !mounted) return;
      _stopPlayLoop();
      setState(() {
        _files = list;
        _selected = sel;
        _loading = false;
      });
      // Release the gate before bindDoc: its notification flushes the
      // bridge queue, which must see an unlocked editor.
      _edit.mutationLocked = false;
      _edit.bindDoc(doc);
      _preferSprites(doc);
      _preferMeshes(doc);
      _refreshAssetImages();
      _refreshAssetMeshes();
      _play.playTime.value = 0;
      if (doc != null &&
          widget.initialRenderMode != 'soft' &&
          widget.initialRenderMode != 'ndc' &&
          !_gpuEnabled &&
          !_gpuAutoStarted) {
        _gpuAutoStarted = true;
        unawaited(_enableGpu());
      }
    } catch (e) {
      if (load != _loadGeneration || !mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    } finally {
      // Only the newest load owns the gate; a superseded load must not
      // release it out from under the active one.
      if (load == _loadGeneration) _edit.mutationLocked = false;
    }
  }

  Future<void> _select(String name) async {
    if (_dirty) {
      final discard = await _confirmDiscard();
      if (!discard || !mounted) return;
    }
    // Stop preview before swapping doc — same as _reload.
    _stopPlayLoop();
    final load = ++_loadGeneration;
    // Scene switch: requests queued under the previous scene's epoch must
    // never flush into the scene that is about to bind.
    widget.bridge?.advanceEpoch();
    // Gate tool mutations for the whole load (see _reload).
    _edit.mutationLocked = true;
    try {
      setState(() {
        _selected = name;
        _error = null;
        _loading = true;
      });
      final doc = await _service.load(name);
      if (load != _loadGeneration || !mounted) return;
      setState(() {
        _loading = false;
      });
      // Release the gate before bindDoc: its notification flushes the
      // bridge queue, which must see an unlocked editor.
      _edit.mutationLocked = false;
      _edit.bindDoc(doc);
      _preferSprites(doc);
      _preferMeshes(doc);
    } catch (e) {
      if (load != _loadGeneration || !mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    } finally {
      // Only the newest load owns the gate; a superseded load must not
      // release it out from under the active one.
      if (load == _loadGeneration) _edit.mutationLocked = false;
    }
  }

  Future<bool> _confirmDiscard() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unsaved changes'),
        content: const Text('Discard scene edits?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep editing'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _createScene() async {
    if (_dirty) {
      final discard = await _confirmDiscard();
      if (!discard || !mounted) return;
    }
    final controller = TextEditingController();
    String? name;
    try {
      name = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('New scene'),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Name',
              hintText: 'main',
            ),
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, controller.text),
              child: const Text('Create'),
            ),
          ],
        ),
      );
    } finally {
      controller.dispose();
    }
    if (name == null || name.trim().isEmpty || !mounted) return;
    try {
      final fileName = await _service.create(name);
      if (!mounted) return; // tab may be disposed while create is on disk
      await _reload();
      if (!mounted) return;
      await _select(fileName);
    } on WorkspaceException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _save() async {
    final sel = _selected;
    final doc = _doc;
    if (sel == null || doc == null || _saving) return;
    setState(() => _saving = true);
    try {
      await _service.save(sel, doc);
      if (!mounted) return;
      _edit.markClean();
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Scene saved')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Save failed: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    if (_loading && _doc == null) {
      return const Center(child: CircularProgressIndicator());
    }

    // _edit + _play notify on selection/mode/start-stop — not every play tick
    // (playTime is a separate ValueNotifier). Avoids full-State setState flood.
    return ListenableBuilder(
      listenable: _editPlayListenable,
      builder: (context, _) {
        return Column(
          children: [
            SceneFileStrip(
              files: _files,
              selected: _selected,
              dirty: _dirty,
              saving: _saving,
              scheme: scheme,
              onSelect: _select,
              onSave: () {
                if (_dirty && !_saving) _save();
              },
              onNew: _createScene,
              onReload: () async {
                if (_dirty) {
                  final d = await _confirmDiscard();
                  if (!d || !mounted) return;
                }
                await _reload();
              },
              onAddSprite: () => _edit.addNode(type: SceneNodeTypes.sprite),
              onAddCamera: () => _edit.addNode(type: SceneNodeTypes.camera),
            ),
            if (_doc != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => setState(() => _consoleOpen = !_consoleOpen),
                  icon: const Icon(Icons.terminal),
                  label:
                      Text(_consoleOpen ? 'Close MCP console' : 'MCP console'),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(_error!, style: TextStyle(color: scheme.error)),
              ),
            Expanded(
              child: _doc == null
                  ? _emptyScenes(scheme)
                  : _consoleOpen
                      ? SceneMcpConsole(
                          controller: _edit, diagnostics: widget.diagnostics)
                      : LayoutBuilder(
                          builder: (context, constraints) {
                            // Side-by-side only when both axes have room; else stack.
                            final wide = constraints.maxWidth >= 560 &&
                                constraints.maxHeight >= 300;
                            // Pad only while a vertex is active — Done hides it without dropping points.
                            final pointsPad = _edit.pointsEditNode != null &&
                                _edit.editPointIndex != null;
                            final selected = _edit.selectedNodeId != null;
                            if (wide) {
                              return Row(
                                children: [
                                  SizedBox(
                                    width: 200,
                                    child: _nodeSidebar(scheme),
                                  ),
                                  const VerticalDivider(width: 1),
                                  Expanded(
                                    child: Column(
                                      children: [
                                        Expanded(
                                            child: RepaintBoundary(
                                                child: _stage(scheme))),
                                        if (pointsPad)
                                          RepaintBoundary(
                                              child: _pointsControlPad(scheme)),
                                      ],
                                    ),
                                  ),
                                ],
                              );
                            }
                            // Phone / portrait: stage is king. Tools live in a fixed
                            // bottom dock (video-editor style) — never a tall top panel.
                            return Column(
                              children: [
                                _phoneNodesBar(scheme),
                                const Divider(height: 1),
                                Expanded(
                                    child:
                                        RepaintBoundary(child: _stage(scheme))),
                                if (pointsPad)
                                  RepaintBoundary(
                                      child: _pointsControlPad(scheme))
                                else if (selected)
                                  _phoneInspector(scheme),
                              ],
                            );
                          },
                        ),
            ),
          ],
        );
      },
    );
  }

  Widget _emptyScenes(ColorScheme scheme) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.landscape_outlined, size: 56, color: scheme.outline),
          const SizedBox(height: 12),
          Text('No scenes yet', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          FilledButton.tonal(
            onPressed: _createScene,
            child: const Text('Create main scene'),
          ),
        ],
      ),
    );
  }

  /// Thin top strip: node chips + add (phone layout).
  Widget _phoneNodesBar(ColorScheme scheme) {
    final doc = _doc;
    final nodes = doc?.nodes ?? const <SceneNode>[];
    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.25),
      child: SizedBox(
        height: 40,
        child: Row(
          children: [
            const SizedBox(width: 8),
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: nodes.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (context, i) {
                  final n = nodes[i];
                  final sel = n.id == _edit.selectedNodeId;
                  return FilterChip(
                    label: Text(
                      n.name,
                      style: const TextStyle(fontSize: 12),
                    ),
                    selected: sel,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    avatar: CircleAvatar(
                      backgroundColor: Color(n.color),
                      radius: 6,
                    ),
                    onSelected: (_) => _edit.selectNode(n.id),
                  );
                },
              ),
            ),
            // Quick add still here; full scene actions live in ⋮ menu.
            IconButton(
              tooltip: 'Add sprite',
              icon: const Icon(Icons.add, size: 22),
              onPressed: () => _edit.addNode(type: SceneNodeTypes.sprite),
            ),
          ],
        ),
      ),
    );
  }

  /// Fixed-height bottom inspector — never grows into the stage.
  /// Shrinks on short / landscape heights so the canvas keeps usable room.
  Widget _phoneInspector(ColorScheme scheme) {
    final doc = _doc;
    SceneNode? node;
    if (doc != null && _edit.selectedNodeId != null) {
      for (final n in doc.nodes) {
        if (n.id == _edit.selectedNodeId) {
          node = n;
          break;
        }
      }
    }
    if (node == null) return const SizedBox.shrink();
    return ScenePhoneInspector(
      scheme: scheme,
      node: node,
      onBeginPointsEdit: () => _edit.setEditPointIndex(0),
      onEnablePoints: _edit.enablePointsOnSelected,
      onClearPoints: _edit.clearPointsOnSelected,
      onDelete: _edit.removeSelectedNode,
      onSetType: _edit.setNodeType,
      onSetColor: _edit.setNodeColor,
      doc: doc!,
      onSetLighting: _edit.setSceneLighting,
      customMeshIds: _assetMeshes,
      onSetMesh: (id) {
        _edit.updateSelectedNode((n) => n.copyWith(mesh: id));
        if (id.isNotEmpty) _meshes.prefer(id);
      },
      onNudgeSize: ({required double dw, required double dh}) =>
          _edit.nudgeSelected(dw: dw, dh: dh),
      onRotateDelta: (axis, d) {
        _edit.updateSelectedNode((n) {
          return switch (axis) {
            'rx' => n.copyWith(rx: n.rx + d),
            'ry' => n.copyWith(ry: n.ry + d),
            'rz' => n.copyWith(rz: n.rz + d),
            _ => n,
          };
        });
      },
      onUpdate: _edit.updateSelectedNode,
    );
  }

  /// Large video-editor style pad: left tool rail + full swipe surface.
  /// Height scales down in landscape / short viewports so the stage is not buried.
  Widget _pointsControlPad(ColorScheme scheme) {
    final node = _edit.pointsEditNode;
    final idx = _edit.editPointIndex;
    if (node == null || idx == null) return const SizedBox.shrink();
    return ScenePointsPad(
      scheme: scheme,
      node: node,
      editIndex: idx,
      onDone: () => _edit.setEditPointIndex(null),
      onAddPoint: _edit.addPointOnSelected,
      onRemovePoint: _edit.removePointOnSelected,
      onSelectIndex: _edit.setEditPointIndex,
      onNudge: ({required double dx, required double dy}) =>
          _edit.nudgeSelectedPoint(dx: dx, dy: dy),
    );
  }

  Widget _nodeSidebar(ColorScheme scheme) {
    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 40,
            child: Row(
              children: [
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Nodes',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Add node',
                  icon: const Icon(Icons.add, size: 20),
                  padding: EdgeInsets.zero,
                  onSelected: (t) => _edit.addNode(type: t),
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: SceneNodeTypes.sprite,
                      child: Text('Sprite'),
                    ),
                    PopupMenuItem(
                      value: SceneNodeTypes.camera,
                      child: Text('Camera'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          // List shrinks when the property stack is tall (rotation rows included).
          Flexible(child: _nodeList(scheme)),
          if (_edit.selectedNodeId != null) ...[
            const Divider(height: 1),
            Flexible(
              child: SingleChildScrollView(
                child: _nodeProperties(scheme),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _nodeProperties(ColorScheme scheme) {
    final doc = _doc;
    SceneNode? node;
    if (doc != null && _edit.selectedNodeId != null) {
      for (final n in doc.nodes) {
        if (n.id == _edit.selectedNodeId) {
          node = n;
          break;
        }
      }
    }
    if (node == null) return const SizedBox.shrink();
    return SceneNodeProperties(
      scheme: scheme,
      node: node,
      nameCtrl: _edit.nameCtrl,
      assetImages: _assetImages,
      customMeshIds: _assetMeshes,
      editPointIndex: _edit.editPointIndex,
      onRename: _edit.renameSelected,
      onSetType: _edit.setNodeType,
      onSetColor: _edit.setNodeColor,
      doc: doc!,
      onSetLighting: _edit.setSceneLighting,
      onSetColorHex: _edit.setNodeColorHex,
      onDelete: _edit.removeSelectedNode,
      onEnablePoints: _edit.enablePointsOnSelected,
      onAddPoint: _edit.addPointOnSelected,
      onRemovePoint: _edit.removePointOnSelected,
      onClearPoints: _edit.clearPointsOnSelected,
      onNudge: ({double dx = 0, double dy = 0, double dw = 0, double dh = 0}) =>
          _edit.nudgeSelected(dx: dx, dy: dy, dw: dw, dh: dh),
      onNudgePoint: ({double dx = 0, double dy = 0}) =>
          _edit.nudgeSelectedPoint(dx: dx, dy: dy),
      onUpdate: _edit.updateSelectedNode,
      onPreferSprite: _sprites.prefer,
      onPreferMesh: _meshes.prefer,
    );
  }

  Widget _nodeList(ColorScheme scheme) {
    final doc = _doc;
    if (doc == null) {
      return SceneNodeList(
        scheme: scheme,
        nodes: const [],
        selectedId: null,
        onSelect: (_) {},
        onReorder: (_, __) {},
      );
    }
    return SceneNodeList(
      scheme: scheme,
      nodes: doc.nodes,
      selectedId: _edit.selectedNodeId,
      onSelect: _edit.selectNode,
      onReorder: _edit.reorderNode,
    );
  }

  /// Aspect-fit stage (toolbar + canvas). Layout lives in [SceneStage].
  Widget _stage(ColorScheme scheme) {
    final doc = _doc!;
    return SceneStage(
      doc: doc,
      dirty: _dirty,
      playing: _playing,
      projectMode: _play.projectMode,
      play: _play,
      sprites: _sprites,
      meshes: _meshes,
      selectedNodeId: _edit.selectedNodeId,
      editPointIndex: _edit.editPointIndex,
      poseDrag: _edit.poseDrag,
      scheme: scheme,
      onTogglePlay: _togglePlay,
      onSelectMode: _selectMode,
      onToggleGrid: _edit.toggleGrid,
      onAddStarter: _edit.addStarterStage,
      onSelect: _edit.selectNode,
      onMove: _edit.moveNode,
      onResize: (id, {required w, required h, x, y, lockCenter = false}) =>
          _edit.resizeNode(id, w: w, h: h, x: x, y: y, lockCenter: lockCenter),
      onSpinDegrees: (id, deg) {
        if (_edit.selectedNodeId != id) return;
        _edit.updateSelectedNode((node) => node.copyWith(rz: deg));
      },
      onBeginPoseDrag: _edit.beginPoseDrag,
      onEndPoseDrag: _edit.endPoseDrag,
      onSelectPoint: _edit.setEditPointIndex,
      onMovePoint: _edit.movePoint,
      onAddPoint: _edit.addPointOnSelected,
      resolveNode: _edit.resolveNode,
      gpuEnabled: _gpuEnabled,
      gpuTextureId: _gpuTextureId,
      gpuStats: _gpuStats,
      canUndo: _edit.canUndo,
      canRedo: _edit.canRedo,
      onUndo: _edit.undo,
      onRedo: _edit.redo,
      // Hidden entirely without a live renderer: a capture in CPU mode
      // could only ever fail with NO_GL.
      onCapture: _gpuTextureId != null ? _captureScreenshot : null,
      onCaptureTransparent: _gpuTextureId != null
          ? () => _captureScreenshot(transparent: true)
          : null,
    );
  }
}
