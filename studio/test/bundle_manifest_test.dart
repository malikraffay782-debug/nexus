import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/domain/bundle_manifest.dart';

const _digest =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

BundleManifest _valid(
        {List<BundleFile>? files, String entryPoint = 'src/main.py'}) =>
    BundleManifest(
      formatVersion: 1,
      projectId: 'demo_project-1',
      entryPoint: entryPoint,
      runtimeRequirements: BundleRuntimeRequirements(
        language: 'python',
        packages: const ['requests'],
      ),
      files:
          files ?? [BundleFile(path: 'src/main.py', size: 5, sha256: _digest)],
    );

Map<String, Object?> _raw({
  Object? version = 1,
  Object? projectId = 'demo_project-1',
  Object? entryPoint = 'src/main.py',
  Object? files,
  Object? requirements,
}) =>
    {
      'formatVersion': version,
      'projectId': projectId,
      'entryPoint': entryPoint,
      'runtimeRequirements': requirements ??
          {
            'language': 'python',
            'packages': ['requests']
          },
      'files': files ??
          [
            {'path': 'src/main.py', 'size': 5, 'sha256': _digest},
          ],
    };

void _expectCode(BundleValidationResult result, BundleIssueCode code) {
  expect(result.issues.map((issue) => issue.code), contains(code));
}

void main() {
  group('BundleManifest', () {
    test('valid manifest round-trips with value equality', () {
      final manifest = _valid();
      final parsed = BundleManifest.tryFromJson(manifest.toJson());
      expect(parsed.ok, isTrue);
      expect(parsed.manifest, manifest);
    });

    test('toJson uses stable key order and sorts files by path', () {
      final json = _valid(files: const [
        BundleFile(path: 'src/z.py', size: 1, sha256: _digest),
        BundleFile(path: 'src/a.py', size: 2, sha256: _digest),
      ]).toJson();
      expect(json.keys.toList(), [
        'formatVersion',
        'projectId',
        'entryPoint',
        'runtimeRequirements',
        'files',
      ]);
      expect((json['files']! as List).map((e) => (e as Map)['path']).toList(),
          ['src/a.py', 'src/z.py']);
      expect((json['runtimeRequirements']! as Map).keys.toList(),
          ['language', 'packages']);
      expect(
          BundleManifest.tryFromJson(json).manifest,
          _valid(files: const [
            BundleFile(path: 'src/z.py', size: 1, sha256: _digest),
            BundleFile(path: 'src/a.py', size: 2, sha256: _digest),
          ]));
    });

    test('validator accepts a valid manifest', () {
      expect(BundleValidator.validate(_valid()).ok, isTrue);
    });

    test('unknown keys are rejected as malformed fields', () {
      final raw = _raw()..['surprise'] = true;
      _expectCode(
          BundleValidator.validateRaw(raw), BundleIssueCode.malformedField);
    });

    test('unsupported and missing format versions have structured errors', () {
      _expectCode(BundleValidator.validateRaw(_raw(version: 9)),
          BundleIssueCode.unsupportedVersion);
      final missing = _raw()..remove('formatVersion');
      _expectCode(
          BundleValidator.validateRaw(missing), BundleIssueCode.malformedField);
    });

    test('unsafe project ids are rejected', () {
      final invalid = BundleManifest(
        formatVersion: 1,
        projectId: 'UpperCase',
        entryPoint: 'src/main.py',
        runtimeRequirements: BundleRuntimeRequirements(language: 'python'),
        files: const [
          BundleFile(path: 'src/main.py', size: 0, sha256: _digest)
        ],
      );
      _expectCode(
          BundleValidator.validate(invalid), BundleIssueCode.invalidProjectId);
    });

    final invalidPaths = <String, BundleIssueCode>{
      'src/../main.py': BundleIssueCode.pathTraversal,
      '/src/main.py': BundleIssueCode.absolutePath,
      r'C:\src\main.py': BundleIssueCode.absolutePath,
      r'\\server\share\main.py': BundleIssueCode.absolutePath,
      r'src\main.py': BundleIssueCode.invalidPath,
      'src/./main.py': BundleIssueCode.invalidPath,
      'src//main.py': BundleIssueCode.invalidPath,
      'src/main.py/': BundleIssueCode.invalidPath,
      'src/a\u0000b.py': BundleIssueCode.invalidPath,
      'src/a\nb.py': BundleIssueCode.invalidPath,
      ' src/main.py': BundleIssueCode.invalidPath,
      'src/CON.txt': BundleIssueCode.invalidPath,
      'src/.hidden.py': BundleIssueCode.invalidPath,
      'src/name:stream.py': BundleIssueCode.invalidPath,
    };
    var pathCase = 0;
    for (final entry in invalidPaths.entries) {
      final caseNumber = pathCase++;
      test('rejects unsafe path case $caseNumber', () {
        final result = BundleValidator.validate(
          _valid(
              files: [BundleFile(path: entry.key, size: 0, sha256: _digest)]),
        );
        _expectCode(result, entry.value);
      });
    }

    test('segment length limit is enforced', () {
      final longSegment = 'a'.padRight(BundleLimits.maxSegmentLength + 1, 'a');
      final result = BundleValidator.validate(
        _valid(files: [
          BundleFile(path: 'src/$longSegment.py', size: 0, sha256: _digest)
        ]),
      );
      _expectCode(result, BundleIssueCode.invalidPath);
    });

    test('complete path length limit is enforced', () {
      final segment = 'a'.padRight(240, 'a');
      final longPath = 'src/$segment/$segment/$segment/$segment/$segment';
      expect(longPath.length, greaterThan(BundleLimits.maxPathLength));
      final result = BundleValidator.validate(
        _valid(files: [BundleFile(path: longPath, size: 0, sha256: _digest)]),
      );
      _expectCode(result, BundleIssueCode.invalidPath);
    });

    test('duplicate file paths are compared case-insensitively', () {
      final result = BundleValidator.validate(_valid(files: const [
        BundleFile(path: 'src/main.py', size: 0, sha256: _digest),
        BundleFile(path: 'SRC/MAIN.PY', size: 0, sha256: _digest),
      ]));
      _expectCode(result, BundleIssueCode.duplicatePath);
    });

    test('entry point must match one safe file path', () {
      final result = BundleValidator.validate(_valid(
        entryPoint: 'src/missing.py',
        files: const [
          BundleFile(path: 'src/main.py', size: 0, sha256: _digest)
        ],
      ));
      _expectCode(result, BundleIssueCode.entryPointMissing);
    });

    test('entry point itself must be a safe relative path', () {
      final result = BundleValidator.validate(_valid(entryPoint: '../main.py'));
      _expectCode(result, BundleIssueCode.pathTraversal);
    });

    for (final entry in <String, String>{
      'uppercase': 'A'.padRight(64, 'A'),
      'short': 'a'.padRight(63, 'a'),
      'non-hex': 'g'.padRight(64, 'g'),
    }.entries) {
      test('rejects ${entry.key} SHA-256', () {
        final result = BundleValidator.validate(
          _valid(files: [
            BundleFile(path: 'src/main.py', size: 0, sha256: entry.value)
          ]),
        );
        _expectCode(result, BundleIssueCode.invalidSha256);
      });
    }

    test('missing SHA-256 is a malformed field', () {
      final missing = _raw(files: [
        {'path': 'src/main.py', 'size': 0},
      ]);
      _expectCode(
          BundleValidator.validateRaw(missing), BundleIssueCode.malformedField);
    });

    test('file count limit accepts boundary and rejects limit plus one', () {
      const limits = BundleLimits(maxFiles: 1, maxBytes: 10);
      final one = _valid();
      expect(BundleValidator.validate(one, limits: limits).ok, isTrue);
      final two = _valid(files: const [
        BundleFile(path: 'src/main.py', size: 0, sha256: _digest),
        BundleFile(path: 'src/other.py', size: 0, sha256: _digest),
      ]);
      _expectCode(BundleValidator.validate(two, limits: limits),
          BundleIssueCode.tooManyFiles);
    });

    test('byte limit accepts exact per-file and total boundary', () {
      const limits = BundleLimits(maxFiles: 4, maxBytes: 5);
      expect(BundleValidator.validate(_valid(), limits: limits).ok, isTrue);
    });

    test('byte limit rejects a file at limit plus one', () {
      const limits = BundleLimits(maxFiles: 4, maxBytes: 5);
      final above = _valid(files: const [
        BundleFile(path: 'src/main.py', size: 6, sha256: _digest),
      ]);
      _expectCode(BundleValidator.validate(above, limits: limits),
          BundleIssueCode.tooManyBytes);
    });

    test('byte limit rejects aggregate size at limit plus one', () {
      const limits = BundleLimits(maxFiles: 4, maxBytes: 5);
      final aggregate = _valid(files: const [
        BundleFile(path: 'src/main.py', size: 3, sha256: _digest),
        BundleFile(path: 'src/other.py', size: 3, sha256: _digest),
      ]);
      _expectCode(BundleValidator.validate(aggregate, limits: limits),
          BundleIssueCode.tooManyBytes);
    });

    test('byte total accumulation cannot overflow', () {
      const limit = 0x7fffffffffffffff;
      final manifest = _valid(files: const [
        BundleFile(path: 'src/main.py', size: limit, sha256: _digest),
        BundleFile(path: 'src/other.py', size: limit, sha256: _digest),
      ]);
      _expectCode(
        BundleValidator.validate(manifest,
            limits: const BundleLimits(maxBytes: limit)),
        BundleIssueCode.tooManyBytes,
      );
    });

    var packageCase = 0;
    for (final packageName in [
      '-option',
      'name;touch',
      'name/path',
      'name==1.0',
      'space name',
      'https://example',
    ]) {
      final caseNumber = packageCase++;
      test('rejects unsafe package identifier case $caseNumber', () {
        final raw = _raw(requirements: {
          'language': 'python',
          'packages': [packageName]
        });
        _expectCode(BundleValidator.validateRaw(raw),
            BundleIssueCode.unsafePackageName);
      });
    }

    test('unsupported language is rejected', () {
      _expectCode(
        BundleValidator.validateRaw(_raw(requirements: {'language': 'ruby'})),
        BundleIssueCode.unsupportedLanguage,
      );
    });

    test('nex bundles pass language validation (registered scene language)',
        () {
      final result = BundleValidator.validateRaw(
        _raw(requirements: {'language': 'nex'}),
      );
      expect(
        result.issues.map((i) => i.code),
        isNot(contains(BundleIssueCode.unsupportedLanguage)),
      );
    });

    test('negative size, non-finite size, and wrong field types do not throw',
        () {
      final negative = BundleManifest(
        formatVersion: 1,
        projectId: 'demo',
        entryPoint: 'src/main.py',
        runtimeRequirements: BundleRuntimeRequirements(language: 'python'),
        files: const [
          BundleFile(path: 'src/main.py', size: -1, sha256: _digest)
        ],
      );
      _expectCode(
          BundleValidator.validate(negative), BundleIssueCode.invalidSize);
      _expectCode(
        BundleValidator.validateRaw(_raw(files: [
          {'path': 'src/main.py', 'size': double.infinity, 'sha256': _digest},
        ])),
        BundleIssueCode.nonFiniteNumber,
      );
      _expectCode(
        BundleValidator.validateRaw(_raw(files: [
          {'path': 'src/main.py', 'size': 1.5, 'sha256': _digest},
        ])),
        BundleIssueCode.malformedField,
      );
      _expectCode(
        BundleValidator.validateRaw(_raw(projectId: 42)),
        BundleIssueCode.malformedField,
      );
    });

    test('finite double and negative raw sizes return stable validation issues',
        () {
      _expectCode(
        BundleValidator.validateRaw(_raw(files: [
          {'path': 'src/main.py', 'size': -1, 'sha256': _digest},
        ])),
        BundleIssueCode.invalidSize,
      );
      _expectCode(
        BundleValidator.validateRaw(_raw(files: [
          {'path': 'src/main.py', 'size': double.nan, 'sha256': _digest},
        ])),
        BundleIssueCode.nonFiniteNumber,
      );
    });
  });
}
