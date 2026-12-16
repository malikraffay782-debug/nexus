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
  });

  final String id;
  final String displayName;
  final List<String> extensions;
  final String defaultEntry;
  final String probeCommand;
  final String runTemplate;
  final bool isCompiled;

  String buildRunCommand(String entryPath) =>
      runTemplate.replaceAll('{entry}', entryPath);
}

/// Central registry of all languages in Nexus Studio.
/// Adding a new language only requires adding a [LanguageSpec] entry here.
class LanguageRegistry {
  LanguageRegistry._();

  static const python = LanguageSpec(
    id: 'python',
    displayName: 'Python 3',
    extensions: ['.py'],
    defaultEntry: 'src/main.py',
    probeCommand: 'python3 --version',
    runTemplate: 'python3 {entry}',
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

  static const List<LanguageSpec> builtIn = [
    python,
    cpp,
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
