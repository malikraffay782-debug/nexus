import 'dart:typed_data';

import 'scene_project.dart';

/// Contract between the Dart scene and the native GL renderer (render only;
/// proot/Python never touches the GPU).
///
/// Conventions, verified by `test/scene_gl_bridge_test.dart`:
///
///  * Stage space: x right, y **down**, z forward (camera looks +Z).
///  * [SceneCamFrame.viewProjectionMatrix] maps stage → OpenGL clip space
///    **as-is**: clip `w = +depth`, NDC z −1 (near) … +1 (far). The GL side
///    needs no extra axis flip.
///  * Winding: a triangle that is counter-clockwise in stage space, seen from
///    outside (right-hand normal pointing at the camera), is also
///    counter-clockwise on screen. Use `glFrontFace(GL_CCW)` (the default)
///    with `glCullFace(GL_BACK)`.
///  * Upload: 16 floats, column-major, float32, `glUniformMatrix4fv` with
///    `transpose = false`.
///
/// Low-end rule: build the view-projection once per frame and reuse one
/// [Float32List] for the upload; do not allocate per object.
class SceneGlBridge {
  const SceneGlBridge._();

  /// Number of floats in one MVP uniform.
  static const int mvpFloats = 16;

  /// Writes `viewProjection × model` (or just [viewProjection] when [model] is
  /// null) into [out] starting at [offset].
  ///
  /// Throws [RangeError] if [out] cannot hold 16 floats at [offset].
  static void writeMvp(
    SceneMat4 viewProjection,
    Float32List out, {
    SceneMat4? model,
    int offset = 0,
  }) {
    if (offset < 0 || out.length < offset + mvpFloats) {
      throw RangeError(
        'MVP needs $mvpFloats floats at offset $offset, buffer has ${out.length}',
      );
    }
    final m = model == null ? viewProjection : viewProjection.mul(model);
    for (var i = 0; i < mvpFloats; i++) {
      out[offset + i] = m.m[i];
    }
  }
}
