import 'package:flutter/material.dart';

import '../scene/scene_budget.dart';
import '../scene/scene_model.dart';
import '../scene/scene_project.dart';

/// Compact stage header: scene name/size, play, Soft↔NDC, grid.
///
/// Parent owns play/grid state; this widget only renders controls.
class SceneStageToolbar extends StatelessWidget {
  const SceneStageToolbar({
    super.key,
    required this.doc,
    required this.dirty,
    required this.playing,
    required this.projectMode,
    required this.scheme,
    required this.onTogglePlay,
    required this.onToggleProjectMode,
    required this.onToggleGrid,
    this.gpuEnabled = false,
    this.onToggleGpu,
  });

  final SceneDoc doc;
  final bool dirty;
  final bool playing;
  final SceneProjectMode projectMode;
  final ColorScheme scheme;
  final VoidCallback onTogglePlay;
  final VoidCallback onToggleProjectMode;
  final VoidCallback onToggleGrid;
  /// Native GLES path (default off — 2 GB safe). Null [onToggleGpu] hides the button.
  final bool gpuEnabled;
  final VoidCallback? onToggleGpu;

  @override
  Widget build(BuildContext context) {
    final drawN = SceneBudget.drawableCount(doc);
    final budgetWarn = SceneBudget.warningMessage(doc);
    final labelColor = budgetWarn != null ? scheme.error : scheme.outline;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              '${doc.name}  ·  ${doc.width}×${doc.height}  ·  $drawN'
              '${dirty ? '  ·  unsaved' : ''}'
              '${budgetWarn != null ? '  ·  budget' : ''}',
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: labelColor,
                  ),
            ),
          ),
          if (budgetWarn != null)
            Tooltip(
              message: budgetWarn,
              child: Icon(Icons.warning_amber_rounded,
                  size: 16, color: scheme.error),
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
          IconButton(
            tooltip: projectMode == SceneProjectMode.soft
                ? 'Projection: Soft (tap → NDC)'
                : 'Projection: NDC (tap → Soft)',
            icon: Icon(
              projectMode == SceneProjectMode.soft
                  ? Icons.view_in_ar_outlined
                  : Icons.view_in_ar,
              size: 18,
              color: projectMode == SceneProjectMode.ndc
                  ? scheme.primary
                  : null,
            ),
            visualDensity: VisualDensity.compact,
            onPressed: onToggleProjectMode,
          ),
          IconButton(
            tooltip: doc.showGrid ? 'Hide grid' : 'Show grid',
            icon: Icon(
              doc.showGrid ? Icons.grid_on : Icons.grid_off,
              size: 18,
            ),
            visualDensity: VisualDensity.compact,
            onPressed: playing ? null : onToggleGrid,
          ),
          if (onToggleGpu != null)
            IconButton(
              tooltip: gpuEnabled
                  ? 'GPU preview ON (tap to use CPU canvas)'
                  : 'GPU preview OFF (tap for native GLES)',
              icon: Icon(
                gpuEnabled ? Icons.memory : Icons.memory_outlined,
                size: 18,
                color: gpuEnabled ? scheme.primary : null,
              ),
              visualDensity: VisualDensity.compact,
              onPressed: onToggleGpu,
            ),
        ],
      ),
    );
  }
}
