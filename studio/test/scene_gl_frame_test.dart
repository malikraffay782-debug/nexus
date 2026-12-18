import 'package:flutter_test/flutter_test.dart';
import 'package:nexus_studio/features/workspace/scene/scene_gl_frame.dart';
import 'package:nexus_studio/features/workspace/scene/scene_model.dart';
import 'package:nexus_studio/features/workspace/scene/scene_play_state.dart';
import 'package:nexus_studio/features/workspace/scene/scene_project.dart';

/// Stage-fit camera so nodes on an 800×600 stage stay inside the frustum
/// (matches the real editor default). A look-at-origin cam would false-cull.
SceneCamFrame _stageCam({int w = 800, int h = 600}) =>
    SceneGlFramePacker.fitStageCam(SceneDoc(name: 't', width: w, height: h));

SceneGlFrame _pack(
  List<SceneNode> nodes, {
  SceneCamFrame? cam,
  int stageW = 800,
  int stageH = 600,
}) {
  final doc = SceneDoc(name: 't', width: stageW, height: stageH, nodes: nodes);
  final c = cam ?? SceneGlFramePacker.fitStageCam(doc);
  return SceneGlFramePacker().pack(
    cam: c,
    doc: doc,
    play: ScenePlayState.fromDoc(doc),
  );
}

/// clip = (VP · model) · p for node [i] of [f], then perspective divide.
(double, double, double) _ndc(
    SceneGlFrame f, int i, double x, double y, double z) {
  final d = f.data;
  final o = SceneGlFramePacker.vpFloats + i * SceneGlFramePacker.nodeStride;
  // world = model · (x, y, z, 1)
  final wx = d[o] * x + d[o + 4] * y + d[o + 8] * z + d[o + 12];
  final wy = d[o + 1] * x + d[o + 5] * y + d[o + 9] * z + d[o + 13];
  final wz = d[o + 2] * x + d[o + 6] * y + d[o + 10] * z + d[o + 14];
  // clip = VP · world
  double row(int r) => d[r] * wx + d[4 + r] * wy + d[8 + r] * wz + d[12 + r];
  final w = row(3);
  return (row(0) / w, row(1) / w, row(2) / w);
}

/// Twice the signed NDC area (x right, y up); > 0 means counter-clockwise.
double _area(
  SceneGlFrame f,
  (double, double, double) a,
  (double, double, double) b,
  (double, double, double) c,
) {
  final pa = _ndc(f, 0, a.$1, a.$2, a.$3);
  final pb = _ndc(f, 0, b.$1, b.$2, b.$3);
  final pc = _ndc(f, 0, c.$1, c.$2, c.$3);
  return (pb.$1 - pa.$1) * (pc.$2 - pa.$2) - (pc.$1 - pa.$1) * (pb.$2 - pa.$2);
}

SceneNode _node({
  String id = 'a',
  double x = 100,
  double y = 200,
  double z = 10,
  double w = 64,
  double h = 32,
  double zDepth = 40,
  double rx = 0,
  double ry = 0,
  double rz = 0,
  String mesh = '',
  int color = 0xFF204060,
}) =>
    SceneNode(
      id: id,
      type: SceneNodeTypes.sprite,
      name: 'N$id',
      x: x,
      y: y,
      z: z,
      w: w,
      h: h,
      zDepth: zDepth,
      rx: rx,
      ry: ry,
      rz: rz,
      mesh: mesh,
      color: color,
    );

void main() {
  group('SceneGlFramePacker layout', () {
    test('header is the view-projection, then one record per node', () {
      final f = _pack([_node(), _node(id: 'b', mesh: 'chest')]);
      final vp = _stageCam().viewProjectionMatrix().m;
      expect(f.nodeCount, 2);
      expect(f.nodeIds, ['a', 'b']);
      expect(
        f.data.length,
        SceneGlFramePacker.vpFloats + 2 * SceneGlFramePacker.nodeStride,
      );
      for (var i = 0; i < 16; i++) {
        expect(f.data[i], closeTo(vp[i], vp[i].abs() * 1e-6 + 1e-6));
      }
    });

    test('colour, mesh table and empty-mesh fallback', () {
      final f = _pack([
        _node(color: 0x80FF8000),
        _node(id: 'b', mesh: 'chest'),
        _node(id: 'c', mesh: 'chest'),
      ]);
      expect(f.meshes, ['crate', 'chest']);
      const s = SceneGlFramePacker.nodeStride;
      const v = SceneGlFramePacker.vpFloats;
      expect(f.data[v + SceneGlFramePacker.colorOffset], closeTo(1.0, 1e-6));
      expect(f.data[v + SceneGlFramePacker.colorOffset + 1],
          closeTo(0x80 / 255, 1e-6));
      expect(
          f.data[v + SceneGlFramePacker.colorOffset + 2], closeTo(0.0, 1e-6));
      expect(f.data[v + SceneGlFramePacker.colorOffset + 3],
          closeTo(0x80 / 255, 1e-6));
      expect(f.data[v + SceneGlFramePacker.meshOffset], 0);
      expect(f.data[v + s + SceneGlFramePacker.meshOffset], 1);
      expect(f.data[v + 2 * s + SceneGlFramePacker.meshOffset], 1);
    });

    test('collected gameplay nodes leave the packed draw list', () {
      const player = SceneNode(
        id: 'actor',
        type: SceneNodeTypes.sprite,
        name: 'Adventurer',
        x: 100,
        y: 100,
        w: 32,
        h: 32,
        gameplayRole: SceneGameplayRole.player,
      );
      const coin = SceneNode(
        id: 'coin',
        type: SceneNodeTypes.sprite,
        name: 'Gold pickup',
        x: 100,
        y: 100,
        w: 32,
        h: 32,
        gameplayRole: SceneGameplayRole.collectible,
      );
      final wall = _node(id: 'wall', x: 400, y: 300, w: 40, h: 40);
      final doc = SceneDoc(
        name: 'collected',
        width: 800,
        height: 600,
        nodes: [player, coin, wall],
      );
      final play = ScenePlayState.fromDoc(doc)
        ..update(1 / 60, Offset.zero, 0, doc);
      final frame = SceneGlFramePacker().pack(
        cam: SceneGlFramePacker.fitStageCam(doc),
        doc: doc,
        play: play,
      );

      expect(play.collectedIds, contains('coin'));
      expect(frame.nodeIds, ['actor', 'wall']);
      expect(frame.nodeCount, 2);
    });

    test('camera nodes are skipped and the list is capped', () {
      final nodes = <SceneNode>[
        const SceneNode(
          id: 'cam',
          type: SceneNodeTypes.camera,
          name: 'Cam',
          x: 0,
          y: 0,
        ),
        for (var i = 0; i < 200; i++)
          _node(
            id: 'n$i',
            x: (i % 16) * 40.0 + 20,
            y: (i ~/ 16) * 40.0 + 20,
            w: 20,
            h: 20,
          ),
      ];
      final f = _pack(nodes);
      expect(f.nodeCount, SceneGlFramePacker.maxNodes);
    });

    test('the buffer is reused between frames', () {
      final packer = SceneGlFramePacker();
      final doc = SceneDoc(name: 't', nodes: [_node()]);
      final play = ScenePlayState.fromDoc(doc);
      final cam = _stageCam();
      final a = packer.pack(cam: cam, doc: doc, play: play);
      final b = packer.pack(cam: cam, doc: doc, play: play);
      // `.buffer` hands out a fresh wrapper per call, so `identical` on it is
      // always false. Shared memory is the real proof of reuse.
      a.data[0] = 42.0;
      expect(b.data[0], 42.0);
    });
  });

  group('SceneGlFramePacker conventions', () {
    test('mesh corner lands where the editor puts it (top-left, centre)', () {
      // x,y is the top-left of the bounds; centre = (132, 216), z slab centre 10.
      // Mesh-local (+.5, +.5, +.5) is (+w/2, −h/2, −d/2) from the centre in stage.
      final cam = _stageCam();
      final f = _pack([_node()], cam: cam);
      final got = _ndc(f, 0, 0.5, 0.5, 0.5);
      final want = SceneProject.toNdc(cam, 164, 200, -10)!;
      expect(got.$1, closeTo(want.$1, 2e-3));
      expect(got.$2, closeTo(want.$2, 2e-3));
      expect(got.$3, closeTo(want.$3, 2e-3));
    });

    test('front face stays counter-clockwise (GL_CCW + cull back)', () {
      const a = (-0.5, -0.5, 0.5);
      const b = (0.5, -0.5, 0.5);
      const c = (0.5, 0.5, 0.5);
      for (final r in [
        (0.0, 0.0, 0.0),
        (0.0, 30.0, 0.0),
        (10.0, 0.0, 20.0),
        (-15.0, 25.0, 40.0),
      ]) {
        final f = _pack([_node(rx: r.$1, ry: r.$2, rz: r.$3)]);
        expect(_area(f, a, b, c), greaterThan(0), reason: 'front $r');
        expect(_area(f, a, c, b), lessThan(0), reason: 'back $r');
      }
    });

    test('positive rz turns clockwise on screen, like the editor', () {
      final flat = _pack([_node(x: 0, y: 0, z: 0, zDepth: 0)]);
      final rolled = _pack([_node(x: 0, y: 0, z: 0, zDepth: 0, rz: 30)]);
      final y0 = _ndc(flat, 0, 0.5, 0, 0).$2;
      final y1 = _ndc(rolled, 0, 0.5, 0, 0).$2;
      expect(y1, lessThan(y0)); // moved down on screen
    });

    test('flat nodes get a minimum thickness', () {
      final f = _pack([_node(zDepth: 0)]);
      final o = SceneGlFramePacker.vpFloats;
      // third model column = −d · (0, 0, 1) for an unrotated node
      expect(f.data[o + 10], closeTo(-SceneGlFramePacker.minDepthPx, 1e-4));
    });

    test('fitStageCam frames the whole stage plane', () {
      final doc = SceneDoc(name: 't', width: 720, height: 1280);
      final cam = SceneGlFramePacker.fitStageCam(doc);
      final tl = SceneProject.toNdc(cam, 0, 0, 0)!;
      final br = SceneProject.toNdc(cam, 720, 1280, 0)!;
      final mid = SceneProject.toNdc(cam, 360, 640, 0)!;
      expect(tl.$1, closeTo(-1, 1e-6));
      expect(tl.$2, closeTo(1, 1e-6));
      expect(br.$1, closeTo(1, 1e-6));
      expect(br.$2, closeTo(-1, 1e-6));
      expect(mid.$1, closeTo(0, 1e-6));
      expect(mid.$2, closeTo(0, 1e-6));
    });

    test('node rotations: mesh origin matches CPU centre under (rx,ry,rz)', () {
      // Mesh-local (0,0,0) is the bounds centre in stage space for every
      // rotation — the GPU path must land where the editor's toNdc does.
      for (final r in [
        (0.0, 0.0, 0.0),
        (25.0, 0.0, 0.0),
        (0.0, -40.0, 0.0),
        (0.0, 0.0, 55.0),
        (12.0, -18.0, 30.0),
      ]) {
        final node = _node(
            x: 120,
            y: 240,
            z: 20,
            w: 80,
            h: 60,
            zDepth: 40,
            rx: r.$1,
            ry: r.$2,
            rz: r.$3);
        final f = _pack([node]);
        final got = _ndc(f, 0, 0, 0, 0);
        // top-left (x,y) + half size → centre; z slab centre = z.
        final want = SceneProject.toNdc(_stageCam(), 160, 270, 20)!;
        expect(got.$1, closeTo(want.$1, 2e-3), reason: 'rxryrz=$r x');
        expect(got.$2, closeTo(want.$2, 2e-3), reason: 'rxryrz=$r y');
        expect(got.$3, closeTo(want.$3, 2e-3), reason: 'rxryrz=$r z');
      }
    });

    test('frustum cull drops nodes fully outside the camera', () {
      final inside = _node(id: 'in', x: 100, y: 100, z: 0, w: 40, h: 40);
      // Far outside the 800×600 stage-fit view.
      final outside = _node(id: 'out', x: 9000, y: 9000, z: 0, w: 40, h: 40);
      final f = _pack([inside, outside]);
      expect(f.nodeCount, 1);
      expect(f.nodeIds, ['in']);
    });

    test('frustum culling keeps rotated bounds that cross into the view', () {
      final node = _node(
        id: 'rotated-edge',
        x: 860,
        y: 170,
        z: 0,
        w: 40,
        h: 260,
        zDepth: 40,
        rz: 90,
      );
      final cam = _stageCam();
      expect(
        SceneProject.aabbVisible(
          cam,
          node.x,
          node.y,
          node.w,
          node.h,
          node.z,
          zDepth: node.zDepth,
          mode: SceneProjectMode.ndc,
        ),
        isFalse,
        reason: 'the authored unrotated bounds are fully off-screen',
      );

      final f = _pack([node], cam: cam);
      expect(f.nodeCount, 1, reason: 'the rotated mesh crosses the frustum');
    });

    test('frustum cull keeps a large node that covers the screen', () {
      // AABB that straddles the whole stage must not be false-culled.
      final wall = _node(id: 'wall', x: -200, y: -200, z: 0, w: 1200, h: 1000);
      final f = _pack([wall]);
      expect(f.nodeCount, 1);
    });

    test('camera node Euler is applied to the packed VP header', () {
      final camNode = SceneNode(
        id: 'cam',
        type: SceneNodeTypes.camera,
        name: 'Cam',
        x: 360,
        y: 640,
        z: -400,
        w: 1,
        h: 1,
        rx: -12,
        ry: 25,
        rz: 8,
      );
      final sprite = _node(id: 's', x: 360, y: 640, z: 80, w: 40, h: 40);
      final doc = SceneDoc(name: 't', width: 720, height: 1280, nodes: [
        camNode,
        sprite,
      ]);
      final cam = SceneGlFramePacker.cameraFor(doc);
      expect(cam.rx, closeTo(-12, 1e-9));
      expect(cam.ry, closeTo(25, 1e-9));
      expect(cam.rz, closeTo(8, 1e-9));

      final f = SceneGlFramePacker().pack(
        cam: cam,
        doc: doc,
        play: ScenePlayState.fromDoc(doc),
      );
      // VP is always written (even if frustum cull drops the sprite).
      final vp = cam.viewProjectionMatrix().m;
      for (var i = 0; i < 16; i++) {
        expect(f.data[i], closeTo(vp[i], vp[i].abs() * 1e-6 + 1e-6));
      }
      final fit = SceneGlFramePacker.fitStageCam(doc).viewProjectionMatrix().m;
      var maxDelta = 0.0;
      for (var i = 0; i < 16; i++) {
        final d = (f.data[i] - fit[i]).abs();
        if (d > maxDelta) maxDelta = d;
      }
      expect(maxDelta, greaterThan(1e-3),
          reason: 'rotated cam VP must differ from stage-fit');
    });

    test('unrotated camera node draws an on-stage sprite', () {
      final camNode = SceneNode(
        id: 'cam',
        type: SceneNodeTypes.camera,
        name: 'Cam',
        x: 360,
        y: 640,
        z: -400,
        w: 1,
        h: 1,
      );
      final sprite = _node(id: 's', x: 340, y: 620, z: 50, w: 40, h: 40);
      final doc = SceneDoc(name: 't', width: 720, height: 1280, nodes: [
        camNode,
        sprite,
      ]);
      final cam = SceneGlFramePacker.cameraFor(doc);
      final f = SceneGlFramePacker().pack(
        cam: cam,
        doc: doc,
        play: ScenePlayState.fromDoc(doc),
      );
      expect(f.nodeCount, 1);
      final got = _ndc(f, 0, 0, 0, 0);
      final want = SceneProject.toNdc(cam, 360, 640, 50)!;
      expect(got.$1, closeTo(want.$1, 2e-3));
      expect(got.$2, closeTo(want.$2, 2e-3));
      expect(got.$3, closeTo(want.$3, 2e-3));
    });
  });

  group('SceneGlFramePacker.cameraForPlay', () {
    SceneNode cam(String id, {double x = 10, double y = 20, double z = -240}) =>
        SceneNode(
          id: id,
          type: SceneNodeTypes.camera,
          name: 'Cam $id',
          x: x,
          y: y,
          z: z,
        );

    const player = SceneNode(
      id: 'p',
      type: SceneNodeTypes.sprite,
      name: 'Player',
      x: 100,
      y: 200,
      z: 30,
    );

    SceneDoc docOf(List<SceneNode> nodes) =>
        SceneDoc(name: 't', width: 720, height: 1280, nodes: nodes);

    test('follows the Player in XY and Z and keeps the camera depth gap', () {
      final doc = docOf([cam('c'), player]);
      final play = ScenePlayState.fromDoc(doc)
        ..update(0.05, const Offset(1, 0), 1.0, doc);
      final c = SceneGlFramePacker.cameraForPlay(doc, play);
      final center = play.playerCenter(doc)!;

      expect(center.dx, greaterThan(132)); // the Player really moved
      expect(play.playerZ, greaterThan(30));
      expect(c.cx, closeTo(center.dx, 1e-9));
      expect(c.cy, closeTo(center.dy, 1e-9));
      // Authored gap: camera z (-240) - player z (30) = -270.
      expect(c.cz, closeTo(play.playerZ - 270, 1e-9));
    });

    test('without a Player the camera node keeps its own pose', () {
      final doc = docOf([cam('c')]);
      final c = SceneGlFramePacker.cameraForPlay(
        doc,
        ScenePlayState.fromDoc(doc),
      );
      final own = SceneGlFramePacker.cameraFor(doc);
      expect(c.cx, own.cx);
      expect(c.cy, own.cy);
      expect(c.cz, own.cz);
    });

    test('without a camera node nothing follows: stage-fit camera', () {
      final doc = docOf([player]);
      final play = ScenePlayState.fromDoc(doc)
        ..update(0.05, const Offset(1, 0), 0, doc);
      final c = SceneGlFramePacker.cameraForPlay(doc, play);
      final fit = SceneGlFramePacker.fitStageCam(doc);
      expect(c.cx, fit.cx);
      expect(c.cy, fit.cy);
      expect(c.cz, fit.cz);
    });

    test('preferredId picks that camera, like the CPU painter', () {
      final doc = docOf([cam('c1', z: -240), cam('c2', z: -500)]);
      final play = ScenePlayState.fromDoc(doc);
      expect(SceneGlFramePacker.cameraForPlay(doc, play).cz, -240);
      expect(
        SceneGlFramePacker.cameraForPlay(doc, play, preferredId: 'c2').cz,
        -500,
      );
      // An unknown / non-camera id falls back to the first camera.
      expect(
        SceneGlFramePacker.cameraForPlay(doc, play, preferredId: 'nope').cz,
        -240,
      );
    });

    test('play orbit/zoom offsets match the CPU painter step for step', () {
      final doc = docOf([cam('c'), player]);
      final play = ScenePlayState.fromDoc(doc);
      const yaw = 18.0;
      const pitch = -7.0;
      const zoom = 140.0;

      // Exactly what `SceneRenderer.paint` does while playing: pick the camera,
      // orbit (zoom moves the eye along Z), then follow the Player and keep the
      // authored camera↔player depth gap.
      SceneCamFrame cpuCamera() {
        var c = SceneCamFrame.fromNodes(
          doc.nodes,
          stageW: doc.width.toDouble(),
          stageH: doc.height.toDouble(),
        )!;
        c = c.withOrbit(yaw, pitch, dZoom: zoom);
        final center = play.playerCenter(doc)!;
        return c.withEyeXyz(
          center.dx,
          center.dy,
          play.playerZ + (c.cz - play.playerAuthoredZ),
        );
      }

      final gpu = SceneGlFramePacker.cameraForPlay(
        doc,
        play,
        yawOffset: yaw,
        pitchOffset: pitch,
        zoomOffset: zoom,
      );
      final cpu = cpuCamera();
      expect(gpu.cx, closeTo(cpu.cx, 1e-9));
      expect(gpu.cy, closeTo(cpu.cy, 1e-9));
      expect(gpu.cz, closeTo(cpu.cz, 1e-9));
      expect(gpu.rx, closeTo(cpu.rx, 1e-9));
      expect(gpu.ry, closeTo(cpu.ry, 1e-9));

      // dZoom survives the follow eye: it used to be overwritten (dropped) when
      // the eye Z was computed from the un-orbited camera.
      final plain = SceneGlFramePacker.cameraForPlay(doc, play);
      final authoredCam = SceneCamFrame.fromNodes(
        doc.nodes,
        stageW: doc.width.toDouble(),
        stageH: doc.height.toDouble(),
      )!;
      expect(
        gpu.cz,
        closeTo(play.playerZ + (authoredCam.cz + zoom - play.playerAuthoredZ),
            1e-9),
      );
      // The zoom is not silently replaced by the plain follow eye.
      expect(gpu.cz, isNot(closeTo(plain.cz, 1e-9)));
      // And the orbit is a real change, not a no-op.
      expect(gpu.ry, isNot(closeTo(plain.ry, 1e-9)));
    });

    test('orbit applies without a Player too (no follow eye)', () {
      final doc = docOf([cam('c')]);
      final play = ScenePlayState.fromDoc(doc);
      final plain = SceneGlFramePacker.cameraForPlay(doc, play);
      final orbited = SceneGlFramePacker.cameraForPlay(
        doc,
        play,
        yawOffset: 12,
        zoomOffset: 90,
      );
      expect(orbited.ry, closeTo(plain.ry + 12, 1e-9));
      // Zoom shifts the eye along Z, like the CPU painter's withOrbit(dZoom:).
      expect(orbited.cz, closeTo(plain.cz + 90, 1e-9));
    });

    test('without a camera node the orbit offsets change nothing', () {
      final doc = docOf([player]);
      final play = ScenePlayState.fromDoc(doc);
      final c = SceneGlFramePacker.cameraForPlay(
        doc,
        play,
        yawOffset: 30,
        pitchOffset: 20,
        zoomOffset: 200,
      );
      final fit = SceneGlFramePacker.fitStageCam(doc);
      expect(c.cx, fit.cx);
      expect(c.cy, fit.cy);
      expect(c.cz, fit.cz);
      expect(c.ry, fit.ry);
    });
  });

  group('SceneGlFramePacker corrupt-input guards', () {
    test('NaN / Infinity coordinates and rotations never reach the frame', () {
      // Hand-edited JSON or a scripted move can poison a node; the packer is
      // the single source of the GL contract, so one non-finite float here
      // would rasterize undefined geometry on every device.
      final f = _pack([
        _node(x: double.nan, y: double.infinity, rz: double.nan),
        _node(id: 'b', z: double.negativeInfinity, rx: double.nan),
      ]);
      expect(f.nodeCount, 2, reason: 'both nodes stay visible after the guard');
      for (var i = 0; i < f.data.length; i++) {
        expect(
          f.data[i].isFinite,
          isTrue,
          reason: 'non-finite float at index $i in the packed frame',
        );
      }
    });

    test('zero / negative extents pack via the size guard, never degenerate',
        () {
      // w <= 0 falls back to 1 px in ScenePose.size and flat z to minDepthPx,
      // so a written model diagonal can never be zero (det == 0 downstream).
      final f = _pack([_node(w: 0, h: -32, zDepth: 0)]);
      for (final v in f.data) {
        expect(v.isFinite, isTrue);
      }
      if (f.nodeCount == 1) {
        const o = SceneGlFramePacker.vpFloats;
        final d = f.data;
        // Columns of R · diag(w, −h, −d): each scale factor must be non-zero.
        for (final i in [o, o + 5, o + 10]) {
          expect(d[i].abs(), greaterThan(0),
              reason: 'degenerate zero scale at model diagonal');
          expect(d[i].isFinite, isTrue);
        }
      }
      // A 1 px node is LOD-dropped (minLodStagePx) rather than drawn
      // degenerate — both outcomes are safe; a NaN/zero diagonal is not.
      expect(f.nodeCount, lessThanOrEqualTo(1));
    });
  });
}
