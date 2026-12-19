import '../../../core/languages/language_registry.dart';
import 'project.dart';

class BundleManifest {
  BundleManifest({
    required this.formatVersion,
    required this.projectId,
    required this.entryPoint,
    required this.runtimeRequirements,
    required List<BundleFile> files,
  }) : files = List.unmodifiable(
            List<BundleFile>.of(files)..sort(_compareBundleFiles));

  final int formatVersion;
  final String projectId;
  final String entryPoint;
  final BundleRuntimeRequirements runtimeRequirements;
  final List<BundleFile> files;

  static const Set<int> supportedFormatVersions = {1};

  Map<String, Object?> toJson() => {
        'formatVersion': formatVersion,
        'projectId': projectId,
        'entryPoint': entryPoint,
        'runtimeRequirements': runtimeRequirements.toJson(),
        'files': files.map((file) => file.toJson()).toList(growable: false),
      };

  static BundleManifestParseResult tryFromJson(Map<String, Object?> raw) =>
      _parseManifest(raw);

  @override
  bool operator ==(Object other) =>
      other is BundleManifest &&
      formatVersion == other.formatVersion &&
      projectId == other.projectId &&
      entryPoint == other.entryPoint &&
      runtimeRequirements == other.runtimeRequirements &&
      _listEquals(files, other.files);

  @override
  int get hashCode => Object.hash(
        formatVersion,
        projectId,
        entryPoint,
        runtimeRequirements,
        Object.hashAll(files),
      );
}

class BundleRuntimeRequirements {
  BundleRuntimeRequirements({required this.language, List<String>? packages})
      : packages = packages == null ? null : List.unmodifiable(packages);

  final String language;
  final List<String>? packages;

  Map<String, Object?> toJson() => {
        'language': language,
        if (packages != null) 'packages': List<String>.of(packages!),
      };

  @override
  bool operator ==(Object other) =>
      other is BundleRuntimeRequirements &&
      language == other.language &&
      _nullableListEquals(packages, other.packages);

  @override
  int get hashCode => Object.hash(
      language, packages == null ? null : Object.hashAll(packages!));
}

class BundleFile {
  const BundleFile(
      {required this.path, required this.size, required this.sha256});

  final String path;
  final int size;
  final String sha256;

  Map<String, Object?> toJson() => {
        'path': path,
        'size': size,
        'sha256': sha256,
      };

  @override
  bool operator ==(Object other) =>
      other is BundleFile &&
      path == other.path &&
      size == other.size &&
      sha256 == other.sha256;

  @override
  int get hashCode => Object.hash(path, size, sha256);
}

enum BundleIssueCode {
  unsupportedVersion,
  pathTraversal,
  absolutePath,
  invalidPath,
  duplicatePath,
  entryPointMissing,
  invalidSha256,
  invalidSize,
  nonFiniteNumber,
  tooManyFiles,
  tooManyBytes,
  unsafePackageName,
  unsupportedLanguage,
  invalidProjectId,
  malformedField,
}

class BundleIssue {
  const BundleIssue(
      {required this.code, required this.path, required this.message});

  final BundleIssueCode code;
  final String path;
  final String message;

  @override
  bool operator ==(Object other) =>
      other is BundleIssue &&
      code == other.code &&
      path == other.path &&
      message == other.message;

  @override
  int get hashCode => Object.hash(code, path, message);
}

class BundleValidationResult {
  BundleValidationResult(Iterable<BundleIssue> issues)
      : issues = _sortedIssues(issues);

  final List<BundleIssue> issues;
  bool get ok => issues.isEmpty;
}

class BundleManifestParseResult extends BundleValidationResult {
  BundleManifestParseResult(
      {required this.manifest, required Iterable<BundleIssue> issues})
      : super(issues);

  final BundleManifest? manifest;
}

class BundleLimits {
  const BundleLimits({
    this.maxFiles = defaultMaxFiles,
    this.maxBytes = defaultMaxBytes,
  });

  static const int defaultMaxFiles = 10000;
  static const int defaultMaxBytes = 512 * 1024 * 1024;
  static const int maxPathLength = 1024;
  static const int maxSegmentLength = 255;
  static const int maxPackages = 256;
  static const int maxPackageNameLength = 128;

  final int maxFiles;
  final int maxBytes;
}

class BundleValidator {
  const BundleValidator._();

  static BundleValidationResult validate(
    BundleManifest manifest, {
    BundleLimits limits = const BundleLimits(),
  }) {
    final issues = <BundleIssue>[];
    if (!BundleManifest.supportedFormatVersions
        .contains(manifest.formatVersion)) {
      issues.add(const BundleIssue(
        code: BundleIssueCode.unsupportedVersion,
        path: 'formatVersion',
        message: 'Unsupported bundle format version',
      ));
    }
    if (!Project.idPattern.hasMatch(manifest.projectId) ||
        manifest.projectId.length > 64 ||
        manifest.projectId != manifest.projectId.toLowerCase()) {
      issues.add(const BundleIssue(
        code: BundleIssueCode.invalidProjectId,
        path: 'projectId',
        message:
            'Project id must use lowercase letters, digits, hyphens, or underscores',
      ));
    }
    final language = manifest.runtimeRequirements.language;
    if (LanguageRegistry.byId(language)?.id != language) {
      issues.add(const BundleIssue(
        code: BundleIssueCode.unsupportedLanguage,
        path: 'runtimeRequirements.language',
        message: 'Unsupported runtime language',
      ));
    }
    final packages = manifest.runtimeRequirements.packages;
    if (packages != null) {
      if (packages.length > BundleLimits.maxPackages) {
        issues.add(const BundleIssue(
          code: BundleIssueCode.unsafePackageName,
          path: 'runtimeRequirements.packages',
          message: 'Too many package entries',
        ));
      }
      for (var i = 0; i < packages.length; i++) {
        if (!_isSafePackageName(language, packages[i])) {
          issues.add(BundleIssue(
            code: BundleIssueCode.unsafePackageName,
            path: 'runtimeRequirements.packages[$i]',
            message: 'Package identifier is not allowed for this language',
          ));
        }
      }
    }

    if (manifest.files.length > limits.maxFiles) {
      issues.add(const BundleIssue(
        code: BundleIssueCode.tooManyFiles,
        path: 'files',
        message: 'Bundle contains too many files',
      ));
    }

    final entryPathIssue = _validatePath(manifest.entryPoint);
    if (entryPathIssue != null) {
      issues.add(BundleIssue(
        code: entryPathIssue,
        path: 'entryPoint',
        message: _pathMessage(entryPathIssue),
      ));
    }

    final seenPaths = <String>{};
    var totalBytes = 0;
    var totalOverflow = false;
    var entryFound = false;
    for (var i = 0; i < manifest.files.length; i++) {
      final file = manifest.files[i];
      final field = 'files[$i]';
      final pathResult = _validatePath(file.path);
      if (pathResult != null) {
        issues.add(BundleIssue(
          code: pathResult,
          path: '$field.path',
          message: _pathMessage(pathResult),
        ));
      } else {
        final normalized = file.path.toLowerCase();
        if (!seenPaths.add(normalized)) {
          issues.add(BundleIssue(
            code: BundleIssueCode.duplicatePath,
            path: '$field.path',
            message: 'Duplicate file path',
          ));
        }
        if (file.path.toLowerCase() == manifest.entryPoint.toLowerCase()) {
          entryFound = true;
        }
      }
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(file.sha256)) {
        issues.add(BundleIssue(
          code: BundleIssueCode.invalidSha256,
          path: '$field.sha256',
          message: 'SHA-256 must be 64 lowercase hexadecimal characters',
        ));
      }
      if (file.size < 0) {
        issues.add(BundleIssue(
          code: BundleIssueCode.invalidSize,
          path: '$field.size',
          message: 'File size must be a non-negative integer',
        ));
      } else {
        if (file.size > limits.maxBytes) {
          issues.add(BundleIssue(
            code: BundleIssueCode.tooManyBytes,
            path: '$field.size',
            message: 'File exceeds the bundle byte limit',
          ));
        }
        if (file.size > limits.maxBytes - totalBytes) {
          totalOverflow = true;
        } else if (!totalOverflow) {
          totalBytes += file.size;
        }
      }
    }
    if (totalOverflow || totalBytes > limits.maxBytes) {
      issues.add(const BundleIssue(
        code: BundleIssueCode.tooManyBytes,
        path: 'files',
        message: 'Total file size exceeds the bundle byte limit',
      ));
    }
    if (!entryFound) {
      issues.add(const BundleIssue(
        code: BundleIssueCode.entryPointMissing,
        path: 'entryPoint',
        message: 'Entry point must identify a file in files',
      ));
    }
    return BundleValidationResult(issues);
  }

  static BundleIssueCode? validatePath(String path) => _validatePath(path);

  static BundleValidationResult validateRaw(
    Map<String, Object?> raw, {
    BundleLimits limits = const BundleLimits(),
  }) {
    final parsed = BundleManifest.tryFromJson(raw);
    if (parsed.manifest == null) return BundleValidationResult(parsed.issues);
    return BundleValidationResult([
      ...parsed.issues,
      ...validate(parsed.manifest!, limits: limits).issues,
    ]);
  }
}

final _pythonPackagePattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
const _reservedWindowsNames = {
  'CON',
  'PRN',
  'AUX',
  'NUL',
  'COM1',
  'COM2',
  'COM3',
  'COM4',
  'COM5',
  'COM6',
  'COM7',
  'COM8',
  'COM9',
  'LPT1',
  'LPT2',
  'LPT3',
  'LPT4',
  'LPT5',
  'LPT6',
  'LPT7',
  'LPT8',
  'LPT9',
};

bool _isSafePackageName(String language, String packageName) {
  if (language != 'python' ||
      packageName.length > BundleLimits.maxPackageNameLength ||
      !LanguageRegistry.isValidPackageName(packageName)) {
    return false;
  }
  return _pythonPackagePattern.hasMatch(packageName);
}

BundleIssueCode? _validatePath(String path) {
  if (path.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(path) ||
      path.startsWith(r'\\')) {
    return BundleIssueCode.absolutePath;
  }
  if (path.contains('..')) {
    final segments = path.split('/');
    if (segments.contains('..')) return BundleIssueCode.pathTraversal;
  }
  if (path.contains(r'\') ||
      path.isEmpty ||
      path.length > BundleLimits.maxPathLength) {
    return BundleIssueCode.invalidPath;
  }
  if (path.trim() != path || path.endsWith('/'))
    return BundleIssueCode.invalidPath;
  if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(path))
    return BundleIssueCode.invalidPath;
  final segments = path.split('/');
  if (segments.any((segment) => segment.isEmpty || segment == '.')) {
    return BundleIssueCode.invalidPath;
  }
  for (final segment in segments) {
    if (segment.length > BundleLimits.maxSegmentLength ||
        segment.startsWith('.') ||
        !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(segment) ||
        segment.endsWith('.') ||
        segment.endsWith(' ')) {
      return BundleIssueCode.invalidPath;
    }
    final deviceBase = segment.split('.').first.toUpperCase();
    if (_reservedWindowsNames.contains(deviceBase))
      return BundleIssueCode.invalidPath;
  }
  return null;
}

String _pathMessage(BundleIssueCode code) => switch (code) {
      BundleIssueCode.pathTraversal => 'Path contains a traversal segment',
      BundleIssueCode.absolutePath => 'Path must be relative',
      _ => 'Path is not a safe relative file path',
    };

BundleManifestParseResult _parseManifest(Map<String, Object?> raw) {
  final issues = <BundleIssue>[];
  try {
    const allowed = {
      'formatVersion',
      'projectId',
      'entryPoint',
      'runtimeRequirements',
      'files',
    };
    for (final key in raw.keys) {
      if (!allowed.contains(key)) {
        issues.add(BundleIssue(
          code: BundleIssueCode.malformedField,
          path: key,
          message: 'Unknown manifest field',
        ));
      }
    }
    final version = raw['formatVersion'];
    final projectId = raw['projectId'];
    final entryPoint = raw['entryPoint'];
    final requirementsRaw = raw['runtimeRequirements'];
    final filesRaw = raw['files'];
    _requireType(issues, raw, 'formatVersion', version, int, 'formatVersion');
    _requireType(issues, raw, 'projectId', projectId, String, 'projectId');
    _requireType(issues, raw, 'entryPoint', entryPoint, String, 'entryPoint');

    String? language;
    List<String>? packages;
    if (requirementsRaw is Map<String, Object?>) {
      for (final key in requirementsRaw.keys) {
        if (key != 'language' && key != 'packages') {
          issues.add(BundleIssue(
            code: BundleIssueCode.malformedField,
            path: 'runtimeRequirements.$key',
            message: 'Unknown runtime requirement field',
          ));
        }
      }
      final languageRaw = requirementsRaw['language'];
      if (languageRaw is String) {
        language = languageRaw;
      } else {
        issues.add(const BundleIssue(
          code: BundleIssueCode.malformedField,
          path: 'runtimeRequirements.language',
          message: 'Expected a string',
        ));
      }
      if (requirementsRaw.containsKey('packages')) {
        final packagesRaw = requirementsRaw['packages'];
        if (packagesRaw is List) {
          packages = <String>[];
          for (var i = 0; i < packagesRaw.length; i++) {
            final value = packagesRaw[i];
            if (value is String) {
              packages.add(value);
            } else {
              issues.add(BundleIssue(
                code: BundleIssueCode.malformedField,
                path: 'runtimeRequirements.packages[$i]',
                message: 'Expected a string',
              ));
            }
          }
        } else {
          issues.add(const BundleIssue(
            code: BundleIssueCode.malformedField,
            path: 'runtimeRequirements.packages',
            message: 'Expected a list of strings',
          ));
        }
      }
    } else {
      issues.add(const BundleIssue(
        code: BundleIssueCode.malformedField,
        path: 'runtimeRequirements',
        message: 'Expected an object',
      ));
    }

    final files = <BundleFile>[];
    if (filesRaw is List) {
      for (var i = 0; i < filesRaw.length; i++) {
        final item = filesRaw[i];
        if (item is! Map<String, Object?>) {
          issues.add(BundleIssue(
            code: BundleIssueCode.malformedField,
            path: 'files[$i]',
            message: 'Expected a file object',
          ));
          continue;
        }
        for (final key in item.keys) {
          if (key != 'path' && key != 'size' && key != 'sha256') {
            issues.add(BundleIssue(
              code: BundleIssueCode.malformedField,
              path: 'files[$i].$key',
              message: 'Unknown file field',
            ));
          }
        }
        final path = item['path'];
        final size = item['size'];
        final digest = item['sha256'];
        if (path is! String) {
          issues.add(BundleIssue(
            code: BundleIssueCode.malformedField,
            path: 'files[$i].path',
            message: 'Expected a string',
          ));
        }
        if (size is! int) {
          issues.add(BundleIssue(
            code: size is double && !size.isFinite
                ? BundleIssueCode.nonFiniteNumber
                : BundleIssueCode.malformedField,
            path: 'files[$i].size',
            message: size is double && !size.isFinite
                ? 'Size must be finite'
                : 'Expected an integer',
          ));
        }
        if (digest is! String) {
          issues.add(BundleIssue(
            code: BundleIssueCode.malformedField,
            path: 'files[$i].sha256',
            message: 'Expected a string',
          ));
        }
        if (path is String && size is int && digest is String) {
          files.add(BundleFile(path: path, size: size, sha256: digest));
        }
      }
    } else {
      issues.add(const BundleIssue(
        code: BundleIssueCode.malformedField,
        path: 'files',
        message: 'Expected a list',
      ));
    }

    if (version is int &&
        projectId is String &&
        entryPoint is String &&
        language != null &&
        filesRaw is List) {
      return BundleManifestParseResult(
        manifest: BundleManifest(
          formatVersion: version,
          projectId: projectId,
          entryPoint: entryPoint,
          runtimeRequirements: BundleRuntimeRequirements(
            language: language,
            packages: packages,
          ),
          files: files,
        ),
        issues: issues,
      );
    }
    return BundleManifestParseResult(manifest: null, issues: issues);
  } catch (_) {
    return BundleManifestParseResult(
      manifest: null,
      issues: const [
        BundleIssue(
          code: BundleIssueCode.malformedField,
          path: '',
          message: 'Manifest could not be parsed',
        ),
      ],
    );
  }
}

void _requireType(
  List<BundleIssue> issues,
  Map<String, Object?> raw,
  String key,
  Object? value,
  Type type,
  String path,
) {
  final valid = key == 'formatVersion' ? value is int : value is String;
  if (!valid) {
    issues.add(BundleIssue(
      code: BundleIssueCode.malformedField,
      path: path,
      message: raw.containsKey(key)
          ? 'Expected ${type.toString()}'
          : 'Required field is missing',
    ));
  }
}

int _compareBundleFiles(BundleFile a, BundleFile b) {
  final byPath = a.path.compareTo(b.path);
  if (byPath != 0) return byPath;
  final bySize = a.size.compareTo(b.size);
  if (bySize != 0) return bySize;
  return a.sha256.compareTo(b.sha256);
}

List<BundleIssue> _sortedIssues(Iterable<BundleIssue> issues) {
  final result = issues.toList()
    ..sort((a, b) {
      final byCode = a.code.name.compareTo(b.code.name);
      if (byCode != 0) return byCode;
      final byPath = a.path.compareTo(b.path);
      if (byPath != 0) return byPath;
      return a.message.compareTo(b.message);
    });
  return List.unmodifiable(result);
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _nullableListEquals<T>(List<T>? a, List<T>? b) =>
    a == null ? b == null : b != null && _listEquals(a, b);
