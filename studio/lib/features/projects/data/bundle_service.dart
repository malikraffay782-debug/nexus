import 'package:flutter/services.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';

/// Channel name shared with the native `ProjectExportPlugin` Kotlin side.
const String kBundleChannelName = 'com.nexus/export';

const String kMethodExportBundle = 'exportBundle';
const String kMethodImportBundle = 'importBundle';

/// Phase 4 dry run: validates a bundle without publishing anything.
const String kMethodInspectBundle = 'inspectBundle';

/// P4 open-with: one-shot pull of a pending `.nexusbundle` intake path.
const String kMethodTakePendingBundleOpen = 'takePendingBundle';

/// P4 open-with: native -> Dart push after a VIEW intent finishes copying.
const String kEventBundleOpen = 'onBundleOpen';

/// Shared wire for P4 open-with (same channel as the bundle operations).
const MethodChannel kBundleOpenChannel = MethodChannel(kBundleChannelName);

/// A `.nexusbundle` file staged by the native open-with intake.
///
/// Reaching this point NEVER imports or runs anything: the path is only
/// prefilled into the existing user-confirmed import sheet.
class BundleOpenPending {
  const BundleOpenPending({required this.path, this.name});

  final String path;
  final String? name;

  static BundleOpenPending? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final path = raw['path'];
    if (path is! String || path.isEmpty) return null;
    final name = raw['name'];
    return BundleOpenPending(path: path, name: name is String ? name : null);
  }
}

/// Pulls (and consumes) a pending open-with path; null when there is none
/// or the platform channel is unavailable (e.g. unit tests).
Future<BundleOpenPending?> takeBundleOpenPending() async {
  try {
    final raw = await kBundleOpenChannel
        .invokeMethod<Object?>(kMethodTakePendingBundleOpen);
    return BundleOpenPending.tryParse(raw);
  } catch (_) {
    return null;
  }
}

/// Registers the native [kEventBundleOpen] push handler (replaces any
/// previous handler on this channel — the open-with listener owns it).
void setBundleOpenHandler(void Function(BundleOpenPending pending) onOpen) {
  kBundleOpenChannel.setMethodCallHandler((call) async {
    if (call.method != kEventBundleOpen) return null;
    final pending = BundleOpenPending.tryParse(call.arguments);
    if (pending != null) onOpen(pending);
    return null;
  });
}

const String kArgOk = 'ok';
const String kArgIssues = 'issues';
const String kArgCode = 'code';
const String kArgPath = 'path';
const String kArgMessage = 'message';
const String kArgOutputPath = 'outputPath';
const String kArgProjectId = 'projectId';
const String kArgFilesCount = 'filesCount';
const String kArgSkippedSymlinks = 'skippedSymlinks';

const String kArgProjectPath = 'projectPath';
const String kArgEntryPoint = 'entryPoint';
const String kArgLanguage = 'language';
const String kArgPackages = 'packages';
const String kArgZipPath = 'zipPath';
const String kArgProjectsRoot = 'projectsRoot';
const String kArgOnConflict = 'onConflict';
const String kArgConflict = 'conflict';
const String kArgManifest = 'manifest';
const String kArgFileCount = 'fileCount';

/// Top-level package NAME list in native import/inspect replies.
const String kArgPackageNames = 'packageNames';

/// Mirrors the native `BundleLimits.maxPackages` ceiling so a hostile or
/// broken reply can never grow the success view without bound.
const int kMaxPackageNames = 256;

/// Hard ceiling on parsed issues so a malformed/hostile payload can never
/// make the UI allocate unbounded native or parsed memory.
const int kMaxBundleIssues = 256;

/// What `importBundle` does when the destination project already exists.
///
/// The [name] doubles as the channel wire value, so the native
/// `ProjectExportPlugin` sees exactly `fail` / `skip` / `overwrite` /
/// `rename`. [fail] is the historical default: absent or `fail` keeps the
/// pre-Phase-4 behaviour byte-for-byte.
enum BundleConflictPolicy {
  fail,
  skip,
  overwrite,
  rename;

  /// Parses a wire value; unknown strings become null (never throw).
  static BundleConflictPolicy? tryParse(String? raw) {
    for (final value in BundleConflictPolicy.values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// Structured result of a native bundle export or import operation.
///
/// Never throws: transport failures and malformed payloads are folded into a
/// single [BundleImportIssueCode.ioError] issue so callers stay crash-free.
class BundleOperationResult {
  const BundleOperationResult({
    required this.ok,
    required this.issues,
    this.outputPath,
    this.projectId,
    this.filesCount,
    this.entryPoint,
    this.language,
    this.packageCount,
    this.packageNames = const [],
    this.skippedSymlinks = 0,
    this.conflict,
  });

  final bool ok;
  final List<BundleImportIssue> issues;
  final String? outputPath;
  final String? projectId;
  final int? filesCount;

  /// Manifest summary fields for the import preview — null when the reply
  /// carried no manifest (old native builds, or validation failed early).
  final String? entryPoint;
  final String? language;
  final int? packageCount;

  /// Package names from the manifest (native reply), in manifest order.
  /// Empty when the bundle declares none or the reply carried none.
  /// Never auto-installed — only offered through the manual installer.
  final List<String> packageNames;

  final int skippedSymlinks;

  /// Which conflict policy acted, when one did — `skip`, `overwrite`, or
  /// `rename` (native reports it additively; null on plain imports, on
  /// failures, and on native builds that predate the key).
  final BundleConflictPolicy? conflict;

  int get totalIssues => issues.length;
}

class ExportBundleRequest {
  const ExportBundleRequest({
    required this.projectPath,
    required this.outputPath,
    required this.projectId,
    required this.entryPoint,
    required this.language,
    this.packages,
  });

  final String projectPath;
  final String outputPath;
  final String projectId;
  final String entryPoint;
  final String language;
  final List<String>? packages;

  Map<String, Object?> toArguments() {
    final args = <String, Object?>{
      kArgProjectPath: projectPath,
      kArgOutputPath: outputPath,
      kArgProjectId: projectId,
      kArgEntryPoint: entryPoint,
      kArgLanguage: language,
    };
    if (packages != null && packages!.isNotEmpty) {
      args[kArgPackages] = List<String>.unmodifiable(packages!);
    }
    return args;
  }
}

class ImportBundleRequest {
  const ImportBundleRequest({
    required this.zipPath,
    required this.projectsRoot,
    this.onConflict = BundleConflictPolicy.fail,
  });

  final String zipPath;
  final String projectsRoot;

  /// Always sent (native treats an absent key as `fail`, so both spellings
  /// are backward-compatible with older native builds).
  final BundleConflictPolicy onConflict;

  Map<String, Object?> toArguments() => <String, Object?>{
        kArgZipPath: zipPath,
        kArgProjectsRoot: projectsRoot,
        kArgOnConflict: onConflict.name,
      };
}

abstract class BundleService {
  Future<BundleOperationResult> exportBundle(ExportBundleRequest request);
  Future<BundleOperationResult> importBundle(ImportBundleRequest request);

  /// Dry-run validation of a bundle: same reply shape as [importBundle]
  /// (manifest summary included), but nothing is written to disk and no
  /// conflict policy acts. Used by the import sheet's preview.
  Future<BundleOperationResult> inspectBundle(ImportBundleRequest request);
}

/// Default [BundleService] backed by the `com.nexus/export` [MethodChannel].
///
/// The channel can be injected for tests; the public constructor defaults to
/// the production channel so widgets never construct it directly.
class MethodChannelBundleService implements BundleService {
  const MethodChannelBundleService([MethodChannel? channel])
      : _channel = channel ?? const MethodChannel(kBundleChannelName);

  final MethodChannel _channel;

  @override
  Future<BundleOperationResult> exportBundle(ExportBundleRequest request) =>
      _invoke(kMethodExportBundle, request.toArguments());

  @override
  Future<BundleOperationResult> importBundle(ImportBundleRequest request) =>
      _invoke(kMethodImportBundle, request.toArguments());

  /// The dry-run handler reads only `zipPath`/`projectsRoot`; a conflict
  /// policy would be meaningless (nothing is published), so it is not sent.
  @override
  Future<BundleOperationResult> inspectBundle(ImportBundleRequest request) =>
      _invoke(kMethodInspectBundle, <String, Object?>{
        kArgZipPath: request.zipPath,
        kArgProjectsRoot: request.projectsRoot,
      });

  Future<BundleOperationResult> _invoke(
    String method,
    Map<String, Object?> arguments,
  ) async {
    try {
      final response = await _channel.invokeMethod<Object?>(method, arguments);
      return _parseResponse(response);
    } on PlatformException {
      return _ioError('Platform error during bundle operation');
    } on MissingPluginException {
      return _ioError('Bundle support is not available on this platform');
    } catch (_) {
      return _ioError('Unexpected error during bundle operation');
    }
  }

  BundleOperationResult _parseResponse(Object? response) {
    if (response is! Map<Object?, Object?>) {
      return _ioError('Malformed bundle response');
    }

    final rawOk = response[kArgOk];
    if (rawOk is! bool) {
      return _ioError('Malformed bundle response');
    }

    final issues = _parseIssues(response[kArgIssues]);

    // Contradictory payloads are never trusted: a success with issues, or a
    // failure with no detail, is treated as a hard failure.
    if (rawOk && issues.isNotEmpty) {
      return BundleOperationResult(
        ok: false,
        issues: <BundleImportIssue>[
          ...issues,
          const BundleImportIssue(
            code: BundleImportIssueCode.ioError,
            path: '',
            message: 'Inconsistent bundle result',
          ),
        ],
      );
    }
    if (!rawOk && issues.isEmpty) {
      return _ioError('Bundle operation failed with no details');
    }

    final outputPath = _asString(response[kArgOutputPath]);
    final manifest = response[kArgManifest] is Map<Object?, Object?>
        ? response[kArgManifest] as Map<Object?, Object?>
        : null;
    // Native nests identity under `manifest` (Phase 4); older replies never
    // carried it at all, so every fallback is a graceful null.
    final projectId = _asString(response[kArgProjectId]) ??
        (manifest == null ? null : _asString(manifest[kArgProjectId]));
    final filesCount = _asInt(response[kArgFilesCount]) ??
        (manifest == null ? null : _asInt(manifest[kArgFileCount]));
    final skipped = _skippedCount(response[kArgSkippedSymlinks]);
    final conflict =
        BundleConflictPolicy.tryParse(_asString(response[kArgConflict]));
    // Preview extras live only under the Phase-4 manifest; absent manifest
    // (or old native) leaves every one of them null.
    final entryPoint =
        manifest == null ? null : _asString(manifest[kArgEntryPoint]);
    final language =
        manifest == null ? null : _asString(manifest[kArgLanguage]);
    // Package names: top-level key first (new native), then the nested
    // manifest summary (older native). Invalid entries are dropped.
    final packageNames = _parsePackageNames(response[kArgPackageNames]) ??
        (manifest == null
            ? null
            : _parsePackageNames(manifest[kArgPackages])) ??
        const <String>[];
    var packageCount = manifest == null
        ? null
        : (manifest[kArgPackages] is List
            ? (manifest[kArgPackages] as List).length
            : null);
    if (packageCount == null && packageNames.isNotEmpty) {
      packageCount = packageNames.length;
    }

    return BundleOperationResult(
      ok: rawOk,
      issues: issues,
      outputPath: outputPath,
      projectId: projectId,
      filesCount: filesCount,
      entryPoint: entryPoint,
      language: language,
      packageCount: packageCount,
      packageNames: packageNames,
      skippedSymlinks: skipped,
      conflict: conflict,
    );
  }

  /// null = key absent (caller falls back); otherwise a filtered list:
  /// non-strings, blanks and over-long names are dropped, capped at
  /// [kMaxPackageNames]. Never throws.
  List<String>? _parsePackageNames(Object? raw) {
    if (raw == null || raw is! List) return null;
    final out = <String>[];
    for (final entry in raw) {
      if (entry is! String) continue;
      final name = entry.trim();
      if (name.isEmpty || name.length > 128) continue;
      out.add(name);
      if (out.length >= kMaxPackageNames) break;
    }
    return out;
  }

  List<BundleImportIssue> _parseIssues(Object? rawIssues) {
    if (rawIssues == null) return const [];
    if (rawIssues is! List) {
      return const [
        BundleImportIssue(
          code: BundleImportIssueCode.ioError,
          path: '',
          message: 'Malformed bundle issue list',
        ),
      ];
    }
    if (rawIssues.length > kMaxBundleIssues) {
      return const [
        BundleImportIssue(
          code: BundleImportIssueCode.ioError,
          path: '',
          message: 'Too many bundle issues reported',
        ),
      ];
    }

    final issues = <BundleImportIssue>[];
    for (final raw in rawIssues) {
      final issue = _parseIssue(raw);
      if (issue != null) issues.add(issue);
    }
    issues.sort(_compareIssues);
    return List.unmodifiable(issues);
  }

  BundleImportIssue? _parseIssue(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final code = _parseCode(raw[kArgCode]);
    final path = _asString(raw[kArgPath]) ?? '';
    final message = _asString(raw[kArgMessage]) ?? '';
    if (code == null) {
      return const BundleImportIssue(
        code: BundleImportIssueCode.ioError,
        path: '',
        message: 'Unknown bundle issue code',
      );
    }
    return BundleImportIssue(code: code, path: path, message: message);
  }

  BundleImportIssueCode? _parseCode(Object? rawCode) {
    if (rawCode is! String || rawCode.isEmpty) return null;
    for (final value in BundleImportIssueCode.values) {
      if (value.name == rawCode) return value;
    }
    return null;
  }

  int _skippedCount(Object? value) {
    if (value is List) return value.length;
    final n = _asInt(value);
    return n ?? 0;
  }

  int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return null;
  }

  String? _asString(Object? value) {
    if (value == null) return null;
    return value.toString();
  }

  BundleOperationResult _ioError(String message) => BundleOperationResult(
        ok: false,
        issues: [
          BundleImportIssue(
            code: BundleImportIssueCode.ioError,
            path: '',
            message: message,
          ),
        ],
      );
}

int _compareIssues(BundleImportIssue a, BundleImportIssue b) {
  final byCode = a.code.name.compareTo(b.code.name);
  if (byCode != 0) return byCode;
  final byPath = a.path.compareTo(b.path);
  if (byPath != 0) return byPath;
  return a.message.compareTo(b.message);
}
