import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../domain/bundle_importer.dart';
import '../domain/bundle_manifest.dart';
import '../domain/bundle_sha256.dart';
import '../domain/project.dart';

typedef StagingWriteHook = Future<void> Function(
    String relativePath, int bytesWritten);
typedef StagingNameGenerator = String Function();

class BundleStagedImportResult extends BundleImportResult {
  BundleStagedImportResult({
    required super.issues,
    super.manifest,
    this.destinationPath,
  });

  final String? destinationPath;
}

class BundleStagedImporter {
  BundleStagedImporter({
    StagingWriteHook? onWriteChunk,
    StagingNameGenerator? stagingNameGenerator,
  })  : _onWriteChunk = onWriteChunk,
        _stagingNameGenerator = stagingNameGenerator ?? _defaultStagingName;

  final StagingWriteHook? _onWriteChunk;
  final StagingNameGenerator _stagingNameGenerator;

  static String _defaultStagingName() {
    final rng = Random.secure();
    final a = rng.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    final b = rng.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return '.import-staging-$a$b';
  }

  Future<BundleStagedImportResult> importBundle({
    required String projectsRoot,
    required BundleArchiveSource source,
    BundleLimits limits = const BundleLimits(),
  }) async {
    final issues = <BundleImportIssue>[];
    Directory? stagingDir;
    var published = false;
    BundleManifest? manifest;

    try {
      final rootDir = Directory(projectsRoot);
      if (await FileSystemEntity.isLink(rootDir.path)) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.stagingFailed,
              path: '',
              message: 'Projects root cannot be a symlink',
            ),
          ],
        );
      }

      if (!await rootDir.exists()) {
        await rootDir.create(recursive: true);
      }
      final rootReal = await rootDir.resolveSymbolicLinks();

      final entries = <BundleArchiveEntry>[];
      await for (final entry in source.openEntries()) {
        entries.add(entry);
      }

      final manifestEntries = entries
          .where((e) => e.path == BundleImportVerifier.manifestFileName)
          .toList(growable: false);
      if (manifestEntries.isEmpty) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.manifestMissing,
              path: BundleImportVerifier.manifestFileName,
              message: 'Bundle manifest entry is missing',
            ),
          ],
        );
      }
      if (manifestEntries.length > 1) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.duplicateEntry,
              path: BundleImportVerifier.manifestFileName,
              message: 'Duplicate bundle manifest entry',
            ),
          ],
        );
      }

      final manifestEntry = manifestEntries.single;
      if (manifestEntry.kind == BundleArchiveEntryKind.symlink) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.symlinkEntry,
              path: BundleImportVerifier.manifestFileName,
              message: 'Manifest entry cannot be a symlink',
            ),
          ],
        );
      }
      if (manifestEntry.kind != BundleArchiveEntryKind.file) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.unsupportedEntryKind,
              path: BundleImportVerifier.manifestFileName,
              message: 'Manifest entry must be a regular file',
            ),
          ],
        );
      }

      final manifestBytes = <int>[];
      await for (final chunk in manifestEntry.openRead()) {
        if (manifestBytes.length + chunk.length >
            BundleImportVerifier.maxManifestBytes) {
          return BundleStagedImportResult(
            issues: const [
              BundleImportIssue(
                code: BundleImportIssueCode.manifestInvalid,
                path: BundleImportVerifier.manifestFileName,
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
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.manifestInvalid,
              path: BundleImportVerifier.manifestFileName,
              message: 'Bundle manifest is not valid JSON',
            ),
          ],
        );
      }
      if (decoded is! Map<String, Object?>) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.manifestInvalid,
              path: BundleImportVerifier.manifestFileName,
              message: 'Bundle manifest must be a JSON object',
            ),
          ],
        );
      }

      final validation = BundleValidator.validateRaw(decoded, limits: limits);
      if (!validation.ok) {
        return BundleStagedImportResult(
          issues: validation.issues.map(
            (issue) => BundleImportIssue(
              code: BundleImportIssueCode.manifestInvalid,
              path: issue.path,
              message: '${issue.code.name}: ${issue.message}',
            ),
          ),
        );
      }

      manifest = BundleManifest.tryFromJson(decoded).manifest;
      if (manifest == null) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.manifestInvalid,
              path: BundleImportVerifier.manifestFileName,
              message: 'Bundle manifest could not be parsed',
            ),
          ],
        );
      }

      final projectId = manifest.projectId;
      if (!Project.idPattern.hasMatch(projectId) ||
          projectId.length > 64 ||
          projectId != projectId.toLowerCase()) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.manifestInvalid,
              path: 'projectId',
              message: 'Invalid project id',
            ),
          ],
          manifest: manifest,
        );
      }

      final destinationPath = p.join(rootReal, projectId);
      if (!p.isWithin(rootReal, destinationPath)) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.invalidEntryPath,
              path: 'projectId',
              message: 'Destination path escaped projects root',
            ),
          ],
          manifest: manifest,
        );
      }

      final destType =
          await FileSystemEntity.type(destinationPath, followLinks: false);
      if (destType != FileSystemEntityType.notFound) {
        return BundleStagedImportResult(
          issues: [
            BundleImportIssue(
              code: BundleImportIssueCode.destinationExists,
              path: projectId,
              message: 'Destination project already exists',
            ),
          ],
          manifest: manifest,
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
      final filesToWrite = <_PendingStageEntry>[];

      for (final entry in entries) {
        final rawPath = entry.path;
        if (rawPath == BundleImportVerifier.manifestFileName) {
          seenEntriesLower.add(rawPath.toLowerCase());
          seenFilesLower.add(rawPath.toLowerCase());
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
          if (BundleValidator.validatePath(normalizedDir) != null) {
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
          if (seenFilesLower.contains(lowerDir) ||
              !ancestorDirsLower.contains(lowerDir)) {
            issues.add(BundleImportIssue(
              code: BundleImportIssueCode.invalidEntryPath,
              path: rawPath,
              message: 'Directory entry is not allowed',
            ));
            continue;
          }
          seenDirsLower.add(lowerDir);
          continue;
        }

        if (BundleValidator.validatePath(rawPath) != null) {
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
        filesToWrite.add(_PendingStageEntry(entry: entry, expected: expected));
      }

      if (issues.isNotEmpty) {
        return BundleStagedImportResult(issues: issues, manifest: manifest);
      }

      final stagingName = _stagingNameGenerator();
      final candidateStaging = Directory(p.join(rootReal, stagingName));
      if (!p.isWithin(rootReal, candidateStaging.path)) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.stagingFailed,
              path: '',
              message: 'Staging path escaped projects root',
            ),
          ],
          manifest: manifest,
        );
      }
      if (await candidateStaging.exists()) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.stagingFailed,
              path: '',
              message: 'Staging directory already exists',
            ),
          ],
          manifest: manifest,
        );
      }

      stagingDir = await candidateStaging.create(recursive: false);
      final stagingReal = await stagingDir.resolveSymbolicLinks();
      if (!p.isWithin(rootReal, stagingReal)) {
        return BundleStagedImportResult(
          issues: const [
            BundleImportIssue(
              code: BundleImportIssueCode.stagingFailed,
              path: '',
              message: 'Resolved staging path escaped projects root',
            ),
          ],
          manifest: manifest,
        );
      }

      var fileCount = 0;
      var totalBytes = 0;

      for (final pending in filesToWrite) {
        fileCount += 1;
        if (fileCount > limits.maxFiles) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.tooManyFiles,
            path: pending.entry.path,
            message: 'Bundle exceeds maximum allowed file count',
          ));
          return BundleStagedImportResult(issues: issues, manifest: manifest);
        }

        final targetPath =
            p.joinAll([stagingReal, ...pending.entry.path.split('/')]);
        if (!p.isWithin(stagingReal, targetPath)) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.invalidEntryPath,
            path: pending.entry.path,
            message: 'Resolved write path escaped staging directory',
          ));
          return BundleStagedImportResult(issues: issues, manifest: manifest);
        }

        final targetFile = File(targetPath);
        await targetFile.parent.create(recursive: true);

        final sink = targetFile.openWrite();
        final hasher = Sha256Sink();
        var entryBytes = 0;
        var entryTooLarge = false;

        try {
          await for (final chunk in pending.entry.openRead()) {
            final remainingBundle = limits.maxBytes - totalBytes;
            if (chunk.length > remainingBundle) {
              issues.add(BundleImportIssue(
                code: BundleImportIssueCode.tooManyBytes,
                path: pending.entry.path,
                message: 'Bundle exceeds maximum allowed byte count',
              ));
              return BundleStagedImportResult(
                issues: issues,
                manifest: manifest,
              );
            }
            if (entryBytes + chunk.length > pending.expected.size) {
              entryTooLarge = true;
              break;
            }
            hasher.add(chunk);
            sink.add(chunk);
            entryBytes += chunk.length;
            totalBytes += chunk.length;
            final onWriteChunk = _onWriteChunk;
            if (onWriteChunk != null) {
              await onWriteChunk(pending.entry.path, entryBytes);
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (entryTooLarge || entryBytes != pending.expected.size) {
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
          verifiedFilesLower.add(pending.expected.path.toLowerCase());
          continue;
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

      if (issues.isNotEmpty) {
        return BundleStagedImportResult(issues: issues, manifest: manifest);
      }

      final manifestTarget =
          p.join(stagingReal, BundleImportVerifier.manifestFileName);
      await File(manifestTarget).writeAsBytes(manifestBytes, flush: true);

      final recheckType =
          await FileSystemEntity.type(destinationPath, followLinks: false);
      if (recheckType != FileSystemEntityType.notFound) {
        return BundleStagedImportResult(
          issues: [
            BundleImportIssue(
              code: BundleImportIssueCode.destinationExists,
              path: projectId,
              message: 'Destination project already exists',
            ),
          ],
          manifest: manifest,
        );
      }

      await stagingDir.rename(destinationPath);
      published = true;
      return BundleStagedImportResult(
        issues: const [],
        manifest: manifest,
        destinationPath: destinationPath,
      );
    } on FileSystemException catch (error) {
      issues.add(BundleImportIssue(
        code: stagingDir == null
            ? BundleImportIssueCode.ioError
            : BundleImportIssueCode.publishFailed,
        path: error.path ?? '',
        message: error.message,
      ));
      return BundleStagedImportResult(issues: issues, manifest: manifest);
    } catch (error) {
      issues.add(BundleImportIssue(
        code: BundleImportIssueCode.ioError,
        path: '',
        message: error.toString(),
      ));
      return BundleStagedImportResult(issues: issues, manifest: manifest);
    } finally {
      if (!published && stagingDir != null) {
        try {
          if (await stagingDir.exists()) {
            await stagingDir.delete(recursive: true);
          }
        } catch (cleanupError) {
          issues.add(BundleImportIssue(
            code: BundleImportIssueCode.stagingFailed,
            path: stagingDir.path,
            message: 'Failed to clean up staging directory: $cleanupError',
          ));
        }
      }
    }
  }
}

class _PendingStageEntry {
  const _PendingStageEntry({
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
