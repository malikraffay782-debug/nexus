import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_sync_scheduler.dart';

void main() {
  test('coalesces in-flight changes and runs the latest state afterward',
      () async {
    final scheduler = SceneGlSyncScheduler();
    final entered = Completer<void>();
    final release = Completer<void>();
    final applied = <int>[];

    final first = scheduler.schedule(() async {
      applied.add(1);
      entered.complete();
      await release.future;
    });
    await entered.future;

    await scheduler.schedule(() async {
      applied.add(2);
    });
    await scheduler.schedule(() async {
      applied.add(3);
    });
    expect(applied, [1]);

    release.complete();
    await first;
    expect(applied, [1, 3]);
  });

  test('does not retain a stale queued operation after draining', () async {
    final scheduler = SceneGlSyncScheduler();
    final applied = <int>[];

    await scheduler.schedule(() async {
      applied.add(1);
    });
    await scheduler.schedule(() async {
      applied.add(2);
    });

    expect(applied, [1, 2]);
  });
}
