import 'dart:math' as math;

import 'scene_model.dart';
import 'scene_play_state.dart';

/// One node's pose resolved to **world (stage) space**.
///
/// This is the single implementation of the hierarchy rules. The GL packer
/// ([SceneGlFramePacker]) and the CPU painter ([SceneStagePainter]) both read
/// it, so the GPU preview, the Soft/NDC preview and the CPU fallback cannot
/// disagree about where a node is or how it is rotated.
///
/// Conventions (must stay identical to the packed frame contract):
///  * Stage space: x right, y **down**, z forward. `(cx, cy)` is the node
///    **centre** of its authored bounds, `cz` the centre of its Z slab.
///  * A node without a resolvable parent is authored directly in stage space:
///    `centre = (x + dx + w/2, y + dy + h/2, worldZ)`, rotation `Rz·Ry·Rx` of
///    its own Euler angles.
///  * A child's `(x, y, z)` is **local to the parent centre**: world centre is
///    `parentCentre + Rparent · localCentre` and world rotation is
///    `Rparent · Rchild`. Chains are walked root→leaf, depth-capped at 16 and
///    cycle-safe; a dangling or cyclic `parentId` falls back to treating the
///    node as a root (so both renderers degrade the same way).
///  * The runtime pose (play) comes from [ScenePlayState]: `runtimeOffset` for
///    XY and `worldZ` for Z. A null state means authored values (edit mode).
class SceneWorldPose {
  const SceneWorldPose({
    required this.cx,
    required this.cy,
    required this.cz,
    required this.r00,
    required this.r01,
    required this.r02,
    required this.r10,
    required this.r11,
    required this.r12,
    required this.r20,
    required this.r21,
    required this.r22,
    this.composed = false,
  });

  /// World centre of the node bounds (stage px).
  final double cx;
  final double cy;

  /// World Z of the slab centre.
  final double cz;

  /// World rotation matrix, `r[row][column]` (a proper rotation, det ≈ +1).
  final double r00;
  final double r01;
  final double r02;
  final double r10;
  final double r11;
  final double r12;
  final double r20;
  final double r21;
  final double r22;

  /// True when at least one ancestor contributed to this pose.
  final bool composed;

  /// True when the resolved rotation is not the identity.
  bool get rotated =>
      r00 != 1 ||
      r01 != 0 ||
      r02 != 0 ||
      r10 != 0 ||
      r11 != 1 ||
      r12 != 0 ||
      r20 != 0 ||
      r21 != 0 ||
      r22 != 1;

  /// Screen-space roll of the local X axis, in degrees (flat painter).
  ///
  /// For an un-composed pose this is exactly the node's `rz` whenever
  /// `|ry| < 90`, which keeps the authored paint path unchanged.
  double get screenRzDeg => math.atan2(r10, r00) * 180.0 / math.pi;

  /// Flat-painter foreshorten of the local X / Y axes, same clamp as
  /// [SceneNode.foreshorten] so a node never vanishes edge-on.
  (double, double) get screenForeshorten {
    final sx = math.sqrt(r00 * r00 + r10 * r10).clamp(0.22, 1.0).toDouble();
    final sy = math.sqrt(r01 * r01 + r11 * r11).clamp(0.22, 1.0).toDouble();
    return (sx, sy);
  }
}

/// Resolves [SceneNode] poses in world space — one implementation, both
/// renderers (see [SceneWorldPose]).
class ScenePose {
  ScenePose._();

  /// Depth cap for the parent chain (cycle safety).
  static const int maxDepth = 16;

  /// Map of node id → node for [resolve]. Build it once per frame, not per node.
  static Map<String, SceneNode> index(Iterable<SceneNode> nodes) {
    final byId = <String, SceneNode>{};
    for (final n in nodes) {
      byId[n.id] = n;
    }
    return byId;
  }

  /// Authored size with the packer's guard: non-finite / non-positive → 1.
  static double size(double v) => (v.isFinite && v > 0) ? v : 1.0;

  /// Finite coordinate guard: NaN / ±Infinity (or overflowed sums) → [fallback].
  static double finite(double v, double fallback) => v.isFinite ? v : fallback;

  /// World pose of [node] under [byId] (hierarchy) and [play] (runtime pose).
  static SceneWorldPose resolve(
    SceneNode node, {
    required Map<String, SceneNode> byId,
    ScenePlayState? play,
  }) {
    // Fast path: no authored parent → authored stage pose. Same arithmetic as
    // the compose loop below, without building a chain (the common case).
    // Every input is run through [finite]/[size]/[rotation] so a corrupt
    // node (NaN/Infinity from hand-edited JSON or a scripted move) can never
    // poison the packed frame or the CPU painter — both read this resolver.
    if (node.parentId.isEmpty) {
      final off = play?.runtimeOffset(node);
      final r = rotation(node.rx, node.ry, node.rz);
      return SceneWorldPose(
        cx: finite(node.x, 0.0) +
            finite(off?.dx ?? 0.0, 0.0) +
            size(node.w) * 0.5,
        cy: finite(node.y, 0.0) +
            finite(off?.dy ?? 0.0, 0.0) +
            size(node.h) * 0.5,
        cz: finite(play?.worldZ(node) ?? node.z, 0.0),
        r00: r.r00,
        r01: r.r01,
        r02: r.r02,
        r10: r.r10,
        r11: r.r11,
        r12: r.r12,
        r20: r.r20,
        r21: r.r21,
        r22: r.r22,
      );
    }

    final chain = <SceneNode>[node];
    final visited = <String>{node.id};
    var parentId = node.parentId;
    for (var depth = 0; depth < maxDepth && parentId.isNotEmpty; depth++) {
      if (!visited.add(parentId)) break;
      final parent = byId[parentId];
      if (parent == null) break;
      chain.add(parent);
      parentId = parent.parentId;
    }

    var cx = 0.0;
    var cy = 0.0;
    var cz = 0.0;
    var hasRoot = false;
    var r00 = 1.0, r01 = 0.0, r02 = 0.0;
    var r10 = 0.0, r11 = 1.0, r12 = 0.0;
    var r20 = 0.0, r21 = 0.0, r22 = 1.0;

    // Compose root → leaf so parent rotation is applied to each child-local
    // translation, and world rotation is Rparent · Rchild.
    for (var i = chain.length - 1; i >= 0; i--) {
      final current = chain[i];
      final off = play?.runtimeOffset(current);
      final nodeW = size(current.w);
      final nodeH = size(current.h);
      final tx =
          finite(current.x, 0.0) + finite(off?.dx ?? 0.0, 0.0) + nodeW * 0.5;
      final ty =
          finite(current.y, 0.0) + finite(off?.dy ?? 0.0, 0.0) + nodeH * 0.5;
      final tz = finite(play?.worldZ(current) ?? current.z, 0.0);

      if (!hasRoot) {
        // The outermost available node is in world coordinates. If a cycle or
        // missing parent truncates the chain, it safely becomes the root.
        cx = tx;
        cy = ty;
        cz = tz;
        hasRoot = true;
      } else {
        final nextCx = cx + r00 * tx + r01 * ty + r02 * tz;
        final nextCy = cy + r10 * tx + r11 * ty + r12 * tz;
        final nextCz = cz + r20 * tx + r21 * ty + r22 * tz;
        cx = nextCx;
        cy = nextCy;
        cz = nextCz;
      }

      final local = rotation(current.rx, current.ry, current.rz);
      final n00 = r00 * local.r00 + r01 * local.r10 + r02 * local.r20;
      final n01 = r00 * local.r01 + r01 * local.r11 + r02 * local.r21;
      final n02 = r00 * local.r02 + r01 * local.r12 + r02 * local.r22;
      final n10 = r10 * local.r00 + r11 * local.r10 + r12 * local.r20;
      final n11 = r10 * local.r01 + r11 * local.r11 + r12 * local.r21;
      final n12 = r10 * local.r02 + r11 * local.r12 + r12 * local.r22;
      final n20 = r20 * local.r00 + r21 * local.r10 + r22 * local.r20;
      final n21 = r20 * local.r01 + r21 * local.r11 + r22 * local.r21;
      final n22 = r20 * local.r02 + r21 * local.r12 + r22 * local.r22;
      r00 = n00;
      r01 = n01;
      r02 = n02;
      r10 = n10;
      r11 = n11;
      r12 = n12;
      r20 = n20;
      r21 = n21;
      r22 = n22;
    }

    return SceneWorldPose(
      cx: finite(cx, 0.0),
      cy: finite(cy, 0.0),
      cz: finite(cz, 0.0),
      r00: finite(r00, 1.0),
      r01: finite(r01, 0.0),
      r02: finite(r02, 0.0),
      r10: finite(r10, 0.0),
      r11: finite(r11, 1.0),
      r12: finite(r12, 0.0),
      r20: finite(r20, 0.0),
      r21: finite(r21, 0.0),
      r22: finite(r22, 1.0),
      composed: chain.length > 1,
    );
  }

  /// `R = Rz·Ry·Rx` (degrees), matching the packed model convention.
  ///
  /// Non-finite angles (NaN / ±Infinity) degrade to 0 instead of poisoning
  /// every downstream matrix — cos/sin(NaN) is NaN and would propagate all
  /// the way into `gl_Position`.
  static ({
    double r00,
    double r01,
    double r02,
    double r10,
    double r11,
    double r12,
    double r20,
    double r21,
    double r22,
  }) rotation(double rxDeg, double ryDeg, double rzDeg) {
    if (!rxDeg.isFinite) rxDeg = 0;
    if (!ryDeg.isFinite) ryDeg = 0;
    if (!rzDeg.isFinite) rzDeg = 0;
    final ax = rxDeg * math.pi / 180.0;
    final ay = ryDeg * math.pi / 180.0;
    final az = rzDeg * math.pi / 180.0;
    final cX = math.cos(ax), sX = math.sin(ax);
    final cY = math.cos(ay), sY = math.sin(ay);
    final cZ = math.cos(az), sZ = math.sin(az);

    // A = Rz·Ry, then R = A·Rx.
    final a00 = cZ * cY, a01 = -sZ, a02 = cZ * sY;
    final a10 = sZ * cY, a11 = cZ, a12 = sZ * sY;
    final a20 = -sY, a21 = 0.0, a22 = cY;
    return (
      r00: a00,
      r01: a01 * cX + a02 * sX,
      r02: -a01 * sX + a02 * cX,
      r10: a10,
      r11: a11 * cX + a12 * sX,
      r12: -a11 * sX + a12 * cX,
      r20: a20,
      r21: a21 * cX + a22 * sX,
      r22: -a21 * sX + a22 * cX,
    );
  }
}
