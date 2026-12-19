import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';
import 'package:nexus_studio/features/projects/domain/bundle_manifest.dart';
import 'package:nexus_studio/features/projects/domain/bundle_sha256.dart';

Map<String, Object?> _makeManifestJson({
  String projectId = 'demo_app',
  String entryPoint = 'src/main.py',
  List<Map<String, Object?>>? files,
}) {
  return {
    'formatVersion': 1,
    'projectId': projectId,
    'entryPoint': entryPoint,
    'runtimeRequirements': {'language': 'python'},
    'files': files ?? [],
  };
}

InMemoryBundleArchiveEntry _manifestEntry(Map<String, Object?> json) {
  return InMemoryBundleArchiveEntry(
    path: BundleImportVerifier.manifestFileName,
    bytes: utf8.encode(jsonEncode(json)),
  );
}

void main() {
  group('Sha256Sink', () {
    test('matches known NIST vectors', () {
      expect(
        Sha256Sink.hex(const []),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        Sha256Sink.hex(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        Sha256Sink.hex(
          utf8.encode(
              'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
    });

    test('matches when split across chunk boundaries', () {
      final input = utf8.encode('a' * 200);
      final expected = Sha256Sink.hex(input);
      final sink = Sha256Sink();
      for (var i = 0; i < input.length; i += 7) {
        final end = i + 7 > input.length ? input.length : i + 7;
        sink.add(input, i, end);
      }
      expect(sink.digestHex(), expected);
    });
  });

  group('BundleImportVerifier', () {
    test('accepts a valid bundle inventory', () async {
      final content = utf8.encode('print("hi")\n');
      final manifest = _makeManifestJson(
        files: [
          {
            'path': 'src/main.py',
            'size': content.length,
            'sha256': Sha256Sink.hex(content),
          },
        ],
      );
      final source = InMemoryBundleArchiveSource([
        _manifestEntry(manifest),
        InMemoryBundleArchiveEntry(
          path: 'src/',
          kind: BundleArchiveEntryKind.directory,
        ),
        InMemoryBundleArchiveEntry(path: 'src/main.py', bytes: content),
      ]);

      final result = await BundleImportVerifier.verify(source);
      expect(result.ok, isTrue);
      expect(result.manifest?.projectId, 'demo_app');
    });

    test('reports missing manifest', () async {
      final source = InMemoryBundleArchiveSource(const []);
      final result = await BundleImportVerifier.verify(source);
      expect(result.ok, isFalse);
      expect(result.issues.map((i) => i.code),
          [BundleImportIssueCode.manifestMissing]);
    });

    test('reports duplicate manifest', () async {
      final manifest = _makeManifestJson(files: [
        {'path': 'src/main.py', 'size': 0, 'sha256': Sha256Sink.hex(const [])},
      ]);
      final source = InMemoryBundleArchiveSource([
        _manifestEntry(manifest),
        _manifestEntry(manifest),
      ]);
      final result = await BundleImportVerifier.verify(source);
      expect(result.ok, isFalse);
      expect(result.issues.map((i) => i.code),
          [BundleImportIssueCode.duplicateEntry]);
    });

    test('reports invalid manifest', () async {
      final source = InMemoryBundleArchiveSource([
        InMemoryBundleArchiveEntry(
          path: BundleImportVerifier.manifestFileName,
          bytes: utf8.encode('{"formatVersion": 99}'),
        ),
      ]);
      final result = await BundleImportVerifier.verify(source);
      expect(result.ok, isFalse);
      expect(
        result.issues
            .every((i) => i.code == BundleImportIssueCode.manifestInvalid),
        isTrue,
      );
    });

    test('reports missing file, extra file, duplicate and case-variant entries',
        () async {
      final content = utf8.encode('x');
      final digest = Sha256Sink.hex(content);
      final manifest = _makeManifestJson(
        files: [
          {'path': 'src/main.py', 'size': content.length, 'sha256': digest},
          {'path': 'src/other.py', 'size': content.length, 'sha256': digest},
        ],
      );
      final source = InMemoryBundleArchiveSource([
        _manifestEntry(manifest),
        InMemoryBundleArchiveEntry(path: 'src/main.py', bytes: content),
        InMemoryBundleArchiveEntry(path: 'src/MAIN.py', bytes: content),
        InMemoryBundleArchiveEntry(path: 'src/extra.py', bytes: content),
      ]);
      final result = await BundleImportVerifier.verify(source);
      final codes = result.issues.map((i) => i.code).toSet();
      expect(codes, contains(BundleImportIssueCode.missingFile));
      expect(codes, contains(BundleImportIssueCode.extraFile));
      expect(codes, contains(BundleImportIssueCode.duplicateEntry));
    });

    test('rejects traversal, absolute, backslash, symlink and other entries',
        () async {
      final content = utf8.encode('x');
      final manifest = _makeManifestJson(
        files: [
          {
            'path': 'src/main.py',
            'size': content.length,
            'sha256': Sha256Sink.hex(content)
          },
        ],
      );
      final source = InMemoryBundleArchiveSource([
        _manifestEntry(manifest),
        InMemoryBundleArchiveEntry(path: 'src/main.py', bytes: content),
        InMemoryBundleArchiveEntry(path: '../evil.py', bytes: content),
        InMemoryBundleArchiveEntry(path: '/etc/passwd', bytes: content),
        InMemoryBundleArchiveEntry(path: r'src\bad.py', bytes: content),
        InMemoryBundleArchiveEntry(
          path: 'src/link.py',
          kind: BundleArchiveEntryKind.symlink,
        ),
        InMemoryBundleArchiveEntry(
          path: 'src/fifo',
          kind: BundleArchiveEntryKind.other,
        ),
      ]);
      final result = await BundleImportVerifier.verify(source);
      final codes = result.issues.map((i) => i.code).toSet();
      expect(codes, contains(BundleImportIssueCode.invalidEntryPath));
      expect(codes, contains(BundleImportIssueCode.symlinkEntry));
      expect(codes, contains(BundleImportIssueCode.unsupportedEntryKind));
    });

    test('rejects spoofed declaredSize and sha256 mismatch', () async {
      final actual = utf8.encode('hello world');
      final manifest = _makeManifestJson(
        files: [
          {
            'path': 'src/main.py',
            'size': 5,
            'sha256': Sha256Sink.hex(utf8.encode('hello')),
          },
          {
            'path': 'src/hash.py',
            'size': actual.length,
            'sha256': Sha256Sink.hex(utf8.encode('wrong hash!')),
          },
        ],
      );
      final source = InMemoryBundleArchiveSource([
        _manifestEntry(manifest),
        InMemoryBundleArchiveEntry(
          path: 'src/main.py',
          declaredSize: 5,
          bytes: actual,
        ),
        InMemoryBundleArchiveEntry(
          path: 'src/hash.py',
          declaredSize: 1,
          bytes: actual,
        ),
      ]);
      final result = await BundleImportVerifier.verify(source);
      final codes = result.issues.map((i) => i.code).toSet();
      expect(codes, contains(BundleImportIssueCode.sizeMismatch));
      expect(codes, contains(BundleImportIssueCode.sha256Mismatch));
    });

    test('enforces maxBytes boundary and stops reading on overflow', () async {
      final bytes = utf8.encode('0123456789');
      final manifest = _makeManifestJson(
        files: [
          {
            'path': 'src/main.py',
            'size': bytes.length,
            'sha256': Sha256Sink.hex(bytes)
          },
        ],
      );
      final okSource = InMemoryBundleArchiveSource([
        _manifestEntry(manifest),
        InMemoryBundleArchiveEntry(path: 'src/main.py', bytes: bytes),
      ]);
      final okResult = await BundleImportVerifier.verify(
        okSource,
        limits: const BundleLimits(maxBytes: 10),
      );
      expect(okResult.ok, isTrue);

      var pulledChunks = 0;
      Stream<List<int>> hugeStream() async* {
        for (var i = 0; i < 100; i++) {
          pulledChunks += 1;
          yield const [1, 2, 3, 4, 5, 6];
        }
      }

      final overflowSource = InMemoryBundleArchiveSource([
        _manifestEntry(manifest),
        InMemoryBundleArchiveEntry(
          path: 'src/main.py',
          declaredSize: 10,
          streamFactory: hugeStream,
        ),
      ]);
      final overflowResult = await BundleImportVerifier.verify(
        overflowSource,
        limits: const BundleLimits(maxBytes: 10),
      );
      expect(overflowResult.ok, isFalse);
      expect(
        overflowResult.issues.map((i) => i.code),
        contains(BundleImportIssueCode.tooManyBytes),
      );
      expect(pulledChunks, lessThanOrEqualTo(2));
    });

    test('enforces maxFiles boundary', () async {
      final data = utf8.encode('a');
      final digest = Sha256Sink.hex(data);
      final manifest = _makeManifestJson(
        files: [
          {'path': 'src/main.py', 'size': 1, 'sha256': digest},
          {'path': 'src/two.py', 'size': 1, 'sha256': digest},
        ],
      );
      final source = InMemoryBundleArchiveSource([
        _manifestEntry(manifest),
        InMemoryBundleArchiveEntry(path: 'src/main.py', bytes: data),
        InMemoryBundleArchiveEntry(path: 'src/two.py', bytes: data),
      ]);
      final result = await BundleImportVerifier.verify(
        source,
        limits: const BundleLimits(maxFiles: 1),
      );
      expect(result.ok, isFalse);
      expect(
        result.issues.map((i) => i.code),
        contains(BundleImportIssueCode.manifestInvalid),
      );
    });
  });
}
