import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'scene_model.dart';
import 'scene_command.dart';
import 'scene_tool_registry.dart';

/// Edit-time scene mutations (select, move, resize, points, reorder).
///
/// Owns [doc], selection, dirty flag, and pose-drag latch. UI listens via
/// [ChangeNotifier]; file IO / play loop stay in the tab.
class SceneEditController extends ChangeNotifier {
  SceneDoc? _doc;
  SceneDoc? get doc => _doc;

  String? selectedNodeId;
  int? editPointIndex;
  bool dirty = false;

  /// True while an async scene load/reload is in flight (set by the scene
  /// tab around `_service.load`). While set, [executeTool] rejects with a
  /// `scene_busy` error: applying a mutation to the outgoing document would
  /// be silently wiped by the trailing `bindDoc`, so it must fail loudly
  /// instead. The tab clears it before binding the newly loaded document
  /// (its notification flushes the bridge queue, which must see an unlocked
  /// editor).
  bool mutationLocked = false;

  /// True while a corner or the rotate handle owns the pointer.
  /// Stops the body-drag recognizer from also translating the node.
  bool poseDrag = false;

  final TextEditingController nameCtrl = TextEditingController();
  String? _nameEditNodeId;

  double _pendingNudgeDx = 0;
  double _pendingNudgeDy = 0;
  bool _nudgeFrameScheduled = false;
  static const int historyLimit = 100;
  final List<SceneCommand> _undo = <SceneCommand>[];
  final List<SceneCommand> _redo = <SceneCommand>[];

  int get undoCount => _undo.length;
  int get redoCount => _redo.length;
  bool get canUndo => _doc != null && _undo.isNotEmpty;
  bool get canRedo => _doc != null && _redo.isNotEmpty;

  /// Monotonic document-edit generation. The scene tab uses this to force a
  /// GPU sync even when two different documents have the same content hash.
  int _revision = 0;
  int get revision => _revision;

  void _commitForward(SceneCommandResult result, {bool clearRedo = true}) {
    _doc = result.doc;
    _undo.add(result.inverse!);
    if (_undo.length > historyLimit) _undo.removeAt(0);
    if (clearRedo) _redo.clear();
    _revision++;
    dirty = true;
    notifyListeners();
  }

  void _commitBackward(SceneCommandResult result) {
    _doc = result.doc;
    _redo.add(result.inverse!);
    _revision++;
    dirty = true;
    notifyListeners();
  }

  bool executeCommand(SceneCommand command) {
    final doc = _doc;
    if (doc == null) return false;
    final result = SceneCommandExecutor.execute(doc, command);
    if (!result.succeeded) return false;
    _commitForward(result);
    return true;
  }

  /// Execute a validated registry tool and record the same bounded history as
  /// an editor-originated command. The returned response is JSON-ready and
  /// contains a structured error rather than throwing on bad input.
  Map<String, Object?> executeTool(
    String toolName,
    Map<String, Object?> args,
  ) {
    // Async scene load in flight (project/scene switch, reload): the doc is
    // about to be replaced, so any mutation would be silently discarded by
    // the trailing bindDoc. Reject explicitly instead of losing the edit.
    if (mutationLocked) {
      return SceneToolRegistry.errorResponse(
        const SceneCommandError(
          'scene_busy',
          'scene load in flight; tool mutations are paused until it completes',
        ),
      );
    }
    final doc = _doc;
    if (doc == null) {
      return SceneToolRegistry.errorResponse(
        const SceneCommandError('no_scene', 'no scene is bound'),
      );
    }
    late final SceneCommand command;
    late final SceneCommandResult result;
    late final Map<String, Object?> response;
    try {
      command = SceneToolRegistry.decode(toolName, args);
      result = SceneCommandExecutor.execute(doc, command);
      response = SceneToolRegistry.responseFor(command, result);
    } catch (e) {
      return SceneToolRegistry.errorResponse(e);
    }
    if (result.succeeded) _commitForward(result);
    return response;
  }

  bool undo() {
    if (_undo.isEmpty || _doc == null) return false;
    final inverse = _undo.removeLast();
    final result = SceneCommandExecutor.execute(_doc!, inverse);
    if (!result.succeeded) {
      _undo.add(inverse);
      return false;
    }
    _commitBackward(result);
    return true;
  }

  bool redo() {
    if (_redo.isEmpty || _doc == null) return false;
    final command = _redo.removeLast();
    final result = SceneCommandExecutor.execute(_doc!, command);
    if (!result.succeeded) {
      _redo.add(command);
      return false;
    }
    _commitForward(result, clearRedo: false);
    return true;
  }

  /// Replace the working document (load / select / create).
  /// When [resetSelection] is true, clears selection and point edit.
  void bindDoc(SceneDoc? doc, {bool resetSelection = true}) {
    _doc = doc;
    if (resetSelection) {
      selectedNodeId = null;
      editPointIndex = null;
      _nameEditNodeId = null;
      nameCtrl.clear();
    }
    dirty = false;
    _undo.clear();
    _redo.clear();
    _revision++;
    notifyListeners();
  }

  /// Mark clean after a successful save (doc unchanged).
  void markClean() {
    if (!dirty) return;
    dirty = false;
    notifyListeners();
  }

  void beginPoseDrag() {
    poseDrag = true;
  }

  void endPoseDrag() {
    poseDrag = false;
  }

  /// Set active vertex index (or null to hide the points pad).
  void setEditPointIndex(int? index) {
    if (editPointIndex == index) return;
    editPointIndex = index;
    notifyListeners();
  }

  // ---- node list / selection ------------------------------------------------

  void addNode({String type = SceneNodeTypes.sprite}) {
    final doc = _doc;
    if (doc == null) return;
    final n = doc.nodes.length;
    final col = n % 4;
    final row = n ~/ 4;
    final t = SceneNodeTypes.normalize(type);
    final isCam = t == SceneNodeTypes.camera;
    final node = SceneNode(
      id: 'n_${DateTime.now().microsecondsSinceEpoch}',
      type: t,
      name: isCam ? 'Camera ${n + 1}' : 'Sprite ${n + 1}',
      x: 80.0 + col * 120,
      y: 80.0 + row * 120,
      // Cameras sit behind the stage (negative z) so sprites at z≈0 have
      // depth > near and show up in NDC mode without hand-tuning.
      z: isCam ? -240 : 0,
      w: isCam ? 48 : 64,
      h: isCam ? 48 : 64,
      color: ScenePalette.forType(t),
      fov: isCam ? SceneNode.defaultFov : SceneNode.defaultFov,
      near: isCam ? SceneNode.defaultNear : SceneNode.defaultNear,
      far: isCam ? SceneNode.defaultFar : SceneNode.defaultFar,
    );
    if (!executeCommand(AddNode(node, doc.nodes.length))) return;
    selectedNodeId = node.id;
    _syncNameField(node);
  }

  void setNodeType(String type) {
    final t = SceneNodeTypes.normalize(type);
    final doc = _doc;
    final id = selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? current;
    for (final n in doc.nodes) {
      if (n.id == id) {
        current = n;
        break;
      }
    }
    if (current == null) return;
    // Keep color unless switching to camera and still on a sprite default.
    final color = t == SceneNodeTypes.camera &&
            current.color == ScenePalette.forType(SceneNodeTypes.sprite)
        ? ScenePalette.forType(t)
        : current.color;
    // Cameras stay axis-aligned rects — drop polygon verts.
    final updated = t == SceneNodeTypes.camera
        ? current.copyWith(type: t, color: color, clearPoints: true)
        : current.copyWith(type: t, color: color);
    _doc = doc.withNodeUpdated(updated);
    selectedNodeId = id;
    if (t == SceneNodeTypes.camera) editPointIndex = null;
    dirty = true;
    notifyListeners();
  }

  void setNodeColor(int argb) {
    updateSelectedNode((n) => n.copyWith(color: argb));
  }

  /// Set the scene key-light direction and ambient via the undoable
  /// [SetSceneLighting] command. Invalid input (non-finite components or
  /// ambient outside 0..1) is rejected with zero mutation — matching the
  /// command's reject-not-clamp contract. Lighting is scene-level, so no node
  /// selection is required.
  void setSceneLighting(
      double lightX, double lightY, double lightZ, double ambient) {
    final doc = _doc;
    if (doc == null) return;
    if (!lightX.isFinite ||
        !lightY.isFinite ||
        !lightZ.isFinite ||
        !ambient.isFinite ||
        ambient < 0 ||
        ambient > 1) {
      return;
    }
    executeCommand(SetSceneLighting(lightX, lightY, lightZ, ambient));
  }

  /// Apply a hex colour to the selected node. Accepts `#RRGGBB`, `#AARRGGBB`,
  /// or the bare forms; invalid input is a no-op (structured error, no mutation)
  /// so a typo never crashes the editor.
  void setNodeColorHex(String hex) {
    final parsed = _parseHexColor(hex);
    if (parsed == null) return;
    setNodeColor(parsed);
  }

  static int? _parseHexColor(String hex) {
    var s = hex.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('#')) s = s.substring(1);
    if (s.length == 6) {
      final v = int.tryParse(s, radix: 16);
      if (v == null) return null;
      return 0xFF000000 | v;
    }
    if (s.length == 8) {
      final v = int.tryParse(s, radix: 16);
      if (v == null) return null;
      return v & 0xFFFFFFFF;
    }
    return null;
  }

  void toggleGrid() {
    final doc = _doc;
    if (doc == null) return;
    _doc = doc.copyWith(showGrid: !doc.showGrid);
    dirty = true;
    notifyListeners();
  }

  /// Fills an existing (already-saved) empty scene with the visible starter
  /// stage: ground, crates, sword, camera + grid on. Ids already present are
  /// skipped, so pressing it twice is harmless and it never clobbers content.
  void addStarterStage() {
    final doc = _doc;
    if (doc == null) return;
    final have = doc.nodes.map((n) => n.id).toSet();
    final extra = SceneDoc.starter(doc.name)
        .nodes
        .where((n) => !have.contains(n.id))
        .toList();
    if (extra.isEmpty && doc.showGrid) return;
    _doc = doc.copyWith(nodes: [...doc.nodes, ...extra], showGrid: true);
    dirty = true;
    notifyListeners();
  }

  void removeSelectedNode() {
    final doc = _doc;
    final id = selectedNodeId;
    if (doc == null || id == null) return;
    if (!executeCommand(RemoveNode(id))) return;
    selectedNodeId = null;
    editPointIndex = null;
    _nameEditNodeId = null;
    nameCtrl.clear();
  }

  /// delta -1 = send backward (earlier paint), +1 = bring forward (later paint).
  void reorderNode(String id, int delta) {
    final doc = _doc;
    if (doc == null || delta == 0) return;
    final list = List<SceneNode>.from(doc.nodes);
    final i = list.indexWhere((n) => n.id == id);
    if (i < 0) return;
    final j = (i + delta).clamp(0, list.length - 1);
    if (j == i) return;
    final node = list.removeAt(i);
    list.insert(j, node);
    _doc = doc.copyWith(nodes: list);
    selectedNodeId = id;
    dirty = true;
    notifyListeners();
  }

  void _syncNameField(SceneNode? node) {
    if (node == null) {
      _nameEditNodeId = null;
      nameCtrl.clear();
      return;
    }
    if (_nameEditNodeId != node.id) {
      _nameEditNodeId = node.id;
      nameCtrl.text = node.name;
    }
  }

  void selectNode(String id) {
    final doc = _doc;
    if (doc == null) return;
    SceneNode? node;
    for (final n in doc.nodes) {
      if (n.id == id) {
        node = n;
        break;
      }
    }
    final same = selectedNodeId == id;
    selectedNodeId = id;
    // Re-tapping the same polygon must not wipe the active vertex —
    // that was dropping pad control mid-edit.
    if (!same) {
      editPointIndex = (node != null && node.hasPoints) ? 0 : null;
    } else if (node != null &&
        node.hasPoints &&
        editPointIndex != null &&
        (editPointIndex! < 0 || editPointIndex! >= node.points!.length)) {
      editPointIndex = 0;
    }
    _syncNameField(node);
    notifyListeners();
  }

  void updateSelectedNode(SceneNode Function(SceneNode) fn) {
    final current = resolveNode(selectedNodeId ?? '');
    if (current == null) return;
    final updated = fn(current);
    if (updated.rx != current.rx ||
        updated.ry != current.ry ||
        updated.rz != current.rz) {
      executeCommand(
          RotateNode(current.id, updated.rx, updated.ry, updated.rz));
    } else if (updated.gameplayRole != current.gameplayRole) {
      executeCommand(SetNodeRole(current.id, updated.gameplayRole));
    } else {
      const props = [
        'name',
        'color',
        'mesh',
        'sprite',
        'z',
        'zDepth',
        'fov',
        'near',
        'far'
      ];
      for (final property in props) {
        final before = _property(current, property);
        final after = _property(updated, property);
        if (before != after)
          executeCommand(SetNodeProperty(current.id, property, after));
      }
    }
    if (_nameEditNodeId == current.id && updated.name != nameCtrl.text) {
      nameCtrl.text = updated.name;
    }
  }

  Object _property(SceneNode n, String key) => switch (key) {
        'name' => n.name,
        'color' => n.color,
        'mesh' => n.mesh,
        'sprite' => n.sprite,
        'z' => n.z,
        'zDepth' => n.zDepth,
        'fov' => n.fov,
        'near' => n.near,
        'far' => n.far,
        _ => throw ArgumentError.value(key),
      };

  bool setNodeRole(String id, SceneGameplayRole role) =>
      executeCommand(SetNodeRole(id, role));

  bool setParent(String id, String parentId) =>
      executeCommand(SetParent(id, parentId));

  bool rotateNode(String id,
          {required double rx, required double ry, required double rz}) =>
      executeCommand(RotateNode(id, rx, ry, rz));

  void renameSelected(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    updateSelectedNode((n) => n.copyWith(name: trimmed));
  }

  // ---- transform ------------------------------------------------------------

  void resizeSelected(double delta) {
    // Prefer vertex-aware path so points mode bbox stays in sync.
    nudgeSelected(dw: delta, dh: delta);
  }

  /// Nudge position or size by small steps (bottom transform strip).
  void nudgeSelected({
    double dx = 0,
    double dy = 0,
    double dw = 0,
    double dh = 0,
  }) {
    final doc = _doc;
    final id = selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? current;
    for (final n in doc.nodes) {
      if (n.id == id) {
        current = n;
        break;
      }
    }
    if (current == null) return;

    // Points mode: shift or scale vertices, then refresh bounds.
    if (current.hasPoints) {
      var pts = List<ScenePoint>.from(current.points!);
      if (dx != 0 || dy != 0) {
        pts = pts.map((p) => ScenePoint(p.x + dx, p.y + dy)).toList();
      }
      if (dw != 0 || dh != 0) {
        final b = SceneNode.boundsOf(pts);
        final ox = b.$1;
        final oy = b.$2;
        final ow = b.$3 <= 0 ? 1.0 : b.$3;
        final oh = b.$4 <= 0 ? 1.0 : b.$4;
        final nw = (ow + dw).clamp(24.0, 512.0);
        final nh = (oh + dh).clamp(24.0, 512.0);
        final sx = nw / ow;
        final sy = nh / oh;
        pts = pts
            .map(
              (p) => ScenePoint(
                ox + (p.x - ox) * sx,
                oy + (p.y - oy) * sy,
              ),
            )
            .toList();
      }
      // Keep inside stage after nudge (apply X/Y independently; no overwrite).
      final b2 = SceneNode.boundsOf(pts);
      var shiftX = 0.0;
      var shiftY = 0.0;
      if (b2.$1 < 0) {
        shiftX = -b2.$1;
      } else if (b2.$1 + b2.$3 > doc.width) {
        shiftX = doc.width - (b2.$1 + b2.$3);
      }
      if (b2.$2 < 0) {
        shiftY = -b2.$2;
      } else if (b2.$2 + b2.$4 > doc.height) {
        shiftY = doc.height - (b2.$2 + b2.$4);
      }
      if (shiftX != 0 || shiftY != 0) {
        pts = pts.map((p) => ScenePoint(p.x + shiftX, p.y + shiftY)).toList();
      }
      final b3 = SceneNode.boundsOf(pts);
      _doc = doc.withNodeUpdated(
        current.copyWith(
          x: b3.$1,
          y: b3.$2,
          w: b3.$3,
          h: b3.$4,
          points: pts,
        ),
      );
      selectedNodeId = id;
      dirty = true;
      notifyListeners();
      return;
    }

    var nx = current.x + dx;
    var ny = current.y + dy;
    var nw = current.w + dw;
    var nh = current.h + dh;
    if (nw < 24) nw = 24;
    if (nh < 24) nh = 24;
    if (nx < 0) nx = 0;
    if (ny < 0) ny = 0;
    if (nx + nw > doc.width) {
      if (dw != 0) {
        nw = doc.width - nx;
      } else {
        nx = doc.width - nw;
      }
    }
    if (ny + nh > doc.height) {
      if (dh != 0) {
        nh = doc.height - ny;
      } else {
        ny = doc.height - nh;
      }
    }
    nw = nw.clamp(24.0, 512.0).toDouble();
    nh = nh.clamp(24.0, 512.0).toDouble();
    executeCommand(ResizeNode(id, nx, ny, nw, nh));
    selectedNodeId = id;
  }

  void moveNode(String id, double x, double y) {
    final doc = _doc;
    final node = resolveNode(id);
    if (doc == null || node == null || !x.isFinite || !y.isFinite) return;
    final maxX = (doc.width - node.w).clamp(0, doc.width.toDouble()).toDouble();
    final maxY =
        (doc.height - node.h).clamp(0, doc.height.toDouble()).toDouble();
    executeCommand(
        MoveNode(id, x.clamp(0, maxX).toDouble(), y.clamp(0, maxY).toDouble()));
    selectedNodeId = id;
  }

  /// Resize with optional origin shift (for non-BR corners). Clamps inside stage.
  void resizeNode(
    String id, {
    required double w,
    required double h,
    double? x,
    double? y,
    bool lockCenter = false,
  }) {
    final doc = _doc;
    if (doc == null) return;
    final nodes = doc.nodes;
    final index = nodes.indexWhere((n) => n.id == id);
    if (index < 0 || !w.isFinite || !h.isFinite) return;
    final n = nodes[index];
    double nx;
    double ny;
    double nw;
    double nh;
    if (lockCenter) {
      nw = w.clamp(24.0, 512.0).toDouble();
      nh = h.clamp(24.0, 512.0).toDouble();
      if (nw > doc.width) nw = doc.width.toDouble();
      if (nh > doc.height) nh = doc.height.toDouble();
      final cx = n.x + n.w / 2;
      final cy = n.y + n.h / 2;
      nx = (cx - nw / 2).clamp(0.0, math.max(0.0, doc.width - nw)).toDouble();
      ny = (cy - nh / 2).clamp(0.0, math.max(0.0, doc.height - nh)).toDouble();
    } else {
      nx = x ?? n.x;
      ny = y ?? n.y;
      nw = w;
      nh = h;
      if (nw < 24) {
        if (x != null) nx = n.x + n.w - 24;
        nw = 24;
      }
      if (nh < 24) {
        if (y != null) ny = n.y + n.h - 24;
        nh = 24;
      }
      if (nx < 0) {
        nw += nx;
        nx = 0;
      }
      if (ny < 0) {
        nh += ny;
        ny = 0;
      }
      if (nx + nw > doc.width) nw = doc.width - nx;
      if (ny + nh > doc.height) nh = doc.height - ny;
      final maxW = (doc.width - nx).clamp(0.0, 512.0).toDouble();
      final maxH = (doc.height - ny).clamp(0.0, 512.0).toDouble();
      final minW = maxW >= 24 ? 24.0 : maxW;
      final minH = maxH >= 24 ? 24.0 : maxH;
      nw = nw.clamp(minW, maxW).toDouble();
      nh = nh.clamp(minH, maxH).toDouble();
    }
    if (executeCommand(ResizeNode(id, nx, ny, nw, nh))) selectedNodeId = id;
  }

  // ---- points / polygon mode ------------------------------------------------

  /// Selected node that is in freeform points mode (for control pad).
  SceneNode? get pointsEditNode {
    final doc = _doc;
    final id = selectedNodeId;
    if (doc == null || id == null) return null;
    for (final n in doc.nodes) {
      if (n.id == id && n.hasPoints) return n;
    }
    return null;
  }

  void enablePointsOnSelected() {
    final doc = _doc;
    final id = selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? cur;
    for (final n in doc.nodes) {
      if (n.id == id) {
        cur = n;
        break;
      }
    }
    if (cur == null || cur.hasPoints) return;
    // Cameras stay rect for now.
    if (cur.type == SceneNodeTypes.camera) return;
    final pts = cur.rectAsPoints();
    _doc = doc.withNodeUpdated(cur.copyWith(points: pts));
    selectedNodeId = id;
    editPointIndex = 0; // start on first vertex for pad control
    dirty = true;
    notifyListeners();
  }

  void clearPointsOnSelected() {
    final doc = _doc;
    final id = selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? cur;
    for (final n in doc.nodes) {
      if (n.id == id) {
        cur = n;
        break;
      }
    }
    if (cur == null || !cur.hasPoints) return;
    _doc = doc.withNodeUpdated(cur.copyWith(clearPoints: true));
    selectedNodeId = id;
    editPointIndex = null;
    dirty = true;
    notifyListeners();
  }

  void movePoint(String id, int index, double sceneX, double sceneY) {
    final doc = _doc;
    if (doc == null) return;
    final nodes = doc.nodes.map((n) {
      if (n.id != id || !n.hasPoints) return n;
      if (index < 0 || index >= n.points!.length) return n;
      final sx = sceneX.clamp(0.0, doc.width.toDouble());
      final sy = sceneY.clamp(0.0, doc.height.toDouble());
      final pts = List<ScenePoint>.from(n.points!);
      pts[index] = ScenePoint(sx, sy);
      final b = SceneNode.boundsOf(pts);
      return n.copyWith(x: b.$1, y: b.$2, w: b.$3, h: b.$4, points: pts);
    }).toList();
    _doc = doc.copyWith(nodes: nodes);
    selectedNodeId = id;
    editPointIndex = index;
    dirty = true;
    notifyListeners();
  }

  /// Nudge the active vertex. Coalesces to one notify per frame.
  void nudgeSelectedPoint({double dx = 0, double dy = 0}) {
    if (dx == 0 && dy == 0) return;
    _pendingNudgeDx += dx;
    _pendingNudgeDy += dy;
    if (_nudgeFrameScheduled) return;
    _nudgeFrameScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _nudgeFrameScheduled = false;
      final pdx = _pendingNudgeDx;
      final pdy = _pendingNudgeDy;
      _pendingNudgeDx = 0;
      _pendingNudgeDy = 0;
      if (pdx == 0 && pdy == 0) return;
      final id = selectedNodeId;
      final i = editPointIndex;
      if (id == null || i == null) return;
      final nodes = _doc?.nodes;
      if (nodes == null) return;
      for (final e in nodes) {
        if (e.id == id && e.hasPoints && i >= 0 && i < e.points!.length) {
          final p = e.points![i];
          movePoint(id, i, p.x + pdx, p.y + pdy);
          return;
        }
      }
    });
  }

  /// Insert a vertex after the selected point (or last). Midpoint of that edge.
  void addPointOnSelected() {
    final doc = _doc;
    final id = selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? cur;
    for (final n in doc.nodes) {
      if (n.id == id) {
        cur = n;
        break;
      }
    }
    if (cur == null || !cur.hasPoints) return;
    final pts = List<ScenePoint>.from(cur.points!);
    final n = pts.length;
    final i = (editPointIndex ?? (n - 1)).clamp(0, n - 1);
    final a = pts[i];
    final b = pts[(i + 1) % n];
    final mid = ScenePoint((a.x + b.x) / 2, (a.y + b.y) / 2);
    pts.insert(i + 1, mid);
    final box = SceneNode.boundsOf(pts);
    _doc = doc.withNodeUpdated(
      cur.copyWith(
        x: box.$1,
        y: box.$2,
        w: box.$3,
        h: box.$4,
        points: pts,
      ),
    );
    selectedNodeId = id;
    editPointIndex = i + 1;
    dirty = true;
    notifyListeners();
  }

  /// Remove selected vertex; keep at least 3.
  /// If no vertex is selected, removes the last one.
  void removePointOnSelected() {
    final doc = _doc;
    final id = selectedNodeId;
    if (doc == null || id == null) return;
    SceneNode? cur;
    for (final n in doc.nodes) {
      if (n.id == id) {
        cur = n;
        break;
      }
    }
    if (cur == null || !cur.hasPoints) return;
    final pts = List<ScenePoint>.from(cur.points!);
    if (pts.length <= 3) return;
    var i = editPointIndex;
    if (i == null || i < 0 || i >= pts.length) {
      i = pts.length - 1;
    }
    pts.removeAt(i);
    final box = SceneNode.boundsOf(pts);
    final nextIdx = i >= pts.length ? pts.length - 1 : i;
    _doc = doc.withNodeUpdated(
      cur.copyWith(
        x: box.$1,
        y: box.$2,
        w: box.$3,
        h: box.$4,
        points: pts,
      ),
    );
    selectedNodeId = id;
    editPointIndex = nextIdx;
    dirty = true;
    notifyListeners();
  }

  SceneNode? resolveNode(String id) {
    final nodes = _doc?.nodes;
    if (nodes == null) return null;
    for (final e in nodes) {
      if (e.id == id) return e;
    }
    return null;
  }

  @override
  void dispose() {
    _nudgeFrameScheduled = false;
    _pendingNudgeDx = 0;
    _pendingNudgeDy = 0;
    nameCtrl.dispose();
    super.dispose();
  }
}
