import 'dart:math' as math;

/// Deterministic directional-ambient shading for the CPU (Canvas) stage preview.
///
/// The GPU preview already applies scene lighting through `setLight` + the
/// native shader. The flat 2D painter has no per-face normals, so it cannot
/// reproduce the shader's per-pixel faceting; instead every node face is treated
/// as facing the viewer (+Z) and only the light direction's Z component and the
/// ambient term drive brightness. This is the same model the shader uses for its
/// diffuse/hemisphere terms (see `SceneGlRenderer.kt`), evaluated on a single
/// representative normal, so the editor preview and the native preview both react
/// to [SceneDoc.lightX]/[lightY]/[lightZ]/[ambient] through the same
/// [SetSceneLighting] command. Exact pixel parity with the 3D GLES shader is not
/// achievable on a 2D canvas; this keeps the *control surface* identical.
class SceneShade {
  SceneShade._();

  /// Returns an ARGB int tinted by the scene lighting. Non-finite inputs fall
  /// back to the documented defaults so the result is always defined — the
  /// painter must never throw on a malformed lighting value.
  static int shadeColor(
    int argb,
    double lightX,
    double lightY,
    double lightZ,
    double ambient,
  ) {
    final a = (argb >> 24) & 0xFF;
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;
    final shade = _shade(lightX, lightY, lightZ, ambient);
    return (a << 24) |
        _scale(r, shade) << 16 |
        _scale(g, shade) << 8 |
        _scale(b, shade);
  }

  static int _scale(int channel, double factor) =>
      _clamp((channel * factor).round());

  static int _clamp(int v) => v < 0 ? 0 : (v > 255 ? 255 : v);

  /// Brightness multiplier in [0, 1.15] for a flat surface facing +Z. Mirrors
  /// the shader: `shade = ambient*hemi + (1-ambient)*diffuse`, with a fixed
  /// hemisphere term and the diffuse term taken from the light direction's Z.
  /// A zero/near-zero or non-finite direction length falls back to the
  /// normalized default direction (0.45, 0.75, 0.50), matching the shader's
  /// `setLight` fallback instead of implying a straight-on +Z light.
  static double _shade(
      double lightX, double lightY, double lightZ, double ambient) {
    final amb = ambient.isFinite ? ambient.clamp(0.0, 1.0) : 0.32;
    final lx = lightX.isFinite ? lightX : 0.45;
    final ly = lightY.isFinite ? lightY : 0.75;
    final lz = lightZ.isFinite ? lightZ : 0.5;
    final len = math.sqrt(lx * lx + ly * ly + lz * lz);
    const dx = 0.45;
    const dy = 0.75;
    const dz = 0.5;
    final nz = len > 1e-6 && len.isFinite
        ? lz / len
        : dz / math.sqrt(dx * dx + dy * dy + dz * dz);
    final diffuse = nz > 0 ? nz : 0.0;
    const hemi =
        0.885; // mix(0.72, 1.05, 0.5) — same as the shader hemisphere term
    final shade = amb * hemi + (1.0 - amb) * diffuse;
    return shade.clamp(0.0, 1.15);
  }
}
