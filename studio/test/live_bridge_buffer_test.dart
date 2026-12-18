import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_code_bridge.dart';

void main() {
  test('ingestOutput takes deltas and runs each command exactly once', () {
    final bridge = SceneBridgeController();
    addTearDown(bridge.dispose);

    bridge.resetOutputCursor();
    bridge.ingestOutput('starting\n@nexus:gravity 680\n');
    expect(bridge.drain(), hasLength(1));

    bridge.ingestOutput('@nexus:add_score 5\n');
    expect(bridge.drain(), hasLength(1));

    // An empty delta is a no-op, not a re-parse of earlier output.
    bridge.ingestOutput('');
    expect(bridge.drain(), isEmpty);
  });

  test('a command split across two chunks runs once, when its newline lands',
      () {
    final bridge = SceneBridgeController();
    addTearDown(bridge.dispose);

    bridge.resetOutputCursor();
    bridge.ingestOutput('@nexus:add_sc');
    expect(bridge.drain(), isEmpty, reason: 'incomplete line must wait');

    bridge.ingestOutput('ore 5\n');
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

    bridge.ingestOutput('@nexus:add_score 1\n');
    expect(bridge.drain(), hasLength(1));
  });

  test('resetOutputCursor drops a stale partial line from the previous run',
      () {
    final bridge = SceneBridgeController();
    addTearDown(bridge.dispose);

    bridge.ingestOutput('@nexus:add_sc'); // run 1 ends mid-line
    bridge.resetOutputCursor();

    bridge.ingestOutput(
        'ore 5\n'); // would complete run 1's line without the reset
    expect(bridge.drain(), isEmpty);
  });
}
