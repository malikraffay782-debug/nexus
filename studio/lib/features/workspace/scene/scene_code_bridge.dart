import 'package:flutter/foundation.dart';

enum SceneBridgeKind {
  gravity,
  jump,
  steer,
  move,
  addScore,
  checkpoint,
  respawn,
}

class SceneBridgeCommand {
  const SceneBridgeCommand({
    required this.kind,
    this.target,
    this.x = 0,
    this.y = 0,
    this.z = 0,
    this.intValue = 0,
  });

  final SceneBridgeKind kind;
  final String? target;
  final double x;
  final double y;
  final double z;
  final int intValue;
}

class SceneBridgeParser {
  static const String prefix = '@nexus:';

  static List<SceneBridgeCommand> parseLines(String output) {
    final cmds = <SceneBridgeCommand>[];
    for (final raw in output.split('\n')) {
      final cmd = parseLine(raw);
      if (cmd != null) cmds.add(cmd);
    }
    return cmds;
  }

  static final RegExp _wsRe = RegExp(r'\s+');

  static SceneBridgeCommand? parseLine(String rawLine) {
    final line = rawLine.trim();
    if (!line.startsWith(prefix)) return null;
    final body = line.substring(prefix.length).trim();
    if (body.isEmpty) return null;
    final parts = body.split(_wsRe);
    final op = parts.first.toLowerCase();

    switch (op) {
      case 'gravity':
        if (parts.length < 2) return null;
        final g = double.tryParse(parts[1]);
        if (g == null || !g.isFinite) return null;
        return SceneBridgeCommand(kind: SceneBridgeKind.gravity, x: g);
      case 'jump':
        return const SceneBridgeCommand(kind: SceneBridgeKind.jump);
      case 'steer':
        if (parts.length < 3) return null;
        final dx = double.tryParse(parts[1]);
        final dy = double.tryParse(parts[2]);
        final dz = parts.length >= 4 ? (double.tryParse(parts[3]) ?? 0.0) : 0.0;
        if (dx == null || dy == null || !dx.isFinite || !dy.isFinite || !dz.isFinite) {
          return null;
        }
        return SceneBridgeCommand(
          kind: SceneBridgeKind.steer,
          x: dx,
          y: dy,
          z: dz,
        );
      case 'move':
        if (parts.length < 4) return null;
        final target = parts[1];
        final x = double.tryParse(parts[2]);
        final y = double.tryParse(parts[3]);
        final z = parts.length >= 5 ? double.tryParse(parts[4]) : null;
        if (x == null || y == null || !x.isFinite || !y.isFinite || (z != null && !z.isFinite)) {
          return null;
        }
        return SceneBridgeCommand(
          kind: SceneBridgeKind.move,
          target: target,
          x: x,
          y: y,
          z: z ?? double.nan,
        );
      case 'score':
      case 'add_score':
        if (parts.length < 2) return null;
        final delta = int.tryParse(parts[1]);
        if (delta == null) return null;
        return SceneBridgeCommand(
          kind: SceneBridgeKind.addScore,
          intValue: delta,
        );
      case 'checkpoint':
        return const SceneBridgeCommand(kind: SceneBridgeKind.checkpoint);
      case 'respawn':
        return const SceneBridgeCommand(kind: SceneBridgeKind.respawn);
      default:
        return null;
    }
  }
}

class SceneBridgeController extends ChangeNotifier {
  final List<SceneBridgeCommand> _pending = [];
  int _lastLength = 0;

  List<SceneBridgeCommand> drain() {
    if (_pending.isEmpty) return const [];
    final copy = List<SceneBridgeCommand>.from(_pending);
    _pending.clear();
    return copy;
  }

  void resetOutputCursor() {
    _lastLength = 0;
    _pending.clear();
  }

  void ingestOutput(String stdoutText) {
    if (stdoutText.length < _lastLength) {
      _lastLength = 0;
    }
    if (stdoutText.length == _lastLength) return;
    final delta = stdoutText.substring(_lastLength);
    _lastLength = stdoutText.length;
    final parsed = SceneBridgeParser.parseLines(delta);
    if (parsed.isEmpty) return;
    _pending.addAll(parsed);
    notifyListeners();
  }
}
