import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_stats.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_project.dart';
import 'package:nexus_studio/features/workspace/widgets/scene_stage_toolbar.dart';

/// Pure-Dart coverage for the additive `SceneGlPlugin.status` draw stats:
/// parsing (full / missing / partial / wrong-typed maps), the compact
/// summary format, the controller's never-throw channel read, and the
/// read-only tooltip surfacing on the stage toolbar.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<Object?, Object?> fullStatusMap() => <Object?, Object?>{
        'ready': true,
        'error': null,
        'drawnOpaque': 9,
        'drawnTransparent': 3,
        'culled': 7,
        'drawVertices': 8192,
        'drawIndices': 12288,
        'frameNodes': 12,
        'meshCache': 6,
        'textureCache': 2,
      };

  group('GlDrawStats.tryParse', () {
    test('reads every key from a full status map', () {
      final stats = GlDrawStats.tryParse(fullStatusMap());
      expect(stats, isNotNull);
      expect(stats!.drawnOpaque, 9);
      expect(stats.drawnTransparent, 3);
      expect(stats.culled, 7);
      expect(stats.drawVertices, 8192);
      expect(stats.drawIndices, 12288);
      expect(stats.frameNodes, 12);
      expect(stats.meshCache, 6);
      expect(stats.textureCache, 2);
    });

    test('null, empty, and pre-stats native maps parse to null', () {
      expect(GlDrawStats.tryParse(null), isNull);
      expect(GlDrawStats.tryParse(<String, Object?>{}), isNull);
      // A native build from before the additive keys only answers ready/error.
      expect(
        GlDrawStats.tryParse(<String, Object?>{'ready': true, 'error': null}),
        isNull,
      );
    });

    test('partial maps keep known values and default the rest to zero', () {
      final stats = GlDrawStats.tryParse(<String, Object?>{
        'ready': true,
        'culled': 4,
        'drawnOpaque': 2,
      });
      expect(stats, isNotNull);
      expect(stats!.culled, 4);
      expect(stats.drawnOpaque, 2);
      expect(stats.drawnTransparent, 0);
      expect(stats.drawVertices, 0);
      expect(stats.drawIndices, 0);
      expect(stats.frameNodes, 0);
      expect(stats.meshCache, 0);
      expect(stats.textureCache, 0);
    });

    test('wrong-typed values degrade to defaults, not throws', () {
      // Every stats key wrong-typed → treated as absent → null overall.
      expect(
        GlDrawStats.tryParse(<String, Object?>{
          'drawnOpaque': 'nine',
          'drawnTransparent': 3.5,
          'culled': null,
          'drawVertices': <int>[8192],
          'drawIndices': true,
          'frameNodes': Object(),
          'meshCache': 6.0,
          'textureCache': '2',
        }),
        isNull,
      );

      // Mixed: valid keys survive, wrong-typed ones become 0.
      final stats = GlDrawStats.tryParse(<String, Object?>{
        'drawnOpaque': 5,
        'culled': 'oops',
        'meshCache': 11,
      });
      expect(stats, isNotNull);
      expect(stats!.drawnOpaque, 5);
      expect(stats.culled, 0);
      expect(stats.meshCache, 11);
    });

    test('negative counts clamp to zero', () {
      final stats = GlDrawStats.tryParse(<String, Object?>{'culled': -3});
      expect(stats, isNotNull);
      expect(stats!.culled, 0);
      expect(stats.drawnOpaque, 0);
    });

    test('value equality covers all eight fields', () {
      final a = GlDrawStats.tryParse(fullStatusMap());
      final b =
          GlDrawStats.tryParse(Map<Object?, Object?>.from(fullStatusMap()));
      expect(a, equals(b));
      expect(a.hashCode, b.hashCode);
      expect(
        a,
        isNot(equals(const GlDrawStats(drawnOpaque: 1))),
      );
    });
  });

  group('GlDrawStats.summary', () {
    test('formats a compact single line', () {
      final stats = GlDrawStats.tryParse(fullStatusMap());
      expect(
        stats!.summary(),
        'nodes 12 · drawn 9+3 · culled 7 · 8192v 12288i · mesh 6 · tex 2',
      );
      expect(stats.toString(), 'GlDrawStats(${stats.summary()})');
    });

    test('all-zero stats still format cleanly', () {
      expect(
        const GlDrawStats().summary(),
        'nodes 0 · drawn 0+0 · culled 0 · 0v 0i · mesh 0 · tex 0',
      );
    });
  });

  group('SceneGlController.drawStats', () {
    const channel = MethodChannel('com.nexus/gl_scene');
    final calls = <MethodCall>[];
    Object? statusReply;

    setUp(() {
      calls.clear();
      statusReply = fullStatusMap();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'create') return 7;
        if (call.method == 'status') return statusReply;
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('parses the status map after initialize', () async {
      final controller = SceneGlController();
      await controller.initialize(width: 8, height: 8);
      final stats = await controller.drawStats();
      expect(stats, isNotNull);
      expect(stats!.drawnOpaque, 9);
      expect(stats.culled, 7);
      expect(stats.textureCache, 2);
      expect(
        calls.where((c) => c.method == 'status'),
        hasLength(1),
      );
      controller.dispose();
    });

    test('returns null before initialize (no texture yet)', () async {
      final controller = SceneGlController();
      expect(await controller.drawStats(), isNull);
      controller.dispose();
    });

    test('returns null for an old-build status map', () async {
      statusReply = <String, Object?>{'ready': true, 'error': null};
      final controller = SceneGlController();
      await controller.initialize(width: 8, height: 8);
      expect(await controller.drawStats(), isNull);
      controller.dispose();
    });

    test('swallows channel errors instead of throwing', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'create') return 7;
        if (call.method == 'status') {
          throw PlatformException(code: 'NO_GL', message: 'gone');
        }
        return null;
      });
      final controller = SceneGlController();
      await controller.initialize(width: 8, height: 8);
      expect(await controller.drawStats(), isNull);
      controller.dispose();
    });
  });

  group('SceneStageToolbar stats tooltip', () {
    SceneDoc doc() => SceneDoc(
          name: 'main',
          width: 720,
          height: 1280,
          nodes: const [
            SceneNode(
              id: 'n1',
              type: SceneNodeTypes.sprite,
              name: 'Hero',
              x: 10,
              y: 10,
            ),
          ],
        );

    Widget host(GlDrawStats? stats) => MaterialApp(
          home: Scaffold(
            body: Center(
              child: SceneStageToolbar(
                doc: doc(),
                dirty: false,
                playing: false,
                projectMode: SceneProjectMode.soft,
                scheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
                onTogglePlay: () {},
                onSelectMode: (_) {},
                onToggleGrid: () {},
                gpuEnabled: true,
                gpuStats: stats,
              ),
            ),
          ),
        );

    Tooltip modeTooltip(WidgetTester tester) => tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .firstWhere((t) => (t.message ?? '').startsWith('Stage mode:'));

    testWidgets('without stats the tooltip stays exactly as before',
        (tester) async {
      await tester.pumpWidget(host(null));
      expect(modeTooltip(tester).message, 'Stage mode: GPU');
    });

    testWidgets('with stats the summary rides along in the same tooltip',
        (tester) async {
      await tester.pumpWidget(
        host(
          const GlDrawStats(
            drawnOpaque: 9,
            drawnTransparent: 3,
            culled: 7,
            frameNodes: 12,
          ),
        ),
      );
      final message = modeTooltip(tester).message;
      expect(message, startsWith('Stage mode: GPU\n'));
      expect(message, contains('nodes 12'));
      expect(message, contains('drawn 9+3'));
      expect(message, contains('culled 7'));
      // Read-only surfacing only: no extra widget, chip label unchanged.
      expect(find.text('GPU'), findsOneWidget);
      expect(find.text('Soft'), findsNothing);
    });
  });
}
