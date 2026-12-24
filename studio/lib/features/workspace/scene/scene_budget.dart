import 'scene_gl_frame.dart';
import 'scene_mesh_gpu.dart';
import 'scene_model.dart';

/// Low-end scene budgets (2 GB phones). Soft = warn; hard = GPU packer cap.
class SceneBudget {
  SceneBudget._();

  /// GPU packer hard cap ([SceneGlFramePacker.maxNodes]).
  static const int hardNodeCap = SceneGlFramePacker.maxNodes;

  /// Soft warning threshold — editor still allows more until [hardNodeCap].
  static const int softNodeWarn = 96;

  /// Max vertices per packed frame (2 GB safe: ~256 KB for 128 nodes × 2 verts each).
  static const int maxVertsPerFrame = 32768;

  /// Max indices per packed frame (16-bit unsigned short: ~192 KB at 49152).
  static const int maxIndicesPerFrame = 49152;

  /// Max cached meshes (matches Kotlin MAX_CACHED_MESHES = 16).
  static const int maxMeshes = 16;

  /// Max vertices per individual mesh (shared by JSON and wire-generated meshes).
  static const int maxVertsPerMesh = SceneMeshGpu.maxVertices;

  /// Max indices per individual mesh (shared by JSON and wire-generated meshes).
  static const int maxIndicesPerMesh = SceneMeshGpu.maxIndices;

  /// Skip nodes whose approximate on-screen radius is below this many
  /// stage pixels (distance / size LOD). Keeps fill cheap on low-end GPUs.
  static const double minLodStagePx = 3.0;

  /// Non-camera node count for budget UI.
  static int drawableCount(SceneDoc doc) {
    var n = 0;
    for (final node in doc.nodes) {
      if (!node.isCamera) n++;
    }
    return n;
  }

  static bool overSoftWarn(SceneDoc doc) => drawableCount(doc) >= softNodeWarn;

  static bool atOrOverHardCap(SceneDoc doc) =>
      drawableCount(doc) >= hardNodeCap;

  /// Short status line for the stage toolbar / strip. Null when healthy.
  static String? warningMessage(SceneDoc doc) {
    final n = drawableCount(doc);
    if (n >= hardNodeCap) {
      return 'Node budget $n/$hardNodeCap — GPU draws first $hardNodeCap only';
    }
    if (n >= softNodeWarn) {
      return 'Node budget $n/$hardNodeCap — approaching low-end limit';
    }
    return null;
  }

  /// Compact frame-time label for the stage toolbar (pure formatting).
  static String frameMessage(FrameTelemetrySnapshot s) {
    final avgMs = s.avgMicros ~/ 1000;
    // Key off the average first: a lone hitch keeps its own marker even
    // though the level (color) escalates to soft.
    if (s.avgMicros >= FrameTelemetry.hardFrameMicros) {
      return '$avgMs ms · too slow';
    }
    if (s.avgMicros >= FrameTelemetry.softFrameMicros) {
      return '$avgMs ms · slow';
    }
    return s.isSpike ? '$avgMs ms · hitch' : '$avgMs ms';
  }
}

/// Severity of an aggregated frame-time window against the low-end budgets.
enum FrameBudgetLevel { ok, soft, hard }

/// One consumed window of [FrameTelemetry]: averages over the ticks fed
/// since the previous [FrameTelemetry.take].
class FrameTelemetrySnapshot {
  const FrameTelemetrySnapshot({
    required this.frames,
    required this.avgMicros,
    required this.maxMicros,
  });

  /// Ticks in the window (0 = nothing sampled yet).
  final int frames;

  /// Mean tick interval in microseconds.
  final int avgMicros;

  /// Slowest single tick in the window, microseconds.
  final int maxMicros;

  /// One tick at or above [FrameTelemetry.spikeFrameMicros] — a hitch,
  /// painful even when the average looks healthy.
  bool get isSpike => maxMicros >= FrameTelemetry.spikeFrameMicros;

  FrameBudgetLevel get level {
    if (avgMicros >= FrameTelemetry.hardFrameMicros) {
      return FrameBudgetLevel.hard;
    }
    if (avgMicros >= FrameTelemetry.softFrameMicros) {
      return FrameBudgetLevel.soft;
    }
    // A lone hitch still deserves the soft warning.
    return isSpike ? FrameBudgetLevel.soft : FrameBudgetLevel.ok;
  }
}

/// Aggregated frame-time telemetry for the runtime preview loop.
///
/// The play ticker feeds [record] every vsync; the paint-throttled UI
/// consumes with [take]. Steady-state cost per tick is a handful of integer
/// operations — no allocations, no logging (2 GB phones).
class FrameTelemetry {
  /// Average at or above 33.3 ms (~30 fps) → soft warning.
  static const int softFrameMicros = 33333;

  /// Average at or above 66.7 ms (~15 fps) → hard warning.
  static const int hardFrameMicros = 66666;

  /// A single tick at or above 100 ms is a spike/hitch.
  static const int spikeFrameMicros = 100000;

  int _lastMicros = -1;
  int _frames = 0;
  int _sumMicros = 0;
  int _maxMicros = 0;

  /// Records one tick's monotonic timestamp (µs). Returns false until the
  /// second tick arms the clock — one timestamp alone is not a sample.
  bool record(int nowMicros) {
    final last = _lastMicros;
    _lastMicros = nowMicros;
    if (last < 0) return false;
    var dt = nowMicros - last;
    if (dt < 0) dt = 0; // defensive: never let a clock jump poison the avg
    _frames += 1;
    _sumMicros += dt;
    if (dt > _maxMicros) _maxMicros = dt;
    return true;
  }

  /// Returns the current window's aggregates and resets. Read-and-reset
  /// keeps the steady state allocation-free; the single small snapshot is
  /// one object per UI read (paint-throttled), never per tick.
  FrameTelemetrySnapshot take() {
    final frames = _frames;
    final sum = _sumMicros;
    final max = _maxMicros;
    _frames = 0;
    _sumMicros = 0;
    _maxMicros = 0;
    return FrameTelemetrySnapshot(
      frames: frames,
      avgMicros: frames == 0 ? 0 : sum ~/ frames,
      maxMicros: max,
    );
  }

  /// Re-arms the clock (fresh play session / new time base).
  void reset() {
    _lastMicros = -1;
    _frames = 0;
    _sumMicros = 0;
    _maxMicros = 0;
  }
}
