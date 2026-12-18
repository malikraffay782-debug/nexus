import 'dart:math' as math;
import 'dart:typed_data';

import 'scene_budget.dart';
import 'scene_model.dart';
import 'scene_play_state.dart';
import 'scene_pose.dart';
import 'scene_project.dart';

/// One packed frame for the native GL renderer (see [SceneGlFramePacker]).
class SceneGlFrame {
  const SceneGlFrame({
    required this.data,
    required this.nodeCount,
    required this.meshes,
    required this.nodeIds,
    this.nodeSpriteKeys = const [],
  });

  /// `[0..15]` view-projection, then [nodeCount] records of
  /// [SceneGlFramePacker.nodeStride] floats. A view onto a reused buffer:
  /// valid until the next `pack` call.
  final Float32List data;
  final int nodeCount;

  /// Mesh id table; each node record stores an index into this list.
  final List<String> meshes;

  /// Node IDs in exact packed-record order (after camera/frustum/LOD filtering).
  final List<String> nodeIds;

  /// Normalized sprite keys in exact packed-record order (matches Kotlin indices).
  final List<String> nodeSpriteKeys;
}

/// Packs the scene into one [Float32List] so Kotlin only has to draw.
///
/// Dart owns every convention (single source of truth, tested):
///  * Stage space (px): x right, y **down**, z forward. The view-projection is
///    [SceneCamFrame.viewProjectionMatrix], uploaded as-is (see
///    [SceneGlBridge]); use `GL_CCW` + back-face culling.
///  * Node `(x, y)` is the **top-left** of its bounds (like the editor); the
///    mesh is placed at the bounds centre, `z` is the centre of the Z slab.
///  * Meshes are authored unit-size, centred, y up, front face toward +z.
///    `model = T(worldCentre) · Rworld · diag(w, −h, −d)`; Rworld composes
///    each ancestor's local rotation. The diag flips Y/Z into stage space,
///    which keeps the transform a proper rotation (no winding flip). Positive
///    `rz` is clockwise on screen, like the editor.
///  * (worldCentre, Rworld) comes from [ScenePose.resolve] — the same helper the
///    CPU painter uses, so the GPU and CPU previews cannot disagree about a
///    parented child.
///  * Flat nodes (`zDepth == 0`) get [minDepthPx] thickness.
///
/// Record layout (21 floats): model (16, column-major) · r g b a (4) ·
/// mesh-table index (1). One reusable buffer. Nodes outside the camera frustum
/// are skipped using their transformed mesh corners.
class SceneGlFramePacker {
  SceneGlFramePacker();

  static const int maxNodes = 128;
  static const int vpFloats = 16;
  static const int nodeStride = 21;
  static const int colorOffset = 16;
  static const int meshOffset = 20;

  /// Thickness given to flat (`zDepth == 0`) nodes, in stage px.
  static const double minDepthPx = 8;

  final Float32List _buf = Float32List(vpFloats + maxNodes * nodeStride);

  /// Reused across packs so a 30 fps preview does not build a fresh mesh
  /// table every frame (2 GB / GC budget). Cleared on each pack.
  final Map<String, int> _table = <String, int>{};
  final List<String> _nodeIds = <String>[];

  /// Camera that frames the whole stage plane (z = 0) exactly.
  static SceneCamFrame fitStageCam(SceneDoc doc, {double fovDeg = 60}) {
    final w = doc.width > 0 ? doc.width.toDouble() : 720.0;
    final h = doc.height > 0 ? doc.height.toDouble() : 1280.0;
    final dist = (h / 2) / math.tan(fovDeg * math.pi / 360.0);
    return SceneCamFrame(
      cx: w / 2,
      cy: h / 2,
      cz: -dist,
      near: dist * 0.1,
      far: dist * 6,
      fovDeg: fovDeg,
      stageW: w,
      stageH: h,
    );
  }

  /// The doc's camera node when it has one (first in list order), otherwise
  /// [fitStageCam]. Both use the same stage size.
  static SceneCamFrame cameraFor(SceneDoc doc) {
    final fit = fitStageCam(doc);
    return SceneCamFrame.fromNodes(
          doc.nodes,
          stageW: fit.stageW,
          stageH: fit.stageH,
        ) ??
        fit;
  }

  /// Camera for the GPU preview **while playing**: same pick, orbit and Player
  /// follow as `SceneRenderer.paint` (preferred camera id, else first camera;
  /// the play orbit/zoom offsets are applied to the picked camera; the eye then
  /// follows the Player in XY and Z, keeping the authored camera↔player depth
  /// gap). Without a camera node nothing follows (same as the CPU painter) and
  /// the stage-fit camera is used. Outside play use [cameraFor].
  ///
  /// Order is part of the contract and mirrors `SceneRenderer.paint` exactly:
  /// orbit **first** (so [zoomOffset] moves the eye along Z), then the follow
  /// eye Z is measured from the orbited camera. Doing it the other way round
  /// drops the zoom on the GPU path while the CPU path keeps it.
  static SceneCamFrame cameraForPlay(
    SceneDoc doc,
    ScenePlayState play, {
    String? preferredId,
    double yawOffset = 0,
    double pitchOffset = 0,
    double zoomOffset = 0,
  }) {
    final fit = fitStageCam(doc);
    final picked = SceneCamFrame.fromNodes(
      doc.nodes,
      stageW: fit.stageW,
      stageH: fit.stageH,
      preferredId: preferredId,
    );
    if (picked == null) return fit;
    // Orbit (and zoom) before the follow eye — identical to the CPU painter.
    final cam = picked.withOrbit(yawOffset, pitchOffset, dZoom: zoomOffset);
    final center = play.playerCenter(doc);
    if (center == null) return cam;
    final eyeZ = play.playerZ + (cam.cz - play.playerAuthoredZ);
    return cam.withEyeXyz(center.dx, center.dy, eyeZ);
  }

  SceneGlFrame pack({
    required SceneCamFrame cam,
    required SceneDoc doc,
    required ScenePlayState play,
  }) {
    // One view-projection for the whole pack: built once (each build allocates
    // several 16-double matrices) and reused for culling, LOD and the header.
    final vpMat = cam.viewProjectionMatrix();
    final vp = vpMat.m;
    for (var i = 0; i < vpFloats; i++) {
      _buf[i] = vp[i];
    }

    final table = _table..clear();
    final spriteKeys = <String>[];
    final nodeIds = _nodeIds..clear();
    var count = 0;
    // LOD scale: true on-screen pixels per stage unit at depth 1, so a node of
    // size s at depth d covers about s * lodK / d pixels. This is the same
    // factor as [SceneProject.perspectiveScale]; lodK <= 0 disables LOD for a
    // degenerate FOV or stage height.
    final tanHalfFov = math.tan(cam.fovDeg * math.pi / 360.0);
    final lodK = (tanHalfFov.isFinite && tanHalfFov > 1e-6)
        ? cam.stageH * 0.5 / tanHalfFov
        : 0.0;
    final lodMinDepth = cam.near > 1e-3 ? cam.near : 1e-3;
    // Hierarchy lookup for the shared world-pose resolver (rebuilt per pack so
    // an edited parent chain is picked up immediately).
    final byId = ScenePose.index(doc.nodes);

    for (final node in doc.nodes) {
      if (node.isCamera || play.isCollected(node.id)) continue;
      if (count >= maxNodes) break;

      final w = ScenePose.size(node.w);
      final h = ScenePose.size(node.h);
      final d = (node.zDepth.isFinite && node.zDepth > 1e-3)
          ? node.zDepth
          : minDepthPx;
      final pose = ScenePose.resolve(node, byId: byId, play: play);
      if (!_transformedBoxVisible(vpMat, pose, w, h, d, cam)) {
        continue;
      }

      final cx = pose.cx;
      final cy = pose.cy;
      final cz = pose.cz;

      // Distance / size LOD: skip nodes that would cover < minLodStagePx.
      if (lodK > 0) {
        final (_, _, _, depthW) = vpMat.transformPoint(cx, cy, cz);
        final depth = depthW > lodMinDepth ? depthW : lodMinDepth;
        final screenR = math.max(w, h) * 0.5 * lodK / depth;
        if (screenR < SceneBudget.minLodStagePx) {
          continue;
        }
      }

      final mesh = node.mesh.isEmpty ? 'crate' : node.mesh;
      final meshIndex = table.putIfAbsent(mesh, () => table.length);

      final o = vpFloats + count * nodeStride;
      _writeModel(o, pose, w, h, d);

      final c = node.color;
      _buf[o + colorOffset] = ((c >> 16) & 0xFF) / 255.0;
      _buf[o + colorOffset + 1] = ((c >> 8) & 0xFF) / 255.0;
      _buf[o + colorOffset + 2] = (c & 0xFF) / 255.0;
      _buf[o + colorOffset + 3] = ((c >> 24) & 0xFF) / 255.0;
      _buf[o + meshOffset] = meshIndex.toDouble();
      nodeIds.add(node.id);
      spriteKeys.add(SceneSprites.normalize(node.sprite));
      count++;
    }

    return SceneGlFrame(
      data: Float32List.sublistView(_buf, 0, vpFloats + count * nodeStride),
      nodeCount: count,
      meshes: table.keys.toList(growable: false),
      // Snapshot reused scratch storage; the next `pack` clears it.
      nodeIds: nodeIds.toList(growable: false),
      nodeSpriteKeys: spriteKeys,
    );
  }

  /// Tests the actual transformed mesh corners against the clip planes.
  ///
  /// Using an authored, unrotated rectangle can reject a long mesh whose
  /// rotated bounds still overlap the view. This conservative plane test only
  /// rejects when all eight corners lie outside the same clip plane.
  bool _transformedBoxVisible(
    SceneMat4 viewProjection,
    SceneWorldPose pose,
    double w,
    double h,
    double d,
    SceneCamFrame cam,
  ) {
    var allLeft = true;
    var allRight = true;
    var allBottom = true;
    var allTop = true;
    var allNear = true;
    var allFar = true;

    for (final u in const [-0.5, 0.5]) {
      for (final v in const [-0.5, 0.5]) {
        for (final p in const [-0.5, 0.5]) {
          // Match model = T · R · diag(w, -h, -d).
          final lx = u * w;
          final ly = -v * h;
          final lz = -p * d;
          final wx = pose.cx + pose.r00 * lx + pose.r01 * ly + pose.r02 * lz;
          final wy = pose.cy + pose.r10 * lx + pose.r11 * ly + pose.r12 * lz;
          final wz = pose.cz + pose.r20 * lx + pose.r21 * ly + pose.r22 * lz;
          final (x, y, _, clipW) =
              viewProjection.transformPoint(wx, wy, wz);

          allLeft = allLeft && x + clipW < 0;
          allRight = allRight && clipW - x < 0;
          allBottom = allBottom && y + clipW < 0;
          allTop = allTop && clipW - y < 0;
          allNear = allNear && clipW < cam.near;
          allFar = allFar && clipW > cam.far;
        }
      }
    }

    return !(allLeft || allRight || allBottom || allTop || allNear || allFar);
  }

  /// Model = T · composed world rotation · diag(w, −h, −d).
  void _writeModel(int o, SceneWorldPose pose, double w, double h, double d) {
    // Columns of R·diag(w, −h, −d), then translation.
    _buf[o] = pose.r00 * w;
    _buf[o + 1] = pose.r10 * w;
    _buf[o + 2] = pose.r20 * w;
    _buf[o + 3] = 0;
    _buf[o + 4] = -pose.r01 * h;
    _buf[o + 5] = -pose.r11 * h;
    _buf[o + 6] = -pose.r21 * h;
    _buf[o + 7] = 0;
    _buf[o + 8] = -pose.r02 * d;
    _buf[o + 9] = -pose.r12 * d;
    _buf[o + 10] = -pose.r22 * d;
    _buf[o + 11] = 0;
    _buf[o + 12] = pose.cx;
    _buf[o + 13] = pose.cy;
    _buf[o + 14] = pose.cz;
    _buf[o + 15] = 1;
  }

}
