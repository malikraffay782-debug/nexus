import 'package:material_ui/material_ui.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';

/// Renders bundle [issues] without ever overflowing, even at 360px width and a
/// large text scale. Each issue shows a code chip, the affected path, and the
/// message. Long values wrap and ellipsize; the list is capped at [maxShown]
/// with an "and N more" tail line.

/// Inserts zero-width break opportunities into runs longer than [maxRun]
/// characters so that very long unbreakable tokens (e.g. a 200-character path
/// segment) can wrap instead of overflowing the available width at large text
/// scales. Zero-width spaces are invisible and do not change the displayed text.
String _breakLongRuns(String value, {int maxRun = 8}) {
  if (value.length <= maxRun) return value;
  final buffer = StringBuffer();
  var count = 0;
  for (final rune in value.runes) {
    buffer.writeCharCode(rune);
    if (++count >= maxRun) {
      buffer.write('\u200B');
      count = 0;
    }
  }
  return buffer.toString();
}

class BundleIssueList extends StatelessWidget {
  const BundleIssueList({
    super.key,
    required this.issues,
    this.maxShown = kMaxShownIssues,
  });

  final List<BundleImportIssue> issues;
  final int maxShown;

  static const int kMaxShownIssues = 50;

  @override
  Widget build(BuildContext context) {
    if (issues.isEmpty) {
      return const SizedBox.shrink();
    }
    final shown = issues.length > maxShown
        ? issues.sublist(0, maxShown)
        : issues;
    final remaining = issues.length - shown.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final issue in shown) ...[
          _IssueRow(issue: issue),
          const SizedBox(height: 8),
        ],
        if (remaining > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'and $remaining more issue${remaining == 1 ? '' : 's'}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}

class _IssueRow extends StatelessWidget {
  const _IssueRow({required this.issue});

  final BundleImportIssue issue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The severity chip is laid out on its own line (not beside the path)
        // because the chip can be wide at large text scales; stacking keeps the
        // row from overflowing the available width while the path and message
        // below wrap within the full width.
        Chip(
          label: Text(issue.code.name),
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        const SizedBox(height: 2),
        Text(
          _breakLongRuns(issue.path.isEmpty ? '(bundle)' : issue.path),
          softWrap: true,
          overflow: TextOverflow.ellipsis,
          maxLines: 3,
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 2),
        Text(
          _breakLongRuns(issue.message),
          softWrap: true,
          overflow: TextOverflow.ellipsis,
          maxLines: 3,
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}
