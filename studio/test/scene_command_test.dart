import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_command.dart';
import 'package:nexus_studio/features/workspace/scene/scene_edit_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';

SceneDoc sample() => const SceneDoc(
      name: 'commands',
      lightX: -0.3,
      lightY: 0.9,
      lightZ: 0.2,
      ambient: 0.7,
      nodes: [
        SceneNode(id: 'parent', type: 'sprite', name: 'Parent', x: 10, y: 20),
        SceneNode(
          id: 'child',
          type: 'sprite',
          name: 'Child',
          x: 30,
          y: 40,
          parentId: 'parent',
          gameplayRole: SceneGameplayRole.solid,
        ),
      ],
    );

void main() {
  final all = <SceneCommand>[
    AddNode(
        const SceneNode(id: 'new', type: 'sprite', name: 'New', x: 1, y: 2), 2),
    const RemoveNode('child'),
    const MoveNode('child', 70, 80),
    const ResizeNode('child', 1, 2, 90, 100),
    const RotateNode('child', 10, 20, 30),
    const SetNodeRole('child', SceneGameplayRole.player),
    const SetParent('child', ''),
    const SetNodeProperty('child', 'name', 'Renamed'),
    const SetSceneLighting(0.2, 0.5, -0.1, 0.6),
  ];

  test('every command has a strict JSON round-trip', () {
    for (final command in all) {
      expect(
          SceneCommand.fromJson(command.toJson()).toJson(), command.toJson());
    }
  });

  test(
      'strict decoder rejects unknown type, missing, extra, and non-finite data',
      () {
    expect(
        () => SceneCommand.fromJson({'type': 'nope'}), throwsFormatException);
    expect(() => SceneCommand.fromJson({'type': 'moveNode', 'id': 'x', 'x': 1}),
        throwsFormatException);
    expect(
        () => SceneCommand.fromJson(
            {'type': 'moveNode', 'id': 'x', 'x': double.nan, 'y': 1}),
        throwsFormatException);
    expect(
        () => SceneCommand.fromJson({
              'type': 'rotateNode',
              'id': 'x',
              'rx': double.infinity,
              'ry': 0,
              'rz': 0
            }),
        throwsFormatException);
    expect(
        () => SceneCommand.fromJson(
            {'type': 'moveNode', 'id': 'x', 'x': 1, 'y': 2, 'oops': true}),
        throwsFormatException);
    expect(
        () => SceneCommand.fromJson(
            {'type': 'setParent', 'id': 'x', 'parentId': 'x'}),
        throwsFormatException);
  });

  test('add/remove inverses preserve exact order and node data', () {
    final original = sample();
    const added = SceneNode(id: 'new', type: 'sprite', name: 'New', x: 2, y: 3);
    final add = SceneCommandExecutor.apply(original, const AddNode(added, 1));
    expect(add.succeeded, isTrue);
    final undoAdd = SceneCommandExecutor.apply(add.doc!, add.inverse!);
    expect(undoAdd.doc!.toJson(), original.toJson());
    final remove =
        SceneCommandExecutor.apply(original, const RemoveNode('child'));
    expect(remove.succeeded, isTrue);
    final undoRemove = SceneCommandExecutor.apply(remove.doc!, remove.inverse!);
    expect(undoRemove.doc!.toJson(), original.toJson());
  });

  test('apply and inverse restore parented nodes and gameplay roles exactly',
      () {
    final original = sample();
    final first = SceneCommandExecutor.execute(
      original,
      const MoveNode('child', 50, 60),
    );
    expect(first.succeeded, isTrue);
    final role = SceneCommandExecutor.execute(
      first.doc!,
      const SetNodeRole('child', SceneGameplayRole.player),
    );
    expect(role.succeeded, isTrue);
    final undoRole = SceneCommandExecutor.execute(role.doc!, role.inverse!);
    final undoMove =
        SceneCommandExecutor.execute(undoRole.doc!, first.inverse!);
    expect(undoMove.doc!.toJson(), original.toJson());
    final redoMove = SceneCommandExecutor.execute(
      undoMove.doc!,
      const MoveNode('child', 50, 60),
    );
    final redoRole = SceneCommandExecutor.execute(
      redoMove.doc!,
      const SetNodeRole('child', SceneGameplayRole.player),
    );
    expect(redoRole.doc!.nodes.last.x, 50);
    expect(redoRole.doc!.nodes.last.gameplayRole, SceneGameplayRole.player);
  });

  test('every valid command returns an exact inverse', () {
    for (final command in all) {
      final original = sample();
      final applied = SceneCommandExecutor.apply(original, command);
      expect(applied.succeeded, isTrue, reason: '${command.toJson()}');
      final restored =
          SceneCommandExecutor.apply(applied.doc!, applied.inverse!);
      expect(restored.succeeded, isTrue, reason: '${command.toJson()} inverse');
      expect(restored.doc!.toJson(), original.toJson(),
          reason: '${command.toJson()}');
    }
  });

  test('SetParent rejects cycles and missing parents atomically', () {
    final original = sample();
    final cycle = SceneCommandExecutor.execute(
        original, const SetParent('parent', 'child'));
    expect(cycle.succeeded, isFalse);
    expect(cycle.error!.code, 'parent_cycle');
    expect(original.toJson(), sample().toJson());
    final dangling = SceneCommandExecutor.execute(
        original, const SetParent('child', 'missing'));
    expect(dangling.succeeded, isFalse);
    expect(dangling.error!.code, 'missing_parent');
  });

  test('controller bounds history and invalid commands are no-ops', () {
    final edit = SceneEditController()..bindDoc(sample());
    addTearDown(edit.dispose);
    final before = edit.doc!.toJson();
    expect(edit.executeCommand(const MoveNode('absent', 1, 2)), isFalse);
    expect(edit.doc!.toJson(), before);
    expect(edit.undoCount, 0);
    expect(edit.canUndo, isFalse);
    expect(edit.canRedo, isFalse);
    for (var i = 0; i < SceneEditController.historyLimit + 5; i++) {
      edit.moveNode('parent', i.toDouble(), 20);
    }
    expect(edit.undoCount, SceneEditController.historyLimit);
    expect(edit.canUndo, isTrue);
    expect(edit.undo(), isTrue);
    expect(edit.canRedo, isTrue);
    expect(edit.redo(), isTrue);
    expect(edit.canRedo, isFalse);
  });
}
