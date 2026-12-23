import 'package:flutter/services.dart';

/// Share-sheet and gallery-save operations for scene screenshots.
///
/// Native side is `ProjectExportPlugin` on `com.nexus/export` — the plugin
/// that already owns the FileProvider and the Android share sheet. Screenshots
/// themselves are produced by `SceneGlController.captureFrame` on the GL
/// channel; this class only acts on the file it returns. Both calls reject
/// any path outside the app's `scene_captures` cache directory natively.
class SceneCaptureActions {
  SceneCaptureActions._();

  static const MethodChannel _channel = MethodChannel('com.nexus/export');

  /// Opens the Android share sheet for the PNG at [path] (image/png).
  /// Throws [PlatformException] (`NO_ACTIVITY` / `BAD_ARGS` / `SHARE_FAILED`).
  static Future<void> shareCapture(String path) =>
      _channel.invokeMethod<void>('shareCapture', {'path': path});

  /// Copies the PNG at [path] into the system gallery (MediaStore,
  /// `Pictures/`). Resolves with the gallery content-uri string.
  /// Throws [PlatformException] (`UNSUPPORTED` below Android 10, `BAD_ARGS`,
  /// `SAVE_FAILED`).
  static Future<String?> saveCaptureToGallery(String path) =>
      _channel.invokeMethod<String>('saveCaptureToGallery', {'path': path});
}
