import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_capture_actions.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.nexus/export');
  final calls = <MethodCall>[];
  const capturePath = '/data/user/0/app/cache/scene_captures/scene_1_1.png';

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'saveCaptureToGallery') {
        return 'content://media/external/images/media/42';
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('shareCapture sends the path over the export channel', () async {
    await SceneCaptureActions.shareCapture(capturePath);

    expect(calls, hasLength(1));
    expect(calls.single.method, 'shareCapture');
    expect(
      (calls.single.arguments as Map<Object?, Object?>)['path'],
      capturePath,
    );
  });

  test('saveCaptureToGallery resolves with the gallery content uri', () async {
    final uri = await SceneCaptureActions.saveCaptureToGallery(capturePath);

    expect(uri, 'content://media/external/images/media/42');
    expect(calls.single.method, 'saveCaptureToGallery');
    expect(
      (calls.single.arguments as Map<Object?, Object?>)['path'],
      capturePath,
    );
  });

  test('native errors propagate so the UI can describe them', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(
        code: 'UNSUPPORTED',
        message: 'Saving to the gallery needs Android 10 or newer',
      );
    });

    await expectLater(
      SceneCaptureActions.saveCaptureToGallery(capturePath),
      throwsA(
        isA<PlatformException>()
            .having((e) => e.code, 'code', 'UNSUPPORTED')
            .having((e) => e.message, 'message', contains('Android 10')),
      ),
    );
    // The tab surfaces this exact string through the shared helper.
    expect(
      SceneGlController.describeError(
        PlatformException(code: 'UNSUPPORTED', message: 'Saving failed'),
      ),
      'Saving failed',
    );
  });
}
