import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';

import '../scene/scene_model.dart';
import '../scene/scene_play_controller.dart';
import '../scene/scene_play_state.dart';
import '../scene/scene_pose.dart';
import '../scene/scene_renderer.dart';
import '../scene/scene_mesh_cache.dart';
import '../scene/scene_sprite_cache.dart';
import 'play_touch_stick.dart';
import 'play_touch_z_pad.dart';
import 'scene_node_chrome.dart';

/// Sized stage box: painter, edit chrome, play sticks, trigger HUD.
///
/// Parent owns layout math (w/h/scale) and all scene mutation; this widget
/// only composites the interactive stage surface. Kept separate so
/// [WorkspaceSceneTab] stays maintainable on low-end devices.
class SceneStageCanvas extends StatelessWidget {
  const SceneStageCanvas({
    super.key,
    required this.doc,
    required this.width,
    required this.height,
    required this.scaleX,
    required this.scaleY,
    required this.scheme,
    required this.playing,
    required this.play,
    required this.sprites,
    required this.meshes,
    required this.selectedNodeId,
    required this.editPointIndex,
    required this.poseDrag,
    required this.onSelect,
    required this.onMove,
    required this.onResize,
    required this.onSpinDegrees,
    required this.onBeginPoseDrag,
    required this.onEndPoseDrag,
    required this.onSelectPoint,
    required this.onMovePoint,
    required this.onAddPoint,
    required this.resolveNode,
    this.background,
    this.onAddStarter,
  });

  final SceneDoc doc;
  final double width;
  final double height;
  final double scaleX;
  final double scaleY;
  final ColorScheme scheme;
  final bool playing;
  final ScenePlayController play;
  final SceneSpriteCache sprites;
  final SceneMeshCache meshes;
  final String? selectedNodeId;
  final int? editPointIndex;
  final bool poseDrag;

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
  final SceneNode? Function(String id) resolveNode;

  /// Scene content behind the edit chrome. Null → the CPU [SceneStagePainter].
  /// Non-null (native GLES `Texture`) → GPU preview, same stage box and the
  /// same chrome/gestures/play HUD on top.
  final Widget? background;

  /// When set, the empty-stage hint offers a one-tap "Add starter scene".
  final VoidCallback? onAddStarter;

  @override
  Widget build(BuildContext context) {
    final hierarchy = ScenePose.index(doc.nodes);
    final chromePlayState = playing ? play.playState : null;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: const Color(0xFF1A1A22),
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.hardEdge,
      child: Focus(
        focusNode: play.focusNode,
        autofocus: playing,
        canRequestFocus: playing,
        onKeyEvent: play.onKey,
        child: Stack(
          children: [
            // Stage content: CPU painter by default, native GLES texture when
            // the GPU preview is on. Edit chrome and play HUD stay on top, so
            // the GPU path changes how the scene is drawn, not how it is used.
            Positioned.fill(
              child: background ??
                  RepaintBoundary(
                    child: ListenableBuilder(
                      listenable: Listenable.merge([play, play.playTime]),
                      builder: (context, _) {
                        return CustomPaint(
                          painter: SceneStagePainter(
                            doc: doc,
                            selectedId: playing ? null : selectedNodeId,
                            editPointIndex: playing ? null : editPointIndex,
                            showGrid: doc.showGrid,
                            playTime: playing ? play.playTime.value : 0.0,
                            camYawOffset: playing ? play.camYawOffset : 0.0,
                            camPitchOffset: playing ? play.camPitchOffset : 0.0,
                            camZoomOffset: playing ? play.camZoomOffset : 0.0,
                            projectMode: play.projectMode,
                            playState: playing ? play.playState : null,
                            spriteCache: sprites,
                            meshCache: meshes,
                          ),
                        );
                      },
                    ),
                  ),
            ),
            // Unity-style 1-finger orbit + 2-finger pinch-to-zoom (Play mode only).
            if (playing)
              Positioned.fill(
                child: _SceneCameraGestureLayer(play: play),
              ),
            // GPU mode swaps the CPU painter for the native texture, so draw
            // the grid as a cheap Canvas overlay — same lines as Soft/NDC,
            // no extra GL work, skipped while playing.
            if (background != null && doc.showGrid && !playing)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: SceneGridOverlayPainter(
                      doc: doc,
                      scaleX: scaleX,
                      scaleY: scaleY,
                    ),
                  ),
                ),
              ),
            if (doc.nodes.isEmpty && background == null)
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Empty stage — place nodes or start from the sample',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.outline),
                    ),
                    if (onAddStarter != null) ...[
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: onAddStarter,
                        child: const Text('Add starter scene'),
                      ),
                    ],
                  ],
                ),
              ),
            // Interactive edit handles only when not in play loop.
            if (!playing)
              for (final n in doc.nodes)
                SceneNodeChrome(
                  node: n,
                  selected: n.id == selectedNodeId,
                  editPointIndex: editPointIndex,
                  poseDrag: poseDrag,
                  scaleX: scaleX,
                  scaleY: scaleY,
                  stageW: width,
                  stageH: height,
                  scheme: scheme,
                  resolveNode: () => resolveNode(n.id),
                  poseForNode: (node) {
                    if (node.parentId.isEmpty) return null;
                    final pose = ScenePose.resolve(
                      node,
                      byId: hierarchy,
                      play: chromePlayState,
                    );
                    return pose.composed ? pose : null;
                  },
                  parentPoseForNode: (node) {
                    final parent = hierarchy[node.parentId];
                    if (parent == null) return null;
                    return ScenePose.resolve(
                      parent,
                      byId: hierarchy,
                      play: chromePlayState,
                    );
                  },
                  onSelect: onSelect,
                  onMove: onMove,
                  onResize: onResize,
                  onSpinDegrees: onSpinDegrees,
                  onBeginPoseDrag: onBeginPoseDrag,
                  onEndPoseDrag: onEndPoseDrag,
                  onSelectPoint: onSelectPoint,
                  onMovePoint: onMovePoint,
                  onAddPoint: onAddPoint,
                  paintBody: false,
                ),
            // Mobile sample control: virtual stick → Player steer.
            if (playing)
              Positioned(
                left: 10,
                bottom: 10,
                child: RepaintBoundary(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      PlayTouchStick(
                        scheme: scheme,
                        onSteer: (o) {
                          if (!playing) return;
                          play.setSteer(o);
                        },
                      ),
                      const SizedBox(width: 10),
                      PlayTouchZPad(
                        scheme: scheme,
                        onSteerZ: (z) {
                          if (!playing) return;
                          play.setSteerZ(z);
                        },
                      ),
                    ],
                  ),
                ),
              ),
            // Play HUD: Score, Deaths, and Gravity toggle (top-left).
            if (playing)
              Positioned(
                left: 10,
                top: 10,
                child: ListenableBuilder(
                  listenable: play,
                  builder: (context, _) {
                    final ps = play.playState;
                    final score = ps?.score ?? 0;
                    final deaths = ps?.deaths ?? 0;
                    final gravOn = play.gravityEnabled;
                    return ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: (width - 20).clamp(120.0, 600.0),
                      ),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          _hudPill(
                            key: const ValueKey('play_hud_score'),
                            icon: Icons.monetization_on_outlined,
                            label: 'Score: $score',
                            color: Colors.amber.shade800,
                          ),
                          _hudPill(
                            key: const ValueKey('play_hud_deaths'),
                            icon: Icons.heart_broken_outlined,
                            label: 'Deaths: $deaths',
                            color: deaths > 0
                                ? Colors.red.shade700
                                : Colors.blueGrey.shade700,
                          ),
                          GestureDetector(
                            key: const ValueKey('play_hud_gravity'),
                            behavior: HitTestBehavior.opaque,
                            onTap: play.toggleGravity,
                            child: _hudPill(
                              icon: Icons.south,
                              label: gravOn ? 'Grav: ON' : 'Grav: OFF',
                              color: gravOn
                                  ? Colors.deepPurple.shade600
                                  : Colors.blueGrey.shade800,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            // Mobile sample control: Jump button (bottom-right).
            if (playing)
              Positioned(
                right: 10,
                bottom: 10,
                child: ListenableBuilder(
                  listenable: play,
                  builder: (context, _) {
                    final gravOn = play.gravityEnabled;
                    return GestureDetector(
                      key: const ValueKey('play_jump_button'),
                      behavior: HitTestBehavior.opaque,
                      onTap: play.requestJump,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: (gravOn
                                  ? scheme.primary
                                  : scheme.surfaceContainerHighest)
                              .withValues(alpha: gravOn ? 0.92 : 0.75),
                          borderRadius: BorderRadius.circular(28),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.arrow_upward,
                                size: 18,
                                color: gravOn
                                    ? scheme.onPrimary
                                    : scheme.onSurface,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'JUMP',
                                style: TextStyle(
                                  color: gravOn
                                      ? scheme.onPrimary
                                      : scheme.onSurface,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            // Trigger feedback: placed below the 48x48 top-right axis gizmo.
            if (playing)
              Positioned(
                right: 10,
                top: 66,
                child: ListenableBuilder(
                  listenable: play,
                  builder: (context, _) {
                    final ps = play.playState;
                    final inside = ps?.insideTriggers ?? const {};
                    final events = play.lastTriggerEvents;

                    String nameOf(String id) {
                      for (final n in doc.nodes) {
                        if (n.id == id) return n.name;
                      }
                      return id;
                    }

                    final chips = <Widget>[];
                    if (play.playWon) {
                      chips.add(_triggerChip('WIN', Colors.green.shade700));
                    }
                    if (play.hasCheckpoint) {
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
                      final label = switch (e.kind) {
                        SceneTriggerKind.enter => 'Enter ${e.name}',
                        SceneTriggerKind.stay => 'Stay ${e.name}',
                        _ => 'Exit ${e.name}',
                      };
                      final color = switch (e.kind) {
                        SceneTriggerKind.enter => Colors.teal,
                        SceneTriggerKind.stay => Colors.amber,
                        _ => Colors.blueGrey,
                      };
                      chips.add(_triggerChip(label, color));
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
            // Corner 3D XYZ axis gizmo (Unity-style; tap once to reset camera).
            if (playing)
              Positioned(
                top: 10,
                right: 10,
                child: ListenableBuilder(
                  listenable: play,
                  builder: (context, _) => SceneAxisGizmo(
                    yawDeg: play.camYawOffset,
                    pitchDeg: play.camPitchOffset,
                    onReset: play.resetCameraOrbit,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  static Widget _hudPill({
    Key? key,
    required IconData icon,
    required String label,
    required Color color,
  }) {
    return DecoratedBox(
      key: key,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: Colors.white),
            const SizedBox(width: 4),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  static Widget _triggerChip(String label, Color color) {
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
}

/// Compact Unity-style 3D XYZ orientation tripod.
/// Rotates with camera orbit offsets; tap once to reset to default view.
class SceneAxisGizmo extends StatelessWidget {
  const SceneAxisGizmo({
    super.key,
    required this.yawDeg,
    required this.pitchDeg,
    required this.onReset,
  });

  final double yawDeg;
  final double pitchDeg;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Reset 3D camera',
      child: GestureDetector(
        key: const Key('scene_axis_gizmo'),
        onTap: onReset,
        child: RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0x8814181F),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0x44FFFFFF), width: 0.75),
            ),
            child: SizedBox(
              width: 48,
              height: 48,
              child: CustomPaint(
                painter: _AxisGizmoPainter(yawDeg: yawDeg, pitchDeg: pitchDeg),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AxisGizmoPainter extends CustomPainter {
  const _AxisGizmoPainter({required this.yawDeg, required this.pitchDeg});

  final double yawDeg;
  final double pitchDeg;

  static final Paint _xPaint = Paint()
    ..color = const Color(0xFFEF5350)
    ..strokeWidth = 2.0
    ..strokeCap = StrokeCap.round;
  static final Paint _yPaint = Paint()
    ..color = const Color(0xFF66BB6A)
    ..strokeWidth = 2.0
    ..strokeCap = StrokeCap.round;
  static final Paint _zPaint = Paint()
    ..color = const Color(0xFF42A5F5)
    ..strokeWidth = 2.0
    ..strokeCap = StrokeCap.round;
  static final Paint _dotPaint = Paint()..color = const Color(0xFFE0E0E0);

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width * 0.34;
    final yaw = yawDeg * math.pi / 180.0;
    final pitch = pitchDeg * math.pi / 180.0;
    final cy = math.cos(yaw), sy = math.sin(yaw);
    final cx = math.cos(pitch), sx = math.sin(pitch);

    Offset proj(double x, double y, double z) {
      final x1 = x * cy + z * sy;
      final z1 = -x * sy + z * cy;
      final y2 = y * cx - z1 * sx;
      return Offset(c.dx + x1 * r, c.dy - y2 * r);
    }

    canvas.drawLine(c, proj(1, 0, 0), _xPaint);
    canvas.drawLine(c, proj(0, 1, 0), _yPaint);
    canvas.drawLine(c, proj(0, 0, 1), _zPaint);
    canvas.drawCircle(c, 2.2, _dotPaint);
  }

  @override
  bool shouldRepaint(covariant _AxisGizmoPainter oldDelegate) =>
      oldDelegate.yawDeg != yawDeg || oldDelegate.pitchDeg != pitchDeg;
}

/// Handles 1-finger orbit drag and 2-finger pinch-to-zoom in Play mode.
class _SceneCameraGestureLayer extends StatefulWidget {
  const _SceneCameraGestureLayer({required this.play});
  final ScenePlayController play;

  @override
  State<_SceneCameraGestureLayer> createState() =>
      _SceneCameraGestureLayerState();
}

class _SceneCameraGestureLayerState extends State<_SceneCameraGestureLayer> {
  double _lastScale = 1.0;
  bool _wasPinching = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onScaleStart: (_) {
        _lastScale = 1.0;
        _wasPinching = false;
      },
      onScaleUpdate: (d) {
        if (d.pointerCount >= 2) {
          if (!_wasPinching) {
            _lastScale = d.scale > 0 ? d.scale : 1.0;
            _wasPinching = true;
            return;
          }
          if (d.scale <= 0) return;
          final ratio = d.scale / (_lastScale <= 0 ? 1.0 : _lastScale);
          _lastScale = d.scale;
          if (ratio.isFinite && ratio != 1.0) {
            widget.play.adjustCameraZoom((ratio - 1.0) * 320.0);
          }
        } else {
          if (_wasPinching) {
            _wasPinching = false;
            _lastScale = 1.0;
            return;
          }
          widget.play.adjustCameraOrbit(
            d.focalPointDelta.dx * 0.35,
            -d.focalPointDelta.dy * 0.35,
          );
        }
      },
    );
  }
}
