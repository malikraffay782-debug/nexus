import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/projects/domain/bundle_manifest.dart';

void main() {
  test('canonical manifest json matches Kotlin golden literal', () {
    final manifest = BundleManifest(
      formatVersion: 1,
      projectId: 'demo_app',
      entryPoint: 'src/main.py',
      runtimeRequirements: BundleRuntimeRequirements(
        language: 'python',
        packages: const ['numpy'],
      ),
      files: const [
        BundleFile(
          path: 'src/z.py',
          size: 1,
          sha256:
              'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
        ),
        BundleFile(
          path: 'src/main.py',
          size: 0,
          sha256:
              'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
        ),
      ],
    );
    const expected =
        '{"formatVersion":1,"projectId":"demo_app","entryPoint":"src/main.py","runtimeRequirements":{"language":"python","packages":["numpy"]},"files":[{"path":"src/main.py","size":0,"sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"},{"path":"src/z.py","size":1,"sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}]}';
    expect(jsonEncode(manifest.toJson()), expected);
  });
}
