import 'scene_model.dart';

/// Stable, strict command contract for deterministic scene edits.
/// JSON schemas use a `type` discriminator and reject extra/missing fields.
sealed class SceneCommand {
  const SceneCommand();
  Map<String, Object?> toJson();

  static SceneCommand fromJson(Map<String, Object?> json) {
    final type = json['type'];
    switch (type) {
      case 'addNode':
        _keys(json, {'type', 'node', 'index'});
        final raw = json['node'];
        if (raw is! Map) throw const FormatException('node must be an object');
        final map = Map<String, dynamic>.from(raw);
        _validateRawNode(map);
        return AddNode(SceneNode.fromJson(map), _integer(json, 'index'));
      case 'removeNode':
        _keys(json, {'type', 'id'});
        return RemoveNode(_string(json, 'id'));
      case 'moveNode':
        _keys(json, {'type', 'id', 'x', 'y'});
        return MoveNode(
            _string(json, 'id'), _number(json, 'x'), _number(json, 'y'));
      case 'resizeNode':
        _keys(json, {'type', 'id', 'x', 'y', 'w', 'h'});
        return ResizeNode(_string(json, 'id'), _number(json, 'x'),
            _number(json, 'y'), _number(json, 'w'), _number(json, 'h'));
      case 'rotateNode':
        _keys(json, {'type', 'id', 'rx', 'ry', 'rz'});
        return RotateNode(_string(json, 'id'), _number(json, 'rx'),
            _number(json, 'ry'), _number(json, 'rz'));
      case 'setNodeRole':
        _keys(json, {'type', 'id', 'role'});
        final role = _string(json, 'role');
        final parsed = SceneGameplayRole.values.where((r) => r.name == role);
        if (parsed.isEmpty)
          throw const FormatException('unknown gameplay role');
        return SetNodeRole(_string(json, 'id'), parsed.single);
      case 'setParent':
        _keys(json, {'type', 'id', 'parentId'});
        final id = _string(json, 'id');
        final parentId = _string(json, 'parentId', allowEmpty: true);
        if (id == parentId)
          throw const FormatException('node cannot parent itself');
        return SetParent(id, parentId);
      case 'setNodeProperty':
        _keys(json, {'type', 'id', 'property', 'value'});
        final id = _string(json, 'id');
        final property = _string(json, 'property');
        return SetNodeProperty(
            id, property, _propertyValue(property, json['value']));
      case 'setSceneLighting':
        _keys(json, {'type', 'lightX', 'lightY', 'lightZ', 'ambient'});
        final lx = _number(json, 'lightX');
        final ly = _number(json, 'lightY');
        final lz = _number(json, 'lightZ');
        final amb = _number(json, 'ambient');
        if (amb < 0 || amb > 1)
          throw const FormatException('ambient must be between 0 and 1');
        return SetSceneLighting(lx, ly, lz, amb);
      default:
        throw FormatException('unknown scene command type: $type');
    }
  }
}

class AddNode extends SceneCommand {
  const AddNode(this.node, this.index);
  final SceneNode node;
  final int index;
  @override
  Map<String, Object?> toJson() =>
      {'type': 'addNode', 'node': node.toJson(), 'index': index};
}

class RemoveNode extends SceneCommand {
  const RemoveNode(this.id);
  final String id;
  @override
  Map<String, Object?> toJson() => {'type': 'removeNode', 'id': id};
}

class MoveNode extends SceneCommand {
  const MoveNode(this.id, this.x, this.y);
  final String id;
  final double x, y;
  @override
  Map<String, Object?> toJson() =>
      {'type': 'moveNode', 'id': id, 'x': x, 'y': y};
}

class ResizeNode extends SceneCommand {
  const ResizeNode(this.id, this.x, this.y, this.w, this.h);
  final String id;
  final double x, y, w, h;
  @override
  Map<String, Object?> toJson() =>
      {'type': 'resizeNode', 'id': id, 'x': x, 'y': y, 'w': w, 'h': h};
}

class RotateNode extends SceneCommand {
  const RotateNode(this.id, this.rx, this.ry, this.rz);
  final String id;
  final double rx, ry, rz;
  @override
  Map<String, Object?> toJson() =>
      {'type': 'rotateNode', 'id': id, 'rx': rx, 'ry': ry, 'rz': rz};
}

class SetNodeRole extends SceneCommand {
  const SetNodeRole(this.id, this.role);
  final String id;
  final SceneGameplayRole role;
  @override
  Map<String, Object?> toJson() =>
      {'type': 'setNodeRole', 'id': id, 'role': role.name};
}

class SetParent extends SceneCommand {
  const SetParent(this.id, this.parentId);
  final String id, parentId;
  @override
  Map<String, Object?> toJson() =>
      {'type': 'setParent', 'id': id, 'parentId': parentId};
}

class SetNodeProperty extends SceneCommand {
  const SetNodeProperty(this.id, this.property, this.value);
  final String id, property;
  final Object value;
  @override
  Map<String, Object?> toJson() => {
        'type': 'setNodeProperty',
        'id': id,
        'property': property,
        'value': value
      };
}

class SetSceneLighting extends SceneCommand {
  const SetSceneLighting(this.lightX, this.lightY, this.lightZ, this.ambient);
  final double lightX, lightY, lightZ, ambient;
  @override
  Map<String, Object?> toJson() => {
        'type': 'setSceneLighting',
        'lightX': lightX,
        'lightY': lightY,
        'lightZ': lightZ,
        'ambient': ambient,
      };
}

class SceneCommandError {
  const SceneCommandError(this.code, this.message);
  final String code;
  final String message;
}

class SceneCommandResult {
  const SceneCommandResult.success(this.doc, this.inverse) : error = null;
  const SceneCommandResult.failure(this.error)
      : doc = null,
        inverse = null;
  final SceneDoc? doc;
  final SceneCommand? inverse;
  final SceneCommandError? error;
  bool get succeeded => error == null;
}

class SceneCommandExecutor {
  const SceneCommandExecutor._();

  static SceneCommandResult apply(SceneDoc input, SceneCommand command) =>
      execute(input, command);

  static SceneCommandResult execute(SceneDoc input, SceneCommand command) {
    try {
      _validateDoc(input);
      final nodes = List<SceneNode>.of(input.nodes);
      SceneCommand inverse;
      if (command is SetSceneLighting) {
        if (command.ambient < 0 || command.ambient > 1) {
          _fail('ambient_range', 'ambient must be between 0 and 1');
        }
        final next = input.copyWith(
          lightX: command.lightX,
          lightY: command.lightY,
          lightZ: command.lightZ,
          ambient: command.ambient,
        );
        _validateDoc(next);
        return SceneCommandResult.success(
          next,
          SetSceneLighting(
              input.lightX, input.lightY, input.lightZ, input.ambient),
        );
      } else if (command is AddNode) {
        if (command.index < 0 || command.index > nodes.length)
          _fail('index', 'node index out of range');
        if (nodes.any((n) => n.id == command.node.id))
          _fail('duplicate_id', 'node id already exists');
        nodes.insert(command.index, command.node);
        inverse = RemoveNode(command.node.id);
      } else if (command is RemoveNode) {
        final i = nodes.indexWhere((n) => n.id == command.id);
        if (i < 0) _fail('missing_node', 'node not found');
        final removed = nodes[i];
        if (nodes.any((n) => n.parentId == removed.id)) {
          _fail('has_children', 'reparent or remove child nodes first');
        }
        nodes.removeAt(i);
        inverse = AddNode(removed, i);
      } else {
        final i = nodes.indexWhere((n) => n.id == _targetId(command));
        if (i < 0) _fail('missing_node', 'node not found');
        final old = nodes[i];
        SceneNode changed;
        if (command is MoveNode) {
          _finite(command.x, 'x');
          _finite(command.y, 'y');
          final dx = command.x - old.x;
          final dy = command.y - old.y;
          final shifted =
              old.points?.map((p) => ScenePoint(p.x + dx, p.y + dy)).toList();
          changed = old.copyWith(x: command.x, y: command.y, points: shifted);
          inverse = MoveNode(old.id, old.x, old.y);
        } else if (command is ResizeNode) {
          _finite(command.x, 'x');
          _finite(command.y, 'y');
          _finite(command.w, 'w');
          _finite(command.h, 'h');
          if (command.w <= 0 || command.h <= 0)
            _fail('bounds', 'size must be positive');
          changed = old.copyWith(
              x: command.x, y: command.y, w: command.w, h: command.h);
          inverse = ResizeNode(old.id, old.x, old.y, old.w, old.h);
        } else if (command is RotateNode) {
          _finite(command.rx, 'rx');
          _finite(command.ry, 'ry');
          _finite(command.rz, 'rz');
          changed =
              old.copyWith(rx: command.rx, ry: command.ry, rz: command.rz);
          inverse = RotateNode(old.id, old.rx, old.ry, old.rz);
        } else if (command is SetNodeRole) {
          changed = old.copyWith(gameplayRole: command.role);
          inverse = SetNodeRole(old.id, old.gameplayRole);
        } else if (command is SetParent) {
          if (command.parentId == old.id)
            _fail('parent_cycle', 'node cannot parent itself');
          if (command.parentId.isNotEmpty &&
              !nodes.any((n) => n.id == command.parentId))
            _fail('missing_parent', 'parent node not found');
          changed = old.copyWith(parentId: command.parentId);
          inverse = SetParent(old.id, old.parentId);
        } else if (command is SetNodeProperty) {
          changed = _setProperty(old, command.property, command.value);
          inverse = SetNodeProperty(
              old.id, command.property, _getProperty(old, command.property));
        } else {
          _fail('unknown_command', 'unsupported scene command');
        }
        nodes[i] = changed;
      }
      final result = input.copyWith(nodes: nodes);
      _validateDoc(result);
      return SceneCommandResult.success(result, inverse);
    } on _CommandFailure catch (e) {
      return SceneCommandResult.failure(SceneCommandError(e.code, e.message));
    } catch (e) {
      return SceneCommandResult.failure(
          SceneCommandError('invalid_command', '$e'));
    }
  }

  static String _targetId(SceneCommand c) => c is MoveNode
      ? c.id
      : c is ResizeNode
          ? c.id
          : c is RotateNode
              ? c.id
              : c is SetNodeRole
                  ? c.id
                  : c is SetParent
                      ? c.id
                      : (c as SetNodeProperty).id;

  static void _validateDoc(SceneDoc doc) {
    if (doc.width <= 0 || doc.height <= 0)
      _fail('invalid_scene', 'scene dimensions must be positive');
    for (final value in [doc.lightX, doc.lightY, doc.lightZ, doc.ambient]) {
      if (!value.isFinite)
        _fail('non_finite', 'scene contains a non-finite number');
    }
    final ids = <String>{};
    for (final n in doc.nodes) {
      if (n.id.trim().isEmpty || !ids.add(n.id))
        _fail('duplicate_id', 'node ids must be non-empty and unique');
      for (final value in [
        n.x,
        n.y,
        n.z,
        n.zDepth,
        n.rx,
        n.ry,
        n.rz,
        n.w,
        n.h,
        n.fov,
        n.near,
        n.far
      ]) {
        if (!value.isFinite)
          _fail('non_finite', 'node contains a non-finite number');
      }
      if (n.w <= 0 ||
          n.h <= 0 ||
          n.zDepth < 0 ||
          n.near <= 0 ||
          n.far <= n.near) {
        _fail('invalid_node', 'node dimensions and camera range must be valid');
      }
      if (n.points != null)
        for (final p in n.points!) {
          _finite(p.x, 'point.x');
          _finite(p.y, 'point.y');
        }
    }
    final byId = {for (final n in doc.nodes) n.id: n};
    for (final n in doc.nodes) {
      if (n.parentId.isNotEmpty && !byId.containsKey(n.parentId))
        _fail('missing_parent', 'scene contains a dangling parent');
      final seen = <String>{};
      var current = n;
      while (current.parentId.isNotEmpty) {
        if (!seen.add(current.id))
          _fail('parent_cycle', 'scene parent graph is cyclic');
        final parent = byId[current.parentId];
        if (parent == null)
          _fail('missing_parent', 'scene contains a dangling parent');
        current = parent;
      }
    }
  }

  static void _finite(double value, String name) {
    if (!value.isFinite) _fail('non_finite', '$name must be finite');
  }

  static Never _fail(String code, String message) =>
      throw _CommandFailure(code, message);
  static Object _getProperty(SceneNode n, String key) => switch (key) {
        'name' => n.name,
        'color' => n.color,
        'mesh' => n.mesh,
        'sprite' => n.sprite,
        'z' => n.z,
        'zDepth' => n.zDepth,
        'fov' => n.fov,
        'near' => n.near,
        'far' => n.far,
        _ => throw _CommandFailure('property', 'unsupported property: $key'),
      };
  static SceneNode _setProperty(SceneNode n, String key, Object value) =>
      switch (key) {
        'name' => n.copyWith(name: value as String),
        'color' => n.copyWith(color: value as int),
        'mesh' => n.copyWith(mesh: value as String),
        'sprite' => n.copyWith(sprite: value as String),
        'z' => n.copyWith(z: value as double),
        'zDepth' => n.copyWith(zDepth: value as double),
        'fov' => n.copyWith(fov: value as double),
        'near' => n.copyWith(near: value as double),
        'far' => n.copyWith(far: value as double),
        _ => throw _CommandFailure('property', 'unsupported property: $key'),
      };
}

class _CommandFailure implements Exception {
  const _CommandFailure(this.code, this.message);
  final String code, message;
}

void _keys(Map<String, Object?> map, Set<String> expected) {
  if (map.keys.toSet().difference(expected).isNotEmpty ||
      expected.difference(map.keys.toSet()).isNotEmpty)
    throw const FormatException('command has missing or unknown fields');
}

String _string(Map<String, Object?> map, String key,
    {bool allowEmpty = false}) {
  final v = map[key];
  if (v is! String || (!allowEmpty && v.trim().isEmpty))
    throw FormatException(
        '$key must be a ${allowEmpty ? 'string' : 'non-empty string'}');
  return v;
}

double _number(Map<String, Object?> map, String key) {
  final v = map[key];
  if (v is! num || !v.toDouble().isFinite)
    throw FormatException('$key must be finite');
  return v.toDouble();
}

int _integer(Map<String, Object?> map, String key) {
  final v = map[key];
  if (v is! int) throw FormatException('$key must be an integer');
  return v;
}

Object _propertyValue(String key, Object? value) {
  switch (key) {
    case 'name':
    case 'mesh':
    case 'sprite':
      if (value is String) return value;
      break;
    case 'color':
      if (value is int) return value;
      break;
    case 'z':
    case 'zDepth':
    case 'fov':
    case 'near':
    case 'far':
      if (value is num && value.toDouble().isFinite) return value.toDouble();
      break;
  }
  throw FormatException('invalid value for property $key');
}

void _validateRawNode(Map<String, dynamic> node) {
  const allowed = {
    'id',
    'type',
    'name',
    'x',
    'y',
    'z',
    'zDepth',
    'rx',
    'ry',
    'rz',
    'w',
    'h',
    'color',
    'points',
    'mesh',
    'sprite',
    'gameplayRole',
    'fov',
    'near',
    'far',
    'parentId',
  };
  const required = {'id', 'type', 'name', 'x', 'y'};
  if (node.keys.toSet().difference(allowed).isNotEmpty ||
      required.difference(node.keys.toSet()).isNotEmpty) {
    throw const FormatException('node has missing or unknown fields');
  }
  for (final key in ['id', 'type', 'name']) {
    if (node[key] is! String || (node[key] as String).trim().isEmpty) {
      throw FormatException('$key must be a non-empty string');
    }
  }
  if (!SceneNodeTypes.all.contains(node['type'])) {
    throw const FormatException('unsupported node type');
  }
  if (node['color'] != null && node['color'] is! int) {
    throw const FormatException('color must be an integer');
  }
  if (node['gameplayRole'] != null &&
      !SceneGameplayRole.values.any((r) => r.name == node['gameplayRole'])) {
    throw const FormatException('invalid gameplay role');
  }
  if (node['points'] != null) {
    final points = node['points'];
    if (points is! List) throw const FormatException('points must be an array');
    for (final point in points) {
      if (point is! Map ||
          point['x'] is! num ||
          point['y'] is! num ||
          !(point['x'] as num).toDouble().isFinite ||
          !(point['y'] as num).toDouble().isFinite) {
        throw const FormatException('points must contain finite x/y values');
      }
    }
  }
  for (final key in ['mesh', 'sprite', 'parentId']) {
    if (node[key] != null && node[key] is! String) {
      throw FormatException('$key must be a string');
    }
  }
  for (final key in [
    'x',
    'y',
    'z',
    'zDepth',
    'rx',
    'ry',
    'rz',
    'w',
    'h',
    'fov',
    'near',
    'far'
  ]) {
    final value = node[key];
    if (required.contains(key) && value is! num)
      throw FormatException('$key must be numeric');
    if (value != null && (value is! num || !value.toDouble().isFinite)) {
      throw FormatException('$key must be finite numeric data');
    }
  }
  if (node['parentId'] != null && node['parentId'] is! String) {
    throw const FormatException('parentId must be a string');
  }
}
