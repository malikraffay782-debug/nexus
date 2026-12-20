import 'dart:convert';
import 'dart:math' as math;

/// Known node types for the 2D stage (extensible later).
class SceneNodeTypes {
  static const sprite = 'sprite';
  static const camera = 'camera';
  static const List<String> all = [sprite, camera];

  static String normalize(String? raw) {
    final t = (raw ?? sprite).trim().toLowerCase();
    return all.contains(t) ? t : sprite;
  }
}

/// Built-in gameplay classification for a scene node.
///
/// `automatic` preserves existing projects by deriving a role from legacy
/// names. Explicit roles are saved in the node JSON and override its name.
enum SceneGameplayRole {
  automatic('Auto (legacy names)'),
  player('Player'),
  solid('Solid'),
  trigger('Trigger'),
  collectible('Collectible'),
  hazard('Hazard'),
  checkpoint('Checkpoint'),
  respawn('Respawn'),
  win('Win'),
  decoration('Decoration');

  const SceneGameplayRole(this.label);

  final String label;

  static SceneGameplayRole fromJson(Object? raw) {
    if (raw is! String) return automatic;
    final value = raw.trim().toLowerCase();
    for (final role in values) {
      if (role.name == value) return role;
    }
    // Unknown future roles must not make an otherwise readable scene fail.
    return automatic;
  }

  /// Compatibility mapping for scenes saved before explicit roles existed.
  static SceneGameplayRole inferLegacy(String rawName) {
    final name = rawName.trim().toLowerCase();
    if (name == 'player') return SceneGameplayRole.player;
    if (name.startsWith('triggercoin')) return SceneGameplayRole.collectible;
    if (name.startsWith('triggerhazard')) return SceneGameplayRole.hazard;
    if (name.startsWith('triggercheckpoint')) {
      return SceneGameplayRole.checkpoint;
    }
    if (name.startsWith('triggerrespawn')) return SceneGameplayRole.respawn;
    if (name.startsWith('triggerwin')) return SceneGameplayRole.win;
    if (name.startsWith('trigger')) return SceneGameplayRole.trigger;
    if (name.startsWith('_')) return SceneGameplayRole.decoration;
    return SceneGameplayRole.solid;
  }

  bool get isTrigger => switch (this) {
        SceneGameplayRole.trigger ||
        SceneGameplayRole.collectible ||
        SceneGameplayRole.hazard ||
        SceneGameplayRole.checkpoint ||
        SceneGameplayRole.respawn ||
        SceneGameplayRole.win =>
          true,
        _ => false,
      };
}

/// Default palette (ARGB ints). UI uses Color(argb).
class ScenePalette {
  static const List<int> colors = [
    0xFF7C4DFF, // purple
    0xFF42A5F5, // blue
    0xFF66BB6A, // green
    0xFFFFCA28, // amber
    0xFFEF5350, // red
    0xFF26C6DA, // cyan
    0xFFFF7043, // deep orange
    0xFFBDBDBD, // grey (cameras default)
  ];

  static int forType(String type) =>
      type == SceneNodeTypes.camera ? colors.last : colors.first;
}

/// Built-in mesh ids that map to samples/cpp GameAssets.hpp makers.
/// Custom ids (`^[a-z][a-z0-9_]{0,31}$`) resolve via [SceneMeshCache]
/// from `assets/meshes/{id}.json`. Empty / invalid = no mesh.
class SceneMeshes {
  static const none = '';
  static const sword = 'sword';
  static const crate = 'crate';
  static const chest = 'chest';
  static const metalcase = 'metalcase';

  static const List<String> all = [none, sword, crate, chest, metalcase];

  /// Built-in ids only (excludes [none]).
  static const Set<String> builtin = {sword, crate, chest, metalcase};

  static final RegExp _customId = RegExp(r'^[a-z][a-z0-9_]{0,31}$');

  static String normalize(String? raw) {
    final t = (raw ?? '').trim().toLowerCase();
    if (t.isEmpty) return none;
    if (all.contains(t)) return t;
    // Custom mesh token — loader decides if file exists.
    if (_customId.hasMatch(t)) return t;
    return none;
  }

  static String label(String id) {
    switch (normalize(id)) {
      case sword:
        return 'Sword';
      case crate:
        return 'Crate';
      case chest:
        return 'Chest';
      case metalcase:
        return 'Metal case';
      case none:
        return 'None';
      default:
        // Custom id — show token as-is.
        return id;
    }
  }
}

/// Sprite path helper — only sandbox-safe assets/ relative paths.
class SceneSprites {
  SceneSprites._();

  static const none = '';

  /// Allow only `assets/...` with simple segments (no `..`, no absolute).
  static String normalize(String? raw) {
    final t = (raw ?? '').trim().replaceAll('\\', '/');
    if (t.isEmpty) return none;
    if (t.startsWith('/') || t.contains('..')) return none;
    if (!t.startsWith('assets/')) return none;
    final parts = t.split('/');
    if (parts.any((p) => p.isEmpty || p == '.' || p == '..')) return none;
    if (t.length > 180) return none;
    final lower = t.toLowerCase();
    if (!(lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.webp'))) {
      return none;
    }
    return t;
  }
}

/// One vertex in scene space (used when a node is in points/edit mode).
class ScenePoint {
  const ScenePoint(this.x, this.y);

  final double x;
  final double y;

  Map<String, dynamic> toJson() => {'x': x, 'y': y};

  factory ScenePoint.fromJson(Map<String, dynamic> json) {
    // NaN / Infinity from hand-edited JSON must not poison boundsOf() —
    // min/max with NaN silently returns NaN and the whole polygon dies.
    // Double literals (0.0, not 0): without a double context an int
    // literal would widen these locals to num and fail the constructor.
    final x = (json['x'] as num?)?.toDouble() ?? 0.0;
    final y = (json['y'] as num?)?.toDouble() ?? 0.0;
    return ScenePoint(x.isFinite ? x : 0.0, y.isFinite ? y : 0.0);
  }

  ScenePoint copyWith({double? x, double? y}) =>
      ScenePoint(x ?? this.x, y ?? this.y);
}

/// One scene node shared by the editor, play simulation, and renderers.
///
/// When [points] is null the node is an axis-aligned rect (x,y,w,h).
/// When [points] is set it is a freeform polygon; x/y/w/h stay the
/// bounding box for list/sidebar and coarse drag.
///
/// 3D foundation (additive, backward-compatible):
/// - [z] depth in scene units (default 0). Used later for sort / projection.
/// - [zDepth] AABB thickness along Z.
/// - [rx] / [ry] / [rz] orientation in degrees (default 0).
///   Rects, cameras, and polygons paint them around the bounds center.
///   Polygon verts stay stored in scene space; the pose is visual.
/// - [fov] / [near] / [far] are meaningful on camera nodes; sprites ignore them
///   in the 2D painter but still persist for future 3D run path.
class SceneNode {
  const SceneNode({
    required this.id,
    required this.type,
    required this.name,
    required this.x,
    required this.y,
    this.z = defaultZ,
    this.zDepth = defaultZDepth,
    this.rx = 0,
    this.ry = 0,
    this.rz = 0,
    this.w = 64,
    this.h = 64,
    this.color = 0xFF7C4DFF,
    this.points,
    this.mesh = '',
    this.sprite = '',
    this.gameplayRole = SceneGameplayRole.automatic,
    this.fov = defaultFov,
    this.near = defaultNear,
    this.far = defaultFar,
    this.parentId = '',
  });

  static const double defaultZ = 0;

  /// Zero = flat plane (legacy). >0 = AABB thickness along Z around [z].
  static const double defaultZDepth = 0;
  static const double defaultFov = 60;
  static const double defaultNear = 0.1;
  static const double defaultFar = 1000;

  final String id;
  final String type;
  final String name;
  final double x;
  final double y;

  /// Depth (scene units). Default 0 keeps existing 2D behaviour.
  final double z;

  /// Z-thickness for 3D AABB. 0 = flat at [z]; >0 → [z − d/2, z + d/2].
  final double zDepth;

  /// Rotation about local X, degrees. Pitch. 0 = legacy flat rect.
  final double rx;

  /// Rotation about local Y, degrees. Yaw. Painted as width foreshorten.
  final double ry;

  /// Rotation about local Z, degrees. Roll. Painted as canvas rotation.
  final double rz;
  final double w;
  final double h;

  /// ARGB packed color for stage paint.
  final int color;

  /// Optional polygon vertices in scene space. Null = rect node.
  final List<ScenePoint>? points;

  /// Optional GameAssets mesh id (sword/crate/chest/metalcase). Empty = none.
  final String mesh;

  /// Optional sprite under assets/ (e.g. assets/hero.png). Empty = solid color.
  final String sprite;

  /// Gameplay classification. `automatic` keeps old name-based scenes working.
  final SceneGameplayRole gameplayRole;

  /// Vertical field of view in degrees (camera nodes).
  final double fov;

  /// Near clip plane (camera nodes).
  final double near;

  /// Far clip plane (camera nodes).
  final double far;

  /// Optional parent node id for hierarchical transforms. Empty = root.
  final String parentId;

  bool get hasPoints => points != null && points!.length >= 3;

  bool get isCamera => type == SceneNodeTypes.camera;

  /// Explicit role wins; older scenes resolve their names through the legacy
  /// mapper. Cameras remain editor-only regardless of accidental role data.
  SceneGameplayRole get resolvedGameplayRole {
    if (isCamera) return SceneGameplayRole.decoration;
    if (gameplayRole != SceneGameplayRole.automatic) return gameplayRole;
    return SceneGameplayRole.inferLegacy(name);
  }

  String get gameplayRoleDisplayLabel =>
      gameplayRole == SceneGameplayRole.automatic
          ? 'Auto · ${resolvedGameplayRole.label}'
          : gameplayRole.label;

  bool get isPlayer =>
      !isCamera && resolvedGameplayRole == SceneGameplayRole.player;

  /// Collision body. Player nodes remain solid for other bodies; the selected
  /// runtime actor is excluded by ID in the play-state collision query.
  bool get isSolid {
    if (isCamera) return false;
    final role = resolvedGameplayRole;
    return role == SceneGameplayRole.solid || role == SceneGameplayRole.player;
  }

  /// Volume that reports enter/exit during play.
  bool get isTrigger => !isCamera && resolvedGameplayRole.isTrigger;

  /// Four corners of the current rect (scene space), TL→TR→BR→BL.
  List<ScenePoint> rectAsPoints() {
    return [
      ScenePoint(x, y),
      ScenePoint(x + w, y),
      ScenePoint(x + w, y + h),
      ScenePoint(x, y + h),
    ];
  }

  /// Bounding box from points (or current rect if none).
  static (double x, double y, double w, double h) boundsOf(
    List<ScenePoint> pts,
  ) {
    if (pts.isEmpty) return (0, 0, 64, 64);
    var minX = pts.first.x;
    var minY = pts.first.y;
    var maxX = pts.first.x;
    var maxY = pts.first.y;
    for (final p in pts) {
      minX = math.min(minX, p.x);
      minY = math.min(minY, p.y);
      maxX = math.max(maxX, p.x);
      maxY = math.max(maxY, p.y);
    }
    final bw = (maxX - minX).clamp(24.0, 4096.0);
    final bh = (maxY - minY).clamp(24.0, 4096.0);
    return (minX, minY, bw, bh);
  }

  /// Pitch/yaw foreshorten used by the stage and the grab layer. Never 0.
  static (double x, double y) foreshorten(double rx, double ry) {
    final sx = math.cos(ry * math.pi / 180.0).abs().clamp(0.22, 1.0);
    final sy = math.cos(rx * math.pi / 180.0).abs().clamp(0.22, 1.0);
    return (sx, sy);
  }

  /// Wrap degrees into (-180, 180]. Non-finite → 0.
  static double normalizeDegrees(double raw) {
    if (!raw.isFinite) return 0;
    var d = raw % 360.0;
    if (d > 180) d -= 360;
    if (d == 0) return 0;
    return d;
  }

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{
      'id': id,
      'type': type,
      'name': name,
      'x': x,
      'y': y,
      'w': w,
      'h': h,
      'color': color,
    };
    // 3D foundation — always write so Python / future run path can read them.
    map['z'] = z;
    if (zDepth != defaultZDepth) map['zDepth'] = zDepth;
    final nrx = normalizeDegrees(rx);
    final nry = normalizeDegrees(ry);
    final nrz = normalizeDegrees(rz);
    if (nrx != 0) map['rx'] = nrx;
    if (nry != 0) map['ry'] = nry;
    if (nrz != 0) map['rz'] = nrz;
    if (isCamera || fov != defaultFov) map['fov'] = fov;
    if (isCamera || near != defaultNear) map['near'] = near;
    if (isCamera || far != defaultFar) map['far'] = far;
    if (points != null && points!.isNotEmpty) {
      map['points'] = points!.map((p) => p.toJson()).toList();
    }
    final meshId = SceneMeshes.normalize(mesh);
    if (meshId.isNotEmpty) map['mesh'] = meshId;
    final spr = SceneSprites.normalize(sprite);
    if (spr.isNotEmpty) map['sprite'] = spr;
    if (gameplayRole != SceneGameplayRole.automatic) {
      map['gameplayRole'] = gameplayRole.name;
    }
    final pid = parentId.trim();
    if (pid.isNotEmpty) map['parentId'] = pid;
    return map;
  }

  factory SceneNode.fromJson(Map<String, dynamic> json) {
    final type = SceneNodeTypes.normalize(json['type'] as String?);
    final rawColor = json['color'];
    int color;
    if (rawColor is int) {
      color = rawColor;
    } else if (rawColor is num) {
      // Same rule as SceneDoc._intOr: NaN/±Infinity (1e999) and
      // out-of-int64-range doubles make toInt() throw and would fail
      // the whole scene load; fall back to the palette instead.
      final c = rawColor.toDouble();
      if (c.isFinite && c.abs() <= 9.2e18) {
        color = c.toInt();
      } else {
        color = ScenePalette.forType(type);
      }
    } else {
      color = ScenePalette.forType(type);
    }
    List<ScenePoint>? points;
    final rawPts = json['points'];
    if (rawPts is List && rawPts.isNotEmpty) {
      points = [];
      for (final e in rawPts) {
        if (e is Map) {
          points.add(ScenePoint.fromJson(Map<String, dynamic>.from(e)));
        }
      }
      if (points.length < 3) points = null;
    }
    final rawId = (json['id'] as String?)?.trim() ?? '';
    // Non-finite x/y/z/w/h (NaN / ±Infinity from corrupt JSON) fall back to
    // the authored defaults; renderers would otherwise pack NaN straight into
    // gl_Position and the CPU painter would draw nothing.
    final rawX = (json['x'] as num?)?.toDouble() ?? 0.0;
    final rawY = (json['y'] as num?)?.toDouble() ?? 0.0;
    final rawZ = (json['z'] as num?)?.toDouble() ?? defaultZ;
    final rawW = (json['w'] as num?)?.toDouble() ?? 64.0;
    final rawH = (json['h'] as num?)?.toDouble() ?? 64.0;
    final px = rawX.isFinite ? rawX : 0.0;
    final py = rawY.isFinite ? rawY : 0.0;
    final pz = rawZ.isFinite ? rawZ : defaultZ;
    final rawZd = (json['zDepth'] as num?)?.toDouble() ?? defaultZDepth;
    final zDepth = rawZd.isFinite && rawZd > 0 ? rawZd : defaultZDepth;
    final rx = normalizeDegrees((json['rx'] as num?)?.toDouble() ?? 0);
    final ry = normalizeDegrees((json['ry'] as num?)?.toDouble() ?? 0);
    final rz = normalizeDegrees((json['rz'] as num?)?.toDouble() ?? 0);
    // Clamp near/far so invariant always holds: near > 0 and far > near.
    // Hand-edited or corrupt JSON must not produce invalid cameras.
    // +Infinity (JSON 1e400) passes them but poisons perspective() with NaN.
    var near = (json['near'] as num?)?.toDouble() ?? defaultNear;
    var far = (json['far'] as num?)?.toDouble() ?? defaultFar;
    if (!near.isFinite || !(near > 0)) near = defaultNear;
    if (!far.isFinite || !(far > near)) {
      far = near < defaultFar ? defaultFar : near + 1.0;
    }
    final mesh = SceneMeshes.normalize(json['mesh'] as String?);
    final sprite = SceneSprites.normalize(json['sprite'] as String?);
    final gameplayRole = SceneGameplayRole.fromJson(json['gameplayRole']);
    // NaN/±Infinity fov would pass the range clamp below (NaN.clamp is NaN)
    // and poison the projection matrix.
    var fov = (json['fov'] as num?)?.toDouble() ?? defaultFov;
    if (!fov.isFinite) fov = defaultFov;
    // Empty id → unique per decode (position alone collides for stacked nodes).
    final id = rawId.isEmpty
        ? 'n_${DateTime.now().microsecondsSinceEpoch}_${_nextFallbackId()}'
        : rawId;
    return SceneNode(
      id: id,
      type: type,
      name: json['name'] as String? ?? 'node',
      x: px,
      y: py,
      z: pz,
      zDepth: zDepth,
      rx: rx,
      ry: ry,
      rz: rz,
      w: rawW.isFinite ? rawW : 64,
      h: rawH.isFinite ? rawH : 64,
      color: color,
      points: points,
      mesh: mesh,
      sprite: sprite,
      gameplayRole: gameplayRole,
      fov: fov.clamp(1.0, 179.0),
      near: near,
      far: far,
      parentId: (json['parentId'] as String?)?.trim() ?? '',
    );
  }

  static int _fallbackIdSeq = 0;

  static int _nextFallbackId() {
    _fallbackIdSeq = (_fallbackIdSeq + 1) & 0x7fffffff;
    return _fallbackIdSeq;
  }

  SceneNode copyWith({
    String? id,
    String? type,
    String? name,
    double? x,
    double? y,
    double? z,
    double? zDepth,
    double? rx,
    double? ry,
    double? rz,
    double? w,
    double? h,
    int? color,
    List<ScenePoint>? points,
    bool clearPoints = false,
    String? mesh,
    String? sprite,
    SceneGameplayRole? gameplayRole,
    double? fov,
    double? near,
    double? far,
    String? parentId,
  }) {
    return SceneNode(
      id: id ?? this.id,
      type: type ?? this.type,
      name: name ?? this.name,
      x: x ?? this.x,
      y: y ?? this.y,
      z: z ?? this.z,
      zDepth: zDepth ?? this.zDepth,
      rx: rx != null ? normalizeDegrees(rx) : this.rx,
      ry: ry != null ? normalizeDegrees(ry) : this.ry,
      rz: rz != null ? normalizeDegrees(rz) : this.rz,
      w: w ?? this.w,
      h: h ?? this.h,
      color: color ?? this.color,
      points: clearPoints ? null : (points ?? this.points),
      mesh: mesh ?? this.mesh,
      sprite: sprite ?? this.sprite,
      gameplayRole: gameplayRole ?? this.gameplayRole,
      fov: fov ?? this.fov,
      near: near ?? this.near,
      far: far ?? this.far,
      parentId: parentId ?? this.parentId,
    );
  }
}

/// Scene document: stage size + nodes + editor flags.
class SceneDoc {
  const SceneDoc({
    required this.name,
    this.version = 1,
    this.width = 720,
    this.height = 1280,
    this.nodes = const [],
    // Grid on by default so an empty stage never reads as a dark void.
    // Step 40 on a 720×1280 doc = ~18+33 drawLine calls: cheap on 2 GB phones.
    this.showGrid = true,
    this.lightX = defaultLightX,
    this.lightY = defaultLightY,
    this.lightZ = defaultLightZ,
    this.ambient = defaultAmbient,
  });

  static const double defaultLightX = 0.45;
  static const double defaultLightY = 0.75;
  static const double defaultLightZ = 0.50;
  static const double defaultAmbient = 0.32;

  final int version;
  final String name;
  final int width;
  final int height;
  final List<SceneNode> nodes;
  final bool showGrid;
  final double lightX;
  final double lightY;
  final double lightZ;
  final double ambient;

  Map<String, dynamic> toJson() => {
        'version': version,
        'name': name,
        'width': width,
        'height': height,
        'showGrid': showGrid,
        if (lightX != defaultLightX) 'lightX': lightX,
        if (lightY != defaultLightY) 'lightY': lightY,
        if (lightZ != defaultLightZ) 'lightZ': lightZ,
        if (ambient != defaultAmbient) 'ambient': ambient,
        'nodes': nodes.map((n) => n.toJson()).toList(),
      };

  factory SceneDoc.fromJson(Map<String, dynamic> json) {
    final rawNodes = json['nodes'];
    final nodes = <SceneNode>[];
    if (rawNodes is List) {
      for (final e in rawNodes) {
        if (e is Map) {
          nodes.add(SceneNode.fromJson(Map<String, dynamic>.from(e)));
        }
      }
    }
    // Force unique ids if a hand-edited JSON reused the same id twice.
    final seen = <String>{};
    final unique = <SceneNode>[];
    for (final n in nodes) {
      if (seen.add(n.id)) {
        unique.add(n);
      } else {
        unique.add(
          n.copyWith(
            id: 'n_${DateTime.now().microsecondsSinceEpoch}_${SceneNode._nextFallbackId()}',
          ),
        );
      }
    }
    return SceneDoc(
      version: _intOr(json['version'], 1),
      name: json['name'] as String? ?? 'untitled',
      width: _intOr(json['width'], 720),
      height: _intOr(json['height'], 1280),
      // Files written before the grid existed get it; explicit `false` wins.
      showGrid: json['showGrid'] as bool? ?? true,
      lightX: _doubleOr(json['lightX'], defaultLightX),
      lightY: _doubleOr(json['lightY'], defaultLightY),
      lightZ: _doubleOr(json['lightZ'], defaultLightZ),
      ambient: _doubleOr(json['ambient'], defaultAmbient).clamp(0.0, 1.0),
      nodes: unique,
    );
  }

  /// Corrupt-JSON int: NaN/±Infinity (`1e999`) or out-of-int64-range values
  /// would make `num.toInt()` throw and fail the whole scene load.
  static int _intOr(Object? raw, int fallback) {
    final d = (raw as num?)?.toDouble();
    if (d == null || !d.isFinite || d > 9.2e18 || d < -9.2e18) return fallback;
    return d.toInt();
  }

  /// Corrupt-JSON double: non-finite → [fallback] (never NaN into the doc).
  static double _doubleOr(Object? raw, double fallback) {
    final d = (raw as num?)?.toDouble();
    return d != null && d.isFinite ? d : fallback;
  }

  static SceneDoc empty(String name) => SceneDoc(name: name);

  /// Minimal demo content — 1 default camera + 4 sample nodes.
  ///
  /// Keeps the "dark void" philosophy: built-in meshes only, no textures,
  /// ~5 nodes total (far inside the 2 GB budget ≤128 nodes/frame).
  /// Camera is positioned overhead with a slight tilt so the scene has
  /// immediate 3D context when play starts.
  static SceneDoc starter(String name) => SceneDoc(
        name: name,
        showGrid: true,
        nodes: const [
          // ── default camera ──────────────────────────────────
          SceneNode(
            id: 'n_camera',
            type: SceneNodeTypes.camera,
            name: 'Default',
            x: 360,
            y: 640,
            w: 96,
            h: 96,
            z: -500,
            ry: 15, // slight overhead yaw
            color: 0xFFBDBDBD,
          ),
          // ── ground slab (colour only, no mesh) ──────────────
          SceneNode(
            id: 'n_ground',
            type: SceneNodeTypes.sprite,
            name: 'Ground',
            x: 0,
            y: 940,
            w: 720,
            h: 340,
            zDepth: 960,
            color: 0xFF2E7D32,
            gameplayRole: SceneGameplayRole.solid,
          ),
          // ── sample crates ───────────────────────────────────
          SceneNode(
            id: 'n_crate_a',
            type: SceneNodeTypes.sprite,
            name: 'Crate A',
            x: 120,
            y: 800,
            w: 120,
            h: 140,
            zDepth: 120,
            mesh: SceneMeshes.crate,
            color: 0xFFFFCA28,
            gameplayRole: SceneGameplayRole.solid,
          ),
          SceneNode(
            id: 'n_crate_b',
            type: SceneNodeTypes.sprite,
            name: 'Crate B',
            x: 420,
            y: 760,
            w: 140,
            h: 160,
            zDepth: 140,
            ry: 25,
            mesh: SceneMeshes.crate,
            color: 0xFF42A5F5,
            gameplayRole: SceneGameplayRole.solid,
          ),
          // ── sample sword marker ─────────────────────────────
          SceneNode(
            id: 'n_sword',
            type: SceneNodeTypes.sprite,
            name: 'Sword',
            x: 560,
            y: 600,
            w: 70,
            h: 200,
            mesh: SceneMeshes.sword,
            color: 0xFFBDBDBD,
            gameplayRole: SceneGameplayRole.decoration,
          ),
          // ── playable character ──────────────────────────────
          SceneNode(
            id: 'n_player',
            type: SceneNodeTypes.sprite,
            name: 'Player',
            x: 290,
            y: 740,
            w: 72,
            h: 120,
            zDepth: 72,
            mesh: SceneMeshes.crate,
            color: 0xFF7C4DFF,
            gameplayRole: SceneGameplayRole.player,
          ),
        ],
      );

  SceneDoc copyWith({
    int? version,
    String? name,
    int? width,
    int? height,
    List<SceneNode>? nodes,
    bool? showGrid,
    double? lightX,
    double? lightY,
    double? lightZ,
    double? ambient,
  }) {
    return SceneDoc(
      version: version ?? this.version,
      name: name ?? this.name,
      width: width ?? this.width,
      height: height ?? this.height,
      nodes: nodes ?? this.nodes,
      showGrid: showGrid ?? this.showGrid,
      lightX: lightX ?? this.lightX,
      lightY: lightY ?? this.lightY,
      lightZ: lightZ ?? this.lightZ,
      ambient: (ambient ?? this.ambient).clamp(0.0, 1.0),
    );
  }

  SceneDoc withNodeAdded(SceneNode node) => copyWith(nodes: [...nodes, node]);

  SceneDoc withNodeRemoved(String id) =>
      copyWith(nodes: nodes.where((n) => n.id != id).toList());

  SceneDoc withNodeUpdated(SceneNode node) => copyWith(
        nodes: nodes.map((n) => n.id == node.id ? node : n).toList(),
      );

  String encodePretty() => const JsonEncoder.withIndent('  ').convert(toJson());

  static SceneDoc decode(String text) {
    final map = jsonDecode(text);
    if (map is! Map) {
      throw const FormatException('Scene root must be a JSON object');
    }
    return SceneDoc.fromJson(Map<String, dynamic>.from(map));
  }
}
