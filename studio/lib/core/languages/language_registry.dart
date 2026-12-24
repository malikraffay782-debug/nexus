/// Metadata and execution contract for a scripting or compiled language
/// supported by Nexus Studio.
class LanguageSpec {
  const LanguageSpec({
    required this.id,
    required this.displayName,
    required this.extensions,
    required this.defaultEntry,
    required this.probeCommand,
    required this.runTemplate,
    this.isCompiled = false,
    this.packageManagerName,
    this.listPackagesCmd,
    this.installPackageTemplate,
    this.removePackageTemplate,
  });

  final String id;
  final String displayName;
  final List<String> extensions;
  final String defaultEntry;
  final String probeCommand;
  final String runTemplate;
  final bool isCompiled;
  final String? packageManagerName;
  final String? listPackagesCmd;
  final String? installPackageTemplate;
  final String? removePackageTemplate;

  String buildRunCommand(String entryPath) =>
      runTemplate.replaceAll('{entry}', entryPath);

  static String _quotePkgArg(String clean) {
    if (RegExp(r'[=<>!~*?\[\]]').hasMatch(clean)) {
      return "'$clean'";
    }
    return clean;
  }

  String? buildInstallPackageCommand(String pkg) {
    final tmpl = installPackageTemplate;
    final clean = pkg.trim();
    if (tmpl == null || !LanguageRegistry.isValidPackageName(clean)) {
      return null;
    }
    return tmpl.replaceAll('{pkg}', _quotePkgArg(clean));
  }

  String? buildRemovePackageCommand(String pkg) {
    final tmpl = removePackageTemplate;
    final clean = pkg.trim();
    if (tmpl == null || !LanguageRegistry.isValidPackageName(clean)) {
      return null;
    }
    return tmpl.replaceAll('{pkg}', _quotePkgArg(clean));
  }
}

/// Central registry of all languages in Nexus Studio.
/// Adding a new language only requires adding a [LanguageSpec] entry here.
class LanguageRegistry {
  LanguageRegistry._();

  static final RegExp _pkgPattern =
      RegExp(r'^[a-zA-Z0-9._-]+([=<>!~]+[a-zA-Z0-9._*-]+)?$');

  static bool isValidPackageName(String raw) =>
      _pkgPattern.hasMatch(raw.trim());

  static const python = LanguageSpec(
    id: 'python',
    displayName: 'Python 3',
    extensions: ['.py'],
    defaultEntry: 'src/main.py',
    probeCommand: 'python3 --version',
    runTemplate: 'python3 {entry}',
    packageManagerName: 'pip',
    listPackagesCmd: 'pip list --format=columns',
    installPackageTemplate: 'pip install {pkg}',
    removePackageTemplate: 'pip uninstall -y {pkg}',
  );

  static const cpp = LanguageSpec(
    id: 'cpp',
    displayName: 'C++17',
    extensions: ['.cpp', '.cc', '.cxx', '.hpp', '.h'],
    defaultEntry: 'src/main.cpp',
    probeCommand: 'clang++ --version',
    runTemplate:
        'clang++ -std=c++17 -O2 {entry} -o /tmp/nexus_cpp_bin && /tmp/nexus_cpp_bin',
    isCompiled: true,
  );

  /// Nex — the 3D scene language (nex-lang). The run/probe contract targets
  /// a future `nex` CLI (`nex {entry}` mirroring `python3 {entry}`); until
  /// that ships on-device the probe fails and the UI honestly shows the
  /// language as not ready. Registered here so nex projects, default
  /// entries and `.nexusbundle` manifests with `run.language: nex` all
  /// resolve.
  static const nex = LanguageSpec(
    id: 'nex',
    displayName: 'Nex',
    extensions: ['.nex'],
    defaultEntry: 'src/main.nex',
    probeCommand: 'nex --version',
    runTemplate: 'nex {entry}',
  );

  static const List<LanguageSpec> builtIn = [
    python,
    cpp,
    nex,
  ];

  static LanguageSpec? byId(String id) {
    final norm = id.trim().toLowerCase();
    for (final spec in builtIn) {
      if (spec.id == norm) return spec;
    }
    return null;
  }

  static LanguageSpec? forExtension(String pathOrExt) {
    final lower = pathOrExt.trim().toLowerCase();
    for (final spec in builtIn) {
      for (final ext in spec.extensions) {
        if (lower.endsWith(ext)) return spec;
      }
    }
    return null;
  }

  static String defaultEntryFor(String id) =>
      byId(id)?.defaultEntry ?? 'src/main';
}
