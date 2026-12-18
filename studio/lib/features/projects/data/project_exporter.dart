import 'package:flutter/services.dart';

import '../domain/project.dart';

class ProjectExportException implements Exception {
  const ProjectExportException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Zips a project folder on the native side and opens the Android share sheet.
class ProjectExporter {
  ProjectExporter._();

  static const MethodChannel _channel = MethodChannel('com.nexus/export');
  static const int maxNameChars = 60;

  /// A file name that is safe on every share target: ASCII letters, digits,
  /// `.`, `_` and `-`. Names with no usable characters (e.g. Hindi-only)
  /// fall back to the project id, which is already validated.
  static String zipFileName(String projectName, String projectId) {
    var base = projectName
        .trim()
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_')
        .replaceAll(RegExp(r'^[._]+|[._]+$'), '');
    if (base.isEmpty) base = projectId;
    if (base.length > maxNameChars) base = base.substring(0, maxNameChars);
    return '$base.zip';
  }

  /// Returns the number of files exported.
  static Future<int> exportAndShare(Project project) async {
    if (!Project.idPattern.hasMatch(project.id)) {
      throw const ProjectExportException('Invalid project id');
    }
    try {
      final count = await _channel.invokeMethod<int>('exportAndShare', {
        'projectPath': project.path,
        'fileName': zipFileName(project.name, project.id),
      });
      return count ?? 0;
    } on PlatformException catch (e) {
      throw ProjectExportException(switch (e.code) {
        'TOO_LARGE' =>
          'Project is too large to export (max 5000 files / 200 MB).',
        _ => e.message ?? 'Export failed',
      });
    } on MissingPluginException {
      throw const ProjectExportException(
          'Export is not available on this platform');
    }
  }
}
