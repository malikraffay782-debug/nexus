import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'scene_model.dart';

/// Persisted Player pose for a scene (disk + runtime).
class PlayCheckpoint {
  const PlayCheckpoint({
    required this.sceneFile,
    required this.x,
    required this.y,
    required this.z,
  });

  final String sceneFile;
  final double x;
  final double y;
  final double z;
}

/// One enter/exit of a Trigger* volume during play.
enum SceneTriggerKind { enter, exit }

class SceneTriggerEvent {
  const SceneTriggerEvent({
    required this.kind,
    required this.nodeId,
    required this.name,
    required this.time,
  });

  final SceneTriggerKind kind;
  final String nodeId;
  final String name;
  final double time;

  @override
  String toString() =>
      'SceneTriggerEvent(${kind.name} $name#$nodeId @${time.toStringAsFixed(2)})';
}

/// Runtime play pose — never writes scene JSON / [SceneDoc].
///
/// Holds a copy of node XY + player Z (+ velocities). [update] integrates
/// steer with real [dt] (clamped). Releasing the stick leaves the Player
/// where it stopped (no snap-back to the authored pose).
class ScenePlayState {
  ScenePlayState._({
    required this.stageW,
    required this.stageH,
    required Map<String, Offset> positions,
    required Map<String, Offset> velocities,
    required this.playerId,
    required this.playerW,
    required this.playerH,
    required this.playerHalfZ,
    required double playerZ,
    required double playerZVel,
    required this.playerAuthoredZ,
  })  : _positions = positions,
        _velocities = velocities,
        _playerZ = playerZ,
        _playerZVel = playerZVel;

  /// Snapshot from [doc] at play start.
  factory ScenePlayState.fromDoc(SceneDoc doc) {
    final positions = <String, Offset>{};
    final velocities = <String, Offset>{};
    String? playerId;
    var playerW = 64.0;
    var playerH = 64.0;
    var playerZ = 0.0;
    // Half-extent along Z for Player collision slab. Derive from authored
    // zDepth when set; fall back to 12 so flat (zDepth==0) players still
    // have a usable thickness against solid slabs.
    var playerHalfZ = 12.0;
    for (final n in doc.nodes) {
      if (n.isCamera) continue;
      positions[n.id] = Offset(n.x, n.y);
      velocities[n.id] = Offset.zero;
      if (playerId == null && n.name.toLowerCase() == 'player') {
        playerId = n.id;
        playerW = n.w > 0 ? n.w : 64.0;
        playerH = n.h > 0 ? n.h : 64.0;
        playerZ = n.z;
        if (n.zDepth.isFinite && n.zDepth > 1e-3) {
          playerHalfZ = n.zDepth * 0.5;
        }
      }
    }
    return ScenePlayState._(
      stageW: doc.width.toDouble(),
      stageH: doc.height.toDouble(),
      positions: positions,
      velocities: velocities,
      playerId: playerId,
      playerW: playerW,
      playerH: playerH,
      playerHalfZ: playerHalfZ,
      playerZ: playerZ,
      playerZVel: 0,
      playerAuthoredZ: playerZ,
    );
  }

  final double stageW;
  final double stageH;
  final String? playerId;

  /// Player node footprint at play start (for stage clamp).
  final double playerW;
  final double playerH;

  /// Half Z-thickness of the Player collision slab (from node.zDepth or 12).
  final double playerHalfZ;

  /// Authored Z at play start (runtime offset = currentZ - this).
  final double playerAuthoredZ;

  final Map<String, Offset> _positions;
  final Map<String, Offset> _velocities;
  double _playerZ;
  double _playerZVel;

  /// Previous physics state for interpolation (captured each step).
  /// Reused map — no per-step allocation on the play loop (2 GB).
  final Map<String, Offset> _prevPositions = <String, Offset>{};
  double _prevPlayerZ = 0.0;

  /// Interpolation alpha [0, 1] where 0 = prev state, 1 = curr state.
  double _interpAlpha = 0;

  /// Trigger node ids the player footprint overlaps this frame.
  final Set<String> _insideTriggers = {};
  final Set<String> _enteredTriggers = {};
  final Set<String> _exitedTriggers = {};

  double gravity = 0.0;
  double jumpSpeed = 380.0;
  bool _isGrounded = false;
  bool get isGrounded => _isGrounded;

  int _score = 0;
  int get score => _score;

  int _deaths = 0;
  int get deaths => _deaths;

  final Set<String> _collectedIds = {};
  Set<String> get collectedIds => Set.unmodifiable(_collectedIds);
  bool isCollected(String nodeId) => _collectedIds.contains(nodeId);

  Offset? _spawnPos;
  double _spawnZ = 0.0;

  /// Max simulation step (avoids huge jumps after a hitch). ~1/20 s.
  static const double maxDt = 1.0 / 20.0;

  /// Stage units per second at full stick (XY and Z).
  static const double moveSpeed = 220.0;

  /// Velocity decay when stick released (units/s² toward zero).
  static const double damping = 900.0;

  /// Soft Z range so player stays in a usable depth band (low-end safe).
  static const double zMin = -800.0;
  static const double zMax = 800.0;

  Offset positionOf(String id) => _positions[id] ?? Offset.zero;

  Offset velocityOf(String id) => _velocities[id] ?? Offset.zero;

  /// Runtime world Z for the Player (others use authored node.z).
  double get playerZ => _playerZ;

  Offset? _checkpointPos;
  double? _checkpointZ;
  bool get hasCheckpoint => _checkpointPos != null;

  void saveCheckpoint() {
    final id = playerId;
    if (id == null) return;
    _checkpointPos = _positions[id];
    _checkpointZ = _playerZ;
  }

  /// Apply disk checkpoint as current pose + in-memory checkpoint.
  void applyPersistedCheckpoint(PlayCheckpoint ckpt) {
    final id = playerId;
    if (id == null) return;
    final pos = Offset(ckpt.x, ckpt.y);
    _positions[id] = pos;
    _playerZ = ckpt.z.clamp(zMin, zMax);
    _velocities[id] = Offset.zero;
    _playerZVel = 0;
    _checkpointPos = pos;
    _checkpointZ = _playerZ;
  }

  PlayCheckpoint? toPlayCheckpoint(String sceneFile) {
    final id = playerId;
    final cp = _checkpointPos;
    if (id == null || cp == null) return null;
    return PlayCheckpoint(
      sceneFile: sceneFile,
      x: cp.dx,
      y: cp.dy,
      z: _checkpointZ ?? _playerZ,
    );
  }

  void moveNode(String idOrName, double x, double y, {double? z, SceneDoc? doc}) {
    var targetId = _positions.containsKey(idOrName) ? idOrName : null;
    if (targetId == null && doc != null) {
      final lower = idOrName.toLowerCase();
      for (final n in doc.nodes) {
        if (n.id == idOrName || n.name.toLowerCase() == lower) {
          targetId = n.id;
          break;
        }
      }
    }
    targetId ??= playerId;
    if (targetId == null) return;
    _positions[targetId] = Offset(x, y);
    _velocities[targetId] = Offset.zero;
    if (targetId == playerId && z != null && z.isFinite) {
      _playerZ = z.clamp(zMin, zMax);
      _playerZVel = 0;
    }
  }

  void addScore(int delta) {
    _score = math.max(0, _score + delta);
  }

  void respawnPlayer() {
    final id = playerId;
    if (id == null) return;
    if (hasCheckpoint) {
      restoreCheckpoint();
    } else if (_spawnPos != null) {
      _positions[id] = _spawnPos!;
      _velocities[id] = Offset.zero;
      _playerZ = _spawnZ;
      _playerZVel = 0;
    }
  }

  Map<String, Object?> toBridgeSnapshot(SceneDoc doc) {
    final id = playerId;
    final pos = id != null ? positionOf(id) : Offset.zero;
    return {
      'scene': doc.name,
      'score': _score,
      'deaths': _deaths,
      'gravity': gravity,
      'isGrounded': _isGrounded,
      'hasCheckpoint': hasCheckpoint,
      'insideTriggers': _insideTriggers.toList(),
      'player': id == null
          ? null
          : {'id': id, 'x': pos.dx, 'y': pos.dy, 'z': _playerZ},
    };
  }

  void restoreCheckpoint() {
    final id = playerId;
    final cp = _checkpointPos;
    if (id == null || cp == null) return;
    _positions[id] = cp;
    _playerZ = _checkpointZ ?? _playerZ;
    _velocities[id] = Offset.zero;
    _playerZVel = 0;
  }

  /// Trigger ids overlapping the player this frame.
  Set<String> get insideTriggers => Set.unmodifiable(_insideTriggers);

  /// Entered this frame (cleared next update start).
  Set<String> get enteredTriggers => Set.unmodifiable(_enteredTriggers);

  /// Left this frame (cleared next update start).
  Set<String> get exitedTriggers => Set.unmodifiable(_exitedTriggers);

  /// Runtime offset for drawing (interpolated for smooth motion).
  Offset runtimeOffset(SceneNode n) {
    if (n.isCamera) return Offset.zero;
    final curr = _positions[n.id];
    final prev = _prevPositions[n.id];
    if (curr == null || prev == null) return Offset.zero;
    if (_interpAlpha <= 0.0) return Offset(curr.dx - n.x, curr.dy - n.y);
    final t = _interpAlpha;
    return Offset(
      prev.dx + (curr.dx - prev.dx) * t - n.x,
      prev.dy + (curr.dy - prev.dy) * t - n.y,
    );
  }

  /// Runtime Z offset for drawing/projection (Player only, interpolated).
  double runtimeZOffset(SceneNode n) {
    if (playerId == null || n.id != playerId) return 0;
    final t = _interpAlpha;
    if (t <= 0.0) return _playerZ - playerAuthoredZ;
    return (_prevPlayerZ + (_playerZ - _prevPlayerZ) * t) - playerAuthoredZ;
  }

  /// World Z for a node during play (Player uses interpolated Z).
  double worldZ(SceneNode n) {
    if (playerId != null && n.id == playerId) {
      final t = _interpAlpha;
      if (t <= 0.0) return _playerZ;
      return _prevPlayerZ + (_playerZ - _prevPlayerZ) * t;
    }
    return n.z;
  }

  /// Center of the Player sprite in stage space, or null.
  Offset? playerCenter(SceneDoc doc) {
    final id = playerId;
    if (id == null) return null;
    SceneNode? node;
    for (final n in doc.nodes) {
      if (n.id == id) {
        node = n;
        break;
      }
    }
    if (node == null) return null;
    final p = positionOf(id);
    return Offset(p.dx + node.w * 0.5, p.dy + node.h * 0.5);
  }

  /// Set interpolation alpha for smooth rendering [0, 1].
  void setInterpolation(double alpha) {
    _interpAlpha = alpha.clamp(0.0, 1.0);
  }

  /// Integrate one frame.
  /// [steer] XY unit-ish (−1…1), stage axes (y down).
  /// [steerZ] −1…1 (Q/E or future pad); 0 = no depth input.
  void update(double dt, Offset steer, [double steerZ = 0, SceneDoc? doc, bool jump = false]) {
    var step = dt;
    if (!step.isFinite || step <= 0) return;
    if (step > maxDt) step = maxDt;

    // Capture pre-step snapshot for interpolation (reuse map).
    _prevPositions
      ..clear()
      ..addAll(_positions);
    _prevPlayerZ = _playerZ;

    final id = playerId;
    if (id == null) return;

    var pos = _positions[id] ?? Offset.zero;
    var vel = _velocities[id] ?? Offset.zero;
    final prevVy = vel.dy;

    final sx = steer.dx.clamp(-1.0, 1.0);
    final sy = steer.dy.clamp(-1.0, 1.0);
    final mag = math.sqrt(sx * sx + sy * sy);

    // Dead-zone 0.08 (touch rest + noise); above it, magnitude shapes speed.
    const dead = 0.08;
    if (mag > dead) {
      final shaped = ((mag - dead) / (1.0 - dead)).clamp(0.0, 1.0);
      final inv = 1.0 / mag;
      vel = Offset(sx * inv * shaped * moveSpeed, sy * inv * shaped * moveSpeed);
    } else {
      // Release: damp velocity; do not snap position back to authored pose.
      final vMag = vel.distance;
      if (vMag < 1.0) {
        vel = Offset.zero;
      } else {
        final decel = damping * step;
        final scale = math.max(0.0, (vMag - decel) / vMag);
        vel = vel * scale;
      }
    }

    final prev = pos;
    final prevZ = _playerZ;
    _spawnPos ??= pos;
    if (gravity > 0) {
      if (jump && _isGrounded) {
        vel = Offset(vel.dx, -jumpSpeed);
        _isGrounded = false;
      } else {
        vel = Offset(vel.dx, prevVy + gravity * step);
      }
    }
    pos = Offset(pos.dx + vel.dx * step, pos.dy + vel.dy * step);

    // Clamp top-left using the player's real footprint.
    const margin = 8.0;
    final maxX = math.max(margin, stageW - playerW - margin);
    final maxY = math.max(margin, stageH - playerH - margin);
    pos = Offset(
      pos.dx.clamp(margin, maxX),
      pos.dy.clamp(margin, maxY),
    );

    // Z axis — same dead-zone / damping feel as XY.
    final sz = steerZ.clamp(-1.0, 1.0);
    if (sz.abs() > dead) {
      final shapedZ = ((sz.abs() - dead) / (1.0 - dead)).clamp(0.0, 1.0);
      _playerZVel = sz.sign * shapedZ * moveSpeed;
    } else {
      final vZ = _playerZVel.abs();
      if (vZ < 1.0) {
        _playerZVel = 0;
      } else {
        final decel = damping * step;
        final scale = math.max(0.0, (vZ - decel) / vZ);
        _playerZVel *= scale;
      }
    }
    _playerZ = (_playerZ + _playerZVel * step).clamp(zMin, zMax);

    // Solid AABB vs other sprites (XY + Z slab). Cameras ignored.
    var landedOnSolid = false;
    final movingDown = gravity > 0 && prevVy >= 0;
    if (doc != null &&
        _hitsSolid(doc, id, pos.dx, pos.dy, playerW, playerH, _playerZ)) {
      // Try axis-separated slides; else full reject.
      final tryX = Offset(pos.dx, prev.dy);
      final tryY = Offset(prev.dx, pos.dy);
      if (!_hitsSolid(doc, id, tryX.dx, tryX.dy, playerW, playerH, prevZ)) {
        pos = tryX;
        _playerZ = prevZ;
        if (movingDown && _hitsSolid(doc, id, tryX.dx, tryX.dy + 1.0, playerW, playerH, prevZ)) {
          landedOnSolid = true;
        }
        vel = Offset(vel.dx, 0);
        _playerZVel = 0;
      } else if (!_hitsSolid(
          doc, id, tryY.dx, tryY.dy, playerW, playerH, prevZ)) {
        pos = tryY;
        _playerZ = prevZ;
        vel = Offset(0, vel.dy);
        _playerZVel = 0;
      } else if (!_hitsSolid(
          doc, id, prev.dx, prev.dy, playerW, playerH, _playerZ)) {
        pos = prev;
        if (movingDown && _hitsSolid(doc, id, prev.dx, prev.dy + 1.0, playerW, playerH, _playerZ)) {
          landedOnSolid = true;
        }
        vel = Offset.zero;
      } else {
        pos = prev;
        _playerZ = prevZ;
        if (movingDown && _hitsSolid(doc, id, prev.dx, prev.dy + 1.0, playerW, playerH, _playerZ)) {
          landedOnSolid = true;
        }
        vel = Offset.zero;
        _playerZVel = 0;
      }
    }

    if (gravity > 0) {
      final floorY = (doc?.height ?? 1280.0) - playerH - 8.0;
      final onStageBottom = pos.dy >= floorY - 0.5 && vel.dy >= 0;
      _isGrounded = landedOnSolid || onStageBottom;
      if (_isGrounded && vel.dy > 0) {
        vel = Offset(vel.dx, 0);
      }
    } else {
      _isGrounded = false;
    }

    _positions[id] = pos;
    _velocities[id] = vel;
    if (doc != null) {
      _scanTriggers(doc, id, pos.dx, pos.dy, playerW, playerH, _playerZ);
    } else {
      _enteredTriggers.clear();
      _exitedTriggers.clear();
    }
  }

  void _scanTriggers(
    SceneDoc doc,
    String playerId,
    double px,
    double py,
    double pw,
    double ph,
    double pz,
  ) {
    _enteredTriggers.clear();
    _exitedTriggers.clear();
    final now = <String>{};
    for (final o in doc.nodes) {
      if (!o.isTrigger || o.id == playerId) continue;
      if (!_aabbOverlap(px, py, pw, ph, pz, o)) continue;
      now.add(o.id);
    }
    for (final id in now) {
      if (!_insideTriggers.contains(id)) _enteredTriggers.add(id);
    }
    for (final id in _insideTriggers) {
      if (!now.contains(id)) _exitedTriggers.add(id);
    }
    _insideTriggers
      ..clear()
      ..addAll(now);

    for (final o in doc.nodes) {
      if (!now.contains(o.id)) continue;
      final lower = o.name.toLowerCase();
      if ((lower.startsWith('triggercoin') ||
              lower.startsWith('coin') ||
              lower.startsWith('collect')) &&
          _collectedIds.add(o.id)) {
        _score++;
      } else if ((lower.startsWith('triggerhazard') ||
              lower.startsWith('hazard')) &&
          _enteredTriggers.contains(o.id)) {
        _deaths++;
        if (hasCheckpoint) {
          restoreCheckpoint();
        } else if (_spawnPos != null) {
          _positions[playerId] = _spawnPos!;
          _velocities[playerId] = Offset.zero;
          _playerZ = _spawnZ;
          _playerZVel = 0;
        }
      }
    }
  }

  /// Shared XY + Z slab test (solids and triggers).
  bool _aabbOverlap(
    double px,
    double py,
    double pw,
    double ph,
    double pz,
    SceneNode o,
  ) {
    if (px + pw <= o.x || o.x + o.w <= px) return false;
    if (py + ph <= o.y || o.y + o.h <= py) return false;
    final pZ0 = pz - playerHalfZ;
    final pZ1 = pz + playerHalfZ;
    final half = (o.zDepth.isFinite && o.zDepth > 1e-3) ? o.zDepth * 0.5 : 16.0;
    final oZ0 = o.z - half;
    final oZ1 = o.z + half;
    if (pZ1 <= oZ0 || oZ1 <= pZ0) return false;
    return true;
  }

  /// Player footprint vs another node's XY rect and Z thickness.
  bool _hitsSolid(
    SceneDoc doc,
    String playerId,
    double px,
    double py,
    double pw,
    double ph,
    double pz,
  ) {
    for (final o in doc.nodes) {
      if (!o.isSolid || o.id == playerId) continue;
      if (_aabbOverlap(px, py, pw, ph, pz, o)) return true;
    }
    return false;
  }
}
