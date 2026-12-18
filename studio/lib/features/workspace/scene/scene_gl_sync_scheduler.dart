/// Serializes scene-frame uploads and coalesces changes that arrive in flight.
///
/// The GL platform channel is stateful: dropping a sync while a mesh/texture
/// upload awaits can leave the viewport permanently one edit behind. Keep only
/// the newest pending operation to bound work during rapid gestures/playback.
class SceneGlSyncScheduler {
  bool _running = false;
  Future<void> Function()? _pending;

  Future<void> schedule(Future<void> Function() operation) async {
    if (_running) {
      _pending = operation;
      return;
    }

    _running = true;
    try {
      Future<void> Function()? next = operation;
      while (next != null) {
        _pending = null;
        await next();
        next = _pending;
      }
    } finally {
      _running = false;
    }
  }
}
