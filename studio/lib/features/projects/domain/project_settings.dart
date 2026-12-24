import 'package:nexus_studio/core/languages/language_registry.dart';

/// Per-project configuration stored in project.json under "settings".
/// Keeps multi-language run targets and engine defaults isolated per project.
class ProjectSettings {
  const ProjectSettings({
    this.enabledLanguages = const ['python'],
    this.activeLanguage = 'python',
    this.entryPoints = const {'python': 'src/main.py'},
    this.renderMode = 'soft',
    this.targetFps = 30,
    this.packages = const [],
  });

  final List<String> enabledLanguages;
  final String activeLanguage;
  final Map<String, String> entryPoints;
  final String renderMode;
  final int targetFps;

  /// Package names this project needs (design: runnable-bundle §5). Filled
  /// by the package installer UI, copied into bundle exports, and restored
  /// on import because the project folder travels as-is. Invalid names are
  /// dropped on parse — same regex as the installer's validation.
  final List<String> packages;

  static const Set<String> validRenderModes = {'soft', 'ndc', 'gpu'};

  String entryFor(String languageId) {
    final custom = entryPoints[languageId]?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    return LanguageRegistry.defaultEntryFor(languageId);
  }

  ProjectSettings withLanguageEnabled(String languageId, bool enabled) {
    final list = List<String>.from(enabledLanguages);
    final entries = Map<String, String>.from(entryPoints);
    if (enabled) {
      if (!list.contains(languageId)) list.add(languageId);
      entries.putIfAbsent(
        languageId,
        () => LanguageRegistry.defaultEntryFor(languageId),
      );
    } else {
      list.remove(languageId);
    }

    final safeList =
        list.isEmpty ? const ['python'] : List<String>.unmodifiable(list);
    final nextActive =
        safeList.contains(activeLanguage) ? activeLanguage : safeList.first;

    return ProjectSettings(
      enabledLanguages: safeList,
      activeLanguage: nextActive,
      entryPoints: Map<String, String>.unmodifiable(entries),
      renderMode: renderMode,
      targetFps: targetFps,
      packages: packages,
    );
  }

  ProjectSettings copyWith({
    List<String>? enabledLanguages,
    String? activeLanguage,
    Map<String, String>? entryPoints,
    String? renderMode,
    int? targetFps,
    List<String>? packages,
  }) {
    return ProjectSettings(
      enabledLanguages: enabledLanguages ?? this.enabledLanguages,
      activeLanguage: activeLanguage ?? this.activeLanguage,
      entryPoints: entryPoints ?? this.entryPoints,
      renderMode: renderMode ?? this.renderMode,
      targetFps: targetFps ?? this.targetFps,
      packages: packages ?? this.packages,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabledLanguages': enabledLanguages,
        'activeLanguage': activeLanguage,
        'entryPoints': entryPoints,
        'renderMode': renderMode,
        'targetFps': targetFps,
        'packages': packages,
      };

  factory ProjectSettings.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const ProjectSettings();

    final rawLangs = json['enabledLanguages'];
    final parsedLangs = <String>[];
    if (rawLangs is List) {
      for (final item in rawLangs) {
        if (item is String && item.trim().isNotEmpty) {
          final id = item.trim().toLowerCase();
          if (!parsedLangs.contains(id)) parsedLangs.add(id);
        }
      }
    }
    final langs = parsedLangs.isEmpty
        ? const ['python']
        : List<String>.unmodifiable(parsedLangs);

    final rawActive = (json['activeLanguage'] as String?)?.trim().toLowerCase();
    final active = (rawActive != null && langs.contains(rawActive))
        ? rawActive
        : langs.first;

    final entries = <String, String>{};
    final rawEntries = json['entryPoints'];
    if (rawEntries is Map) {
      for (final e in rawEntries.entries) {
        if (e.key is String && e.value is String) {
          final k = (e.key as String).trim().toLowerCase();
          final v = (e.value as String).trim();
          if (k.isNotEmpty && v.isNotEmpty) entries[k] = v;
        }
      }
    }
    for (final id in langs) {
      entries.putIfAbsent(id, () => LanguageRegistry.defaultEntryFor(id));
    }

    final rawRender = (json['renderMode'] as String?)?.trim().toLowerCase();
    final render = (rawRender != null && validRenderModes.contains(rawRender))
        ? rawRender
        : 'soft';

    final rawFps = json['targetFps'];
    final fps = (rawFps is int && (rawFps == 30 || rawFps == 60)) ? rawFps : 30;

    final pkgs = <String>[];
    final rawPkgs = json['packages'];
    if (rawPkgs is List) {
      for (final item in rawPkgs) {
        if (item is! String) continue;
        final clean = item.trim();
        if (clean.isNotEmpty &&
            LanguageRegistry.isValidPackageName(clean) &&
            !pkgs.contains(clean)) {
          pkgs.add(clean);
        }
      }
    }

    return ProjectSettings(
      enabledLanguages: langs,
      activeLanguage: active,
      entryPoints: Map<String, String>.unmodifiable(entries),
      renderMode: render,
      targetFps: fps,
      packages: List<String>.unmodifiable(pkgs),
    );
  }
}
