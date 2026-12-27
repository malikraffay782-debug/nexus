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

/// One enter/stay/exit of a Trigger* volume during play.
enum SceneTriggerKind { enter, stay, exit }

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

typedef SceneTriggerEdge = ({
  SceneTriggerKind kind,
  String nodeId,
  Offset playerPosition,
  double playerZ,
});

/// Runtime play pose — never writes scene JSON / [SceneDoc].
///
/// Holds runtime XYZ for non-camera nodes plus Player velocities. [update]
/// integrates steer with real [dt] (clamped). Releasing the stick leaves the
/// Player where it stopped (no snap-back to the authored pose).
class ScenePlayState {
  ScenePlayState._({
    required this.stageW,
    required this.stageH,
    required Map<String, Offset> positions,
    required Map<String, Offset> velocities,
    required Map<String, double> zPositions,
    required this.playerId,
    required this.playerW,
    required this.playerH,
    required this.playerHalfZ,
    required double playerZ,
    required double playerZVel,
    required this.playerAuthoredZ,
  })  : _positions = positions,
        _velocities = velocities,
        _zPositions = zPositions,
        _playerZ = playerZ,
        _playerZVel = playerZVel;

  /// Snapshot from [doc] at play start.
  factory ScenePlayState.fromDoc(SceneDoc doc) {
    final positions = <String, Offset>{};
    final velocities = <String, Offset>{};
    final zPositions = <String, double>{};
    SceneNode? explicitPlayer;
    SceneNode? legacyPlayer;
    for (final n in doc.nodes) {
      if (n.isCamera) continue;
      positions[n.id] = Offset(n.x, n.y);
      velocities[n.id] = Offset.zero;
      zPositions[n.id] = n.z;
      if (n.gameplayRole == SceneGameplayRole.player) {
        explicitPlayer ??= n;
      } else if (n.gameplayRole == SceneGameplayRole.automatic && n.isPlayer) {
        legacyPlayer ??= n;
      }
    }

    // Explicit role assignments win over the compatibility name lookup. The
    // first node of either category wins deterministically in document order.
    final player = explicitPlayer ?? legacyPlayer;
    final playerId = player?.id;
    final playerW = player != null && player.w > 0 ? player.w : 64.0;
    final playerH = player != null && player.h > 0 ? player.h : 64.0;
    final playerZ = player?.z ?? 0.0;
    // Half-extent along Z for Player collision slab. Derive from authored
    // zDepth when set; fall back to 12 so flat (zDepth==0) players still
    // have a usable thickness against solid slabs.
    final playerHalfZ =
        player != null && player.zDepth.isFinite && player.zDepth > 1e-3
            ? player.zDepth * 0.5
            : 12.0;

    return ScenePlayState._(
      stageW: doc.width.toDouble(),
      stageH: doc.height.toDouble(),
      positions: positions,
      velocities: velocities,
      zPositions: zPositions,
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
  final Map<String, double> _zPositions;
  double _playerZ;
  double _playerZVel;

  /// Previous physics state for interpolation (captured each step).
  /// Reused maps — no per-step allocation on the play loop (2 GB).
  final Map<String, Offset> _prevPositions = <String, Offset>{};
  final Map<String, double> _prevZPositions = <String, double>{};

  /// Interpolation alpha [0, 1] where 0 = prev state, 1 = curr state.
  double _interpAlpha = 1.0;

  /// Trigger node ids the player footprint overlaps this frame.
  final Set<String> _insideTriggers = {};
  final Set<String> _enteredTriggers = {};
  final Set<String> _exitedTriggers = {};
  // Preserve every transition until ScenePlayController drains it. It drains
  // after each fixed step so built-in actions run in simulation order.
  final List<SceneTriggerEdge> _pendingTriggerEdges = [];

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
  double? _spawnZ;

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

  void saveCheckpoint({Offset? position, double? z}) {
    final id = playerId;
    if (id == null) return;
    _checkpointPos = position ?? _positions[id];
    _checkpointZ = z ?? _playerZ;
  }

  /// Apply disk checkpoint as current pose + in-memory checkpoint.
  void applyPersistedCheckpoint(PlayCheckpoint ckpt) {
    final id = playerId;
    if (id == null) return;
    final pos = Offset(ckpt.x, ckpt.y);
    _positions[id] = pos;
    _prevPositions[id] = pos;
    _playerZ = ckpt.z.clamp(zMin, zMax);
    _zPositions[id] = _playerZ;
    _prevZPositions[id] = _playerZ;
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

  void moveNode(String idOrName, double x, double y,
      {double? z, SceneDoc? doc}) {
    // A scripted move with NaN/Infinity must not poison the runtime maps:
    // every renderer interpolates from these, and NaN here would blank both
    // previews for the rest of the session.
    if (!x.isFinite || !y.isFinite) return;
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

    final position = Offset(x, y);
    _positions[targetId] = position;
    // Scripted moves are teleports, not physics steps: render the new pose
    // immediately instead of interpolating from a stale prior snapshot.
    _prevPositions[targetId] = position;
    _velocities[targetId] = Offset.zero;

    if (z != null && z.isFinite) {
      final nextZ = targetId == playerId ? z.clamp(zMin, zMax).toDouble() : z;
      _zPositions[targetId] = nextZ;
      _prevZPositions[targetId] = nextZ;
      if (targetId == playerId) {
        _playerZ = nextZ;
        _playerZVel = 0;
      }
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
      _prevPositions[id] = _spawnPos!;
      _velocities[id] = Offset.zero;
      _playerZ = _spawnZ ?? _playerZ;
      _zPositions[id] = _playerZ;
      _prevZPositions[id] = _playerZ;
      _playerZVel = 0;
    }
  }

  /// Generic trigger event contract, keyed by stable node id.
  List<Map<String, Object?>> triggerEdgeContract() {
    final out = <Map<String, Object?>>[];
    for (final e in _pendingTriggerEdges) {
      final item = <String, Object?>{
        'id': e.nodeId,
        'kind': e.kind.name,
        'x': e.playerPosition.dx,
        'y': e.playerPosition.dy,
        'z': e.playerZ,
      };
      out.add(item);
    }
    return out;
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
      'collectedIds': _collectedIds.toList(),
      'triggerEdges': triggerEdgeContract(),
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
    _prevPositions[id] = cp;
    _playerZ = _checkpointZ ?? _playerZ;
    _zPositions[id] = _playerZ;
    _prevZPositions[id] = _playerZ;
    _velocities[id] = Offset.zero;
    _playerZVel = 0;
  }

  /// Trigger ids overlapping the player this frame.
  Set<String> get insideTriggers => Set.unmodifiable(_insideTriggers);

  /// Entered this frame (cleared next update start).
  Set<String> get enteredTriggers => Set.unmodifiable(_enteredTriggers);

  /// Left this physics step (cleared on the next update).
  Set<String> get exitedTriggers => Set.unmodifiable(_exitedTriggers);

  /// Enter/exit edges since the previous drain, in simulation order.
  List<SceneTriggerEdge> drainTriggerEdges() {
    if (_pendingTriggerEdges.isEmpty) return const [];
    final edges = List<SceneTriggerEdge>.unmodifiable(_pendingTriggerEdges);
    _pendingTriggerEdges.clear();
    return edges;
  }

  /// Runtime offset for drawing (interpolated for smooth motion).
  Offset runtimeOffset(SceneNode n) {
    if (n.isCamera) return Offset.zero;
    final curr = _positions[n.id];
    final prev = _prevPositions[n.id];
    if (curr == null || prev == null) return Offset.zero;
    final t = _interpAlpha.clamp(0.0, 1.0);
    return Offset(
      prev.dx + (curr.dx - prev.dx) * t - n.x,
      prev.dy + (curr.dy - prev.dy) * t - n.y,
    );
  }

  /// Runtime Z offset for drawing/projection (interpolated for every node).
  double runtimeZOffset(SceneNode n) {
    if (n.isCamera) return 0;
    return worldZ(n) - n.z;
  }

  /// Runtime world Z for any movable node; Player Z is kept in sync with the
  /// physics field while other nodes use the same interpolation maps.
  double worldZ(SceneNode n) {
    if (n.isCamera) return n.z;
    final curr = _zPositions[n.id];
    if (curr == null) return n.z;
    final prev = _prevZPositions[n.id];
    if (prev == null) return curr;
    final t = _interpAlpha.clamp(0.0, 1.0);
    return prev + (curr - prev) * t;
  }

  /// Center of the Player sprite in stage space (interpolated to match render).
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
    final off = runtimeOffset(node);
    return Offset(
        node.x + off.dx + node.w * 0.5, node.y + off.dy + node.h * 0.5);
  }

  /// Set interpolation alpha for smooth rendering [0, 1].
  void setInterpolation(double alpha) {
    _interpAlpha = alpha.clamp(0.0, 1.0);
  }

  /// Integrate one frame.
  /// [steer] XY unit-ish (−1…1), stage axes (y down).
  /// [steerZ] −1…1 (Q/E or future pad); 0 = no depth input.
  void update(double dt, Offset steer,
      [double steerZ = 0, SceneDoc? doc, bool jump = false]) {
    var step = dt;
    if (!step.isFinite || step <= 0) return;
    if (step > maxDt) step = maxDt;

    // Capture pre-step snapshot for interpolation (reuse map).
    _prevPositions
      ..clear()
      ..addAll(_positions);
    _prevZPositions
      ..clear()
      ..addAll(_zPositions);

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
      vel =
          Offset(sx * inv * shaped * moveSpeed, sy * inv * shaped * moveSpeed);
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
    // Capture the spawn pose once, XY and Z together — respawn without a
    // checkpoint must restore the authored Z, not snap to 0.
    _spawnPos ??= pos;
    _spawnZ ??= _playerZ;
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

    // Separated 3D axis collision resolution (X -> Z -> Y) so walking in
    // X/Z while grounded under gravity never locks Z or sticks to walls.
    var landedOnSolid = false;
    final targetX = pos.dx;
    final targetY = pos.dy;
    final targetZ = _playerZ;

    var curX = prev.dx;
    var curY = prev.dy;
    var curZ = prevZ;

    if (doc != null) {
      // 1) Resolve X
      if (!_hitsSolid(doc, id, targetX, curY, playerW, playerH, curZ)) {
        curX = targetX;
      } else {
        vel = Offset(0, vel.dy);
      }

      // 2) Resolve Z
      if (!_hitsSolid(doc, id, curX, curY, playerW, playerH, targetZ)) {
        curZ = targetZ;
      } else {
        _playerZVel = 0;
      }

      // 3) Resolve Y
      if (!_hitsSolid(doc, id, curX, targetY, playerW, playerH, curZ)) {
        curY = targetY;
      } else {
        if (gravity > 0 && vel.dy >= 0) {
          landedOnSolid = true;
        }
        vel = Offset(vel.dx, 0);
      }
    } else {
      curX = targetX;
      curY = targetY;
      curZ = targetZ;
    }

    pos = Offset(curX, curY);
    _playerZ = curZ;

    if (gravity > 0) {
      final floorY = (doc?.height ?? 1280.0) - playerH - 8.0;
      final onStageBottom = pos.dy >= floorY - 0.5 && vel.dy >= 0;
      final restingOnSolid = doc != null &&
          vel.dy >= 0 &&
          _hitsSolid(doc, id, pos.dx, pos.dy + 1.0, playerW, playerH, _playerZ);
      _isGrounded = landedOnSolid || restingOnSolid || onStageBottom;
      if (_isGrounded && vel.dy > 0) {
        vel = Offset(vel.dx, 0);
      }
    } else {
      _isGrounded = false;
    }

    _positions[id] = pos;
    _velocities[id] = vel;
    _zPositions[id] = _playerZ;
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
      if (!o.isTrigger || o.id == playerId || _collectedIds.contains(o.id)) {
        continue;
      }
      if (!_aabbOverlap(px, py, pw, ph, pz, o)) continue;
      now.add(o.id);
    }
    for (final id in now) {
      if (!_insideTriggers.contains(id)) {
        _enteredTriggers.add(id);
        _pendingTriggerEdges.add((
          kind: SceneTriggerKind.enter,
          nodeId: id,
          playerPosition: Offset(px, py),
          playerZ: pz,
        ));
      } else {
        _pendingTriggerEdges.add((
          kind: SceneTriggerKind.stay,
          nodeId: id,
          playerPosition: Offset(px, py),
          playerZ: pz,
        ));
      }
    }
    for (final id in _insideTriggers) {
      if (!now.contains(id)) {
        _exitedTriggers.add(id);
        _pendingTriggerEdges.add((
          kind: SceneTriggerKind.exit,
          nodeId: id,
          playerPosition: Offset(px, py),
          playerZ: pz,
        ));
      }
    }

    for (final o in doc.nodes) {
      if (!now.contains(o.id)) continue;
      switch (o.resolvedGameplayRole) {
        case SceneGameplayRole.collectible:
          if (_collectedIds.add(o.id)) {
            _score++;
            // Consumed pickups stop contributing to current overlap state.
            now.remove(o.id);
          }
          break;
        case SceneGameplayRole.hazard:
          if (_enteredTriggers.contains(o.id)) {
            _deaths++;
            if (hasCheckpoint) {
              restoreCheckpoint();
            } else if (_spawnPos != null) {
              _positions[playerId] = _spawnPos!;
              _prevPositions[playerId] = _spawnPos!;
              _velocities[playerId] = Offset.zero;
              _playerZ = _spawnZ ?? _playerZ;
              _zPositions[playerId] = _playerZ;
              _prevZPositions[playerId] = _playerZ;
              _playerZVel = 0;
            }
          }
          break;
        default:
          break;
      }
    }
    _insideTriggers
      ..clear()
      ..addAll(now);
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
    // Collision uses current runtime coordinates (not the render interpolation
    // snapshot), so scripted moves and moving hazards/solids take effect now.
    final position = _positions[o.id] ?? Offset(o.x, o.y);
    final oX = position.dx;
    final oY = position.dy;
    final oZ = _zPositions[o.id] ?? o.z;
    if (px + pw <= oX || oX + o.w <= px) return false;
    if (py + ph <= oY || oY + o.h <= py) return false;
    final pZ0 = pz - playerHalfZ;
    final pZ1 = pz + playerHalfZ;
    final half = (o.zDepth.isFinite && o.zDepth > 1e-3) ? o.zDepth * 0.5 : 16.0;
    final oZ0 = oZ - half;
    final oZ1 = oZ + half;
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
