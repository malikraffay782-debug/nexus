import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_code_bridge.dart';

void main() {
  test('ingestOutput takes deltas and runs each command exactly once', () {
    final bridge = SceneBridgeController();
    addTearDown(bridge.dispose);

    bridge.resetOutputCursor();
    bridge.ingestOutput('starting\n@nexus:score=10\n');
    expect(bridge.drain(), hasLength(1));

    bridge.ingestOutput('@nexus:add_score=5\n');
    expect(bridge.drain(), hasLength(1));

    // An empty delta is a no-op, not a re-parse of earlier output.
    bridge.ingestOutput('');
    expect(bridge.drain(), isEmpty);
  });

  test('a command split across two chunks runs once, when its newline lands', () {
    final bridge = SceneBridgeController();
    addTearDown(bridge.dispose);

    bridge.resetOutputCursor();
    bridge.ingestOutput('@nexus:add_sco');
    expect(bridge.drain(), isEmpty, reason: 'incomplete line must wait');

    bridge.ingestOutput('re=5\n');
    expect(bridge.drain(), hasLength(1));
  });

  test('commands past the old 64 KB window are still delivered', () {
    final bridge = SceneBridgeController();
    addTearDown(bridge.dispose);

    bridge.resetOutputCursor();
    final filler = 'x' * 1024 + '\n';
    for (var i = 0; i < 100; i++) {
      bridge.ingestOutput(filler);
    }
    expect(bridge.drain(), isEmpty);

    bridge.ingestOutput('@nexus:score=1\n');
    expect(bridge.drain(), hasLength(1));
  });

  test('resetOutputCursor drops a stale partial line from the previous run', () {
    final bridge = SceneBridgeController();
    addTearDown(bridge.dispose);

    bridge.ingestOutput('@nexus:add_sco'); // run 1 ends mid-line
    bridge.resetOutputCursor();

    bridge.ingestOutput('re=5\n'); // run 2 must not complete run 1's line
    expect(bridge.drain(), isEmpty);
  });
}
