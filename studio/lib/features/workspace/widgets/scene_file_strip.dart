import 'package:material_ui/material_ui.dart';

/// Top strip: scene file chips + overflow menu (save / new / reload / add).
///
/// Parent owns file list and all actions; this widget only renders the strip.
class SceneFileStrip extends StatelessWidget {
  const SceneFileStrip({
    super.key,
    required this.files,
    required this.selected,
    required this.dirty,
    required this.saving,
    required this.scheme,
    required this.onSelect,
    required this.onSave,
    required this.onNew,
    required this.onReload,
    required this.onAddSprite,
    required this.onAddCamera,
  });

  final List<String> files;
  final String? selected;
  final bool dirty;
  final bool saving;
  final ColorScheme scheme;
  final ValueChanged<String> onSelect;
  final VoidCallback onSave;
  final VoidCallback onNew;
  final VoidCallback onReload;
  final VoidCallback onAddSprite;
  final VoidCallback onAddCamera;

  @override
  Widget build(BuildContext context) {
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
                itemCount: files.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (context, i) {
                  final name = files[i];
                  final isSelected = name == selected;
                  return ChoiceChip(
                    label: Text(
                      name.replaceAll('.json', ''),
                      style: const TextStyle(fontSize: 12),
                    ),
                    selected: isSelected,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => onSelect(name),
                  );
                },
              ),
            ),
            if (dirty)
              const Padding(
                padding: EdgeInsets.only(right: 2),
                child: Icon(Icons.circle, size: 9, color: Colors.orange),
              ),
            // Overflow menu — strip stays free as features grow.
            PopupMenuButton<String>(
              tooltip: 'Scene menu',
              icon: const Icon(Icons.more_vert, size: 22),
              padding: EdgeInsets.zero,
              onSelected: (v) {
                switch (v) {
                  case 'save':
                    if (dirty && !saving) onSave();
                    return;
                  case 'new':
                    onNew();
                    return;
                  case 'reload':
                    onReload();
                    return;
                  case 'add_sprite':
                    onAddSprite();
                    return;
                  case 'add_camera':
                    onAddCamera();
                    return;
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'save',
                  enabled: dirty && !saving,
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: saving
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
}
