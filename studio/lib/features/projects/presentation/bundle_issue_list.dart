import 'package:material_ui/material_ui.dart';
import 'package:nexus_studio/features/projects/domain/bundle_importer.dart';

/// Renders bundle [issues] without ever overflowing, even at 360px width and a
/// large text scale. Each issue shows a code chip, the affected path, and the
/// message. Long values wrap and ellipsize; the list is capped at [maxShown]
/// with an "and N more" tail line.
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
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Chip(
              label: Text(issue.code.name),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                issue.path.isEmpty ? '(bundle)' : issue.path,
                softWrap: true,
                overflow: TextOverflow.ellipsis,
                maxLines: 3,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          issue.message,
          softWrap: true,
          overflow: TextOverflow.ellipsis,
          maxLines: 3,
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}
