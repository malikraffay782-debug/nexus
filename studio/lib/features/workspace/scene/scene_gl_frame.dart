import 'dart:math' as math;
import 'dart:typed_data';

import 'scene_budget.dart';
import 'scene_model.dart';
import 'scene_play_state.dart';
import 'scene_project.dart';
import 'scene_sprites.dart';

/// One packed frame for the native GL renderer (see [SceneGlFramePacker]).
class SceneGlFrame {
  const SceneGlFrame({
    required this.data,
    required this.nodeCount,
    required this.meshes,
    this.nodeSpriteKeys = const [],
  });

  /// `[0..15]` view-projection, then [nodeCount] records of
  /// [SceneGlFramePacker.nodeStride] floats. A view onto a reused buffer:
  /// valid until the next `pack` call.
  final Float32List data;
  final int nodeCount;

  /// Mesh id table; each node record stores an index into this list.
  final List<String> meshes;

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
///    `model = T(centre) · Rz·Ry·Rx · diag(w, −h, −d)`; the diag flips Y/Z
///    into stage space, which keeps the transform a proper rotation (no
///    winding flip). Positive `rz` is clockwise on screen, like the editor.
///  * Flat nodes (`zDepth == 0`) get [minDepthPx] thickness.
///
/// Record layout (21 floats): model (16, column-major) · r g b a (4) ·
/// mesh-table index (1). One reusable buffer; no per-node allocation.
/// Nodes outside the camera frustum are skipped ([SceneProject.aabbVisible]).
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

  /// Camera for the GPU preview **while playing**: same pick and Player follow
  /// as `SceneRenderer.paint` (preferred camera id, else first camera; eye
  /// follows the Player in XY and Z, keeping the authored camera↔player depth
  /// gap). Without a camera node nothing follows (same as the CPU painter) and
  /// the stage-fit camera is used. Outside play use [cameraFor].
  static SceneCamFrame cameraForPlay(
    SceneDoc doc,
    ScenePlayState play, {
    String? preferredId,
    double yawOffset = 0,
    double pitchOffset = 0,
    double zoomOffset = 0,
  }) {
    final fit = fitStageCam(doc);
    final cam = SceneCamFrame.fromNodes(
      doc.nodes,
      stageW: fit.stageW,
      stageH: fit.stageH,
      preferredId: preferredId,
    );
    if (cam == null) return fit;
    final center = play.playerCenter(doc);
    if (center == null) return cam;
    final eyeZ = play.playerZ + (cam.cz - play.playerAuthoredZ);
    cam = cam.withOrbit(yawOffset, pitchOffset, dZoom: zoomOffset);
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
    var count = 0;
    // LOD scale: true on-screen pixels per stage unit at depth 1, so a node of
    // size s at depth d covers about s * lodK / d pixels (1:1 at the stage-fit
    // camera on z = 0). Not [SceneProject.perspectiveScale]: that is the soft
    // path's legacy scale, ~0.4x of the real size, and made LOD drop sprites up
    // to ~15 px wide that the CPU painter still draws. lodK <= 0 disables LOD
    // (degenerate FOV or stage height).
    final tanHalfFov = math.tan(cam.fovDeg * math.pi / 360.0);
    final lodK = (tanHalfFov.isFinite && tanHalfFov > 1e-6)
        ? cam.stageH * 0.5 / tanHalfFov
        : 0.0;
    final lodMinDepth = cam.near > 1e-3 ? cam.near : 1e-3;
    final byId = <String, SceneNode>{};
    for (final n in doc.nodes) {
      byId[n.id] = n;
    }

    for (final node in doc.nodes) {
      if (node.isCamera) continue;
      if (count >= maxNodes) break;

      final w = _size(node.w);
      final h = _size(node.h);
      final d = (node.zDepth.isFinite && node.zDepth > 1e-3)
          ? node.zDepth
          : minDepthPx;
      final pose = _resolveWorldPose(node, byId, play, w, h);
      final left = pose.left;
      final top = pose.top;
      final cz = pose.cz;
      final rx = pose.rx;
      final ry = pose.ry;
      final rz = pose.rz;

      if (!SceneProject.aabbVisible(
        cam,
        left,
        top,
        w,
        h,
        cz,
        zDepth: d,
        mode: SceneProjectMode.ndc,
        viewProjection: vpMat,
      )) {
        continue;
      }

      final cx = left + w * 0.5;
      final cy = top + h * 0.5;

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
      _writeModel(o, cx, cy, cz, w, h, d, rx, ry, rz);

      final c = node.color;
      _buf[o + colorOffset] = ((c >> 16) & 0xFF) / 255.0;
      _buf[o + colorOffset + 1] = ((c >> 8) & 0xFF) / 255.0;
      _buf[o + colorOffset + 2] = (c & 0xFF) / 255.0;
      _buf[o + colorOffset + 3] = ((c >> 24) & 0xFF) / 255.0;
      _buf[o + meshOffset] = meshIndex.toDouble();
      spriteKeys.add(SceneSprites.normalize(node.sprite));
      count++;
    }

    return SceneGlFrame(
      data: Float32List.sublistView(_buf, 0, vpFloats + count * nodeStride),
      nodeCount: count,
      meshes: table.keys.toList(growable: false),
      nodeSpriteKeys: spriteKeys,
    );
  }

  static double _size(double v) => (v.isFinite && v > 0) ? v : 1.0;

  /// Resolves world pose across parentId chain (cycle-safe, max depth 16).
  ({double left, double top, double cz, double rx, double ry, double rz})
      _resolveWorldPose(
    SceneNode node,
    Map<String, SceneNode> byId,
    ScenePlayState play,
    double w,
    double h,
  ) {
    final off = play.runtimeOffset(node);
    var left = node.x + off.dx;
    var top = node.y + off.dy;
    var cz = play.worldZ(node);
    if (node.parentId.isEmpty) {
      return (left: left, top: top, cz: cz, rx: node.rx, ry: node.ry, rz: node.rz);
    }

    var cx = left + w * 0.5;
    var cy = top + h * 0.5;
    var rx = node.rx;
    var ry = node.ry;
    var rz = node.rz;

    final visited = <String>{node.id};
    var pid = node.parentId;
    for (var depth = 0; depth < 16 && pid.isNotEmpty; depth++) {
      if (!visited.add(pid)) break;
      final parent = byId[pid];
      if (parent == null) break;

      final pOff = play.runtimeOffset(parent);
      final pw = _size(parent.w);
      final ph = _size(parent.h);
      final pcx = parent.x + pOff.dx + pw * 0.5;
      final pcy = parent.y + pOff.dy + ph * 0.5;
      final pcz = play.worldZ(parent);

      final rotated = _rotateVec(cx, cy, cz, parent.rx, parent.ry, parent.rz);
      cx = pcx + rotated.$1;
      cy = pcy + rotated.$2;
      cz = pcz + rotated.$3;
      rx = SceneNode.normalizeDegrees(rx + parent.rx);
      ry = SceneNode.normalizeDegrees(ry + parent.ry);
      rz = SceneNode.normalizeDegrees(rz + parent.rz);
      pid = parent.parentId;
    }

    return (
      left: cx - w * 0.5,
      top: cy - h * 0.5,
      cz: cz,
      rx: rx,
      ry: ry,
      rz: rz,
    );
  }

  (double, double, double) _rotateVec(
    double x,
    double y,
    double z,
    double rxDeg,
    double ryDeg,
    double rzDeg,
  ) {
    if (rxDeg == 0 && ryDeg == 0 && rzDeg == 0) return (x, y, z);
    final ax = rxDeg * math.pi / 180.0;
    final ay = ryDeg * math.pi / 180.0;
    final az = rzDeg * math.pi / 180.0;
    final cX = math.cos(ax), sX = math.sin(ax);
    final cY = math.cos(ay), sY = math.sin(ay);
    final cZ = math.cos(az), sZ = math.sin(az);

    // Rx
    final y1 = y * cX - z * sX;
    final z1 = y * sX + z * cX;
    // Ry
    final x2 = x * cY + z1 * sY;
    final z2 = -x * sY + z1 * cY;
    // Rz
    final x3 = x2 * cZ - y1 * sZ;
    final y3 = x2 * sZ + y1 * cZ;
    return (x3, y3, z2);
  }

  /// R = Rz·Ry·Rx (angles in degrees), model = T · R · diag(w, −h, −d).
  void _writeModel(
    int o,
    double cx,
    double cy,
    double cz,
    double w,
    double h,
    double d,
    double rxDeg,
    double ryDeg,
    double rzDeg,
  ) {
    final ax = rxDeg * math.pi / 180.0;
    final ay = ryDeg * math.pi / 180.0;
    final az = rzDeg * math.pi / 180.0;
    final cX = math.cos(ax), sX = math.sin(ax);
    final cY = math.cos(ay), sY = math.sin(ay);
    final cZ = math.cos(az), sZ = math.sin(az);

    // A = Rz·Ry
    final a00 = cZ * cY, a01 = -sZ, a02 = cZ * sY;
    final a10 = sZ * cY, a11 = cZ, a12 = sZ * sY;
    final a20 = -sY, a21 = 0.0, a22 = cY;
    // R = A·Rx
    final r00 = a00, r01 = a01 * cX + a02 * sX, r02 = -a01 * sX + a02 * cX;
    final r10 = a10, r11 = a11 * cX + a12 * sX, r12 = -a11 * sX + a12 * cX;
    final r20 = a20, r21 = a21 * cX + a22 * sX, r22 = -a21 * sX + a22 * cX;

    // Columns of R·diag(w, −h, −d), then translation.
    _buf[o] = r00 * w;
    _buf[o + 1] = r10 * w;
    _buf[o + 2] = r20 * w;
    _buf[o + 3] = 0;
    _buf[o + 4] = -r01 * h;
    _buf[o + 5] = -r11 * h;
    _buf[o + 6] = -r21 * h;
    _buf[o + 7] = 0;
    _buf[o + 8] = -r02 * d;
    _buf[o + 9] = -r12 * d;
    _buf[o + 10] = -r22 * d;
    _buf[o + 11] = 0;
    _buf[o + 12] = cx;
    _buf[o + 13] = cy;
    _buf[o + 14] = cz;
    _buf[o + 15] = 1;
  }
}
