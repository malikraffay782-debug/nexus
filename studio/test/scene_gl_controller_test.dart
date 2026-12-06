import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.nexus/gl_scene');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'create' ? 7 : null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  /// Runs one sync through the mocked channel and returns its arguments.
  Future<Map<Object?, Object?>> sync(List<SceneNode> nodes) async {
    final doc = SceneDoc(name: 't', nodes: nodes);
    final controller = SceneGlController();
    await controller.initialize();
    await controller.syncScene(doc, ScenePlayState.fromDoc(doc));
    final call = calls.lastWhere((c) => c.method == 'syncScene');
    controller.dispose();
    return call.arguments as Map<Object?, Object?>;
  }

  List<Map<Object?, Object?>> nodesOf(Map<Object?, Object?> args) =>
      (args['nodes']! as List<Object?>).cast<Map<Object?, Object?>>();

  test('initialize stores the texture id from the platform', () async {
    final controller = SceneGlController();
    await controller.initialize();
    expect(controller.textureId, 7);
    controller.dispose();
  });

  test('stage px become world units (/64) with Y flipped', () async {
    final args = await sync(const [
      SceneNode(
        id: 'a',
        type: SceneNodeTypes.sprite,
        name: 'A',
        x: 64,
        y: 128,
        z: 64,
        w: 128,
        h: 64,
        mesh: 'chest',
      ),
    ]);
    final n = nodesOf(args).single;
    expect(n['meshId'], 'chest');
    expect(n['x'], 1.0);
    expect(n['y'], -2.0);
    expect(n['z'], 1.0);
    expect(n['sx'], 2.0);
    expect(n['sy'], 1.0);
  });

  test('empty mesh falls back to crate', () async {
    final args = await sync(const [
      SceneNode(id: 'a', type: SceneNodeTypes.sprite, name: 'A', x: 0, y: 0),
    ]);
    expect(nodesOf(args).single['meshId'], 'crate');
  });

  test('rz is negated so GL roll matches the editor (clockwise)', () async {
    final args = await sync(const [
      SceneNode(
        id: 'a',
        type: SceneNodeTypes.sprite,
        name: 'A',
        x: 0,
        y: 0,
        rz: 30,
      ),
    ]);
    expect(nodesOf(args).single['rz'], -30.0);
  });

  test('node list is capped at maxNodesPerFrame', () async {
    final nodes = <SceneNode>[
      for (var i = 0; i < 200; i++)
        SceneNode(
          id: 'n$i',
          type: SceneNodeTypes.sprite,
          name: 'N$i',
          x: i.toDouble(),
          y: 0,
        ),
    ];
    final args = await sync(nodes);
    expect(nodesOf(args).length, SceneGlController.maxNodesPerFrame);
  });

  test('camera node drives the camera and is not drawn as a node', () async {
    final args = await sync(const [
      SceneNode(
        id: 'c',
        type: SceneNodeTypes.camera,
        name: 'Cam',
        x: 64,
        y: 64,
        z: -384,
        fov: 70,
        near: 0.5,
        far: 200,
      ),
      SceneNode(id: 'a', type: SceneNodeTypes.sprite, name: 'A', x: 0, y: 0),
    ]);
    final cam = args['camera']! as Map<Object?, Object?>;
    expect(cam['x'], 1.0);
    expect(cam['y'], -1.0);
    expect(cam['z'], -6.0);
    expect(cam['fov'], 70.0);
    expect(cam['near'], 0.5);
    expect(cam['far'], 200.0);
    expect(nodesOf(args).length, 1);
  });

  test('without a camera node the default camera is used', () async {
    final args = await sync(const [
      SceneNode(id: 'a', type: SceneNodeTypes.sprite, name: 'A', x: 0, y: 0),
    ]);
    final cam = args['camera']! as Map<Object?, Object?>;
    expect(cam['z'], -6.0);
    expect(cam['fov'], 55.0);
  });
}
