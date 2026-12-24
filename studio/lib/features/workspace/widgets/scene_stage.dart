import 'package:material_ui/material_ui.dart';

import '../scene/scene_gl_stats.dart';
import '../scene/scene_model.dart';
import '../scene/scene_play_controller.dart';
import '../scene/scene_project.dart';
import '../scene/scene_mesh_cache.dart';
import '../scene/scene_sprite_cache.dart';
import 'scene_stage_canvas.dart';
import 'scene_stage_toolbar.dart';

/// Stage surface: aspect-fit sizing, toolbar, and interactive canvas.
///
/// Parent owns scene mutation and play state; this widget only lays out
/// and composites the visual stage. Extracted so [WorkspaceSceneTab]
/// stays under the low-end maintainability budget.
class SceneStage extends StatelessWidget {
  const SceneStage({
    super.key,
    required this.doc,
    required this.dirty,
    required this.playing,
    required this.projectMode,
    required this.play,
    required this.sprites,
    required this.meshes,
    required this.selectedNodeId,
    required this.editPointIndex,
    required this.poseDrag,
    required this.scheme,
    required this.onTogglePlay,
    required this.onSelectMode,
    required this.onToggleGrid,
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
    this.gpuEnabled = false,
    this.gpuTextureId,
    this.gpuStats,
    this.onAddStarter,
    this.canUndo = false,
    this.canRedo = false,
    this.onUndo,
    this.onRedo,
    this.onCapture,
    this.onCaptureTransparent,
  });

  final SceneDoc doc;
  final bool dirty;
  final bool playing;
  final SceneProjectMode projectMode;
  final ScenePlayController play;
  final SceneSpriteCache sprites;
  final SceneMeshCache meshes;
  final String? selectedNodeId;
  final int? editPointIndex;
  final bool poseDrag;
  final ColorScheme scheme;

  final VoidCallback onTogglePlay;

  /// Soft / NDC / GPU pick from the stage toolbar.
  final ValueChanged<SceneStageMode> onSelectMode;
  final VoidCallback onToggleGrid;
  final bool gpuEnabled;

  /// When non-null and [gpuEnabled], the stage shows this native Texture.
  final int? gpuTextureId;

  /// Read-only native draw stats for the active GPU preview; forwarded to
  /// the toolbar tooltip only.
  final GlDrawStats? gpuStats;

  /// Fills an empty stage with the starter scene (one-tap fix from the hint).
  final VoidCallback? onAddStarter;
  final bool canUndo;
  final bool canRedo;
  final VoidCallback? onUndo;
  final VoidCallback? onRedo;

  /// Screenshot of the GPU preview; forwarded to the toolbar (null hides
  /// the button).
  final VoidCallback? onCapture;

  /// Long-press screenshot with a transparent background; forwarded to the
  /// toolbar (null disables the long-press).
  final VoidCallback? onCaptureTransparent;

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

  @override
  Widget build(BuildContext context) {
    final toolbar = SceneStageToolbar(
      doc: doc,
      dirty: dirty,
      playing: playing,
      projectMode: projectMode,
      scheme: scheme,
      onTogglePlay: onTogglePlay,
      onSelectMode: onSelectMode,
      onToggleGrid: onToggleGrid,
      gpuEnabled: gpuEnabled,
      gpuStats: gpuStats,
      frameStats: play.frameStats,
      canUndo: canUndo,
      canRedo: canRedo,
      onUndo: onUndo,
      onRedo: onRedo,
      onCapture: onCapture,
      onCaptureTransparent: onCaptureTransparent,
    );

    return Column(
      children: [
        toolbar,
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              const pad = 12.0;
              final maxW =
                  (constraints.maxWidth - pad * 2).clamp(40.0, double.infinity);
              final maxH = (constraints.maxHeight - pad * 2)
                  .clamp(40.0, double.infinity);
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

              // GPU preview: the native texture becomes the stage background instead
              // of replacing the whole canvas, so edit handles, gestures and the play
              // HUD keep working. Null → the CPU painter path (the default).
              final Widget? gpuBackground = (gpuEnabled && gpuTextureId != null)
                  ? ColoredBox(
                      color: const Color(0xFF0D0F17),
                      child: Texture(textureId: gpuTextureId!),
                    )
                  : null;

              final stageBody = SceneStageCanvas(
                doc: doc,
                width: w,
                height: h,
                scaleX: scaleX,
                scaleY: scaleY,
                scheme: scheme,
                playing: playing,
                play: play,
                sprites: sprites,
                meshes: meshes,
                selectedNodeId: selectedNodeId,
                editPointIndex: editPointIndex,
                poseDrag: poseDrag,
                onSelect: onSelect,
                onMove: onMove,
                onResize: onResize,
                onSpinDegrees: onSpinDegrees,
                onBeginPoseDrag: onBeginPoseDrag,
                onEndPoseDrag: onEndPoseDrag,
                onSelectPoint: onSelectPoint,
                onMovePoint: onMovePoint,
                onAddPoint: onAddPoint,
                resolveNode: resolveNode,
                background: gpuBackground,
                onAddStarter: onAddStarter,
              );

              return Center(child: stageBody);
            },
          ),
        ),
      ],
    );
  }
}
