import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_edit_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';

void main() {
  group('addStarterStage', () {
    test('fills a saved empty scene with visible geometry and the grid', () {
      // This is the "jl" case: a scene written before the starter existed has
      // zero nodes and showGrid:false, so every mode rendered a dark void.
      final edit = SceneEditController();
      edit.bindDoc(SceneDoc(name: 'jl', showGrid: false));
      var notified = 0;
      edit.addListener(() => notified++);

      edit.addStarterStage();

      expect(edit.doc!.nodes.length, 5);
      expect(edit.doc!.nodes.where((n) => n.isCamera).length, 1);
      expect(edit.doc!.showGrid, isTrue);
      expect(edit.dirty, isTrue, reason: 'user must still save it');
      expect(notified, 1);
      edit.dispose();
    });

    test('is idempotent — a second tap adds nothing and does not notify', () {
      final edit = SceneEditController();
      edit.bindDoc(SceneDoc.starter('jl'));
      var notified = 0;
      edit.addListener(() => notified++);

      edit.addStarterStage();

      expect(edit.doc!.nodes.length, 5);
      expect(notified, 0);
      edit.dispose();
    });

    test('keeps existing nodes and only tops up the missing ones', () {
      const keep = SceneNode(
        id: 'n_crate_a',
        type: SceneNodeTypes.sprite,
        name: 'My crate',
        x: 40,
        y: 380,
        w: 80,
        h: 80,
      );
      final edit = SceneEditController();
      edit.bindDoc(SceneDoc(name: 'jl', nodes: const [keep]));

      edit.addStarterStage();

      expect(edit.doc!.nodes.length, 5);
      // The authored node is untouched (same id, same position).
      final same = edit.doc!.nodes.firstWhere((n) => n.id == 'n_crate_a');
      expect(same.name, 'My crate');
      expect(same.x, 40);
      expect(same.y, 380);
      edit.dispose();
    });
  });
}
