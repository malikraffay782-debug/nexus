import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../files/workspace_paths.dart';
import '../files/workspace_file_service.dart';
import '../scene/scene_model.dart';
import '../scene/scene_play_controller.dart';
import '../scene/scene_play_state.dart';
import '../scene/scene_project.dart';
import '../scene/scene_renderer.dart';
import '../scene/scene_service.dart';
import '../scene/scene_sprite_cache.dart';
import 'play_touch_stick.dart';
import 'play_touch_z_pad.dart';
import 'scene_phone_inspector.dart';
import 'scene_points_pad.dart';
import 'scene_node_list.dart';
import 'scene_node_chrome.dart';

/// Scene tab: list/create scenes + sized nodes (drag, rename, resize).
class WorkspaceSceneTab extends StatefulWidget {
  const WorkspaceSceneTab({super.key, required this.projectPath});

  final String projectPath;

  @override
  State<WorkspaceSceneTab> createState() => _WorkspaceSceneTabState();
}

class _WorkspaceSceneTabState extends State<WorkspaceSceneTab>
    with SingleTickerProviderStateMixin {
  late final SceneService _service;
  List<String> _files = [];
  String? _selected;
  SceneDoc? _doc;
  String? _error;
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  String? _selectedNodeId;
  final TextEditingController _nameCtrl = TextEditingController();
  String? _nameEditNodeId;
  /// Index of vertex being edited when node.hasPoints.
  int? _editPointIndex;

  /// Play preview (ticker / steer / Soft↔NDC) — see [ScenePlayController].
  late final ScenePlayController _play;
  late SceneSpriteCache _sprites;
  List<String> _assetImages = const [];

  /// True while a corner or the rotate handle owns the pointer.
  /// Stops the body-drag recognizer from also translating the node.
  bool _poseDrag = false;
  double _pendingNudgeDx = 0;
  double _pendingNudgeDy = 0;
  bool _nudgeFrameScheduled = false;

  bool get _playing => _play.playing;

  @override
  void initState() {
    super.initState();
    _play = ScenePlayController(this);
    _sprites = SceneSpriteCache(widget.projectPath);
    _sprites.addListener(_onSprites);
    _service = SceneService(widget.projectPath);
    _reload();
  }

  @override
  void didUpdateWidget(covariant WorkspaceSceneTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.projectPath != widget.projectPath) {
      _sprites.removeListener(_onSprites);
      _sprites.dispose();
      _sprites = SceneSpriteCache(widget.projectPath);
      _sprites.addListener(_onSprites);
      // Project switched without disposing this State — rebind service + reload.
      _play.stop();
      _service = SceneService(widget.projectPath);
      _selected = null;
      _doc = null;
      _selectedNodeId = null;
      _editPointIndex = null;
      _dirty = false;
      _reload();
    }
  }

  void _onSprites() {
    if (mounted) setState(() {});
  }

  /// Kick off size-capped decodes for every sprite path in [doc].
  void _preferSprites(SceneDoc? doc) {
    if (doc == null) return;
    for (final n in doc.nodes) {
      if (n.sprite.isNotEmpty) _sprites.prefer(n.sprite);
    }
  }

  Widget _triggerChip(String label, Color color) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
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

  @override
  void dispose() {
    _sprites.removeListener(_onSprites);
    _sprites.dispose();
    _nudgeFrameScheduled = false;
    _pendingNudgeDx = 0;
    _pendingNudgeDy = 0;
    _play.dispose();
    _nameCtrl.dispose();
    super.dispose();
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
    setState(() {
      if (nowPlaying) _editPointIndex = null;
    });
    if (nowPlaying) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _play.playing) _play.focusNode.requestFocus();
      });
    }
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _service.listScenes();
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
      if (!mounted) return;
      _stopPlayLoop();
      setState(() {
        _files = list;
        _selected = sel;
        _doc = doc;
        _dirty = false;
        _selectedNodeId = null;
        _editPointIndex = null;
        _loading = false;
      });
      _preferSprites(doc);
      _refreshAssetImages();
      _play.playTime.value = 0;
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _select(String name) async {
    if (_dirty) {
      final discard = await _confirmDiscard();
      if (!discard || !mounted) return;
    }
    // Stop preview before swapping doc — same as _reload.
    _stopPlayLoop();
    setState(() {
      _selected = name;
      _error = null;
      _loading = true;
      _selectedNodeId = null;
      _editPointIndex = null;
    });
    try {
      final doc = await _service.load(name);
      if (!mounted) return;
      setState(() {
        _doc = doc;
        _dirty = false;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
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
      await _reload();
      if (!mounted) return;
      await _select(fileName);
    } on WorkspaceException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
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
      setState(() {
        _dirty = false;
        _saving = false;
      });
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

  void _addNode({String type = SceneNodeTypes.sprite}) {
    final doc = _doc;
    if (doc == null) return;
    final n = doc.nodes.length;
    final col = n % 4;
    final row = n ~/ 4;
    final t = SceneNodeTypes.normalize(type);
    final isCam = t == SceneNodeTypes.camera;
    final node = SceneNode(
      id: 'n_${DateTime.now().microsecondsSinceEpoch}',
      type: t,
      name: isCam ? 'Camera ${n + 1}' : 'Sprite ${n + 1}',
      x: 80.0 + col * 120,
      y: 80.0 + row * 120,
      // Cameras sit behind the stage (negative z) so sprites at z≈0 have
      // depth > near and show up in NDC mode without hand-tuning.
      z: isCam ? -240 : 0,
      w: isCam ? 48 : 64,
      h: isCam ? 48 : 64,
      color: ScenePalette.forType(t),
      // Camera 3D foundation defaults (sprites keep model defaults).
      fov: isCam ? SceneNode.defaultFov : SceneNode.defaultFov,
      near: isCam ? SceneNode.defaultNear : SceneNode.defaultNear,
      far: isCam ? SceneNode.defaultFar : SceneNode.defaultFar,
    );
    setState(() {
      _doc = doc.withNodeAdded(node);
      _selectedNodeId = node.id;
      _syncNameField(node);
      _dirty = true;
    });
  }

  void _setNodeType(String type) {
    final t = SceneNodeTypes.normalize(type);
    final doc = _doc;
    final id = _selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? current;
    for (final n in doc.nodes) {
      if (n.id == id) {
        current = n;
        break;
      }
    }
    if (current == null) return;
    // Keep color unless switching to camera and still on a sprite default.
    final color = t == SceneNodeTypes.camera &&
            current.color == ScenePalette.forType(SceneNodeTypes.sprite)
        ? ScenePalette.forType(t)
        : current.color;
    // Cameras stay axis-aligned rects — drop polygon verts.
    final updated = t == SceneNodeTypes.camera
        ? current.copyWith(type: t, color: color, clearPoints: true)
        : current.copyWith(type: t, color: color);
    setState(() {
      _doc = doc.withNodeUpdated(updated);
      _selectedNodeId = id;
      if (t == SceneNodeTypes.camera) _editPointIndex = null;
      _dirty = true;
    });
  }

  void _setNodeColor(int argb) {
    _updateSelectedNode((n) => n.copyWith(color: argb));
  }

  void _toggleGrid() {
    final doc = _doc;
    if (doc == null) return;
    setState(() {
      _doc = doc.copyWith(showGrid: !doc.showGrid);
      _dirty = true;
    });
  }

  void _removeSelectedNode() {
    final doc = _doc;
    final id = _selectedNodeId;
    if (doc == null || id == null) return;
    setState(() {
      _doc = doc.withNodeRemoved(id);
      _selectedNodeId = null;
      _editPointIndex = null;
      _nameEditNodeId = null;
      _nameCtrl.clear();
      _dirty = true;
    });
  }

  /// delta -1 = send backward (earlier paint), +1 = bring forward (later paint).
  void _reorderNode(String id, int delta) {
    final doc = _doc;
    if (doc == null || delta == 0) return;
    final list = List<SceneNode>.from(doc.nodes);
    final i = list.indexWhere((n) => n.id == id);
    if (i < 0) return;
    final j = (i + delta).clamp(0, list.length - 1);
    if (j == i) return;
    final node = list.removeAt(i);
    list.insert(j, node);
    setState(() {
      _doc = doc.copyWith(nodes: list);
      _selectedNodeId = id;
      _dirty = true;
    });
  }

  void _syncNameField(SceneNode? node) {
    if (node == null) {
      _nameEditNodeId = null;
      _nameCtrl.clear();
      return;
    }
    if (_nameEditNodeId != node.id) {
      _nameEditNodeId = node.id;
      _nameCtrl.text = node.name;
    }
  }

  void _selectNode(String id) {
    final doc = _doc;
    if (doc == null) return;
    SceneNode? node;
    for (final n in doc.nodes) {
      if (n.id == id) {
        node = n;
        break;
      }
    }
    setState(() {
      final same = _selectedNodeId == id;
      _selectedNodeId = id;
      // Re-tapping the same polygon must not wipe the active vertex —
      // that was dropping pad control mid-edit.
      if (!same) {
        _editPointIndex = (node != null && node.hasPoints) ? 0 : null;
      } else if (node != null &&
          node.hasPoints &&
          _editPointIndex != null &&
          (_editPointIndex! < 0 ||
              _editPointIndex! >= node.points!.length)) {
        _editPointIndex = 0;
      }
      _syncNameField(node);
    });
  }

  void _updateSelectedNode(SceneNode Function(SceneNode) fn) {
    final doc = _doc;
    final id = _selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? current;
    for (final n in doc.nodes) {
      if (n.id == id) {
        current = n;
        break;
      }
    }
    if (current == null) return;
    final updated = fn(current);
    setState(() {
      _doc = doc.withNodeUpdated(updated);
      _selectedNodeId = id;
      if (_nameEditNodeId == id && updated.name != _nameCtrl.text) {
        _nameCtrl.text = updated.name;
      }
      _dirty = true;
    });
  }

  void _renameSelected(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    _updateSelectedNode((n) => n.copyWith(name: trimmed));
  }

  void _resizeSelected(double delta) {
    // Prefer vertex-aware path so points mode bbox stays in sync.
    _nudgeSelected(dw: delta, dh: delta);
  }

  /// Nudge position or size by small steps (bottom transform strip).
  void _nudgeSelected({
    double dx = 0,
    double dy = 0,
    double dw = 0,
    double dh = 0,
  }) {
    final doc = _doc;
    final id = _selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? current;
    for (final n in doc.nodes) {
      if (n.id == id) {
        current = n;
        break;
      }
    }
    if (current == null) return;

    // Points mode: shift or scale vertices, then refresh bounds.
    if (current.hasPoints) {
      var pts = List<ScenePoint>.from(current.points!);
      if (dx != 0 || dy != 0) {
        pts = pts
            .map((p) => ScenePoint(p.x + dx, p.y + dy))
            .toList();
      }
      if (dw != 0 || dh != 0) {
        final b = SceneNode.boundsOf(pts);
        final ox = b.$1;
        final oy = b.$2;
        final ow = b.$3 <= 0 ? 1.0 : b.$3;
        final oh = b.$4 <= 0 ? 1.0 : b.$4;
        final nw = (ow + dw).clamp(24.0, 512.0);
        final nh = (oh + dh).clamp(24.0, 512.0);
        final sx = nw / ow;
        final sy = nh / oh;
        pts = pts
            .map(
              (p) => ScenePoint(
                ox + (p.x - ox) * sx,
                oy + (p.y - oy) * sy,
              ),
            )
            .toList();
      }
      // Keep inside stage after nudge (apply X/Y independently; no overwrite).
      final b2 = SceneNode.boundsOf(pts);
      var shiftX = 0.0;
      var shiftY = 0.0;
      if (b2.$1 < 0) {
        shiftX = -b2.$1;
      } else if (b2.$1 + b2.$3 > doc.width) {
        shiftX = doc.width - (b2.$1 + b2.$3);
      }
      if (b2.$2 < 0) {
        shiftY = -b2.$2;
      } else if (b2.$2 + b2.$4 > doc.height) {
        shiftY = doc.height - (b2.$2 + b2.$4);
      }
      if (shiftX != 0 || shiftY != 0) {
        pts = pts
            .map((p) => ScenePoint(p.x + shiftX, p.y + shiftY))
            .toList();
      }
      final b3 = SceneNode.boundsOf(pts);
      setState(() {
        _doc = doc.withNodeUpdated(
          current!.copyWith(
            x: b3.$1,
            y: b3.$2,
            w: b3.$3,
            h: b3.$4,
            points: pts,
          ),
        );
        _selectedNodeId = id;
        _dirty = true;
      });
      return;
    }

    var nx = current.x + dx;
    var ny = current.y + dy;
    var nw = current.w + dw;
    var nh = current.h + dh;
    if (nw < 24) nw = 24;
    if (nh < 24) nh = 24;
    if (nx < 0) nx = 0;
    if (ny < 0) ny = 0;
    if (nx + nw > doc.width) {
      if (dw != 0) {
        nw = doc.width - nx;
      } else {
        nx = doc.width - nw;
      }
    }
    if (ny + nh > doc.height) {
      if (dh != 0) {
        nh = doc.height - ny;
      } else {
        ny = doc.height - nh;
      }
    }
    nw = nw.clamp(24.0, 512.0);
    nh = nh.clamp(24.0, 512.0);
    setState(() {
      _doc = doc.withNodeUpdated(
        current!.copyWith(x: nx, y: ny, w: nw, h: nh),
      );
      _selectedNodeId = id;
      _dirty = true;
    });
  }

  void _moveNode(String id, double x, double y) {
    final doc = _doc;
    if (doc == null) return;
    final nodes = doc.nodes.map((n) {
      if (n.id != id) return n;
      final maxX = (doc.width - n.w).clamp(0, doc.width.toDouble()).toDouble();
      final maxY = (doc.height - n.h).clamp(0, doc.height.toDouble()).toDouble();
      final nx = x.clamp(0, maxX).toDouble();
      final ny = y.clamp(0, maxY).toDouble();
      final dx = nx - n.x;
      final dy = ny - n.y;
      if (n.hasPoints) {
        final shifted = n.points!
            .map((p) => ScenePoint(p.x + dx, p.y + dy))
            .toList();
        final b = SceneNode.boundsOf(shifted);
        return n.copyWith(
          x: b.$1,
          y: b.$2,
          w: b.$3,
          h: b.$4,
          points: shifted,
        );
      }
      return n.copyWith(x: nx, y: ny);
    }).toList();
    setState(() {
      _doc = doc.copyWith(nodes: nodes);
      _selectedNodeId = id;
      _dirty = true;
    });
  }

  void _enablePointsOnSelected() {
    final doc = _doc;
    final id = _selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? cur;
    for (final n in doc.nodes) {
      if (n.id == id) {
        cur = n;
        break;
      }
    }
    if (cur == null || cur.hasPoints) return;
    // Cameras stay rect for now.
    if (cur.type == SceneNodeTypes.camera) return;
    final pts = cur.rectAsPoints();
    setState(() {
      _doc = doc.withNodeUpdated(cur!.copyWith(points: pts));
      _selectedNodeId = id;
      _editPointIndex = 0; // start on first vertex for pad control
      _dirty = true;
    });
  }

  /// Selected node that is in freeform points mode (for control pad).
  SceneNode? get _pointsEditNode {
    final doc = _doc;
    final id = _selectedNodeId;
    if (doc == null || id == null) return null;
    for (final n in doc.nodes) {
      if (n.id == id && n.hasPoints) return n;
    }
    return null;
  }

  void _ensureEditPointSelected() {
    final n = _pointsEditNode;
    if (n == null) return;
    final i = _editPointIndex;
    if (i == null || i < 0 || i >= n.points!.length) {
      setState(() => _editPointIndex = 0);
    }
  }

  void _clearPointsOnSelected() {
    final doc = _doc;
    final id = _selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? cur;
    for (final n in doc.nodes) {
      if (n.id == id) {
        cur = n;
        break;
      }
    }
    if (cur == null || !cur.hasPoints) return;
    setState(() {
      _doc = doc.withNodeUpdated(cur!.copyWith(clearPoints: true));
      _selectedNodeId = id;
      _editPointIndex = null;
      _dirty = true;
    });
  }

  void _movePoint(String id, int index, double sceneX, double sceneY) {
    final doc = _doc;
    if (doc == null) return;
    final nodes = doc.nodes.map((n) {
      if (n.id != id || !n.hasPoints) return n;
      if (index < 0 || index >= n.points!.length) return n;
      final sx = sceneX.clamp(0.0, doc.width.toDouble());
      final sy = sceneY.clamp(0.0, doc.height.toDouble());
      final pts = List<ScenePoint>.from(n.points!);
      pts[index] = ScenePoint(sx, sy);
      final b = SceneNode.boundsOf(pts);
      return n.copyWith(x: b.$1, y: b.$2, w: b.$3, h: b.$4, points: pts);
    }).toList();
    setState(() {
      _doc = doc.copyWith(nodes: nodes);
      _selectedNodeId = id;
      _editPointIndex = index;
      _dirty = true;
    });
  }

  /// Nudge the active vertex. Coalesces to one setState per frame.
  void _nudgeSelectedPoint({double dx = 0, double dy = 0}) {
    if (dx == 0 && dy == 0) return;
    _pendingNudgeDx += dx;
    _pendingNudgeDy += dy;
    if (_nudgeFrameScheduled) return;
    _nudgeFrameScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _nudgeFrameScheduled = false;
      if (!mounted) {
        _pendingNudgeDx = 0;
        _pendingNudgeDy = 0;
        return;
      }
      final pdx = _pendingNudgeDx;
      final pdy = _pendingNudgeDy;
      _pendingNudgeDx = 0;
      _pendingNudgeDy = 0;
      if (pdx == 0 && pdy == 0) return;
      final id = _selectedNodeId;
      final i = _editPointIndex;
      if (id == null || i == null) return;
      final nodes = _doc?.nodes;
      if (nodes == null) return;
      for (final e in nodes) {
        if (e.id == id && e.hasPoints && i >= 0 && i < e.points!.length) {
          final p = e.points![i];
          _movePoint(id, i, p.x + pdx, p.y + pdy);
          return;
        }
      }
    });
  }

  /// Insert a vertex after the selected point (or last). Midpoint of that edge.
  void _addPointOnSelected() {
    final doc = _doc;
    final id = _selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? cur;
    for (final n in doc.nodes) {
      if (n.id == id) {
        cur = n;
        break;
      }
    }
    if (cur == null || !cur.hasPoints) return;
    final pts = List<ScenePoint>.from(cur.points!);
    final n = pts.length;
    final i = (_editPointIndex ?? (n - 1)).clamp(0, n - 1);
    final a = pts[i];
    final b = pts[(i + 1) % n];
    final mid = ScenePoint((a.x + b.x) / 2, (a.y + b.y) / 2);
    pts.insert(i + 1, mid);
    final box = SceneNode.boundsOf(pts);
    setState(() {
      _doc = doc.withNodeUpdated(
        cur!.copyWith(
          x: box.$1,
          y: box.$2,
          w: box.$3,
          h: box.$4,
          points: pts,
        ),
      );
      _selectedNodeId = id;
      _editPointIndex = i + 1;
      _dirty = true;
    });
  }

  /// Remove selected vertex; keep at least 3.
  /// If no vertex is selected, removes the last one.
  void _removePointOnSelected() {
    final doc = _doc;
    final id = _selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? cur;
    for (final n in doc.nodes) {
      if (n.id == id) {
        cur = n;
        break;
      }
    }
    if (cur == null || !cur.hasPoints) return;
    final pts = List<ScenePoint>.from(cur.points!);
    if (pts.length <= 3) return;
    var i = _editPointIndex;
    if (i == null || i < 0 || i >= pts.length) {
      i = pts.length - 1;
    }
    pts.removeAt(i);
    final box = SceneNode.boundsOf(pts);
    final nextIdx = i >= pts.length ? pts.length - 1 : i;
    setState(() {
      _doc = doc.withNodeUpdated(
        cur!.copyWith(
          x: box.$1,
          y: box.$2,
          w: box.$3,
          h: box.$4,
          points: pts,
        ),
      );
      _selectedNodeId = id;
      _editPointIndex = nextIdx;
      _dirty = true;
    });
  }

  /// Resize with optional origin shift (for non-BR corners). Clamps inside stage.
  void _resizeNode(
    String id, {
    required double w,
    required double h,
    double? x,
    double? y,
    bool lockCenter = false,
  }) {
    final doc = _doc;
    if (doc == null) return;
    final nodes = doc.nodes.map((n) {
      if (n.id != id) return n;
      if (lockCenter) {
        // Rotation is around the center — keep that pivot while scaling.
        var nw = w.clamp(24.0, 512.0);
        var nh = h.clamp(24.0, 512.0);
        if (nw > doc.width) nw = doc.width.toDouble();
        if (nh > doc.height) nh = doc.height.toDouble();
        final cx = n.x + n.w / 2;
        final cy = n.y + n.h / 2;
        final maxX = math.max(0.0, doc.width - nw);
        final maxY = math.max(0.0, doc.height - nh);
        final nx = (cx - nw / 2).clamp(0.0, maxX);
        final ny = (cy - nh / 2).clamp(0.0, maxY);
        return n.copyWith(x: nx, y: ny, w: nw, h: nh);
      }
      var nx = x ?? n.x;
      var ny = y ?? n.y;
      var nw = w;
      var nh = h;
      // Min size (origin shift for non-BR corners).
      if (nw < 24) {
        if (x != null) nx = n.x + n.w - 24;
        nw = 24;
      }
      if (nh < 24) {
        if (y != null) ny = n.y + n.h - 24;
        nh = 24;
      }
      // Keep inside stage.
      if (nx < 0) {
        nw += nx;
        nx = 0;
      }
      if (ny < 0) {
        nh += ny;
        ny = 0;
      }
      if (nx + nw > doc.width) nw = doc.width - nx;
      if (ny + nh > doc.height) nh = doc.height - ny;
      // Prefer >=24 only when stage has room; never overflow after min clamp.
      final maxW = (doc.width - nx).clamp(0.0, 512.0);
      final maxH = (doc.height - ny).clamp(0.0, 512.0);
      final minW = maxW >= 24 ? 24.0 : maxW;
      final minH = maxH >= 24 ? 24.0 : maxH;
      nw = nw.clamp(minW, maxW);
      nh = nh.clamp(minH, maxH);
      return n.copyWith(x: nx, y: ny, w: nw, h: nh);
    }).toList();
    setState(() {
      _doc = doc.copyWith(nodes: nodes);
      _selectedNodeId = id;
      _dirty = true;
    });
  }


  void _beginPoseDrag() => _poseDrag = true;

  void _endPoseDrag() => _poseDrag = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    if (_loading && _doc == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return Column(
      children: [
        _sceneStrip(scheme),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(_error!, style: TextStyle(color: scheme.error)),
          ),
        Expanded(
          child: _doc == null
              ? _emptyScenes(scheme)
              : LayoutBuilder(
                  builder: (context, constraints) {
                    // Side-by-side only when both axes have room; else stack.
                    final wide = constraints.maxWidth >= 560 &&
                        constraints.maxHeight >= 300;
                    // Pad only while a vertex is active — Done hides it without dropping points.
                    final pointsPad =
                        _pointsEditNode != null && _editPointIndex != null;
                    final selected = _selectedNodeId != null;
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
                                Expanded(child: _buildCanvas(scheme)),
                                if (pointsPad) _pointsControlPad(scheme),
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
                        Expanded(child: _buildCanvas(scheme)),
                        if (pointsPad)
                          _pointsControlPad(scheme)
                        else if (selected)
                          _phoneInspector(scheme),
                      ],
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _sceneStrip(ColorScheme scheme) {
    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
      child: SizedBox(
        height: 42,
        child: Row(
          children: [
            const SizedBox(width: 8),
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 2),
                itemCount: _files.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (context, i) {
                  final name = _files[i];
                  final selected = name == _selected;
                  return ChoiceChip(
                    label: Text(
                      name.replaceAll('.json', ''),
                      style: const TextStyle(fontSize: 12),
                    ),
                    selected: selected,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => _select(name),
                  );
                },
              ),
            ),
            if (_dirty)
              const Padding(
                padding: EdgeInsets.only(right: 2),
                child: Icon(Icons.circle, size: 9, color: Colors.orange),
              ),
            // Overflow menu — strip stays free as features grow.
            PopupMenuButton<String>(
              tooltip: 'Scene menu',
              icon: const Icon(Icons.more_vert, size: 22),
              padding: EdgeInsets.zero,
              onSelected: (v) async {
                switch (v) {
                  case 'save':
                    if (_dirty && !_saving) await _save();
                    return;
                  case 'new':
                    await _createScene();
                    return;
                  case 'reload':
                    if (_dirty) {
                      final d = await _confirmDiscard();
                      if (!d || !mounted) return;
                    }
                    await _reload();
                    return;
                  case 'add_sprite':
                    _addNode(type: SceneNodeTypes.sprite);
                    return;
                  case 'add_camera':
                    _addNode(type: SceneNodeTypes.camera);
                    return;
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'save',
                  enabled: _dirty && !_saving,
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: _saving
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined, size: 20),
                    title: const Text('Save scene'),
                  ),
                ),
                const PopupMenuItem(
                  value: 'new',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.note_add_outlined, size: 20),
                    title: Text('New scene'),
                  ),
                ),
                const PopupMenuItem(
                  value: 'reload',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.refresh, size: 20),
                    title: Text('Reload'),
                  ),
                ),
                const PopupMenuDivider(),
                const PopupMenuItem(
                  value: 'add_sprite',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.crop_square, size: 20),
                    title: Text('Add sprite'),
                  ),
                ),
                const PopupMenuItem(
                  value: 'add_camera',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.videocam_outlined, size: 20),
                    title: Text('Add camera'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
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
                  final sel = n.id == _selectedNodeId;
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
                    onSelected: (_) => _selectNode(n.id),
                  );
                },
              ),
            ),
            // Quick add still here; full scene actions live in ⋮ menu.
            IconButton(
              tooltip: 'Add sprite',
              icon: const Icon(Icons.add, size: 22),
              onPressed: () => _addNode(type: SceneNodeTypes.sprite),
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
    if (doc != null && _selectedNodeId != null) {
      for (final n in doc.nodes) {
        if (n.id == _selectedNodeId) {
          node = n;
          break;
        }
      }
    }
    if (node == null) return const SizedBox.shrink();
    return ScenePhoneInspector(
      scheme: scheme,
      node: node,
      onBeginPointsEdit: () => setState(() => _editPointIndex = 0),
      onEnablePoints: _enablePointsOnSelected,
      onClearPoints: _clearPointsOnSelected,
      onDelete: _removeSelectedNode,
      onSetType: _setNodeType,
      onSetColor: _setNodeColor,
      onNudgeSize: ({required double dw, required double dh}) =>
          _nudgeSelected(dw: dw, dh: dh),
      onRotateDelta: (axis, d) {
        _updateSelectedNode((n) {
          return switch (axis) {
            'rx' => n.copyWith(rx: n.rx + d),
            'ry' => n.copyWith(ry: n.ry + d),
            'rz' => n.copyWith(rz: n.rz + d),
            _ => n,
          };
        });
      },
    );
  }

  /// Large video-editor style pad: left tool rail + full swipe surface.
  /// Height scales down in landscape / short viewports so the stage is not buried.
  Widget _pointsControlPad(ColorScheme scheme) {
    final node = _pointsEditNode;
    final idx = _editPointIndex;
    if (node == null || idx == null) return const SizedBox.shrink();
    return ScenePointsPad(
      scheme: scheme,
      node: node,
      editIndex: idx,
      onDone: () => setState(() => _editPointIndex = null),
      onAddPoint: _addPointOnSelected,
      onRemovePoint: _removePointOnSelected,
      onSelectIndex: (i) => setState(() => _editPointIndex = i),
      onNudge: ({required double dx, required double dy}) =>
          _nudgeSelectedPoint(dx: dx, dy: dy),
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
                  onSelected: (t) => _addNode(type: t),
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
          if (_selectedNodeId != null) ...[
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
    if (doc != null && _selectedNodeId != null) {
      for (final n in doc.nodes) {
        if (n.id == _selectedNodeId) {
          node = n;
          break;
        }
      }
    }
    if (node == null) return const SizedBox.shrink();

    Widget stepper(String label, int value, VoidCallback onMinus, VoidCallback onPlus) {
      return Expanded(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: TextStyle(fontSize: 11, color: scheme.outline)),
            IconButton(
              icon: const Icon(Icons.remove, size: 16),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onPressed: onMinus,
            ),
            Text('$value', style: const TextStyle(fontSize: 12)),
            IconButton(
              icon: const Icon(Icons.add, size: 16),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onPressed: onPlus,
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 1, 4, 1),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _nameCtrl,
            style: const TextStyle(fontSize: 12),
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'Name',
              border: OutlineInputBorder(),
              contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            ),
            textInputAction: TextInputAction.done,
            onSubmitted: _renameSelected,
            onChanged: (v) {
              if (v.trim().isNotEmpty) _renameSelected(v);
            },
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              for (final t in SceneNodeTypes.all)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: ChoiceChip(
                    label: Text(t, style: const TextStyle(fontSize: 11)),
                    selected: node.type == t,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => _setNodeType(t),
                  ),
                ),
              const Spacer(),
              IconButton(
                tooltip: 'Remove node',
                icon: Icon(Icons.delete_outline, size: 18, color: scheme.error),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                onPressed: _removeSelectedNode,
              ),
            ],
          ),
          // Edit points (sprites only)
          if (node.type != SceneNodeTypes.camera)
            Padding(
              padding: const EdgeInsets.only(bottom: 0),
              child: Row(
                children: [
                  Text(
                    node.hasPoints ? 'Points' : 'Rect',
                    style: TextStyle(fontSize: 11, color: scheme.outline),
                  ),
                  const SizedBox(width: 6),
                  if (!node.hasPoints)
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 28),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: _enablePointsOnSelected,
                      child: const Text('Edit points', style: TextStyle(fontSize: 12)),
                    )
                  else ...[
                    Text(
                      '${node.points!.length} verts',
                      style: const TextStyle(fontSize: 11),
                    ),
                    IconButton(
                      tooltip: 'Add vertex',
                      icon: const Icon(Icons.add, size: 18),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                      onPressed: _addPointOnSelected,
                    ),
                    IconButton(
                      tooltip: 'Remove vertex',
                      icon: const Icon(Icons.remove, size: 18),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                      onPressed: node.points!.length > 3
                          ? _removePointOnSelected
                          : null,
                    ),
                    const Spacer(),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 28),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: _clearPointsOnSelected,
                      child: const Text('Back to rect', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ],
              ),
            ),
          // Transform: node X/Y or selected vertex Px/Py (YOKOSO-style point coords)
          if (node.hasPoints &&
              _editPointIndex != null &&
              _editPointIndex! >= 0 &&
              _editPointIndex! < node.points!.length) ...[
            Row(
              children: [
                Text(
                  'P${_editPointIndex! + 1}',
                  style: TextStyle(fontSize: 11, color: scheme.outline),
                ),
                const SizedBox(width: 4),
                stepper(
                  'X',
                  node.points![_editPointIndex!].x.round(),
                  () => _nudgeSelectedPoint(dx: -8),
                  () => _nudgeSelectedPoint(dx: 8),
                ),
                stepper(
                  'Y',
                  node.points![_editPointIndex!].y.round(),
                  () => _nudgeSelectedPoint(dy: -8),
                  () => _nudgeSelectedPoint(dy: 8),
                ),
              ],
            ),
          ] else
            Row(
              children: [
                stepper('X', node.x.round(), () => _nudgeSelected(dx: -8), () => _nudgeSelected(dx: 8)),
                stepper('Y', node.y.round(), () => _nudgeSelected(dy: -8), () => _nudgeSelected(dy: 8)),
              ],
            ),
          // Size: W H (bbox; scales verts when in points mode)
          Row(
            children: [
              stepper('W', node.w.round(), () => _nudgeSelected(dw: -8), () => _nudgeSelected(dw: 8)),
              stepper('H', node.h.round(), () => _nudgeSelected(dh: -8), () => _nudgeSelected(dh: 8)),
            ],
          ),
          // 3D foundation: Z / zDepth on nodes; FOV / near / far on cameras
          Row(
            children: [
              stepper(
                'Z',
                node.z.round(),
                () => _updateSelectedNode((n) => n.copyWith(z: n.z - 8)),
                () => _updateSelectedNode((n) => n.copyWith(z: n.z + 8)),
              ),
              if (!node.isCamera)
                stepper(
                  'Zd',
                  node.zDepth.round(),
                  () => _updateSelectedNode(
                    (n) => n.copyWith(zDepth: (n.zDepth - 8).clamp(0.0, 1e6)),
                  ),
                  () => _updateSelectedNode(
                    (n) => n.copyWith(zDepth: (n.zDepth + 8).clamp(0.0, 1e6)),
                  ),
                ),
              if (node.isCamera)
                stepper(
                  'FOV',
                  node.fov.round(),
                  () => _updateSelectedNode(
                    (n) => n.copyWith(fov: (n.fov - 5).clamp(1.0, 179.0)),
                  ),
                  () => _updateSelectedNode(
                    (n) => n.copyWith(fov: (n.fov + 5).clamp(1.0, 179.0)),
                  ),
                ),
            ],
          ),
          // Orientation (degrees). Two per row — sidebar is ~200px.
          Row(
            children: [
              stepper(
                'RX',
                node.rx.round(),
                () => _updateSelectedNode((n) => n.copyWith(rx: n.rx - 15)),
                () => _updateSelectedNode((n) => n.copyWith(rx: n.rx + 15)),
              ),
              stepper(
                'RY',
                node.ry.round(),
                () => _updateSelectedNode((n) => n.copyWith(ry: n.ry - 15)),
                () => _updateSelectedNode((n) => n.copyWith(ry: n.ry + 15)),
              ),
            ],
          ),
          Row(
            children: [
              stepper(
                'RZ',
                node.rz.round(),
                () => _updateSelectedNode((n) => n.copyWith(rz: n.rz - 15)),
                () => _updateSelectedNode((n) => n.copyWith(rz: n.rz + 15)),
              ),
              const Expanded(child: SizedBox.shrink()),
            ],
          ),
          if (node.isCamera)
            Row(
              children: [
                stepper(
                  'Near',
                  node.near < 1
                      ? (node.near * 10).round()
                      : node.near.round(),
                  () => _updateSelectedNode((n) {
                    final v = n.near <= 1
                        ? (n.near - 0.1).clamp(0.01, n.far - 0.01)
                        : (n.near - 1).clamp(0.01, n.far - 0.01);
                    return n.copyWith(near: v);
                  }),
                  () => _updateSelectedNode((n) {
                    final v = n.near < 1
                        ? (n.near + 0.1).clamp(0.01, n.far - 0.01)
                        : (n.near + 1).clamp(0.01, n.far - 0.01);
                    return n.copyWith(near: v);
                  }),
                ),
                stepper(
                  'Far',
                  node.far.round(),
                  () => _updateSelectedNode((n) {
                    final v = (n.far - 10).clamp(n.near + 0.01, 100000.0);
                    return n.copyWith(far: v);
                  }),
                  () => _updateSelectedNode((n) {
                    final v = (n.far + 10).clamp(n.near + 0.01, 100000.0);
                    return n.copyWith(far: v);
                  }),
                ),
              ],
            ),
          // Color
          SizedBox(
            height: 26,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: ScenePalette.colors.length,
              separatorBuilder: (_, __) => const SizedBox(width: 5),
              itemBuilder: (context, i) {
                final c = ScenePalette.colors[i];
                final selected = node!.color == c;
                return GestureDetector(
                  onTap: () => _setNodeColor(c),
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: Color(c),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: selected ? scheme.onSurface : scheme.outlineVariant,
                        width: selected ? 2.2 : 1,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          // Mesh link (sprites → GameAssets.hpp makers)
          if (node.type != SceneNodeTypes.camera) ...[
            const SizedBox(height: 2),
            SizedBox(
              height: 28,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final id in SceneMeshes.all)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: ChoiceChip(
                        label: Text(
                          SceneMeshes.label(id),
                          style: const TextStyle(fontSize: 10),
                        ),
                        selected: SceneMeshes.normalize(node.mesh) == id,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onSelected: (_) => _updateSelectedNode(
                          (n) => n.copyWith(mesh: id),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 2),
            SizedBox(
              height: 32,
              child: TextFormField(
                key: ValueKey('sprite-${node.id}-${node.sprite}'),
                initialValue: node.sprite,
                style: const TextStyle(fontSize: 11),
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'Sprite (assets/…png)',
                  border: OutlineInputBorder(),
                  contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                ),
                onFieldSubmitted: (v) {
                  final s = SceneSprites.normalize(v);
                  _updateSelectedNode((n) => n.copyWith(sprite: s));
                  if (s.isNotEmpty) _sprites.prefer(s);
                },
              ),
            ),
            if (_assetImages.isNotEmpty) ...[
              const SizedBox(height: 2),
              SizedBox(
                height: 28,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: ChoiceChip(
                        label: const Text('None', style: TextStyle(fontSize: 10)),
                        selected: node.sprite.isEmpty,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onSelected: (_) => _updateSelectedNode(
                          (n) => n.copyWith(sprite: ''),
                        ),
                      ),
                    ),
                    for (final path in _assetImages)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: ChoiceChip(
                          label: Text(
                            path.startsWith('assets/')
                                ? path.substring(7)
                                : path,
                            style: const TextStyle(fontSize: 10),
                          ),
                          selected: node.sprite == path,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          onSelected: (_) {
                            _updateSelectedNode((n) => n.copyWith(sprite: path));
                            _sprites.prefer(path);
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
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
      selectedId: _selectedNodeId,
      onSelect: _selectNode,
      onReorder: _reorderNode,
    );
  }

  Widget _buildCanvas(ColorScheme scheme) {
    final doc = _doc!;
    return LayoutBuilder(
      builder: (context, constraints) {
        const pad = 12.0;
        final maxW = (constraints.maxWidth - pad * 2).clamp(40.0, double.infinity);
        final maxH = (constraints.maxHeight - pad * 2 - 24).clamp(40.0, double.infinity);
        // Corrupt / zero scene size must not produce NaN layout or infinite scale.
        final docW = doc.width <= 0 ? 1.0 : doc.width.toDouble();
        final docH = doc.height <= 0 ? 1.0 : doc.height.toDouble();
        final aspect = docW / docH;
        double w = maxW;
        double h = w / aspect;
        if (h > maxH) {
          h = maxH;
          w = h * aspect;
        }
        if (w <= 0 || h <= 0 || !w.isFinite || !h.isFinite) {
          return const SizedBox.shrink();
        }
        final scaleX = w / docW;
        final scaleY = h / docH;

        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(
                        '${doc.name}  ·  ${doc.width}×${doc.height}  ·  ${doc.nodes.length}'
                        '${_dirty ? '  ·  unsaved' : ''}',
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                              color: scheme.outline,
                            ),
                      ),
                    ),
                    IconButton(
                      tooltip: _playing ? 'Stop preview' : 'Play 2D preview',
                      icon: Icon(
                        _playing ? Icons.stop : Icons.play_arrow,
                        size: 20,
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: _togglePlay,
                    ),
                    IconButton(
                      tooltip: _play.projectMode == SceneProjectMode.soft
                          ? 'Projection: Soft (tap → NDC)'
                          : 'Projection: NDC (tap → Soft)',
                      icon: Icon(
                        _play.projectMode == SceneProjectMode.soft
                            ? Icons.view_in_ar_outlined
                            : Icons.view_in_ar,
                        size: 18,
                        color: _play.projectMode == SceneProjectMode.ndc
                            ? scheme.primary
                            : null,
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        setState(() => _play.toggleProjectMode());
                      },
                    ),
                    IconButton(
                      tooltip: doc.showGrid ? 'Hide grid' : 'Show grid',
                      icon: Icon(
                        doc.showGrid ? Icons.grid_on : Icons.grid_off,
                        size: 18,
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: _playing ? null : _toggleGrid,
                    ),
                  ],
                ),
              ),
              Container(
                width: w,
                height: h,
                decoration: BoxDecoration(
                  color: const Color(0xFF1A1A22),
                  border: Border.all(color: scheme.outlineVariant),
                  borderRadius: BorderRadius.circular(8),
                ),
                clipBehavior: Clip.hardEdge,
                child: Focus(
                  focusNode: _play.focusNode,
                  autofocus: _playing,
                  canRequestFocus: _playing,
                  onKeyEvent: _play.onKey,
                  child: Stack(
                  children: [
                    // Graphical 2D stage (play ticker only rebuilds this layer).
                    Positioned.fill(
                      child: ListenableBuilder(
                        // playTime for ticks; controller for steer / mode.
                        listenable: Listenable.merge([_play, _play.playTime]),
                        builder: (context, _) {
                          return CustomPaint(
                            painter: SceneStagePainter(
                              doc: doc,
                              selectedId:
                                  _playing ? null : _selectedNodeId,
                              editPointIndex:
                                  _playing ? null : _editPointIndex,
                              showGrid: doc.showGrid,
                              playTime: _playing ? _play.playTime.value : 0.0,
                              projectMode: _play.projectMode,
                              playState: _playing ? _play.playState : null,
                              spriteCache: _sprites,
                            ),
                          );
                        },
                      ),
                    ),
                    if (doc.nodes.isEmpty)
                      Center(
                        child: Text(
                          'Dark void — add sprites, cameras, meshes as you build',
                          style: TextStyle(color: scheme.outline),
                        ),
                      ),
                    // Interactive edit handles only when not in play loop.
                    if (!_playing)
                      for (final n in doc.nodes)
                        SceneNodeChrome(
                          node: n,
                          selected: n.id == _selectedNodeId,
                          editPointIndex: _editPointIndex,
                          poseDrag: _poseDrag,
                          scaleX: scaleX,
                          scaleY: scaleY,
                          stageW: w,
                          stageH: h,
                          scheme: scheme,
                          resolveNode: () {
                            final nodes = _doc?.nodes;
                            if (nodes == null) return null;
                            for (final e in nodes) {
                              if (e.id == n.id) return e;
                            }
                            return null;
                          },
                          onSelect: _selectNode,
                          onMove: _moveNode,
                          onResize: (id, {required w, required h, x, y, lockCenter = false}) =>
                              _resizeNode(id, w: w, h: h, x: x, y: y, lockCenter: lockCenter),
                          onSpinDegrees: (id, deg) {
                            if (_selectedNodeId != id) return;
                            _updateSelectedNode((node) => node.copyWith(rz: deg));
                          },
                          onBeginPoseDrag: _beginPoseDrag,
                          onEndPoseDrag: _endPoseDrag,
                          onSelectPoint: (i) => setState(() => _editPointIndex = i),
                          onMovePoint: _movePoint,
                          onAddPoint: _addPointOnSelected,
                          paintBody: false,
                        ),
                    // Mobile sample control: virtual stick → Player steer.
                    if (_playing)
                      Positioned(
                        left: 10,
                        bottom: 10,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            PlayTouchStick(
                              scheme: scheme,
                              onSteer: (o) {
                                if (!mounted || !_playing) return;
                                _play.setSteer(o);
                              },
                            ),
                            const SizedBox(width: 10),
                            PlayTouchZPad(
                              scheme: scheme,
                              onSteerZ: (z) {
                                if (!mounted || !_playing) return;
                                _play.setSteerZ(z);
                              },
                            ),
                          ],
                        ),
                      ),
                    // Trigger feedback: edge event + Stay-style Inside (low-end).
                    if (_playing)
                      Positioned(
                        right: 10,
                        top: 10,
                        child: ListenableBuilder(
                          listenable:
                              Listenable.merge([_play, _play.playTime]),
                          builder: (context, _) {
                            final ps = _play.playState;
                            final inside = ps?.insideTriggers ?? const {};
                            final events = _play.lastTriggerEvents;
                            final doc = _doc;
                            String nameOf(String id) {
                              if (doc == null) return id;
                              for (final n in doc.nodes) {
                                if (n.id == id) return n.name;
                              }
                              return id;
                            }

                            final chips = <Widget>[];
                            if (_play.playWon) {
                              chips.add(_triggerChip('WIN', Colors.green.shade700));
                            }
                            if (_play.hasCheckpoint) {
                              chips.add(
                                _triggerChip('CKPT', Colors.indigo.shade600),
                              );
                            }
                            if (inside.isNotEmpty) {
                              final names = inside.map(nameOf).join(', ');
                              chips.add(_triggerChip(
                                'Inside $names',
                                Colors.amber.shade800,
                              ));
                            }
                            if (events.isNotEmpty) {
                              final e = events.last;
                              final enter =
                                  e.kind == SceneTriggerKind.enter;
                              chips.add(_triggerChip(
                                enter
                                    ? 'Enter ${e.name}'
                                    : 'Exit ${e.name}',
                                enter ? Colors.teal : Colors.blueGrey,
                              ));
                            }
                            if (chips.isEmpty) {
                              return const SizedBox.shrink();
                            }
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (var i = 0; i < chips.length; i++) ...[
                                  if (i > 0) const SizedBox(height: 4),
                                  chips[i],
                                ],
                              ],
                            );
                          },
                        ),
                      ),
                  ],
                ), // Stack
                ), // Focus (play keyboard)
              ),
            ],
          ),
        );
      },
    );
  }

