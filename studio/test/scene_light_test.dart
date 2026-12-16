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
      if (call.method == 'create') return 7;
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('SceneDoc light roundtrips and clamps ambient', () {
    final doc = SceneDoc.fromJson({
      'name': 'lit',
      'lightX': -1.0,
      'lightY': 2.0,
      'lightZ': 0.5,
      'ambient': 1.8,
    });
    expect(doc.lightX, -1.0);
    expect(doc.lightY, 2.0);
    expect(doc.lightZ, 0.5);
    expect(doc.ambient, 1.0);
    final back = SceneDoc.fromJson(doc.toJson());
    expect(back.lightX, -1.0);
    expect(back.ambient, 1.0);
  });

  test('SceneGlController sends setLight only when light changes', () async {
    final ctrl = SceneGlController();
    await ctrl.initialize();
    final doc = SceneDoc(name: 's', lightX: 1.0, ambient: 0.5);
    final play = ScenePlayState.fromDoc(doc);

    await ctrl.syncScene(doc, play);
    await ctrl.syncScene(doc, play);
    final lightCalls = calls.where((c) => c.method == 'setLight').toList();
    expect(lightCalls.length, 1);

    await ctrl.syncScene(doc.copyWith(ambient: 0.2), play);
    expect(calls.where((c) => c.method == 'setLight').length, 2);
    ctrl.dispose();
  });
}
