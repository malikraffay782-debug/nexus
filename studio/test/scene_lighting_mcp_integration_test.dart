import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_edit_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_controller.dart';
import 'package:nexus_studio/features/workspace/scene/scene_mcp_adapter.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.nexus/gl_scene');

  Map<String, Object?> lightingCall(Map<String, Object?> args) =>
      <String, Object?>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': <String, Object?>{
          'name': 'set_scene_lighting',
          'arguments': args,
        },
      };

  test(
      'bound MCP set_scene_lighting keeps gameplayRole and undo/redo restores '
      'state and GPU light', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        calls.add(call);
        if (call.method == 'create') return 7;
        return null;
      },
    );

    final edit = SceneEditController()
      ..bindDoc(const SceneDoc(
        name: 'mcp',
        nodes: [
          SceneNode(
            id: 'n1',
            type: SceneNodeTypes.sprite,
            name: 'Hero',
            x: 0,
            y: 0,
            color: 0xFF42A5F5,
            gameplayRole: SceneGameplayRole.player,
          ),
        ],
      ));
    final adapter = SceneMcpAdapter(
      documentProvider: () => edit.doc,
      executeTool: edit.executeTool,
    );

    const litArgs = <String, Object?>{
      'lightX': 0.9,
      'lightY': 0.1,
      'lightZ': 0.8,
      'ambient': 0.05,
    };
    const litLight = <String, Object?>{
      'lx': 0.9,
      'ly': 0.1,
      'lz': 0.8,
      'ambient': 0.05,
    };
    const defaultLight = <String, Object?>{
      'lx': SceneDoc.defaultLightX,
      'ly': SceneDoc.defaultLightY,
      'lz': SceneDoc.defaultLightZ,
      'ambient': SceneDoc.defaultAmbient,
    };

    List<Map<Object?, Object?>> lights() => calls
        .where((c) => c.method == 'setLight')
        .map((c) => c.arguments! as Map<Object?, Object?>)
        .toList();

    final gl = SceneGlController();
    await gl.initialize();
    Future<void> sync() =>
        gl.syncScene(edit.doc!, ScenePlayState.fromDoc(edit.doc!));

    await sync();
    expect(lights().last, defaultLight);
    await sync();
    expect(lights().length, 1);

    final response = adapter.handle(lightingCall(litArgs))!;
    expect((response['result'] as Map)['isError'], false);
    expect(edit.doc!.lightX, 0.9);
    expect(edit.doc!.lightY, 0.1);
    expect(edit.doc!.lightZ, 0.8);
    expect(edit.doc!.ambient, 0.05);
    expect(edit.doc!.nodes.single.gameplayRole, SceneGameplayRole.player);
    expect(edit.dirty, isTrue);
    expect(edit.undoCount, 1);
    expect(edit.redoCount, 0);
    final litJson = edit.doc!.toJson();

    await sync();
    expect(lights().last, litLight);

    final rejected =
        adapter.handle(lightingCall(<String, Object?>{
          'lightX': 0.9,
          'lightY': 0.1,
          'lightZ': 0.8,
          'ambient': 1.5,
        }))!;
    final rejectedError = rejected['error']! as Map;
    expect((rejectedError['data'] as Map)['code'], 'invalid_arguments');
    expect(edit.doc!.ambient, 0.05);
    expect(edit.doc!.lightX, 0.9);
    expect(edit.dirty, isTrue);
    expect(edit.undoCount, 1);
    expect(edit.redoCount, 0);

    expect(edit.undo(), isTrue);
    expect(edit.doc!.lightX, SceneDoc.defaultLightX);
    expect(edit.doc!.lightY, SceneDoc.defaultLightY);
    expect(edit.doc!.lightZ, SceneDoc.defaultLightZ);
    expect(edit.doc!.ambient, SceneDoc.defaultAmbient);
    expect(edit.doc!.nodes.single.gameplayRole, SceneGameplayRole.player);
    expect(edit.dirty, isTrue);
    expect(edit.undoCount, 0);
    expect(edit.redoCount, 1);

    await sync();
    expect(lights().last, defaultLight);

    expect(edit.redo(), isTrue);
    expect(edit.doc!.toJson(), litJson);
    expect(edit.doc!.nodes.single.gameplayRole, SceneGameplayRole.player);
    expect(edit.dirty, isTrue);
    expect(edit.undoCount, 1);
    expect(edit.redoCount, 0);

    await sync();
    expect(lights().last, litLight);
    expect(lights().length, 4);

    gl.dispose();
    edit.dispose();
    TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    );
  });
}
