import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:nexus_studio/features/workspace/scene/scene_command.dart';
import 'package:nexus_studio/features/workspace/scene/scene_edit_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';
import 'package:nexus_studio/features/workspace/scene/scene_shade.dart';
import 'package:nexus_studio/features/workspace/widgets/scene_node_properties.dart';
import 'package:nexus_studio/features/workspace/widgets/scene_phone_inspector.dart';

/// Scene-level lighting (SetSceneLighting) + CPU/GPU parity + DOC-level controls.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const color = 0xFF3366FF;

  group('SceneShade (CPU painter lighting parity)', () {
    test('is deterministic for identical inputs', () {
      final a = SceneShade.shadeColor(color, 0.45, 0.75, 0.5, 0.32);
      final b = SceneShade.shadeColor(color, 0.45, 0.75, 0.5, 0.32);
      expect(a, b);
    });

    test('produces a visible, non-trivial change under lighting', () {
      final lit = SceneShade.shadeColor(color, 0.45, 0.75, 0.5, 0.9);
      final dark = SceneShade.shadeColor(color, 0.45, 0.75, -0.9, 0.1);
      expect(lit, isNot(dark));
      // Alpha is preserved.
      expect((lit >> 24) & 0xFF, 0xFF);
      expect((dark >> 24) & 0xFF, 0xFF);
    });

    test('ambient drives brightness and is never identity', () {
      final low = SceneShade.shadeColor(color, 0, 0, 1, 0.0);
      final high = SceneShade.shadeColor(color, 0, 0, 1, 1.0);
      expect(high, isNot(low));
    });

    test('never throws on non-finite or out-of-range input', () {
      expect(
        () => SceneShade.shadeColor(
          color,
          double.nan,
          double.infinity,
          double.negativeInfinity,
          double.nan,
        ),
        returnsNormally,
      );
      final safe = SceneShade.shadeColor(color, double.nan, 0.75, 0.5, 5.0);
      expect((safe >> 24) & 0xFF, 0xFF);
    });

    test('degenerate light direction falls back to the default direction', () {
      const amb = 0.32;
      final defaultDir = SceneShade.shadeColor(color, 0.45, 0.75, 0.5, amb);
      final zero = SceneShade.shadeColor(color, 0, 0, 0, amb);
      final tiny = SceneShade.shadeColor(color, 5e-7, 0, 0, amb);
      final nan = SceneShade.shadeColor(color, double.nan, 0.75, 0.5, amb);
      final aboveThreshold = SceneShade.shadeColor(color, 0.001, 0, 0, amb);
      expect(zero, defaultDir);
      expect(tiny, defaultDir);
      expect(nan, defaultDir);
      expect(aboveThreshold, isNot(defaultDir));
    });
  });

  group('SetSceneLighting command', () {
    final doc = const SceneDoc(
      name: 'lit',
      nodes: [SceneNode(id: 'a', type: 'sprite', name: 'A', x: 0, y: 0)],
    );

    test('strict JSON round-trip and exact inverse', () {
      const cmd = SetSceneLighting(0.1, -0.2, 0.3, 0.9);
      final round = SceneCommand.fromJson(cmd.toJson());
      expect(round.toJson(), cmd.toJson());

      final applied = SceneCommandExecutor.apply(doc, cmd);
      expect(applied.succeeded, isTrue);
      expect(applied.doc!.lightX, 0.1);
      expect(applied.doc!.lightY, -0.2);
      expect(applied.doc!.lightZ, 0.3);
      expect(applied.doc!.ambient, 0.9);

      final restored =
          SceneCommandExecutor.apply(applied.doc!, applied.inverse!);
      expect(restored.succeeded, isTrue);
      expect(restored.doc!.toJson(), doc.toJson());
    });

    test('decoder rejects missing/extra fields and out-of-range ambient', () {
      expect(
        () => SceneCommand.fromJson(const {
          'type': 'setSceneLighting',
          'lightX': 0.1,
          'lightY': 0.2,
          'lightZ': 0.3,
        }),
        throwsFormatException,
      );
      expect(
        () => SceneCommand.fromJson(const {
          'type': 'setSceneLighting',
          'lightX': 0.1,
          'lightY': 0.2,
          'lightZ': 0.3,
          'ambient': 0.6,
          'extra': true,
        }),
        throwsFormatException,
      );
      expect(
        () => SceneCommand.fromJson(const {
          'type': 'setSceneLighting',
          'lightX': 0.1,
          'lightY': 0.2,
          'lightZ': 0.3,
          'ambient': 1.4,
        }),
        throwsFormatException,
      );
      expect(
        () => SceneCommand.fromJson(const {
          'type': 'setSceneLighting',
          'lightX': 0.1,
          'lightY': 0.2,
          'lightZ': 0.3,
          'ambient': -0.2,
        }),
        throwsFormatException,
      );
    });
  });

  group('controller lighting + hex glue', () {
    SceneEditController ctrl() {
      final c = SceneEditController();
      c.bindDoc(const SceneDoc(
        name: 's',
        nodes: [
          SceneNode(
              id: 'a', type: 'sprite', name: 'A', x: 0, y: 0, color: color),
        ],
      ));
      return c;
    }

    test('setSceneLighting mutates doc and rejects invalid input', () {
      final c = ctrl();
      c.setSceneLighting(0.2, 0.4, 0.6, 0.8);
      expect(c.doc!.lightX, 0.2);
      expect(c.doc!.ambient, 0.8);
      final before = c.doc!.toJson();
      // Non-finite + out-of-range ambient must be a no-op.
      c.setSceneLighting(double.nan, 0.4, 0.6, 0.8);
      c.setSceneLighting(0.2, 0.4, 0.6, 1.5);
      c.setSceneLighting(0.2, 0.4, 0.6, -0.1);
      expect(c.doc!.toJson(), before);
    });

    test('setNodeColorHex accepts valid and ignores invalid', () {
      final c = ctrl();
      c.selectNode('a');
      c.setNodeColorHex('#00FF00');
      expect(c.doc!.nodes.first.color, 0xFF00FF00);
      c.setNodeColorHex('not-a-hex');
      expect(c.doc!.nodes.first.color, 0xFF00FF00);
      c.setNodeColorHex('#80FF0000');
      expect(c.doc!.nodes.first.color, 0x80FF0000);
    });
  });

  group('command -> GPU setLight integration', () {
    const channel = MethodChannel('com.nexus/gl_scene');
    final calls = <MethodCall>[];

    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'create') return 7;
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
        'applying SetSceneLighting then syncing fires setLight with new lighting',
        () async {
      final doc = const SceneDoc(name: 's');
      final lit = SceneCommandExecutor.apply(
        doc,
        const SetSceneLighting(0.1, 0.2, 0.3, 0.9),
      ).doc!;
      expect(lit.lightX, 0.1);

      final controller = SceneGlController();
      await controller.initialize();
      await controller.syncScene(lit, ScenePlayState.fromDoc(lit));

      final setLight = calls.where((c) => c.method == 'setLight').toList();
      expect(setLight.length, 1);
      expect(setLight.first.arguments, <String, Object?>{
        'lx': 0.1,
        'ly': 0.2,
        'lz': 0.3,
        'ambient': 0.9,
      });
      controller.dispose();
    });
  });

  group('DOC-level lighting + color controls (360px / textScale 2.0 safe)', () {
    SceneDoc doc() => const SceneDoc(
          name: 'main',
          width: 720,
          height: 1280,
          nodes: [
            SceneNode(
                id: 'n1',
                type: SceneNodeTypes.sprite,
                name: 'Hero',
                x: 0,
                y: 0,
                color: color),
          ],
        );

    SceneNode node() => const SceneNode(
          id: 'n1',
          type: SceneNodeTypes.sprite,
          name: 'Hero',
          x: 0,
          y: 0,
          color: color,
        );

    final scheme = ColorScheme.fromSeed(seedColor: Colors.indigo);

    Widget phoneHost() => MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                  textScaler: TextScaler.linear(2.0), size: Size(360, 800)),
              child: SizedBox(
                width: 360,
                child: ScenePhoneInspector(
                  scheme: scheme,
                  node: node(),
                  onBeginPointsEdit: () {},
                  onEnablePoints: () {},
                  onClearPoints: () {},
                  onDelete: () {},
                  onSetType: (_) {},
                  onSetColor: (_) {},
                  onSetMesh: (_) {},
                  onNudgeSize: ({required double dw, required double dh}) {},
                  onRotateDelta: (axis, delta) {},
                  onUpdate: (_) {},
                  doc: doc(),
                  onSetLighting: (a, b, c, d) {},
                ),
              ),
            ),
          ),
        );

    Widget sidebarHost() => MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                  textScaler: TextScaler.linear(2.0), size: Size(360, 800)),
              child: SizedBox(
                width: 360,
                child: SingleChildScrollView(
                  child: SceneNodeProperties(
                    scheme: scheme,
                    node: node(),
                    nameCtrl: TextEditingController(),
                    assetImages: const [],
                    onRename: (_) {},
                    onSetType: (_) {},
                    onSetColor: (_) {},
                    onDelete: () {},
                    onEnablePoints: () {},
                    onAddPoint: () {},
                    onRemovePoint: () {},
                    onClearPoints: () {},
                    onNudge: (
                        {double dx = 0,
                        double dy = 0,
                        double dw = 0,
                        double dh = 0}) {},
                    onNudgePoint: ({double dx = 0, double dy = 0}) {},
                    onUpdate: (_) {},
                    onPreferSprite: (_) {},
                    doc: doc(),
                    onSetLighting: (a, b, c, d) {},
                    onSetColorHex: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );

    testWidgets('phone inspector does not overflow at 360px / textScale 2.0',
        (tester) async {
      await tester.pumpWidget(phoneHost());
      expect(tester.takeException(), isNull);
      expect(find.text('Light'), findsWidgets);
      expect(find.text('Amb'), findsWidgets);
    });

    testWidgets('desktop sidebar does not overflow at 360px / textScale 2.0',
        (tester) async {
      await tester.pumpWidget(sidebarHost());
      expect(tester.takeException(), isNull);
      expect(find.text('Light'), findsWidgets);
      expect(find.text('Amb'), findsWidgets);
    });
  });
}
