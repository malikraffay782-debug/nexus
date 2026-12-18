import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/core/languages/language_registry.dart';

void main() {
  test('LanguageSpec quotes version constraints to prevent shell redirection',
      () {
    expect(
      LanguageRegistry.python.buildInstallPackageCommand('numpy'),
      'pip install numpy',
    );
    expect(
      LanguageRegistry.python.buildInstallPackageCommand('numpy>=1.26'),
      "pip install 'numpy>=1.26'",
    );
    expect(
      LanguageRegistry.python.buildRemovePackageCommand('scipy<1.12'),
      "pip uninstall -y 'scipy<1.12'",
    );
  });
}
