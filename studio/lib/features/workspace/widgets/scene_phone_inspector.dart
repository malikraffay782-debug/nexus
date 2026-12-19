import 'package:material_ui/material_ui.dart';

import '../scene/scene_model.dart';

/// ±15° step for one rotation axis (phone dock scrolls these horizontally).
class SceneRotAxisStep extends StatelessWidget {
  const SceneRotAxisStep({
    super.key,
    required this.scheme,
    required this.label,
    required this.degrees,
    required this.onDelta,
  });

  final ColorScheme scheme;
  final String label;
  final double degrees;
  final void Function(double delta) onDelta;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: scheme.outline)),
          IconButton(
            tooltip: '$label −15°',
            icon: const Icon(Icons.remove, size: 18),
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            padding: EdgeInsets.zero,
            onPressed: () => onDelta(-15),
          ),
          SizedBox(
            width: 40,
            child: Text(
              '${degrees.round()}°',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12),
            ),
          ),
          IconButton(
            tooltip: '$label +15°',
            icon: const Icon(Icons.add, size: 18),
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            padding: EdgeInsets.zero,
            onPressed: () => onDelta(15),
          ),
        ],
      ),
    );
  }
}

/// Fixed-height bottom inspector for phone layout — never grows into the stage.
class ScenePhoneInspector extends StatelessWidget {
  const ScenePhoneInspector({
    super.key,
    required this.scheme,
    required this.node,
    required this.onBeginPointsEdit,
    required this.onEnablePoints,
    required this.onClearPoints,
    required this.onDelete,
    required this.onSetType,
    required this.onSetColor,
    required this.onSetMesh,
    this.customMeshIds = const [],
    required this.onNudgeSize,
    required this.onRotateDelta,
    required this.onUpdate,
    required this.doc,
    required this.onSetLighting,
  });

  final ColorScheme scheme;
  final SceneNode node;
  final VoidCallback onBeginPointsEdit;
  final VoidCallback onEnablePoints;
  final VoidCallback onClearPoints;
  final VoidCallback onDelete;
  final ValueChanged<String> onSetType;
  final ValueChanged<int> onSetColor;

  /// Scene document, needed for scene-level lighting controls.
  final SceneDoc doc;

  /// Set the scene key-light direction + ambient (scene-level, not per-node).
  final void Function(
          double lightX, double lightY, double lightZ, double ambient)
      onSetLighting;

  /// Mesh id from [SceneMeshes] (empty string = none). Sprites only.
  final ValueChanged<String> onSetMesh;

  /// Extra ids from `assets/meshes/{id}.json` (project-local).
  final List<String> customMeshIds;
  final void Function({required double dw, required double dh}) onNudgeSize;
  final void Function(String axis, double delta) onRotateDelta;

  /// Generic node mutation (Z / zDepth / FOV on phone 3D strip).
  final void Function(SceneNode Function(SceneNode)) onUpdate;

  @override
  Widget build(BuildContext context) {
    final n = node;
    final screenH = MediaQuery.sizeOf(context).height;
    final inspectorH = screenH < 420 ? 120.0 : (screenH < 560 ? 140.0 : 158.0);
    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.92),
      elevation: 4,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: inspectorH,
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, screenH < 420 ? 4 : 8, 8, 6),
            child: SingleChildScrollView(
              child: Column(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              n.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${n.x.round()},${n.y.round()} · ${n.w.round()}×${n.h.round()}',
                            style:
                                TextStyle(fontSize: 12, color: scheme.outline),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          if (n.type != SceneNodeTypes.camera) ...[
                            FilledButton.tonal(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 40),
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 12),
                                tapTargetSize: MaterialTapTargetSize.padded,
                              ),
                              onPressed: n.hasPoints
                                  ? () {
                                      FocusScope.of(context).unfocus();
                                      onBeginPointsEdit();
                                    }
                                  : () {
                                      FocusScope.of(context).unfocus();
                                      onEnablePoints();
                                    },
                              child: Text(
                                n.hasPoints ? 'Points' : 'Edit points',
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                            if (n.hasPoints)
                              TextButton(
                                style: TextButton.styleFrom(
                                  minimumSize: const Size(0, 40),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10),
                                ),
                                onPressed: onClearPoints,
                                child: const Text('Rect',
                                    style: TextStyle(fontSize: 13)),
                              ),
                          ],
                          IconButton(
                            tooltip: 'Delete',
                            icon: Icon(Icons.delete_outline,
                                size: 22, color: scheme.error),
                            constraints: const BoxConstraints(
                                minWidth: 44, minHeight: 44),
                            onPressed: onDelete,
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  SizedBox(
                    height: 44,
                    child: Row(
                      children: [
                        Expanded(
                          child: ListView(
                            scrollDirection: Axis.horizontal,
                            children: [
                              for (final t in SceneNodeTypes.all)
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: ChoiceChip(
                                    label: Text(t,
                                        style: const TextStyle(fontSize: 12)),
                                    selected: n.type == t,
                                    onSelected: (_) => onSetType(t),
                                  ),
                                ),
                              const SizedBox(width: 4),
                              for (final c in ScenePalette.colors)
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => onSetColor(c),
                                  child: SizedBox(
                                    width: 36,
                                    height: 36,
                                    child: Center(
                                      child: Container(
                                        width: 26,
                                        height: 26,
                                        decoration: BoxDecoration(
                                          color: Color(c),
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: n.color == c
                                                ? scheme.onSurface
                                                : scheme.outlineVariant,
                                            width: n.color == c ? 2.4 : 1,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Smaller',
                          icon: const Icon(Icons.remove, size: 22),
                          constraints:
                              const BoxConstraints(minWidth: 44, minHeight: 44),
                          onPressed: () => onNudgeSize(dw: -8, dh: -8),
                        ),
                        IconButton(
                          tooltip: 'Larger',
                          icon: const Icon(Icons.add, size: 22),
                          constraints:
                              const BoxConstraints(minWidth: 44, minHeight: 44),
                          onPressed: () => onNudgeSize(dw: 8, dh: 8),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    height: 40,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        if (!n.isCamera)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: PopupMenuButton<SceneGameplayRole>(
                              tooltip: 'Gameplay role',
                              onSelected: (role) => onUpdate(
                                (node) => node.copyWith(gameplayRole: role),
                              ),
                              itemBuilder: (_) => [
                                for (final role in SceneGameplayRole.values)
                                  PopupMenuItem<SceneGameplayRole>(
                                    value: role,
                                    child: Text(role.label),
                                  ),
                              ],
                              child: Chip(
                                avatar: const Icon(
                                  Icons.gamepad_outlined,
                                  size: 16,
                                ),
                                label: Text(
                                  n.gameplayRoleDisplayLabel,
                                  style: const TextStyle(fontSize: 11),
                                ),
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 4),
                              ),
                            ),
                          ),
                        // Mesh chips (sprites only) — built-ins + assets/meshes/*.json.
                        if (n.type != SceneNodeTypes.camera) ...[
                          for (final id in SceneMeshes.all)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: FilterChip(
                                label: Text(
                                  SceneMeshes.label(id),
                                  style: const TextStyle(fontSize: 11),
                                ),
                                selected: SceneMeshes.normalize(n.mesh) == id,
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                onSelected: (_) => onSetMesh(id),
                              ),
                            ),
                          for (final id in customMeshIds)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: FilterChip(
                                label: Text(
                                  id,
                                  style: const TextStyle(fontSize: 11),
                                ),
                                selected: SceneMeshes.normalize(n.mesh) == id,
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                onSelected: (_) {
                                  onSetMesh(id);
                                },
                              ),
                            ),
                          const SizedBox(width: 8),
                        ],
                        // 3D foundation strip (matches desktop Z / zDepth / FOV).
                        SceneRotAxisStep(
                          scheme: scheme,
                          label: 'Z',
                          degrees: n.z,
                          onDelta: (d) => onUpdate(
                            (node) => node.copyWith(z: node.z + d),
                          ),
                        ),
                        if (!n.isCamera)
                          SceneRotAxisStep(
                            scheme: scheme,
                            label: 'ZD',
                            degrees: n.zDepth,
                            onDelta: (d) => onUpdate(
                              (node) => node.copyWith(
                                zDepth: (node.zDepth + d).clamp(0.0, 1e6),
                              ),
                            ),
                          ),
                        if (n.isCamera) ...[
                          SceneRotAxisStep(
                            scheme: scheme,
                            label: 'FOV',
                            degrees: n.fov,
                            onDelta: (d) => onUpdate(
                              (node) => node.copyWith(
                                fov: (node.fov + d).clamp(1.0, 179.0),
                              ),
                            ),
                          ),
                          // Near: fine 0.1 steps below 1, else 1 (desktop parity).
                          SceneRotAxisStep(
                            scheme: scheme,
                            label: 'N',
                            degrees: n.near < 1 ? n.near * 10 : n.near,
                            onDelta: (d) {
                              final sign = d >= 0 ? 1.0 : -1.0;
                              onUpdate((node) {
                                final step =
                                    node.near < 1 ? 0.1 * sign : 1.0 * sign;
                                final v = (node.near + step)
                                    .clamp(0.01, node.far - 0.01);
                                return node.copyWith(near: v);
                              });
                            },
                          ),
                          // Far: ±10 per tap (desktop parity).
                          SceneRotAxisStep(
                            scheme: scheme,
                            label: 'F',
                            degrees: n.far,
                            onDelta: (d) {
                              final sign = d >= 0 ? 1.0 : -1.0;
                              onUpdate((node) {
                                final v = (node.far + 10.0 * sign)
                                    .clamp(node.near + 0.01, 100000.0);
                                return node.copyWith(far: v);
                              });
                            },
                          ),
                        ],
                        SceneRotAxisStep(
                          scheme: scheme,
                          label: 'RX',
                          degrees: n.rx,
                          onDelta: (d) => onRotateDelta('rx', d),
                        ),
                        SceneRotAxisStep(
                          scheme: scheme,
                          label: 'RY',
                          degrees: n.ry,
                          onDelta: (d) => onRotateDelta('ry', d),
                        ),
                        SceneRotAxisStep(
                          scheme: scheme,
                          label: 'RZ',
                          degrees: n.rz,
                          onDelta: (d) => onRotateDelta('rz', d),
                        ),
                      ],
                    ),
                  ),
                  // Lighting (scene-level key light + ambient).
                  SizedBox(
                    height: 40,
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        const Text('Light', style: TextStyle(fontSize: 12)),
                        IconButton(
                          icon: const Icon(Icons.remove, size: 18),
                          constraints:
                              const BoxConstraints(minWidth: 32, minHeight: 32),
                          padding: EdgeInsets.zero,
                          onPressed: () => onSetLighting(doc.lightX - 0.05,
                              doc.lightY, doc.lightZ, doc.ambient),
                        ),
                        IconButton(
                          icon: const Icon(Icons.add, size: 18),
                          constraints:
                              const BoxConstraints(minWidth: 32, minHeight: 32),
                          padding: EdgeInsets.zero,
                          onPressed: () => onSetLighting(doc.lightX + 0.05,
                              doc.lightY, doc.lightZ, doc.ambient),
                        ),
                        const Text('Amb', style: TextStyle(fontSize: 12)),
                        Text('${(doc.ambient * 100).round()}%',
                            style: const TextStyle(fontSize: 12)),
                        IconButton(
                          icon: const Icon(Icons.remove, size: 18),
                          constraints:
                              const BoxConstraints(minWidth: 32, minHeight: 32),
                          padding: EdgeInsets.zero,
                          onPressed: () => onSetLighting(doc.lightX, doc.lightY,
                              doc.lightZ, (doc.ambient - 0.05).clamp(0.0, 1.0)),
                        ),
                        IconButton(
                          icon: const Icon(Icons.add, size: 18),
                          constraints:
                              const BoxConstraints(minWidth: 32, minHeight: 32),
                          padding: EdgeInsets.zero,
                          onPressed: () => onSetLighting(doc.lightX, doc.lightY,
                              doc.lightZ, (doc.ambient + 0.05).clamp(0.0, 1.0)),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
