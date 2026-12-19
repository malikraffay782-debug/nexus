import 'package:flutter/services.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';

/// Channel name shared with the native `ProjectExportPlugin` Kotlin side.
const String kBundleChannelName = 'com.nexus/export';

const String kMethodExportBundle = 'exportBundle';
const String kMethodImportBundle = 'importBundle';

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

/// Hard ceiling on parsed issues so a malformed/hostile payload can never
/// make the UI allocate unbounded memory.
const int kMaxBundleIssues = 256;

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
    this.skippedSymlinks = 0,
  });

  final bool ok;
  final List<BundleImportIssue> issues;
  final String? outputPath;
  final String? projectId;
  final int? filesCount;
  final int skippedSymlinks;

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
  });

  final String zipPath;
  final String projectsRoot;

  Map<String, Object?> toArguments() => <String, Object?>{
        kArgZipPath: zipPath,
        kArgProjectsRoot: projectsRoot,
      };
}

abstract class BundleService {
  Future<BundleOperationResult> exportBundle(ExportBundleRequest request);
  Future<BundleOperationResult> importBundle(ImportBundleRequest request);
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

  Future<BundleOperationResult> _invoke(
    String method,
    Map<String, Object?> arguments,
  ) async {
    try {
      final response =
          await _channel.invokeMethod<Object?>(method, arguments);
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
    final projectId = _asString(response[kArgProjectId]);
    final filesCount = _asInt(response[kArgFilesCount]);
    final skipped = _skippedCount(response[kArgSkippedSymlinks]);

    return BundleOperationResult(
      ok: rawOk,
      issues: issues,
      outputPath: outputPath,
      projectId: projectId,
      filesCount: filesCount,
      skippedSymlinks: skipped,
    );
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
        issues: const [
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
