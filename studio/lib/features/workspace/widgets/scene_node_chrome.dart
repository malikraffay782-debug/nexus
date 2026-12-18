import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../scene/scene_model.dart';
import '../scene/scene_pose.dart';
import 'scene_chrome_layout.dart';

enum SceneResizeCorner { tl, tr, bl, br }

/// Maps a pointer delta in stage pixels into the parent's local X/Y plane.
/// The parent pose's projected 2×2 basis is inverted; singular/edge-on poses
/// retain the prior stage-space behavior rather than amplifying noise.
@visibleForTesting
Offset sceneDragDeltaToParentLocal(
  Offset delta, {
  required double scaleX,
  required double scaleY,
  SceneWorldPose? parentPose,
}) {
  final stageDx = delta.dx / scaleX;
  final stageDy = delta.dy / scaleY;
  if (parentPose == null) return Offset(stageDx, stageDy);
  final determinant = parentPose.r00 * parentPose.r11 -
      parentPose.r01 * parentPose.r10;
  if (!determinant.isFinite || determinant.abs() < 1e-6) {
    return Offset(stageDx, stageDy);
  }
  return Offset(
    (parentPose.r11 * stageDx - parentPose.r01 * stageDy) / determinant,
    (-parentPose.r10 * stageDx + parentPose.r00 * stageDy) / determinant,
  );
}

/// Edit-mode node hit targets + resize/rotate/point handles.
class SceneNodeChrome extends StatelessWidget {
  const SceneNodeChrome({
    super.key,
    required this.node,
    required this.selected,
    required this.editPointIndex,
    required this.poseDrag,
    required this.scaleX,
    required this.scaleY,
    required this.stageW,
    required this.stageH,
    required this.scheme,
    required this.resolveNode,
    this.poseForNode,
    this.parentPoseForNode,
    required this.onSelect,
    required this.onMove,
    required this.onResize,
    required this.onSpinDegrees,
    required this.onBeginPoseDrag,
    required this.onEndPoseDrag,
    required this.onSelectPoint,
    required this.onMovePoint,
    required this.onAddPoint,
    this.paintBody = false,
  });

  final SceneNode node;
  final bool selected;
  final int? editPointIndex;
  final bool poseDrag;
  final double scaleX;
  final double scaleY;
  final double stageW;
  final double stageH;
  final ColorScheme scheme;
  final SceneNode? Function() resolveNode;

  /// Composed world pose used by the painter for a parented child. Null keeps
  /// the original authored/root layout path (including for dangling parents).
  final SceneWorldPose? Function(SceneNode node)? poseForNode;

  /// World pose of a node's parent, used to convert screen drag deltas back to
  /// the child model's parent-local X/Y axes.
  final SceneWorldPose? Function(SceneNode node)? parentPoseForNode;

  Offset _dragDeltaInParentAxes(SceneNode node, Offset delta) {
    final parentPose = node.parentId.isEmpty
        ? null
        : parentPoseForNode?.call(node);
    return sceneDragDeltaToParentLocal(
      delta,
      scaleX: scaleX,
      scaleY: scaleY,
      parentPose: parentPose,
    );
  }
  final ValueChanged<String> onSelect;
  final void Function(String id, double x, double y) onMove;
  final void Function(
    String id, {
    required double w,
    required double h,
    double? x,
    double? y,
    bool lockCenter,
  }) onResize;
  final void Function(String id, double degrees) onSpinDegrees;
  final VoidCallback onBeginPoseDrag;
  final VoidCallback onEndPoseDrag;
  final ValueChanged<int> onSelectPoint;
  final void Function(String id, int index, double sceneX, double sceneY)
      onMovePoint;
  final VoidCallback onAddPoint;
  final bool paintBody;

  @override
  Widget build(BuildContext context) => _marker(node);

  Widget _marker(SceneNode n) {
    final selected = this.selected;
    final isCamera = n.type == SceneNodeTypes.camera;
    // Polygon points are authored in stage space and intentionally use the
    // painter's local-bound path. Rect/mesh nodes use the same composed pose
    // as SceneStagePainter and SceneGlFramePacker. The parentId guard also
    // makes the root path independent of a callback implementation.
    final pose =
        n.parentId.isEmpty || n.hasPoints ? null : poseForNode?.call(n);
    final roll = pose?.screenRzDeg ?? n.rz;
    final fill = Color(n.color).withValues(alpha: selected ? 0.95 : 0.82);
    // Touch-friendly: ~40dp hit, visible ~20dp.
    const handleVisual = 20.0;
    const handleHit = 40.0;

    // --- Polygon (edit-points) mode ---
    // Layout box matches the unrotated model bounds. Rotate + foreshorten match
    // SceneStagePainter so vertex handles sit on the painted pose.
    if (n.hasPoints) {
      final pts = n.points!;
      final left = (n.x * scaleX).clamp(0.0, stageW);
      final top = (n.y * scaleY).clamp(0.0, stageH);
      final mw = (n.w * scaleX).clamp(8.0, stageW);
      final mh = (n.h * scaleY).clamp(8.0, stageH);
      final squash = _poseSquash(n, pose);

      // Body is drawn by SceneStagePainter; this layer is hit-targets + handles.
      final polyChildren = <Widget>[
        SizedBox(width: mw, height: mh),
      ];

      if (selected) {
        for (var i = 0; i < pts.length; i++) {
          final p = pts[i];
          final px = (p.x - n.x) * scaleX;
          final py = (p.y - n.y) * scaleY;
          final active = editPointIndex == i;
          polyChildren.add(
            Positioned(
              left: px - handleHit / 2,
              top: py - handleHit / 2,
              width: handleHit,
              height: handleHit,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) {
                  onSelectPoint(i);
                },
                onPanUpdate: (details) {
                  // Read current point from doc (avoid stale build closure).
                  double cx = p.x;
                  double cy = p.y;
                  final live = resolveNode();
                  if (live != null &&
                      live.hasPoints &&
                      i < live.points!.length) {
                    cx = live.points![i].x;
                    cy = live.points![i].y;
                  }
                  // Inside rotate + scale transforms: global→local already
                  // undoes pose, so only stage scale maps to model units.
                  final nx = cx + details.delta.dx / scaleX;
                  final ny = cy + details.delta.dy / scaleY;
                  onMovePoint(n.id, i, nx, ny);
                },
                child: Center(
                  child: Container(
                    width: handleVisual,
                    height: handleVisual,
                    decoration: BoxDecoration(
                      color: active ? const Color(0xFF69F0AE) : Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: fill,
                        width: 2,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.4),
                          blurRadius: 4,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }
        // Edge midpoints — tap to insert a vertex on that edge.
        for (var i = 0; i < pts.length; i++) {
          final a = pts[i];
          final b = pts[(i + 1) % pts.length];
          final mx = ((a.x + b.x) / 2 - n.x) * scaleX;
          final my = ((a.y + b.y) / 2 - n.y) * scaleY;
          const midHit = 28.0;
          const midVisual = 14.0;
          final edgeIndex = i;
          polyChildren.add(
            Positioned(
              left: mx - midHit / 2,
              top: my - midHit / 2,
              width: midHit,
              height: midHit,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  onSelectPoint(edgeIndex);
                  onAddPoint();
                },
                child: Center(
                  child: Container(
                    width: midVisual,
                    height: midVisual,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: scheme.surface.withValues(alpha: 0.9),
                      shape: BoxShape.circle,
                      border: Border.all(color: fill, width: 1.5),
                    ),
                    child: Icon(Icons.add, size: 10, color: fill),
                  ),
                ),
              ),
            ),
          );
        }
      }

      final stackChildren = <Widget>[
        Transform(
          alignment: Alignment.center,
          transform: Matrix4.diagonal3Values(squash.$1, squash.$2, 1),
          child: SizedBox(
            width: mw,
            height: mh,
            child: Stack(
              clipBehavior: Clip.none,
              children: polyChildren,
            ),
          ),
        ),
        if (selected)
          ..._rotateHandle(
            n: n,
            boxW: mw,
            boxH: mh,
            fill: fill,
            visual: handleVisual,
            hit: handleHit,
            pose: pose,
          ),
      ];

      return Positioned(
        left: left,
        top: top,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onSelect(n.id),
          onPanUpdate: (details) {
            if (poseDrag) return;
            SceneNode? cur = resolveNode();
            if (cur == null) return;
            final localDelta = _dragDeltaInParentAxes(cur, details.delta);
            final newX = cur.x + localDelta.dx;
            final newY = cur.y + localDelta.dy;
            onMove(n.id, newX, newY);
          },
          child: Transform.rotate(
            angle: roll * math.pi / 180.0,
            alignment: Alignment.center,
            child: SizedBox(
              width: mw,
              height: mh,
              child: Stack(
                clipBehavior: Clip.none,
                children: stackChildren,
              ),
            ),
          ),
        ),
      );
    }

    // --- Rect mode (default) ---
    // Layout box matches the unrotated model. Rotate + foreshorten are the
    // same as SceneStagePainter so the grab shape matches the paint.
    final mw = math.max(n.w * scaleX, 1.0);
    final mh = math.max(n.h * scaleY, 1.0);
    final layout = resolveSceneChromeLayout(
      n,
      scaleX: scaleX,
      scaleY: scaleY,
      pose: pose,
    );
    final left = layout.left;
    final top = layout.top;
    final squash = layout.squash;

    Widget body = paintBody
        ? Container(
            width: mw,
            height: mh,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(isCamera ? 20 : 6),
              border: Border.all(
                color: selected ? Colors.white : fill.withValues(alpha: 1),
                width: selected ? 2.5 : 1,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: fill.withValues(alpha: 0.45),
                        blurRadius: 8,
                        spreadRadius: 1,
                      ),
                    ]
                  : null,
            ),
            child: Icon(
              isCamera ? Icons.videocam : Icons.square_rounded,
              size: (mw < 28 || mh < 28) ? 12 : 18,
              color: Colors.white.withValues(alpha: 0.95),
            ),
          )
        : SizedBox(width: mw, height: mh);

    return Positioned(
      left: left,
      top: top,
      child: GestureDetector(
        behavior: HitTestBehavior.deferToChild,
        onTap: () => onSelect(n.id),
        onPanUpdate: (details) {
          if (poseDrag) return;
          SceneNode? cur = resolveNode();
          if (cur == null) return;
          final localDelta = _dragDeltaInParentAxes(cur, details.delta);
          final newX = cur.x + localDelta.dx;
          final newY = cur.y + localDelta.dy;
          onMove(n.id, newX, newY);
        },
        child: Transform.rotate(
          angle: layout.rollDegrees * math.pi / 180.0,
          alignment: Alignment.center,
          child: SizedBox(
            width: mw,
            height: mh,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Transform(
                  alignment: Alignment.center,
                  transform: Matrix4.diagonal3Values(squash.$1, squash.$2, 1),
                  child: body,
                ),
                if (selected) ...[
                  for (final corner in SceneResizeCorner.values)
                    _resizeHandle(
                      n: n,
                      scaleX: scaleX,
                      scaleY: scaleY,
                      boxW: mw,
                      boxH: mh,
                      fill: fill,
                      visual: handleVisual,
                      hit: handleHit,
                      corner: corner,
                      pose: pose,
                    ),
                  ..._rotateHandle(
                    n: n,
                    boxW: mw,
                    boxH: mh,
                    fill: fill,
                    visual: handleVisual,
                    hit: handleHit,
                    pose: pose,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Pitch/yaw foreshorten. A composed pose comes from the same world matrix
  /// as [SceneStagePainter]; roots still use [SceneNode.foreshorten].
  (double, double) _poseSquash(SceneNode n, [SceneWorldPose? pose]) {
    if (n.isCamera) return (1.0, 1.0);
    return pose?.screenForeshorten ?? SceneNode.foreshorten(n.rx, n.ry);
  }

  bool _hasPose(SceneNode n) =>
      n.rx.abs() > 0.01 || n.ry.abs() > 0.01 || n.rz.abs() > 0.01;

  /// Point the orbit handle at [globalPointer]. Absolute angle, so it does not
  /// depend on whether drag delta is local or screen space.
  void _spinNodeTo(String id, Offset globalPointer, Offset globalCenter) {
    final v = globalPointer - globalCenter;
    if (v.distanceSquared < 36) return;
    final deg = (math.atan2(v.dy, v.dx) + math.pi / 2) * 180.0 / math.pi;
    onSpinDegrees(id, deg);
  }

  Widget _resizeHandle({
    required SceneNode n,
    required double scaleX,
    required double scaleY,
    required double boxW,
    required double boxH,
    required Color fill,
    required double visual,
    required double hit,
    required SceneResizeCorner corner,
    required SceneWorldPose? pose,
  }) {
    final squash = _poseSquash(n, pose);
    final hx = boxW / 2 * squash.$1;
    final hy = boxH / 2 * squash.$2;
    final cx = boxW / 2;
    final cy = boxH / 2;
    // Sit on the foreshortened corner (outside the scale transform) so the
    // 40dp hit does not collapse when pitch/yaw squash the rect.
    late final double cornerX;
    late final double cornerY;
    switch (corner) {
      case SceneResizeCorner.tl:
        cornerX = cx - hx + 2;
        cornerY = cy - hy + 2;
        break;
      case SceneResizeCorner.tr:
        cornerX = cx + hx - 2;
        cornerY = cy - hy + 2;
        break;
      case SceneResizeCorner.bl:
        cornerX = cx - hx + 2;
        cornerY = cy + hy - 2;
        break;
      case SceneResizeCorner.br:
        cornerX = cx + hx - 2;
        cornerY = cy + hy - 2;
        break;
    }
    return Positioned(
      left: cornerX - hit / 2,
      top: cornerY - hit / 2,
      width: hit,
      height: hit,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (_) => onBeginPoseDrag(),
        onPanEnd: (_) => onEndPoseDrag(),
        onPanCancel: onEndPoseDrag,
        onPanUpdate: (details) {
          SceneNode? cur = resolveNode();
          if (cur == null) return;
          // Delta is already in model-local axes (parent Transform.rotate
          // undoes roll). Divide by the resolved foreshorten so the corner
          // tracks the finger for both authored and composed poses.
          final livePose = cur.parentId.isEmpty || cur.hasPoints
              ? null
              : poseForNode?.call(cur);
          final sq = _poseSquash(cur, livePose);
          final dx = details.delta.dx / (scaleX * sq.$1);
          final dy = details.delta.dy / (scaleY * sq.$2);
          final lock = _hasPose(cur) || (livePose?.rotated ?? false);
          switch (corner) {
            case SceneResizeCorner.br:
              onResize(
                n.id,
                w: cur.w + dx,
                h: cur.h + dy,
                lockCenter: lock,
              );
              break;
            case SceneResizeCorner.bl:
              onResize(
                n.id,
                w: cur.w - dx,
                h: cur.h + dy,
                x: cur.x + dx,
                lockCenter: lock,
              );
              break;
            case SceneResizeCorner.tr:
              onResize(
                n.id,
                w: cur.w + dx,
                h: cur.h - dy,
                y: cur.y + dy,
                lockCenter: lock,
              );
              break;
            case SceneResizeCorner.tl:
              onResize(
                n.id,
                w: cur.w - dx,
                h: cur.h - dy,
                x: cur.x + dx,
                y: cur.y + dy,
                lockCenter: lock,
              );
              break;
          }
        },
        child: Center(
          child: Container(
            width: visual,
            height: visual,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: fill, width: 2),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.4),
                  blurRadius: 4,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Amber orbit handle above the visual top edge. Rolls with [Transform.rotate].
  /// Direct [Positioned] children — a nested stack would be 0×0 and drop hits.
  List<Widget> _rotateHandle({
    required SceneNode n,
    required double boxW,
    required double boxH,
    required Color fill,
    required double visual,
    required double hit,
    required SceneWorldPose? pose,
  }) {
    final sy = _poseSquash(n, pose).$2;
    final orbit = boxH / 2 * sy + 22;
    return [
      Positioned(
        left: boxW / 2 - 1,
        top: boxH / 2 - orbit,
        width: 2,
        height: 22,
        child: const IgnorePointer(
          child: ColoredBox(color: Color(0xFFFFC107)),
        ),
      ),
      Positioned(
        left: boxW / 2 - hit / 2,
        top: boxH / 2 - orbit - hit / 2,
        width: hit,
        height: hit,
        child: Builder(
          builder: (handleContext) {
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => onBeginPoseDrag(),
              onPanEnd: (_) => onEndPoseDrag(),
              onPanCancel: onEndPoseDrag,
              onPanUpdate: (details) {
                final box = handleContext.findRenderObject() as RenderBox?;
                if (box == null || !box.hasSize) return;
                // Layout +Y from the handle center is the node center.
                final center = box.localToGlobal(
                  Offset(hit / 2, hit / 2 + orbit),
                );
                _spinNodeTo(n.id, details.globalPosition, center);
              },
              child: Center(
                child: Container(
                  width: visual,
                  height: visual,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFC107),
                    shape: BoxShape.circle,
                    border: Border.all(color: fill, width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.4),
                        blurRadius: 4,
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.rotate_right,
                    size: 14,
                    color: Colors.black,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ];
  }
}
