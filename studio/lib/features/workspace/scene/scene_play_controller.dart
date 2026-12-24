import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'scene_budget.dart';
import 'scene_code_bridge.dart';
import 'scene_model.dart';
import 'scene_play_state.dart';
import 'scene_project.dart';
import 'scene_service.dart';

/// Play-preview loop for the scene stage (Flutter ticker — not proot).
///
/// Owns time, steer, keyboard focus helpers, Soft/NDC mode, and
/// [ScenePlayState] (real dt integration). UI calls [toggle] / [stop];
/// stage listens to [playTime] for repaints.
class ScenePlayController extends ChangeNotifier {
  double _camYawOffset = 0;
  double _camPitchOffset = 0;

  double get camYawOffset => _camYawOffset;
  double get camPitchOffset => _camPitchOffset;
  double _camZoomOffset = 0;
  double get camZoomOffset => _camZoomOffset;

  void adjustCameraOrbit(double dYaw, double dPitch) {
    final nextYaw = (_camYawOffset + dYaw).clamp(-60.0, 60.0).toDouble();
    final nextPitch = (_camPitchOffset + dPitch).clamp(-35.0, 35.0).toDouble();
    if (nextYaw == _camYawOffset && nextPitch == _camPitchOffset) return;
    _camYawOffset = nextYaw;
    _camPitchOffset = nextPitch;
    notifyListeners();
  }

  void adjustCameraZoom(double dZoom) {
    final nextZoom = (_camZoomOffset + dZoom).clamp(-400.0, 350.0).toDouble();
    if (nextZoom == _camZoomOffset) return;
    _camZoomOffset = nextZoom;
    notifyListeners();
  }

  void resetCameraOrbit() {
    if (_camYawOffset == 0 && _camPitchOffset == 0 && _camZoomOffset == 0)
      return;
    _camYawOffset = 0;
    _camPitchOffset = 0;
    _camZoomOffset = 0;
    notifyListeners();
  }

  ScenePlayController(this._vsync) {
    focusNode.addListener(_onFocusChange);
  }

  final TickerProvider _vsync;

  final ValueNotifier<double> playTime = ValueNotifier(0.0);

  /// Aggregated per-tick CPU frame time (see [FrameTelemetry]). Zero-cost
  /// integer bookkeeping on every ticker tick; one small snapshot per paint
  /// for the toolbar readout.
  final FrameTelemetry frameTelemetry = FrameTelemetry();

  /// Latest consumed frame window (null until the first paint of a session,
  /// cleared on stop). Toolbar listens here — no parent rebuild needed.
  final ValueNotifier<FrameTelemetrySnapshot?> frameStats = ValueNotifier(null);
  final FocusNode focusNode = FocusNode(debugLabel: 'scenePlay');

  bool _playing = false;
  bool get playing => _playing;

  SceneProjectMode projectMode = SceneProjectMode.soft;

  Offset _steer = Offset.zero;
  Offset get steer => _steer;

  double _steerZ = 0;
  double get steerZ => _steerZ;

  ScenePlayState? _playState;
  ScenePlayState? get playState => _playState;

  /// Snapshot doc for solid collision while playing.
  SceneDoc? _playDoc;

  /// Ring of recent trigger enter/exit events (newest last). Cap 32.
  final List<SceneTriggerEvent> _triggerEvents = [];
  List<SceneTriggerEvent> get lastTriggerEvents =>
      List.unmodifiable(_triggerEvents);

  static const int maxTriggerEvents = 32;

  /// Set when Player enters a Win role (including legacy `TriggerWin*`);
  /// cleared on stop.
  bool _playWon = false;
  bool get playWon => _playWon;

  bool get hasCheckpoint => _playState?.hasCheckpoint ?? false;

  static const double defaultGravity = 680.0;
  bool _gravityEnabled = false;
  bool get gravityEnabled => _gravityEnabled;
  bool _jumpQueued = false;

  void toggleGravity() {
    _gravityEnabled = !_gravityEnabled;
    final ps = _playState;
    if (ps != null) {
      ps.gravity = _gravityEnabled ? defaultGravity : 0.0;
    }
    notifyListeners();
  }

  void applyBridgeCommand(SceneBridgeCommand cmd) {
    final ps = _playState;
    switch (cmd.kind) {
      case SceneBridgeKind.gravity:
        _gravityEnabled = cmd.x > 0;
        if (ps != null) ps.gravity = cmd.x > 0 ? cmd.x : 0.0;
        notifyListeners();
        break;
      case SceneBridgeKind.jump:
        requestJump();
        break;
      case SceneBridgeKind.steer:
        setSteer(Offset(cmd.x, cmd.y));
        setSteerZ(cmd.z);
        break;
      case SceneBridgeKind.move:
        if (ps != null && cmd.target != null) {
          ps.moveNode(
            cmd.target!,
            cmd.x,
            cmd.y,
            z: cmd.z.isFinite ? cmd.z : null,
            doc: _playDoc,
          );
          notifyListeners();
        }
        break;
      case SceneBridgeKind.addScore:
        if (ps != null) {
          ps.addScore(cmd.intValue);
          notifyListeners();
        }
        break;
      case SceneBridgeKind.checkpoint:
        if (ps != null) {
          ps.saveCheckpoint();
          _persistCheckpoint(ps);
          notifyListeners();
        }
        break;
      case SceneBridgeKind.respawn:
        if (ps != null) {
          ps.respawnPlayer();
          notifyListeners();
        }
        break;
    }
  }

  void requestJump() {
    if (!_playing) return;
    _jumpQueued = true;
  }

  SceneService? _ckptService;
  String? _ckptScene;

  void bindCheckpointStore(SceneService? service, String? sceneFile) {
    _ckptService = service;
    _ckptScene = sceneFile;
  }

  /// Persist in-memory checkpoint to disk (best-effort; play loop must not block).
  void _persistCheckpoint(ScenePlayState ps) {
    final service = _ckptService;
    final scene = _ckptScene;
    if (service == null || scene == null || scene.isEmpty) return;
    final ckpt = ps.toPlayCheckpoint(scene);
    if (ckpt == null) return;
    // Fire-and-forget — play tick must stay allocation-light.
    // ignore: unawaited_futures
    service.savePlayCheckpoint(ckpt).catchError((Object e, StackTrace st) {
      debugPrint('Checkpoint save failed: $e');
    });
  }

  final Set<LogicalKeyboardKey> _keys = {};
  Ticker? _ticker;
  Duration _lastElapsed = Duration.zero;

  /// Fixed-timestep accumulator for deterministic physics.
  double _accumulator = 0;
  bool _disposed = false;

  /// Unit steer from keyboard (WASD / arrows). Touch stick calls [setSteer].
  void setSteer(Offset o) {
    if (_steer == o) return;
    _steer = o;
    notifyListeners();
  }

  /// Depth steer (−1…1). Touch Z pad or Q/E via [_syncSteerFromKeys].
  void setSteerZ(double z) {
    final v = z.clamp(-1.0, 1.0);
    if (_steerZ == v) return;
    _steerZ = v;
    notifyListeners();
  }

  void _syncSteerFromKeys() {
    var x = 0.0;
    var y = 0.0;
    var z = 0.0;
    if (_keys.contains(LogicalKeyboardKey.arrowLeft) ||
        _keys.contains(LogicalKeyboardKey.keyA)) {
      x -= 1;
    }
    if (_keys.contains(LogicalKeyboardKey.arrowRight) ||
        _keys.contains(LogicalKeyboardKey.keyD)) {
      x += 1;
    }
    if (_keys.contains(LogicalKeyboardKey.arrowUp) ||
        _keys.contains(LogicalKeyboardKey.keyW)) {
      y -= 1;
    }
    if (_keys.contains(LogicalKeyboardKey.arrowDown) ||
        _keys.contains(LogicalKeyboardKey.keyS)) {
      y += 1;
    }
    // Q = toward camera (−Z in look +Z), E = away (+Z).
    if (_keys.contains(LogicalKeyboardKey.keyQ)) z -= 1;
    if (_keys.contains(LogicalKeyboardKey.keyE)) z += 1;
    setSteer(Offset(x, y));
    if (_steerZ != z) {
      _steerZ = z;
      notifyListeners();
    }
  }

  KeyEventResult onKey(FocusNode node, KeyEvent event) {
    if (!_playing) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent) {
        requestJump();
      }
      return KeyEventResult.handled;
    }
    final interesting = key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.keyA ||
        key == LogicalKeyboardKey.keyD ||
        key == LogicalKeyboardKey.keyW ||
        key == LogicalKeyboardKey.keyS ||
        key == LogicalKeyboardKey.keyQ ||
        key == LogicalKeyboardKey.keyE;
    if (!interesting) return KeyEventResult.ignored;
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      _keys.add(key);
      _syncSteerFromKeys();
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) {
      _keys.remove(key);
      _syncSteerFromKeys();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Clear stuck keys when focus is lost (KeyUp may never arrive).
  void _onFocusChange() {
    if (focusNode.hasFocus) return;
    if (_keys.isEmpty) return;
    _keys.clear();
    _syncSteerFromKeys();
  }

  void stop({bool notify = true}) {
    _camYawOffset = 0;
    _camPitchOffset = 0;
    _camZoomOffset = 0;
    _ticker?.dispose();
    _ticker = null;
    final was = _playing;
    _playing = false;
    _steer = Offset.zero;
    _steerZ = 0;
    _keys.clear();
    _playState = null;
    _playDoc = null;
    _triggerEvents.clear();
    _playWon = false;
    _lastElapsed = Duration.zero;
    _accumulator = 0;
    frameTelemetry.reset();
    frameStats.value = null;
    if (playTime.value != 0) {
      playTime.value = 0;
    }
    if (notify && was) notifyListeners();
  }

  /// Start or stop. Pass [doc] when starting so runtime state can snapshot.
  /// Returns whether play is active after the call.
  bool toggle([SceneDoc? doc, PlayCheckpoint? checkpoint]) {
    if (_playing) {
      stop();
      return false;
    }
    if (doc == null) return false;
    _ticker?.dispose();
    _ticker = null;
    playTime.value = 0;
    _steer = Offset.zero;
    _steerZ = 0;
    _keys.clear();
    _lastElapsed = Duration.zero;
    _accumulator = 1.0 / 60.0;
    frameTelemetry.reset();
    frameStats.value = null;
    _playDoc = doc;
    _playState = ScenePlayState.fromDoc(doc);
    _playState!.gravity = _gravityEnabled ? defaultGravity : 0.0;
    _jumpQueued = false;
    if (checkpoint != null) {
      _playState!.applyPersistedCheckpoint(checkpoint);
    }
    _ticker = _vsync.createTicker((elapsed) {
      if (_disposed || !_playing) return;
      // Raw (unclamped) ticker spacing — physics clamps dt, telemetry must
      // see the real hitch. Integer math only, no allocation.
      frameTelemetry.record(elapsed.inMicroseconds);
      final rawDt = ((elapsed - _lastElapsed).inMicroseconds / 1000000.0)
          .clamp(0.0, 0.05);
      _lastElapsed = elapsed;

      // Fixed timestep physics (60 Hz) for deterministic simulation.
      final t = elapsed.inMilliseconds / 1000.0;
      final ps = _playState;
      final doc = _playDoc;
      var hadTrigger = false;

      _accumulator += rawDt;
      const fixedDt = 1.0 / 60.0;
      int steps = 0;
      while (_accumulator >= fixedDt && steps < 5) {
        final doJump = _jumpQueued;
        _jumpQueued = false;
        ps?.update(fixedDt, _steer, _steerZ, doc, doJump);
        if (ps != null && doc != null) {
          if (_collectTriggerEvents(ps, doc, t)) hadTrigger = true;
        }
        _accumulator -= fixedDt;
        steps++;
      }

      // Interpolation alpha for smooth rendering between physics frames.
      final alpha = _accumulator / fixedDt;
      ps?.setInterpolation(alpha);
      // ~30 fps paint throttle for 2 GB phones; physics still 60 Hz.
      // Trigger edges always notify so enter/exit HUD stays instant.
      if ((t - playTime.value).abs() < 1 / 30 && !hadTrigger) return;
      playTime.value = t;
      frameStats.value = frameTelemetry.take();
      if (hadTrigger) notifyListeners();
    })
      ..start();
    _playing = true;
    notifyListeners();
    return true;
  }

  bool _collectTriggerEvents(ScenePlayState ps, SceneDoc doc, double t) {
    final edges = ps.drainTriggerEdges();
    if (edges.isEmpty) return false;

    SceneNode? nodeOf(String id) {
      for (final node in doc.nodes) {
        if (node.id == id) return node;
      }
      return null;
    }

    for (final edge in edges) {
      final node = nodeOf(edge.nodeId);
      final name = node?.name ?? edge.nodeId;
      _triggerEvents.add(SceneTriggerEvent(
        kind: edge.kind,
        nodeId: edge.nodeId,
        name: name,
        time: t,
      ));

      if (edge.kind != SceneTriggerKind.enter) continue;
      // Explicit roles drive actions; automatic roles keep legacy names working.
      switch (node?.resolvedGameplayRole) {
        case SceneGameplayRole.win:
          _playWon = true;
          break;
        case SceneGameplayRole.checkpoint:
          ps.saveCheckpoint(
            position: edge.playerPosition,
            z: edge.playerZ,
          );
          _persistCheckpoint(ps);
          break;
        case SceneGameplayRole.respawn:
          ps.restoreCheckpoint();
          break;
        default:
          break;
      }
    }

    while (_triggerEvents.length > maxTriggerEvents) {
      _triggerEvents.removeAt(0);
    }
    return true;
  }

  void toggleProjectMode() {
    setProjectMode(
      projectMode == SceneProjectMode.soft
          ? SceneProjectMode.ndc
          : SceneProjectMode.soft,
    );
  }

  /// Set the CPU projection path directly (stage mode selector).
  ///
  /// Soft stays the low-end default; NDC is opt-in. No-op when unchanged, so
  /// tapping the already-active mode does not rebuild the stage.
  void setProjectMode(SceneProjectMode mode) {
    if (projectMode == mode) return;
    projectMode = mode;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    focusNode.removeListener(_onFocusChange);
    stop(notify: false);
    focusNode.dispose();
    playTime.dispose();
    frameStats.dispose();
    super.dispose();
  }
}
