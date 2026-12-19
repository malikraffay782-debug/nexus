import 'package:material_ui/material_ui.dart';

import '../scene/scene_model.dart';

/// Desktop/wide sidebar property stack for the selected scene node.
///
/// Parent owns mutation; this widget only renders controls.
class SceneNodeProperties extends StatelessWidget {
  const SceneNodeProperties({
    super.key,
    required this.scheme,
    required this.node,
    required this.nameCtrl,
    required this.assetImages,
    this.customMeshIds = const [],
    this.editPointIndex,
    required this.onRename,
    required this.onSetType,
    required this.onSetColor,
    required this.onDelete,
    required this.onEnablePoints,
    required this.onAddPoint,
    required this.onRemovePoint,
    required this.onClearPoints,
    required this.onNudge,
    required this.onNudgePoint,
    required this.onUpdate,
    required this.onPreferSprite,
    this.onPreferMesh,
    required this.doc,
    required this.onSetLighting,
    required this.onSetColorHex,
  });

  final ColorScheme scheme;
  final SceneNode node;
  final TextEditingController nameCtrl;
  final List<String> assetImages;

  /// Custom ids from `assets/meshes/{id}.json` (project-local).
  final List<String> customMeshIds;

  /// Active vertex when [node] is in points mode (null = whole-node transform).
  final int? editPointIndex;
  final ValueChanged<String> onRename;
  final ValueChanged<String> onSetType;
  final ValueChanged<int> onSetColor;
  final VoidCallback onDelete;
  final VoidCallback onEnablePoints;
  final VoidCallback onAddPoint;
  final VoidCallback onRemovePoint;
  final VoidCallback onClearPoints;
  final void Function({double dx, double dy, double dw, double dh}) onNudge;
  final void Function({double dx, double dy}) onNudgePoint;
  final void Function(SceneNode Function(SceneNode)) onUpdate;
  final ValueChanged<String> onPreferSprite;

  /// Prefetch custom mesh JSON when user picks a non-built-in id.
  final ValueChanged<String>? onPreferMesh;

  /// Scene document, needed for the scene-level lighting controls.
  final SceneDoc doc;

  /// Set the scene key-light direction + ambient (scene-level, not per-node).
  final void Function(
          double lightX, double lightY, double lightZ, double ambient)
      onSetLighting;

  /// Apply a validated hex colour to the selected node.
  final ValueChanged<String> onSetColorHex;

  @override
  Widget build(BuildContext context) {
    Widget stepper(
        String label, int value, VoidCallback onMinus, VoidCallback onPlus) {
      return Expanded(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: TextStyle(fontSize: 11, color: scheme.outline)),
            IconButton(
              icon: const Icon(Icons.remove, size: 16),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onPressed: onMinus,
            ),
            Text('$value', style: const TextStyle(fontSize: 12)),
            IconButton(
              icon: const Icon(Icons.add, size: 16),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onPressed: onPlus,
            ),
          ],
        ),
      );
    }

    Widget lightAxis(
        String label, double value, ValueChanged<double> onChanged) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: scheme.outline)),
          IconButton(
            icon: const Icon(Icons.remove, size: 16),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: () => onChanged((value - 0.05).clamp(-4.0, 4.0)),
          ),
          Text(value.toStringAsFixed(2), style: const TextStyle(fontSize: 12)),
          IconButton(
            icon: const Icon(Icons.add, size: 16),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: () => onChanged((value + 0.05).clamp(-4.0, 4.0)),
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 1, 4, 1),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: nameCtrl,
            style: const TextStyle(fontSize: 12),
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'Name',
              border: OutlineInputBorder(),
              contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            ),
            textInputAction: TextInputAction.done,
            onSubmitted: onRename,
            onChanged: (v) {
              if (v.trim().isNotEmpty) onRename(v);
            },
          ),
          const SizedBox(height: 2),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final t in SceneNodeTypes.all)
                ChoiceChip(
                  label: Text(t, style: const TextStyle(fontSize: 11)),
                  selected: node.type == t,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onSelected: (_) => onSetType(t),
                ),
              IconButton(
                tooltip: 'Remove node',
                icon: Icon(Icons.delete_outline, size: 18, color: scheme.error),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                onPressed: onDelete,
              ),
            ],
          ),
          if (!node.isCamera)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: DropdownButtonFormField<SceneGameplayRole>(
                key: ValueKey(
                  'gameplay-role-${node.id}-${node.gameplayRole.name}',
                ),
                initialValue: node.gameplayRole,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'Gameplay role',
                  border: OutlineInputBorder(),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                ),
                items: [
                  for (final role in SceneGameplayRole.values)
                    DropdownMenuItem<SceneGameplayRole>(
                      value: role,
                      child: Text(
                        role == SceneGameplayRole.automatic
                            ? node.gameplayRoleDisplayLabel
                            : role.label,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (role) {
                  if (role != null) {
                    onUpdate((n) => n.copyWith(gameplayRole: role));
                  }
                },
              ),
            ),
          // Edit points (sprites only)
          if (node.type != SceneNodeTypes.camera)
            Padding(
              padding: const EdgeInsets.only(bottom: 0),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                runSpacing: 4,
                children: [
                  Text(
                    node.hasPoints ? 'Points' : 'Rect',
                    style: TextStyle(fontSize: 11, color: scheme.outline),
                  ),
                  if (!node.hasPoints)
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 28),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: onEnablePoints,
                      child: const Text('Edit points',
                          style: TextStyle(fontSize: 12)),
                    )
                  else ...[
                    Text(
                      '${node.points!.length} verts',
                      style: const TextStyle(fontSize: 11),
                    ),
                    IconButton(
                      tooltip: 'Add vertex',
                      icon: const Icon(Icons.add, size: 18),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 30, minHeight: 30),
                      onPressed: onAddPoint,
                    ),
                    IconButton(
                      tooltip: 'Remove vertex',
                      icon: const Icon(Icons.remove, size: 18),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 30, minHeight: 30),
                      onPressed: node.points!.length > 3 ? onRemovePoint : null,
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 28),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: onClearPoints,
                      child: const Text('Back to rect',
                          style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ],
              ),
            ),
          // Transform: node X/Y or selected vertex Px/Py (YOKOSO-style point coords)
          if (node.hasPoints &&
              editPointIndex != null &&
              editPointIndex! >= 0 &&
              editPointIndex! < node.points!.length) ...[
            Row(
              children: [
                Text(
                  'P${editPointIndex! + 1}',
                  style: TextStyle(fontSize: 11, color: scheme.outline),
                ),
                const SizedBox(width: 4),
                stepper(
                  'X',
                  node.points![editPointIndex!].x.round(),
                  () => onNudgePoint(dx: -8),
                  () => onNudgePoint(dx: 8),
                ),
                stepper(
                  'Y',
                  node.points![editPointIndex!].y.round(),
                  () => onNudgePoint(dy: -8),
                  () => onNudgePoint(dy: 8),
                ),
              ],
            ),
          ] else
            Row(
              children: [
                stepper('X', node.x.round(), () => onNudge(dx: -8),
                    () => onNudge(dx: 8)),
                stepper('Y', node.y.round(), () => onNudge(dy: -8),
                    () => onNudge(dy: 8)),
              ],
            ),
          // Size: W H (bbox; scales verts when in points mode)
          Row(
            children: [
              stepper('W', node.w.round(), () => onNudge(dw: -8),
                  () => onNudge(dw: 8)),
              stepper('H', node.h.round(), () => onNudge(dh: -8),
                  () => onNudge(dh: 8)),
            ],
          ),
          // 3D foundation: Z / zDepth on nodes; FOV / near / far on cameras
          Row(
            children: [
              stepper(
                'Z',
                node.z.round(),
                () => onUpdate((n) => n.copyWith(z: n.z - 8)),
                () => onUpdate((n) => n.copyWith(z: n.z + 8)),
              ),
              if (!node.isCamera)
                stepper(
                  'Zd',
                  node.zDepth.round(),
                  () => onUpdate(
                    (n) => n.copyWith(zDepth: (n.zDepth - 8).clamp(0.0, 1e6)),
                  ),
                  () => onUpdate(
                    (n) => n.copyWith(zDepth: (n.zDepth + 8).clamp(0.0, 1e6)),
                  ),
                ),
              if (node.isCamera)
                stepper(
                  'FOV',
                  node.fov.round(),
                  () => onUpdate(
                    (n) => n.copyWith(fov: (n.fov - 5).clamp(1.0, 179.0)),
                  ),
                  () => onUpdate(
                    (n) => n.copyWith(fov: (n.fov + 5).clamp(1.0, 179.0)),
                  ),
                ),
            ],
          ),
          // Orientation (degrees). Two per row — sidebar is ~200px.
          Row(
            children: [
              stepper(
                'RX',
                node.rx.round(),
                () => onUpdate((n) => n.copyWith(rx: n.rx - 15)),
                () => onUpdate((n) => n.copyWith(rx: n.rx + 15)),
              ),
              stepper(
                'RY',
                node.ry.round(),
                () => onUpdate((n) => n.copyWith(ry: n.ry - 15)),
                () => onUpdate((n) => n.copyWith(ry: n.ry + 15)),
              ),
            ],
          ),
          Row(
            children: [
              stepper(
                'RZ',
                node.rz.round(),
                () => onUpdate((n) => n.copyWith(rz: n.rz - 15)),
                () => onUpdate((n) => n.copyWith(rz: n.rz + 15)),
              ),
            ],
          ),
          if (node.isCamera)
            Row(
              children: [
                stepper(
                  'Near',
                  node.near < 1 ? (node.near * 10).round() : node.near.round(),
                  () => onUpdate((n) {
                    final v = n.near <= 1
                        ? (n.near - 0.1).clamp(0.01, n.far - 0.01)
                        : (n.near - 1).clamp(0.01, n.far - 0.01);
                    return n.copyWith(near: v);
                  }),
                  () => onUpdate((n) {
                    final v = n.near < 1
                        ? (n.near + 0.1).clamp(0.01, n.far - 0.01)
                        : (n.near + 1).clamp(0.01, n.far - 0.01);
                    return n.copyWith(near: v);
                  }),
                ),
                stepper(
                  'Far',
                  node.far.round(),
                  () => onUpdate((n) {
                    final v = (n.far - 10).clamp(n.near + 0.01, 100000.0);
                    return n.copyWith(far: v);
                  }),
                  () => onUpdate((n) {
                    final v = (n.far + 10).clamp(n.near + 0.01, 100000.0);
                    return n.copyWith(far: v);
                  }),
                ),
              ],
            ),
          // Color
          SizedBox(
            height: 26,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: ScenePalette.colors.length,
              separatorBuilder: (_, __) => const SizedBox(width: 5),
              itemBuilder: (context, i) {
                final c = ScenePalette.colors[i];
                final selected = node.color == c;
                return GestureDetector(
                  onTap: () => onSetColor(c),
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: Color(c),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color:
                            selected ? scheme.onSurface : scheme.outlineVariant,
                        width: selected ? 2.2 : 1,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          // Color hex (validated upstream; invalid input is ignored).
          SizedBox(
            height: 30,
            child: TextFormField(
              key: ValueKey('colorHex-${node.id}-${node.color}'),
              initialValue:
                  '#${node.color.toRadixString(16).padLeft(8, '0').toUpperCase()}',
              style: const TextStyle(fontSize: 11),
              decoration: InputDecoration(
                isDense: true,
                labelText: 'Hex',
                border: const OutlineInputBorder(),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              ),
              onFieldSubmitted: onSetColorHex,
            ),
          ),
          // Lighting (scene-level key light + ambient).
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    Text('Light',
                        style: TextStyle(fontSize: 11, color: scheme.outline)),
                    lightAxis(
                        'X',
                        doc.lightX,
                        (v) => onSetLighting(
                            v, doc.lightY, doc.lightZ, doc.ambient)),
                    lightAxis(
                        'Y',
                        doc.lightY,
                        (v) => onSetLighting(
                            doc.lightX, v, doc.lightZ, doc.ambient)),
                    lightAxis(
                        'Z',
                        doc.lightZ,
                        (v) => onSetLighting(
                            doc.lightX, doc.lightY, v, doc.ambient)),
                  ],
                ),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    Text('Amb',
                        style: TextStyle(fontSize: 11, color: scheme.outline)),
                    IconButton(
                      icon: const Icon(Icons.remove, size: 16),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 28, minHeight: 28),
                      onPressed: () => onSetLighting(doc.lightX, doc.lightY,
                          doc.lightZ, (doc.ambient - 0.05).clamp(0.0, 1.0)),
                    ),
                    Text('${(doc.ambient * 100).round()}%',
                        style: const TextStyle(fontSize: 12)),
                    IconButton(
                      icon: const Icon(Icons.add, size: 16),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 28, minHeight: 28),
                      onPressed: () => onSetLighting(doc.lightX, doc.lightY,
                          doc.lightZ, (doc.ambient + 0.05).clamp(0.0, 1.0)),
                    ),
                  ],
                ),
              ],
            ),
          ),
          // Mesh link — built-ins + assets/meshes/*.json customs
          if (node.type != SceneNodeTypes.camera) ...[
            const SizedBox(height: 2),
            SizedBox(
              height: 28,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final id in SceneMeshes.all)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: ChoiceChip(
                        label: Text(
                          SceneMeshes.label(id),
                          style: const TextStyle(fontSize: 10),
                        ),
                        selected: SceneMeshes.normalize(node.mesh) == id,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onSelected: (_) => onUpdate(
                          (n) => n.copyWith(mesh: id),
                        ),
                      ),
                    ),
                  for (final id in customMeshIds)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: ChoiceChip(
                        label: Text(
                          id,
                          style: const TextStyle(fontSize: 10),
                        ),
                        selected: SceneMeshes.normalize(node.mesh) == id,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onSelected: (_) {
                          onUpdate((n) => n.copyWith(mesh: id));
                          onPreferMesh?.call(id);
                        },
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 2),
            SizedBox(
              height: 32,
              child: TextFormField(
                key: ValueKey('sprite-${node.id}-${node.sprite}'),
                initialValue: node.sprite,
                style: const TextStyle(fontSize: 11),
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'Sprite (assets/…png)',
                  border: OutlineInputBorder(),
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                ),
                onFieldSubmitted: (v) {
                  final s = SceneSprites.normalize(v);
                  onUpdate((n) => n.copyWith(sprite: s));
                  if (s.isNotEmpty) onPreferSprite(s);
                },
              ),
            ),
            if (assetImages.isNotEmpty) ...[
              const SizedBox(height: 2),
              SizedBox(
                height: 28,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: ChoiceChip(
                        label:
                            const Text('None', style: TextStyle(fontSize: 10)),
                        selected: node.sprite.isEmpty,
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onSelected: (_) => onUpdate(
                          (n) => n.copyWith(sprite: ''),
                        ),
                      ),
                    ),
                    for (final path in assetImages)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: ChoiceChip(
                          label: Text(
                            path.startsWith('assets/')
                                ? path.substring(7)
                                : path,
                            style: const TextStyle(fontSize: 10),
                          ),
                          selected: node.sprite == path,
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          onSelected: (_) {
                            onUpdate((n) => n.copyWith(sprite: path));
                            onPreferSprite(path);
                          },
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
