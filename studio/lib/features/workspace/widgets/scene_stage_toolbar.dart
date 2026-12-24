import 'package:material_ui/material_ui.dart';

import '../scene/scene_budget.dart';
import '../scene/scene_gl_stats.dart';
import '../scene/scene_model.dart';
import '../scene/scene_project.dart';

/// Which renderer / projection the stage is using right now.
///
/// [soft] and [ndc] are the CPU painter paths (Soft is the 2 GB default);
/// [gpu] is the optional native GLES2 preview, which still falls back to
/// [soft] on any native error.
enum SceneStageMode { soft, ndc, gpu }

/// Compact stage header: scene name/size, history, play, mode, and grid.
///
/// Parent owns play/grid/mode/history state; this widget only renders controls.
class SceneStageToolbar extends StatelessWidget {
  const SceneStageToolbar({
    super.key,
    required this.doc,
    required this.dirty,
    required this.playing,
    required this.projectMode,
    required this.scheme,
    required this.onTogglePlay,
    required this.onSelectMode,
    required this.onToggleGrid,
    this.gpuEnabled = false,
    this.gpuStats,
    this.frameStats,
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
  final ColorScheme scheme;
  final VoidCallback onTogglePlay;

  /// Called with the tapped mode. Soft/NDC only change the CPU projection;
  /// GPU asks the parent to start (or keep) the native preview.
  final ValueChanged<SceneStageMode> onSelectMode;
  final VoidCallback onToggleGrid;

  /// Native GLES path is active (default off — 2 GB safe).
  final bool gpuEnabled;

  /// Read-only draw-stats snapshot for the active GPU preview; appended to
  /// the mode chip's tooltip only (no layout change). Null on CPU modes or
  /// when the native build reports no stats.
  final GlDrawStats? gpuStats;

  /// Live frame-time window from the play loop. Null hides the readout —
  /// the editor never shows it (event-driven repaints are not frames).
  final ValueNotifier<FrameTelemetrySnapshot?>? frameStats;

  /// History availability comes from the edit controller. Optional defaults
  /// keep existing toolbar callers source-compatible; unavailable history is
  /// always rendered as a disabled button.
  final bool canUndo;
  final bool canRedo;
  final VoidCallback? onUndo;
  final VoidCallback? onRedo;

  /// Saves a screenshot of the active GPU preview. Null hides the button
  /// (CPU modes / no native renderer) instead of showing a dead control.
  final VoidCallback? onCapture;

  /// Long-press variant: same screenshot with a transparent background.
  /// Null disables the long-press (the button still captures normally).
  final VoidCallback? onCaptureTransparent;

  /// The mode the stage is showing: GPU wins, then the CPU projection.
  SceneStageMode get mode {
    if (gpuEnabled) return SceneStageMode.gpu;
    return projectMode == SceneProjectMode.ndc
        ? SceneStageMode.ndc
        : SceneStageMode.soft;
  }

  static String labelOf(SceneStageMode mode) => switch (mode) {
        SceneStageMode.soft => 'Soft',
        SceneStageMode.ndc => 'NDC',
        SceneStageMode.gpu => 'GPU',
      };

  static String _hintOf(SceneStageMode mode) => switch (mode) {
        SceneStageMode.soft => 'Soft depth — default, cheapest for 2 GB phones',
        SceneStageMode.ndc => 'NDC perspective — matrix camera, still CPU',
        SceneStageMode.gpu => 'GPU preview — native GLES2, falls back to Soft',
      };

  static IconData _iconOf(SceneStageMode mode) => switch (mode) {
        SceneStageMode.soft => Icons.view_in_ar_outlined,
        SceneStageMode.ndc => Icons.view_in_ar,
        SceneStageMode.gpu => Icons.memory,
      };

  @override
  Widget build(BuildContext context) {
    final drawN = SceneBudget.drawableCount(doc);
    final budgetWarn = SceneBudget.warningMessage(doc);
    final current = mode;
    final baseTitle = '${doc.name}  ·  ${doc.width}×${doc.height}  ·  $drawN'
        '${dirty ? '  ·  unsaved' : ''}'
        '${budgetWarn != null ? '  ·  budget' : ''}';
    Text titleOf(String extra, Color color) => Text(
          baseTitle + extra,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: color,
              ),
        );
    final slowColor = budgetWarn != null ? scheme.error : scheme.outline;
    // Frame readout updates straight from the play loop's notifier — the
    // toolbar does not depend on a parent rebuild to stay live.
    final title = frameStats == null
        ? titleOf('', slowColor)
        : ValueListenableBuilder<FrameTelemetrySnapshot?>(
            valueListenable: frameStats!,
            builder: (context, frame, _) {
              if (frame == null) return titleOf('', slowColor);
              final slow = frame.level != FrameBudgetLevel.ok;
              return titleOf(
                '  ·  ${SceneBudget.frameMessage(frame)}',
                slow ? scheme.error : scheme.outline,
              );
            },
          );
    final warning = budgetWarn == null
        ? null
        : Tooltip(
            message: budgetWarn,
            child: Icon(
              Icons.warning_amber_rounded,
              size: 16,
              color: scheme.error,
            ),
          );
    final stats = gpuStats;
    final controls = <Widget>[
      IconButton(
        key: const ValueKey('scene-undo'),
        tooltip: 'Undo',
        icon: const Icon(Icons.undo, size: 20),
        visualDensity: VisualDensity.compact,
        onPressed: canUndo ? onUndo : null,
      ),
      IconButton(
        key: const ValueKey('scene-redo'),
        tooltip: 'Redo',
        icon: const Icon(Icons.redo, size: 20),
        visualDensity: VisualDensity.compact,
        onPressed: canRedo ? onRedo : null,
      ),
      IconButton(
        tooltip: playing ? 'Stop preview' : 'Play 2D preview',
        icon: Icon(
          playing ? Icons.stop : Icons.play_arrow,
          size: 20,
        ),
        visualDensity: VisualDensity.compact,
        onPressed: onTogglePlay,
      ),
      // One tap target instead of three tiny icons: Soft / NDC / GPU.
      PopupMenuButton<SceneStageMode>(
        key: const ValueKey('scene-stage-mode'),
        // Read-only stats ride along in the existing tooltip: no extra
        // widget, no layout change (goldens unaffected).
        tooltip: stats == null
            ? 'Stage mode: ${labelOf(current)}'
            : 'Stage mode: ${labelOf(current)}\n${stats.summary()}',
        initialValue: current,
        padding: EdgeInsets.zero,
        position: PopupMenuPosition.under,
        onSelected: onSelectMode,
        itemBuilder: (context) => [
          for (final m in SceneStageMode.values)
            PopupMenuItem<SceneStageMode>(
              key: ValueKey('scene-stage-mode-${m.name}'),
              value: m,
              height: 44,
              child: Row(
                children: [
                  Icon(_iconOf(m), size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          labelOf(m),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: m == current
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        Text(
                          _hintOf(m),
                          style: TextStyle(
                            fontSize: 10,
                            color: scheme.outline,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (m == current)
                    Icon(Icons.check, size: 16, color: scheme.primary),
                ],
              ),
            ),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _iconOf(current),
                size: 18,
                color: current == SceneStageMode.soft ? null : scheme.primary,
              ),
              const SizedBox(width: 4),
              Text(
                labelOf(current),
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: current == SceneStageMode.soft
                          ? null
                          : scheme.primary,
                    ),
              ),
            ],
          ),
        ),
      ),
      IconButton(
        tooltip: current == SceneStageMode.gpu
            ? 'Grid is CPU-canvas only'
            : (doc.showGrid ? 'Hide grid' : 'Show grid'),
        icon: Icon(
          doc.showGrid ? Icons.grid_on : Icons.grid_off,
          size: 18,
        ),
        visualDensity: VisualDensity.compact,
        onPressed:
            (playing || current == SceneStageMode.gpu) ? null : onToggleGrid,
      ),
      if (onCapture != null)
        IconButton(
          key: const ValueKey('scene-stage-capture'),
          tooltip: onCaptureTransparent != null
              ? 'Save screenshot (long-press: transparent background)'
              : 'Save screenshot',
          icon: const Icon(Icons.photo_camera, size: 18),
          visualDensity: VisualDensity.compact,
          onPressed: playing ? null : onCapture,
          onLongPress: playing ? null : onCaptureTransparent,
        ),
    ];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // A phone cannot fit the title and all five controls in one Row at
          // every density/font scale. Give the title its own row and let the
          // controls wrap, rather than allowing a RenderFlex overflow.
          if (constraints.maxWidth < 520) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(child: title),
                    if (warning != null) ...[
                      const SizedBox(width: 4),
                      warning,
                    ],
                  ],
                ),
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: controls,
                ),
              ],
            );
          }
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(child: title),
              if (warning != null) warning,
              ...controls,
            ],
          );
        },
      ),
    );
  }
}
