import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'scene_command.dart';
import 'scene_edit_controller.dart';
import 'scene_tool_registry.dart';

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

/// A validated JSON scene-tool request extracted from an `@nexus:cmd` line.
class SceneBridgeToolRequest {
  const SceneBridgeToolRequest(this.toolName, this.args, {this.epoch = 0});

  final String toolName;
  final Map<String, Object?> args;

  /// The bridge epoch this request was ingested under. A queued request only
  /// executes while the controller's epoch still matches (see
  /// [SceneBridgeController.flushToolRequests]), so it can never mutate a
  /// scene it was not produced for.
  final int epoch;

  Map<String, Object?> toJson() => <String, Object?>{
        'tool': toolName,
        'args': args,
        'epoch': epoch,
      };
}

/// The structured result of a JSON tool line. Legacy bridge commands do not
/// pass through this queue and retain their original `drain()` behavior.
class SceneBridgeToolResult {
  const SceneBridgeToolResult(this.request, this.response, {this.source = 'Python', this.toolLabel});

  final SceneBridgeToolRequest? request;
  final Map<String, Object?> response;
  final String source;
  final String? toolLabel;

  bool get ok => response['ok'] == true;

  Map<String, Object?> toJson() => response;

  /// Chip label for structured diagnostics: the error code (`stale_epoch`,
  /// `invalid_json`, `scene_busy`, …) or `ok`.
  String get codeLabel {
    if (ok) return 'ok';
    final error = response['error'];
    if (error is Map && error['code'] != null) {
      return error['code'].toString();
    }
    return 'error';
  }

  /// Concise message for structured diagnostics: the tool name on success,
  /// and the tool-scoped structured error message on failure.
  String get message {
    if (ok) return toolLabel ?? request?.toolName ?? 'ok';
    final error = response['error'];
    final body = (error is Map && error['message'] is String)
        ? error['message'] as String
        : codeLabel;
    final tool = toolLabel ?? request?.toolName;
    if (tool == null || tool.isEmpty) return body;
    return '$tool: $body';
  }
}

/// One parsed stdout line. Exactly one of `legacy`, `tool`, or `error` is set
/// for a recognized bridge line; ordinary output produces an empty event.
class SceneBridgeLineEvent {
  const SceneBridgeLineEvent({this.legacy, this.tool, this.error});

  final SceneBridgeCommand? legacy;
  final SceneBridgeToolRequest? tool;
  final SceneBridgeToolResult? error;

  bool get isEmpty => legacy == null && tool == null && error == null;
}

class SceneBridgeParser {
  static const String prefix = '@nexus:';

  /// Legacy parser retained bit-for-bit for existing stdout consumers.
  static List<SceneBridgeCommand> parseLines(String output) {
    final cmds = <SceneBridgeCommand>[];
    for (final raw in output.split('\n')) {
      final cmd = parseLine(raw);
      if (cmd != null) cmds.add(cmd);
    }
    return cmds;
  }

  /// Parse both legacy commands and the strict JSON tool envelope. This is
  /// additive; [parseLines] and [parseLine] keep their legacy return types.
  static List<SceneBridgeLineEvent> parseEvents(String output) {
    return output.split('\n').map(parseLineEvent).toList();
  }

  static final RegExp _wsRe = RegExp(r'\s+');

  static SceneBridgeLineEvent parseLineEvent(String rawLine) {
    final line = rawLine.trim();
    if (!line.startsWith(prefix)) return const SceneBridgeLineEvent();
    final body = line.substring(prefix.length).trim();
    if (body.isEmpty) return const SceneBridgeLineEvent();
    final parts = body.split(_wsRe);
    final op = parts.first.toLowerCase();
    if (op == 'cmd' || body.startsWith('cmd{')) {
      return _parseToolBody(body);
    }
    return SceneBridgeLineEvent(legacy: parseLine(rawLine));
  }

  /// Alias for adapters that only need to inspect a single JSON tool line.
  static SceneBridgeLineEvent parseToolLine(String rawLine) =>
      parseLineEvent(rawLine);

  static SceneBridgeLineEvent _parseToolBody(String body) {
    final whitespace = _wsRe.firstMatch(body);
    if (whitespace == null) {
      return _toolError('invalid_json', 'missing JSON payload');
    }
    final jsonText = body.substring(whitespace.end).trim();
    if (jsonText.isEmpty) {
      return _toolError('invalid_json', 'missing JSON payload');
    }

    try {
      final decoded = jsonDecode(jsonText);
      if (decoded is! Map) {
        return _toolError('invalid_envelope', 'JSON command must be an object');
      }
      final envelope = Map<String, Object?>.from(decoded);
      final keys = envelope.keys.toSet();
      final hasEnvelopeTool = keys.any(
        <String>['tool', 'toolName', 'name'].contains,
      );
      final hasEnvelopeArgs = keys.any(
        <String>['args', 'arguments', 'params'].contains,
      );
      // Also accept the existing SceneCommand JSON representation directly:
      // {"type":"moveNode","id":"child","x":1,"y":2}.
      if (!hasEnvelopeTool && !hasEnvelopeArgs && envelope['type'] is String) {
        final toolName = SceneToolRegistry.toolNameForCommandType(
          envelope['type'] as String,
        );
        if (toolName != null) {
          final args = Map<String, Object?>.from(envelope)..remove('type');
          return _validatedToolEvent(toolName, args);
        }
      }
      String? toolKey;
      String? argsKey;
      for (final key in <String>['tool', 'toolName', 'name']) {
        if (keys.contains(key)) toolKey = key;
      }
      for (final key in <String>['args', 'arguments', 'params']) {
        if (keys.contains(key)) argsKey = key;
      }
      // Exactly one tool key and one argument key are accepted. In particular,
      // extra envelope fields are rejected instead of being silently ignored.
      if (keys.length != 2 || toolKey == null || argsKey == null) {
        return _toolError(
          'invalid_envelope',
          'expected exactly one tool/name field and one args/arguments field',
        );
      }
      final rawTool = envelope[toolKey];
      final rawArgs = envelope[argsKey];
      if (rawTool is! String ||
          rawTool.trim().isEmpty ||
          rawArgs is! Map) {
        return _toolError(
          'invalid_envelope',
          'tool must be a non-empty string and args must be an object',
        );
      }
      final args = Map<String, Object?>.from(rawArgs);
      return _validatedToolEvent(rawTool, args);
    } on FormatException catch (e) {
      return _toolError('invalid_json', e.message);
    } catch (e) {
      return _toolError('invalid_json', '$e');
    }
  }

  static SceneBridgeLineEvent _validatedToolEvent(
    String toolName,
    Map<String, Object?> args,
  ) {
    // Validate the tool schema at the line boundary too. Document-dependent
    // checks (missing ids, index bounds, and parent cycles) are performed by
    // SceneCommandExecutor when the request is executed.
    try {
      SceneToolRegistry.decode(toolName, args);
    } catch (e) {
      return SceneBridgeLineEvent(
        error: SceneBridgeToolResult(
          null,
          SceneToolRegistry.errorResponse(e),
        ),
      );
    }
    return SceneBridgeLineEvent(
      tool: SceneBridgeToolRequest(toolName, args),
    );
  }

  static SceneBridgeLineEvent _toolError(String code, String message) {
    return SceneBridgeLineEvent(
      error: SceneBridgeToolResult(
        null,
        SceneToolRegistry.errorResponse(SceneCommandError(code, message)),
      ),
    );
  }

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
  SceneBridgeController({SceneEditController? editor})
      : _sceneEditor = editor;

  final List<SceneBridgeCommand> _pending = [];
  final List<SceneBridgeToolRequest> _pendingToolRequests = [];
  final List<SceneBridgeToolResult> _pendingToolResults = [];

  /// Upper bound for queued-but-not-yet-drained tool results. The Output
  /// tab's diagnostics store drains on every notification, so this cap is
  /// only a safety net for a bridge with no consumer: once it is hit the
  /// OLDEST results are dropped and one bounded debug line marks the
  /// episode (reset whenever the queue is drained).
  static const int maxPendingToolResults = 128;
  bool _resultCapNoticeShown = false;

  SceneEditController? _sceneEditor;

  /// Queue epoch: bumped on project switch, scene switch, and explicit
  /// output reset. Tool requests are tagged at ingest and only flushed while
  /// the epoch still matches (see [flushToolRequests]).
  int _epoch = 0;

  /// A trailing line that has not seen its `\n` yet. Commands can be split
  /// across native stdout flushes (4 KB / 33 ms batches), so the incomplete
  /// tail is held here until the rest arrives instead of being parsed (and
  /// silently dropped) on its own.
  final StringBuffer _carry = StringBuffer();

  /// Upper bound for the unterminated tail. A real legacy `@nexus:` line is
  /// well under this; anything longer is line-buffered garbage whose head can
  /// be dropped without losing a command that starts near the end.
  static const int _maxCarryChars = 4096;
  static const int _maxJsonCarryChars = 1024 * 1024;

  /// Only JSON tool lines get a larger carry window. Legacy output retains the
  /// original 4 KB garbage-tail behavior, while a split add_node/points payload
  /// is not truncated before its newline arrives.
  static bool _isPotentialJsonCommand(String value) {
    final start = value.lastIndexOf(SceneBridgeParser.prefix);
    if (start < 0) return false;
    final candidate = value.substring(start);
    const commandPrefix = '@nexus:cmd';
    if (candidate.length < commandPrefix.length ||
        candidate.substring(0, commandPrefix.length).toLowerCase() !=
            commandPrefix) {
      return false;
    }
    if (candidate.length == commandPrefix.length) return true;
    final next = candidate[commandPrefix.length];
    return next == '{' || next.trim().isEmpty;
  }

  static int _carryLimit(String value) =>
      _isPotentialJsonCommand(value) ? _maxJsonCarryChars : _maxCarryChars;

  List<SceneBridgeCommand> drain() {
    if (_pending.isEmpty) return const [];
    final copy = List<SceneBridgeCommand>.from(_pending);
    _pending.clear();
    return copy;
  }

  List<SceneBridgeToolRequest> drainToolRequests() {
    if (_pendingToolRequests.isEmpty) return const [];
    final copy = List<SceneBridgeToolRequest>.from(_pendingToolRequests);
    _pendingToolRequests.clear();
    return copy;
  }

  /// Drain queued tool results for the single UI consumer (the Output
  /// tab's diagnostics store). The queue itself is hard-capped at
  /// [maxPendingToolResults], so a bridge without a consumer stays bounded
  /// too (oldest results drop first).
  List<SceneBridgeToolResult> drainToolResults() {
    _resultCapNoticeShown = false;
    if (_pendingToolResults.isEmpty) return const [];
    final copy = List<SceneBridgeToolResult>.from(_pendingToolResults);
    _pendingToolResults.clear();
    return copy;
  }

  /// Append one result while enforcing [maxPendingToolResults]: beyond the
  /// cap the oldest entries are dropped, keeping memory flat regardless of
  /// run length or of whether any UI consumer is attached.
  void _queueToolResult(SceneBridgeToolResult result) {
    _pendingToolResults.add(result);
    final overflow = _pendingToolResults.length - maxPendingToolResults;
    if (overflow <= 0) return;
    _pendingToolResults.removeRange(0, overflow);
    if (_resultCapNoticeShown) return;
    _resultCapNoticeShown = true;
    debugPrint(
      'SceneBridge: tool results exceeded $maxPendingToolResults; '
      'oldest dropped until drained',
    );
  }

  List<SceneBridgeToolResult> drainToolResponses() => drainToolResults();

  /// Current queue epoch. Requests are tagged with it at ingest and only
  /// flush while it still matches, so a queued request can never apply to a
  /// scene it was not produced for.
  int get epoch => _epoch;

  /// Advance the queue epoch: queued requests tagged with an older epoch are
  /// dropped (with a structured `stale_epoch` result) instead of mutating the
  /// scene that binds next. Called on project switch, scene switch, and
  /// explicit output reset ([resetOutputCursor]).
  void advanceEpoch() {
    _epoch++;
  }

  /// Bind the editor that owns the current document and undo/redo history.
  /// Queued requests are flushed when a document is available.
  void bindSceneEditor(SceneEditController? editor) {
    // A different, previously bound editor means the scene tab was recreated
    // for another project (the tab is keyed by project path, so the new
    // tab's initState binds before the old tab's dispose unbinds). Requests
    // queued for the old project must not flush into the new one — and the
    // legacy queue / partial carry line belong to the old project's stdout
    // too, so they are dropped here instead of draining into the new scene.
    // (Tool requests keep their explicit stale_epoch results via the epoch.)
    if (editor != null &&
        _sceneEditor != null &&
        !identical(_sceneEditor, editor)) {
      _epoch++;
      _pending.clear();
      _carry.clear();
    }
    _sceneEditor = editor;
    // flushToolRequests() notifies the diagnostics consumer itself when it
    // queues results (see below), so no extra notify is needed here.
    flushToolRequests();
  }

  void unbindSceneEditor(SceneEditController editor) {
    if (identical(_sceneEditor, editor)) _sceneEditor = null;
  }

  /// Execute queued tool requests against the bound editor. Requests remain
  /// queued when no editor/document is available, so loading a scene cannot
  /// cause a malformed or stale command to be applied accidentally. Once a
  /// document is bound every queued request is consumed: requests from an
  /// older epoch are dropped with a structured `stale_epoch` error instead
  /// of mutating the scene that just bound (never silently).
  bool flushToolRequests() {
    final editor = _sceneEditor;
    if (editor == null ||
        editor.doc == null ||
        _pendingToolRequests.isEmpty) {
      return false;
    }
    final requests = List<SceneBridgeToolRequest>.of(_pendingToolRequests);
    _pendingToolRequests.clear();
    var applied = 0;
    var dropped = 0;
    for (final request in requests) {
      late final Map<String, Object?> response;
      if (request.epoch != _epoch) {
        // Queued under a previous project/scene epoch — never execute it
        // against the document that bound later.
        response = SceneToolRegistry.errorResponse(
          SceneCommandError(
            'stale_epoch',
            'dropped: queued in epoch ${request.epoch}, '
                'current epoch is $_epoch',
          ),
        );
        dropped++;
      } else {
        try {
          response = editor.executeTool(request.toolName, request.args);
          applied++;
        } catch (e) {
          response = SceneToolRegistry.errorResponse(e);
          applied++;
        }
      }
      _queueToolResult(SceneBridgeToolResult(request, response));
    }
    if (dropped > 0) {
      // Bounded diagnostic: one line per flush, regardless of queue length.
      debugPrint(
        'SceneBridge: dropped $dropped stale tool request(s) at epoch $_epoch',
      );
    }
    // Results are part of the bridge state: notify the diagnostics consumer
    // right here so a flush triggered outside ingestOutput (document bind,
    // edit notification) still reaches the UI instead of waiting for the
    // next stdout chunk. The queue was cleared before this loop, so a
    // re-entrant flush from a listener returns at the guard above and
    // cannot recurse into another notification.
    notifyListeners();
    return applied > 0 || dropped > 0;
  }

  /// Start of a new run: drop any partial line and any queued commands.
  void resetOutputCursor() {
    // A new run is a new epoch: anything still queued belongs to output the
    // caller has explicitly discarded.
    _epoch++;
    _carry.clear();
    _pending.clear();
    _pendingToolRequests.clear();
    _pendingToolResults.clear();
    _resultCapNoticeShown = false;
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
      final limit = _carryLimit(all);
      if (all.length > limit) {
        _carry
          ..clear()
          ..write(all.substring(all.length - limit));
      }
      return;
    }
    final complete = all.substring(0, lastNl + 1);
    final rest = all.substring(lastNl + 1);
    final restLimit = _carryLimit(rest);
    _carry
      ..clear()
      ..write(rest.length > restLimit
          ? rest.substring(rest.length - restLimit)
          : rest);

    var changed = false;
    for (final raw in complete.split('\n')) {
      final event = SceneBridgeParser.parseLineEvent(raw);
      final legacy = event.legacy;
      final tool = event.tool;
      final error = event.error;
      if (legacy != null) {
        _pending.add(legacy);
        changed = true;
      }
      if (tool != null) {
        // Tag with the current epoch so a later scene/project bind drops
        // (never applies) requests that were produced for another scene.
        _pendingToolRequests.add(
          SceneBridgeToolRequest(tool.toolName, tool.args, epoch: _epoch),
        );
        changed = true;
      }
      if (error != null) {
        _queueToolResult(error);
        changed = true;
      }
    }
    // flushToolRequests() notifies the diagnostics consumer itself when it
    // queues results; only announce state this loop changed otherwise, so
    // every path dispatches exactly one notification.
    final flushed = flushToolRequests();
    if (changed && !flushed) notifyListeners();
  }
}
