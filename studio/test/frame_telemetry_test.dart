import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_budget.dart';

void main() {
  group('FrameTelemetry.record/take', () {
    test('first tick only arms the clock — no sample yet', () {
      final t = FrameTelemetry();
      expect(t.record(1000000), isFalse);
      final snap = t.take();
      expect(snap.frames, 0);
      expect(snap.avgMicros, 0);
      expect(snap.maxMicros, 0);
      expect(snap.level, FrameBudgetLevel.ok);
    });

    test('aggregates frames, mean and max over the window', () {
      final t = FrameTelemetry();
      t.record(0); // arms
      t.record(10000); // dt 10000
      t.record(30000); // dt 20000
      t.record(60000); // dt 30000
      final snap = t.take();
      expect(snap.frames, 3);
      expect(snap.avgMicros, 20000);
      expect(snap.maxMicros, 30000);
    });

    test('take resets the window', () {
      final t = FrameTelemetry();
      t.record(0);
      t.record(10000);
      expect(t.take().frames, 1);
      expect(t.take().frames, 0);
      // Clock stays armed: next tick samples against the old timestamp.
      t.record(25000);
      final snap = t.take();
      expect(snap.frames, 1);
      expect(snap.maxMicros, 15000);
    });

    test('non-monotonic timestamps clamp to a zero dt', () {
      final t = FrameTelemetry();
      t.record(10000);
      t.record(5000); // clock jumped backwards
      final snap = t.take();
      expect(snap.frames, 1);
      expect(snap.avgMicros, 0);
      expect(snap.maxMicros, 0);
    });

    test('reset re-arms and clears aggregates', () {
      final t = FrameTelemetry();
      t.record(0);
      t.record(50000);
      t.reset();
      expect(t.record(9000), isFalse, reason: 'fresh session arms again');
      expect(t.take().frames, 0);
    });
  });

  group('threshold logic', () {
    FrameTelemetrySnapshot snap(int avg, int max) => FrameTelemetrySnapshot(
          frames: 2,
          avgMicros: avg,
          maxMicros: max,
        );

    test('average just below soft stays ok', () {
      expect(snap(FrameTelemetry.softFrameMicros - 1, 30000).level,
          FrameBudgetLevel.ok);
    });

    test('average at soft warns', () {
      expect(snap(FrameTelemetry.softFrameMicros, 34000).level,
          FrameBudgetLevel.soft);
    });

    test('average at hard escalates', () {
      expect(snap(FrameTelemetry.hardFrameMicros, 70000).level,
          FrameBudgetLevel.hard);
    });

    test('hard outranks a concurrent spike', () {
      expect(
        snap(FrameTelemetry.hardFrameMicros + 5000,
                FrameTelemetry.spikeFrameMicros + 50000)
            .level,
        FrameBudgetLevel.hard,
      );
    });

    test('a lone hitch flags soft even with a healthy average', () {
      final s = snap(14000, FrameTelemetry.spikeFrameMicros);
      expect(s.isSpike, isTrue);
      expect(s.level, FrameBudgetLevel.soft);
    });

    test('healthy window is ok and not a spike', () {
      final s = snap(14000, 16000);
      expect(s.isSpike, isFalse);
      expect(s.level, FrameBudgetLevel.ok);
    });
  });

  group('frameMessage', () {
    FrameTelemetrySnapshot snap(int avg, int max) => FrameTelemetrySnapshot(
          frames: 2,
          avgMicros: avg,
          maxMicros: max,
        );

    test('ok shows plain milliseconds', () {
      expect(SceneBudget.frameMessage(snap(14000, 16000)), '14 ms');
    });

    test('ok with a hitch shows the marker', () {
      expect(
        SceneBudget.frameMessage(snap(14000, 120000)),
        '14 ms · hitch',
      );
    });

    test('soft and hard get their markers', () {
      expect(SceneBudget.frameMessage(snap(40000, 45000)), '40 ms · slow');
      expect(
        SceneBudget.frameMessage(snap(80000, 90000)),
        '80 ms · too slow',
      );
    });

    test('empty window renders zero', () {
      expect(
        SceneBudget.frameMessage(
          const FrameTelemetrySnapshot(frames: 0, avgMicros: 0, maxMicros: 0),
        ),
        '0 ms',
      );
    });
  });
}
