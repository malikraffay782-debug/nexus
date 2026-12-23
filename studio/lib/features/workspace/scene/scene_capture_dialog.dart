import 'package:material_ui/material_ui.dart';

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
      content:
          Text(transparent ? '$fileName (transparent background)' : fileName),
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
