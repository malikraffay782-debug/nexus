import 'package:material_ui/material_ui.dart';

/// `scene_1_2@2x.png` → 2× readback (native only adds the suffix when the
/// offscreen pbuffer really was used — a fallback stays a plain name).
String _captureLabel(String fileName, bool transparent) {
  final tags = <String>[
    if (transparent) 'transparent background',
    if (fileName.contains('@2x')) '2×',
  ];
  return tags.isEmpty ? fileName : '$fileName (${tags.join(', ')})';
}

/// Post-capture decision dialog: share the screenshot, write it straight to
/// the gallery, or just dismiss. Callbacks are injected so tests (and the
/// stage tab) supply their own channel calls; every button closes the dialog
/// first, then runs the callback.
Future<void> showCaptureResultDialog(
  BuildContext context, {
  required String fileName,
  bool transparent = false,
  required Future<void> Function() onShare,
  required Future<void> Function() onSave,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Screenshot saved'),
      content: Text(_captureLabel(fileName, transparent)),
      actions: [
        TextButton(
          key: const ValueKey('capture-share'),
          onPressed: () {
            Navigator.of(dialogContext).pop();
            onShare();
          },
          child: const Text('Share'),
        ),
        TextButton(
          key: const ValueKey('capture-save'),
          onPressed: () {
            Navigator.of(dialogContext).pop();
            onSave();
          },
          child: const Text('Save to gallery'),
        ),
        TextButton(
          key: const ValueKey('capture-done'),
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('Done'),
        ),
      ],
    ),
  );
}
