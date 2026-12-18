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
        if (dx == null ||
            dy == null ||
            !dx.isFinite ||
            !dy.isFinite ||
            !dz.isFinite) {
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
        if (x == null ||
            y == null ||
            !x.isFinite ||
            !y.isFinite ||
            (z != null && !z.isFinite)) {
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

  /// A trailing line that has not seen its `\n` yet. Commands can be split
  /// across native stdout flushes (4 KB / 33 ms batches), so the incomplete
  /// tail is held here until the rest arrives instead of being parsed (and
  /// silently dropped) on its own.
  final StringBuffer _carry = StringBuffer();

  /// Upper bound for the unterminated tail. A real `@nexus:` line is well
  /// under this; anything longer is line-buffered garbage whose head can be
  /// dropped without losing a command that starts near the end.
  static const int _maxCarryChars = 4096;

  List<SceneBridgeCommand> drain() {
    if (_pending.isEmpty) return const [];
    final copy = List<SceneBridgeCommand>.from(_pending);
    _pending.clear();
    return copy;
  }

  /// Start of a new run: drop any partial line and any queued commands.
  void resetOutputCursor() {
    _carry.clear();
    _pending.clear();
  }

  /// Feed NEW stdout text — the delta since the previous call, not the
  /// whole buffer. Complete lines are parsed immediately; an unterminated
  /// tail is carried over so a command split across two chunks still runs
  /// exactly once, when its newline arrives.
  void ingestOutput(String newText) {
    if (newText.isEmpty) return;
    _carry.write(newText);
    final all = _carry.toString();
    final lastNl = all.lastIndexOf('\n');
    if (lastNl < 0) {
      // No complete line yet — keep only a bounded tail.
      if (all.length > _maxCarryChars) {
        _carry
          ..clear()
          ..write(all.substring(all.length - _maxCarryChars));
      }
      return;
    }
    final complete = all.substring(0, lastNl + 1);
    final rest = all.substring(lastNl + 1);
    _carry
      ..clear()
      ..write(rest.length > _maxCarryChars
          ? rest.substring(rest.length - _maxCarryChars)
          : rest);
    final parsed = SceneBridgeParser.parseLines(complete);
    if (parsed.isEmpty) return;
    _pending.addAll(parsed);
    notifyListeners();
  }
}
