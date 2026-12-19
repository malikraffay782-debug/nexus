import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/data/bundle_service.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.nexus/export');

  MethodCall? lastCall;
  Object? responseForExport;
  Object? responseForImport;

  setUp(() {
    lastCall = null;
    responseForExport = null;
    responseForImport = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      lastCall = call;
      if (call.method == 'exportBundle') return responseForExport;
      if (call.method == 'importBundle') return responseForImport;
      throw MissingPluginException(call.method);
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  const exportRequest = ExportBundleRequest(
    projectPath: '/p',
    outputPath: '/o.zip',
    projectId: 'proj1',
    entryPoint: 'src/main.py',
    language: 'python',
  );
  final exportRequestWithPackages = ExportBundleRequest(
    projectPath: '/p',
    outputPath: '/o.zip',
    projectId: 'proj1',
    entryPoint: 'src/main.py',
    language: 'python',
    packages: const ['requests', 'numpy'],
  );
  const importRequest = ImportBundleRequest(
    zipPath: '/b.zip',
    projectsRoot: '/root',
  );

  group('exportBundle', () {
    test('success with empty issues parses as ok', () async {
      responseForExport = <String, Object?>{'ok': true, 'issues': []};
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);

      expect(result.ok, isTrue);
      expect(result.issues, isEmpty);
      expect(lastCall?.method, 'exportBundle');
      final args = lastCall!.arguments as Map<Object?, Object?>;
      expect(args['projectPath'], '/p');
      expect(args['outputPath'], '/o.zip');
      expect(args['projectId'], 'proj1');
      expect(args['entryPoint'], 'src/main.py');
      expect(args['language'], 'python');
      expect(args.containsKey('packages'), isFalse);
    });

    test('includes packages argument only when provided', () async {
      responseForExport = <String, Object?>{'ok': true, 'issues': []};
      await const MethodChannelBundleService()
          .exportBundle(exportRequestWithPackages);
      final args = lastCall!.arguments as Map<Object?, Object?>;
      expect(args['packages'], const ['requests', 'numpy']);
    });

    test('parses and sorts structured issues by code name', () async {
      responseForExport = <String, Object?>{
        'ok': false,
        'issues': [
          {
            'code': 'sizeMismatch',
            'path': 'a.py',
            'message': 'wrong size',
          },
          {
            'code': 'ioError',
            'path': '',
            'message': 'boom',
          },
          {
            'code': 'manifestMissing',
            'path': 'bundle.manifest.json',
            'message': 'no manifest',
          },
        ],
      };
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);

      expect(result.ok, isFalse);
      expect(result.issues.map((i) => i.code.name).toList(),
          ['ioError', 'manifestMissing', 'sizeMismatch']);
      expect(result.issues.first.message, 'boom');
    });

    test('unknown code becomes ioError', () async {
      responseForExport = <String, Object?>{
        'ok': false,
        'issues': [
          {'code': 'NOT_A_REAL_CODE', 'path': 'x', 'message': 'y'},
        ],
      };
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.ok, isFalse);
      expect(result.issues.single.code, BundleImportIssueCode.ioError);
    });

    test('parses outputPath and skippedSymlinks count', () async {
      responseForExport = <String, Object?>{
        'ok': true,
        'issues': [],
        'outputPath': '/out.zip',
        'skippedSymlinks': ['s1', 's2'],
      };
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.outputPath, '/out.zip');
      expect(result.skippedSymlinks, 2);
    });
  });

  group('importBundle', () {
    test('success asserts method and argument keys', () async {
      responseForImport = <String, Object?>{'ok': true, 'issues': []};
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);

      expect(result.ok, isTrue);
      expect(result.issues, isEmpty);
      expect(lastCall?.method, 'importBundle');
      final args = lastCall!.arguments as Map<Object?, Object?>;
      expect(args['zipPath'], '/b.zip');
      expect(args['projectsRoot'], '/root');
    });
  });

  group('malformed payloads', () {
    test('null response becomes ioError', () async {
      responseForExport = null;
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.ok, isFalse);
      expect(result.issues.single.code, BundleImportIssueCode.ioError);
    });

    test('non-map response becomes ioError', () async {
      responseForExport = 'not a map';
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.ok, isFalse);
      expect(result.issues.single.code, BundleImportIssueCode.ioError);
    });

    test('ok of wrong type becomes ioError', () async {
      responseForExport = <String, Object?>{'ok': 1, 'issues': []};
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.ok, isFalse);
      expect(result.issues.single.code, BundleImportIssueCode.ioError);
    });

    test('empty map becomes ioError', () async {
      responseForExport = <String, Object?>{};
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.ok, isFalse);
      expect(result.issues.single.code, BundleImportIssueCode.ioError);
    });

    test('non-list issues becomes ioError', () async {
      responseForExport = <String, Object?>{'ok': false, 'issues': 'oops'};
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.issues.single.code, BundleImportIssueCode.ioError);
    });

    test('oversized issue list becomes ioError', () async {
      final issues = <Map<String, Object?>>[];
      for (var i = 0; i < 500; i++) {
        issues.add({'code': 'ioError', 'path': 'p$i', 'message': 'm'});
      }
      responseForExport = <String, Object?>{'ok': false, 'issues': issues};
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.issues.single.code, BundleImportIssueCode.ioError);
    });

    test('ok true with issues is treated as failure', () async {
      responseForExport = <String, Object?>{
        'ok': true,
        'issues': [
          {'code': 'ioError', 'path': '', 'message': 'x'},
        ],
      };
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.ok, isFalse);
      expect(result.issues.length, greaterThanOrEqualTo(2));
    });

    test('ok false with empty issues is treated as failure', () async {
      responseForExport = <String, Object?>{'ok': false, 'issues': []};
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.ok, isFalse);
      expect(result.issues.single.code, BundleImportIssueCode.ioError);
    });
  });

  group('transport errors', () {
    test('MissingPluginException becomes ioError (not available)', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw MissingPluginException(call.method);
      });
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.ok, isFalse);
      expect(result.issues.single.code, BundleImportIssueCode.ioError);
      expect(result.issues.single.message,
          contains('not available'));
    });

    test('PlatformException becomes ioError', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'BAD_ARGS', message: 'missing');
      });
      final result =
          await const MethodChannelBundleService().exportBundle(exportRequest);
      expect(result.ok, isFalse);
      expect(result.issues.single.code, BundleImportIssueCode.ioError);
    });
  });
}
