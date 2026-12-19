import 'dart:convert';

import 'bundle_manifest.dart';
import 'bundle_sha256.dart';

enum BundleArchiveEntryKind {
  file,
  directory,
  symlink,
  other,
}

abstract class BundleArchiveEntry {
  String get path;
  BundleArchiveEntryKind get kind;
  int get declaredSize;
  Stream<List<int>> openRead();
}

abstract class BundleArchiveSource {
  Stream<BundleArchiveEntry> openEntries();
}

class InMemoryBundleArchiveEntry implements BundleArchiveEntry {
  InMemoryBundleArchiveEntry({
    required this.path,
    this.kind = BundleArchiveEntryKind.file,
    int? declaredSize,
    List<int>? bytes,
    Stream<List<int>> Function()? streamFactory,
  })  : _bytes = bytes,
        _streamFactory = streamFactory,
        declaredSize = declaredSize ?? (bytes?.length ?? 0);

  @override
  final String path;

  @override
  final BundleArchiveEntryKind kind;

  @override
  final int declaredSize;

  final List<int>? _bytes;
  final Stream<List<int>> Function()? _streamFactory;

  @override
  Stream<List<int>> openRead() {
    final factory = _streamFactory;
    if (factory != null) return factory();
    final data = _bytes;
    if (data == null) return const Stream<List<int>>.empty();
    return Stream<List<int>>.value(data);
  }
}

class InMemoryBundleArchiveSource implements BundleArchiveSource {
  InMemoryBundleArchiveSource(Iterable<BundleArchiveEntry> entries)
      : _entries = List<BundleArchiveEntry>.unmodifiable(entries);

  final List<BundleArchiveEntry> _entries;

  @override
  Stream<BundleArchiveEntry> openEntries() =>
      Stream<BundleArchiveEntry>.fromIterable(_entries);
}

enum BundleImportIssueCode {
  manifestMissing,
  manifestInvalid,
  missingFile,
  extraFile,
  duplicateEntry,
  invalidEntryPath,
  symlinkEntry,
  unsupportedEntryKind,
  sizeMismatch,
  sha256Mismatch,
  tooManyFiles,
  tooManyBytes,
  destinationExists,
  stagingFailed,
  publishFailed,
  ioError,
}

class BundleImportIssue {
  const BundleImportIssue({
    required this.code,
    required this.path,
    required this.message,
  });

  final BundleImportIssueCode code;
  final String path;
  final String message;

  @override
  bool operator ==(Object other) =>
      other is BundleImportIssue &&
      code == other.code &&
      path == other.path &&
      message == other.message;

  @override
  int get hashCode => Object.hash(code, path, message);
}

class BundleImportResult {
  BundleImportResult({
    required Iterable<BundleImportIssue> issues,
    this.manifest,
  }) : issues = _sortedIssues(issues);

  final List<BundleImportIssue> issues;
  final BundleManifest? manifest;

  bool get ok => issues.isEmpty;
}

class BundleImportVerifier {
  const BundleImportVerifier._();

  static const String manifestFileName = 'bundle.manifest.json';
  static const int maxManifestBytes = 1024 * 1024;

  static Future<BundleImportResult> verify(
    BundleArchiveSource source, {
    BundleLimits limits = const BundleLimits(),
  }) async {
    final issues = <BundleImportIssue>[];
    try {
      final entries = <BundleArchiveEntry>[];
      await for (final entry in source.openEntries()) {
        entries.add(entry);
      }

      final manifestEntries = <BundleArchiveEntry>[];
      for (final entry in entries) {
        if (entry.path == manifestFileName) {
          manifestEntries.add(entry);
        }
      }

      if (manifestEntries.isEmpty) {
        return BundleImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.manifestMissing,
              path: manifestFileName,
              message: 'Bundle manifest entry is missing',
            ),
          ],
        );
      }

      if (manifestEntries.length > 1) {
        return BundleImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.duplicateEntry,
              path: manifestFileName,
              message: 'Duplicate bundle manifest entry',
            ),
          ],
        );
      }

      final manifestEntry = manifestEntries.single;
      if (manifestEntry.kind == BundleArchiveEntryKind.symlink) {
        return BundleImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.symlinkEntry,
              path: manifestFileName,
              message: 'Manifest entry cannot be a symlink',
            ),
          ],
        );
      }
      if (manifestEntry.kind != BundleArchiveEntryKind.file) {
        return BundleImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.unsupportedEntryKind,
              path: manifestFileName,
              message: 'Manifest entry must be a regular file',
            ),
          ],
        );
      }

      final manifestBytes = <int>[];
      await for (final chunk in manifestEntry.openRead()) {
        if (manifestBytes.length + chunk.length > maxManifestBytes) {
          return BundleImportResult(
            issues: const [
              BundleImportIssue(
                code: BundleImportIssueCode.manifestInvalid,
                path: manifestFileName,
                message: 'Bundle manifest exceeds maximum allowed size',
              ),
            ],
          );
        }
        manifestBytes.addAll(chunk);
      }

      final Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(manifestBytes));
      } catch (_) {
        return BundleImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.manifestInvalid,
              path: manifestFileName,
              message: 'Bundle manifest is not valid JSON',
            ),
          ],
        );
      }

      if (decoded is! Map<String, Object?>) {
        return BundleImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.manifestInvalid,
              path: manifestFileName,
              message: 'Bundle manifest must be a JSON object',
            ),
          ],
        );
      }

      final validation = BundleValidator.validateRaw(decoded, limits: limits);
      if (!validation.ok) {
        return BundleImportResult(
          issues: validation.issues.map(
            (issue) => BundleImportIssue(
              code: BundleImportIssueCode.manifestInvalid,
              path: issue.path,
              message: '${issue.code.name}: ${issue.message}',
            ),
          ),
        );
      }

      final parsed = BundleManifest.tryFromJson(decoded);
      final manifest = parsed.manifest;
      if (manifest == null) {
        return BundleImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.manifestInvalid,
              path: manifestFileName,
              message: 'Bundle manifest could not be parsed',
            ),
          ],
        );
      }

      final manifestFilesByLower = <String, BundleFile>{};
      final ancestorDirsLower = <String>{};
      for (final file in manifest.files) {
        final lower = file.path.toLowerCase();
        manifestFilesByLower[lower] = file;
        final parts = lower.split('/');
        for (var i = 1; i < parts.length; i++) {
          ancestorDirsLower.add(parts.sublist(0, i).join('/'));
        }
      }

      final seenEntriesLower = <String>{};
      final seenFilesLower = <String>{};
      final seenDirsLower = <String>{};
      final verifiedFilesLower = <String>{};
      final filesToRead = <_PendingFileEntry>[];

      for (final entry in entries) {
        final rawPath = entry.path;
        if (rawPath == manifestFileName) {
          seenEntriesLower.add(manifestFileName.toLowerCase());
          seenFilesLower.add(manifestFileName.toLowerCase());
          continue;
        }

        if (entry.kind == BundleArchiveEntryKind.symlink) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.symlinkEntry,
            path: rawPath,
            message: 'Symlink entries are not allowed',
          ));
          continue;
        }
        if (entry.kind == BundleArchiveEntryKind.other) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.unsupportedEntryKind,
            path: rawPath,
            message: 'Unsupported archive entry kind',
          ));
          continue;
        }

        if (entry.kind == BundleArchiveEntryKind.directory) {
          final normalizedDir = rawPath.endsWith('/')
              ? rawPath.substring(0, rawPath.length - 1)
              : rawPath;
          final pathIssue = BundleValidator.validatePath(normalizedDir);
          if (pathIssue != null) {
            issues.add(BundleImportIssue(
              code: BundleImportIssueCode.invalidEntryPath,
              path: rawPath,
              message: 'Directory path is not safe',
            ));
            continue;
          }
          final lowerDir = normalizedDir.toLowerCase();
          if (!seenEntriesLower.add(lowerDir)) {
            issues.add(BundleImportIssue(
              code: BundleImportIssueCode.duplicateEntry,
              path: rawPath,
              message: 'Duplicate or case-colliding archive entry',
            ));
            continue;
          }
          if (seenFilesLower.contains(lowerDir)) {
            issues.add(BundleImportIssue(
              code: BundleImportIssueCode.invalidEntryPath,
              path: rawPath,
              message: 'Directory conflicts with an existing file entry',
            ));
            continue;
          }
          if (!ancestorDirsLower.contains(lowerDir)) {
            issues.add(BundleImportIssue(
              code: BundleImportIssueCode.invalidEntryPath,
              path: rawPath,
              message:
                  'Directory entry is not an ancestor of any manifest file',
            ));
            continue;
          }
          seenDirsLower.add(lowerDir);
          continue;
        }

        final pathIssue = BundleValidator.validatePath(rawPath);
        if (pathIssue != null) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.invalidEntryPath,
            path: rawPath,
            message: 'Entry path is not safe',
          ));
          continue;
        }

        final lowerPath = rawPath.toLowerCase();
        if (!seenEntriesLower.add(lowerPath)) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.duplicateEntry,
            path: rawPath,
            message: 'Duplicate or case-colliding archive entry',
          ));
          continue;
        }

        if (seenDirsLower.contains(lowerPath) ||
            _hasAncestorIn(lowerPath, seenFilesLower)) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.invalidEntryPath,
            path: rawPath,
            message: 'File conflicts with a directory entry',
          ));
          continue;
        }

        seenFilesLower.add(lowerPath);
        final expected = manifestFilesByLower[lowerPath];
        if (expected == null) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.extraFile,
            path: rawPath,
            message: 'Archive entry is not listed in the manifest',
          ));
          continue;
        }

        filesToRead.add(_PendingFileEntry(entry: entry, expected: expected));
      }

      var fileCount = 0;
      var totalBytes = 0;

      for (final pending in filesToRead) {
        fileCount += 1;
        if (fileCount > limits.maxFiles) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.tooManyFiles,
            path: pending.entry.path,
            message: 'Bundle exceeds maximum allowed file count',
          ));
          return BundleImportResult(issues: issues, manifest: manifest);
        }

        final hasher = Sha256Sink();
        var entryBytes = 0;
        final maxEntryBytes = pending.expected.size;
        var entryTooLarge = false;

        await for (final chunk in pending.entry.openRead()) {
          final remainingBundle = limits.maxBytes - totalBytes;
          if (chunk.length > remainingBundle) {
            issues.add(BundleImportIssue(
              code: BundleImportIssueCode.tooManyBytes,
              path: pending.entry.path,
              message: 'Bundle exceeds maximum allowed byte count',
            ));
            return BundleImportResult(issues: issues, manifest: manifest);
          }

          if (entryBytes + chunk.length > maxEntryBytes) {
            entryTooLarge = true;
            break;
          }

          hasher.add(chunk);
          entryBytes += chunk.length;
          totalBytes += chunk.length;
        }

        if (entryTooLarge || entryBytes != maxEntryBytes) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.sizeMismatch,
            path: pending.entry.path,
            message: 'Streamed byte count does not match manifest size',
          ));
          verifiedFilesLower.add(pending.expected.path.toLowerCase());
          continue;
        }

        final digest = hasher.digestHex();
        if (digest != pending.expected.sha256) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.sha256Mismatch,
            path: pending.entry.path,
            message: 'SHA-256 digest does not match manifest',
          ));
        }
        verifiedFilesLower.add(pending.expected.path.toLowerCase());
      }

      for (final file in manifest.files) {
        if (!verifiedFilesLower.contains(file.path.toLowerCase())) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.missingFile,
            path: file.path,
            message: 'Manifest file is missing from archive',
          ));
        }
      }

      return BundleImportResult(issues: issues, manifest: manifest);
    } catch (error) {
      issues.add(BundleImportIssue(
        code: BundleImportIssueCode.ioError,
        path: '',
        message: error.toString(),
      ));
      return BundleImportResult(issues: issues);
    }
  }
}

class _PendingFileEntry {
  const _PendingFileEntry({
    required this.entry,
    required this.expected,
  });

  final BundleArchiveEntry entry;
  final BundleFile expected;
}

bool _hasAncestorIn(String lowerPath, Set<String> files) {
  final parts = lowerPath.split('/');
  for (var i = 1; i < parts.length; i++) {
    if (files.contains(parts.sublist(0, i).join('/'))) {
      return true;
    }
  }
  return false;
}

List<BundleImportIssue> _sortedIssues(Iterable<BundleImportIssue> issues) {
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
