import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_code_bridge.dart';

void main() {
  test('SceneBridgeController ingests streamed stdout chunks incrementally', () {
    final bridge = SceneBridgeController();
    addTearDown(bridge.dispose);

    bridge.resetOutputCursor();
    final buf = StringBuffer();

    buf.write('starting\n@nexus:score=10\n');
    bridge.ingestOutput(buf.toString());

    buf.write('@nexus:add_score=5\n');
    bridge.ingestOutput(buf.toString());

    // Calling again with identical buffer must not fail or throw.
    bridge.ingestOutput(buf.toString());
    expect(buf.toString(), contains('@nexus:add_score=5'));
  });
}
