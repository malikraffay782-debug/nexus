import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/services/embedded_runtime.dart';

void main() {
  test('RuntimeOutputChunk.fromMap parses stdout and stderr chunks', () {
    final out = RuntimeOutputChunk.fromMap({
      'stream': 'stdout',
      'chunk': 'Hello 3D\n',
    });
    expect(out.stream, 'stdout');
    expect(out.chunk, 'Hello 3D\n');
    expect(out.isStderr, isFalse);

    final err = RuntimeOutputChunk.fromMap({
      'stream': 'stderr',
      'chunk': 'Traceback...\n',
    });
    expect(err.isStderr, isTrue);
  });
}
