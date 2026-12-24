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
      if (call.method == 'inspectBundle') return responseForImport;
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
      expect(result.issues.single.message, contains('not available'));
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

  group('importBundle conflict policy and manifest', () {
    test('onConflict defaults to fail and is always sent', () async {
      responseForImport = <String, Object?>{'ok': true, 'issues': []};
      await const MethodChannelBundleService().importBundle(importRequest);
      final args = lastCall!.arguments as Map<Object?, Object?>;
      expect(args['onConflict'], 'fail');
    });

    test('custom onConflict policy is sent by wire name', () async {
      responseForImport = <String, Object?>{'ok': true, 'issues': []};
      const request = ImportBundleRequest(
        zipPath: '/b.zip',
        projectsRoot: '/root',
        onConflict: BundleConflictPolicy.rename,
      );
      await const MethodChannelBundleService().importBundle(request);
      final args = lastCall!.arguments as Map<Object?, Object?>;
      expect(args['onConflict'], 'rename');
      expect(
          BundleConflictPolicy.tryParse('rename'), BundleConflictPolicy.rename);
      expect(BundleConflictPolicy.tryParse('weird'), isNull);
      expect(BundleConflictPolicy.tryParse(null), isNull);
    });

    test('parses conflict outcome and nested manifest summary', () async {
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'outputPath': '/root/demo_app-1',
        'conflict': 'rename',
        'manifest': <String, Object?>{
          'formatVersion': 1,
          'projectId': 'demo_app-1',
          'entryPoint': 'src/main.py',
          'language': 'python',
          'packages': <Object?>[],
          'fileCount': 7,
        },
        'skippedSymlinks': <Object?>[],
      };
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);

      expect(result.ok, isTrue);
      expect(result.conflict, BundleConflictPolicy.rename);
      expect(result.projectId, 'demo_app-1');
      expect(result.filesCount, 7);
      expect(result.outputPath, '/root/demo_app-1');
    });

    test('top-level packageNames round-trip into the result', () async {
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'outputPath': '/root/demo_app',
        'packageNames': <Object?>['requests', 'numpy'],
        'manifest': <String, Object?>{
          'projectId': 'demo_app',
          'language': 'python',
          'packages': <Object?>['requests', 'numpy'],
          'fileCount': 3,
        },
      };
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);

      expect(result.ok, isTrue);
      expect(result.packageNames, const ['requests', 'numpy']);
      expect(result.packageCount, 2);
    });

    test('older native without top-level key falls back to manifest.packages',
        () async {
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'manifest': <String, Object?>{
          'projectId': 'demo_app',
          'packages': <Object?>['requests'],
        },
      };
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);

      expect(result.packageNames, const ['requests']);
      expect(result.packageCount, 1);
    });

    test('invalid package-name entries are dropped, valid ones kept', () async {
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'packageNames': <Object?>[
          7,
          null,
          '  numpy  ',
          '',
          '   ',
          'x' * 200,
          'requests',
        ],
        'manifest': <String, Object?>{'projectId': 'demo_app'},
      };
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);

      // Non-strings, blanks and over-long names never reach the UI.
      expect(result.packageNames, const ['numpy', 'requests']);
      // Count comes from the manifest when present (empty here -> null),
      // then falls back to the filtered names.
      expect(result.packageCount, 2);
    });

    test('non-list packageNames falls back to the manifest list', () async {
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'packageNames': 'not-a-list',
        'manifest': <String, Object?>{
          'projectId': 'demo_app',
          'packages': <Object?>['requests'],
        },
      };
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);

      expect(result.packageNames, const ['requests']);
      expect(result.packageCount, 1);
    });

    test('no names anywhere -> empty list and null count', () async {
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'manifest': <String, Object?>{'projectId': 'demo_app'},
      };
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);

      expect(result.packageNames, isEmpty);
      expect(result.packageCount, isNull);
    });

    test('names without a manifest still yield a count', () async {
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'packageNames': <Object?>['requests', 'numpy'],
      };
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);

      expect(result.packageNames, const ['requests', 'numpy']);
      expect(result.packageCount, 2);
    });

    test('packageNames list is capped at kMaxPackageNames', () async {
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'packageNames': [for (var i = 0; i < 300; i++) 'pkg$i'],
      };
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);

      expect(result.packageNames, hasLength(kMaxPackageNames));
      expect(result.packageNames.first, 'pkg0');
      expect(result.packageNames.last, 'pkg${kMaxPackageNames - 1}');
    });

    test('skip outcome parses without an output path', () async {
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'outputPath': null,
        'conflict': 'skip',
        'manifest': <String, Object?>{'projectId': 'demo_app'},
      };
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);
      expect(result.ok, isTrue);
      expect(result.conflict, BundleConflictPolicy.skip);
      expect(result.outputPath, isNull);
      expect(result.projectId, 'demo_app');
    });

    test('unknown conflict string and wrong-typed manifest degrade safely',
        () async {
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'conflict': 'something-else',
        'manifest': 'not-a-map',
      };
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);
      expect(result.ok, isTrue);
      expect(result.conflict, isNull);
      expect(result.projectId, isNull);
      expect(result.filesCount, isNull);
    });

    test('old native replies without the new keys still parse', () async {
      // Pre-Phase-4 shape: only the four original keys.
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'outputPath': '/root/demo_app',
        'skippedSymlinks': <Object?>['a', 'b'],
      };
      final result =
          await const MethodChannelBundleService().importBundle(importRequest);
      expect(result.ok, isTrue);
      expect(result.conflict, isNull);
      expect(result.projectId, isNull);
      expect(result.filesCount, isNull);
      expect(result.skippedSymlinks, 2);
    });
  });

  group('inspectBundle', () {
    test('dry run sends only zipPath and projectsRoot', () async {
      responseForImport = <String, Object?>{'ok': true, 'issues': []};
      await const MethodChannelBundleService().inspectBundle(importRequest);

      expect(lastCall?.method, 'inspectBundle');
      final args = lastCall!.arguments as Map<Object?, Object?>;
      expect(args['zipPath'], '/b.zip');
      expect(args['projectsRoot'], '/root');
      // A dry run never acts on conflicts, so no policy is sent.
      expect(args.containsKey('onConflict'), isFalse);
    });

    test('parses the manifest summary for the preview', () async {
      responseForImport = <String, Object?>{
        'ok': true,
        'issues': <Object?>[],
        'outputPath': null,
        'conflict': null,
        'manifest': <String, Object?>{
          'formatVersion': 1,
          'projectId': 'demo_app',
          'entryPoint': 'src/main.py',
          'language': 'python',
          'packages': <Object?>['requests'],
          'fileCount': 7,
        },
      };
      final result =
          await const MethodChannelBundleService().inspectBundle(importRequest);

      expect(result.ok, isTrue);
      expect(result.projectId, 'demo_app');
      expect(result.entryPoint, 'src/main.py');
      expect(result.language, 'python');
      expect(result.packageCount, 1);
      expect(result.filesCount, 7);
      // Dry run publishes nothing.
      expect(result.outputPath, isNull);
      expect(result.conflict, isNull);
    });

    test('transport failure becomes a readable ioError, not a throw', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'INSPECT_FAILED', message: 'boom');
      });
      final result =
          await const MethodChannelBundleService().inspectBundle(importRequest);
      expect(result.ok, isFalse);
      expect(result.issues.single.code, BundleImportIssueCode.ioError);
    });
  });
}
