import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/projects/application/projects_providers.dart';
import '../../features/projects/data/bundle_staging_cleanup.dart';

/// Runs the best-effort orphan staging sweep exactly once per app launch and
/// renders [child]. It is intentionally not tied to any rebuild so it never
/// re-runs when the project list refreshes, and it silently ignores any
/// failure (cleanup must never block or crash the app).
class AppLaunchGate extends ConsumerStatefulWidget {
  const AppLaunchGate({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AppLaunchGate> createState() => _AppLaunchGateState();
}

class _AppLaunchGateState extends ConsumerState<AppLaunchGate> {
  static bool _stagingCleanupRun = false;

  @override
  void initState() {
    super.initState();
    _runStagingCleanup();
  }

  void _runStagingCleanup() {
    if (_stagingCleanupRun) return;
    _stagingCleanupRun = true;

    // An in-flight import owns any staging dirs right now: skip the sweep.
    if (ref.read(bundleImportActiveProvider)) return;

    final cleanup = ref.read(orphanStagingCleanupProvider);
    ref
        .read(projectRepositoryProvider)
        .rootPath()
        .then((root) => cleanup.cleanup(root))
        .catchError((_) => const OrphanStagingCleanupResult(
              errors: ['staging cleanup failed'],
            ));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
