import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../scene/scene_code_bridge.dart';
import '../scene/scene_edit_controller.dart';
import 'bridge_diagnostics.dart';
import '../scene/scene_mcp_adapter.dart';

/// An active-only local console. No transport or work survives its disposal.
class SceneMcpConsole extends StatefulWidget {
  const SceneMcpConsole(
      {super.key, required this.controller, this.diagnostics});
  final SceneEditController controller;
  final BridgeDiagnosticsStore? diagnostics;

  @override
  State<SceneMcpConsole> createState() => _SceneMcpConsoleState();
}

class _SceneMcpConsoleState extends State<SceneMcpConsole> {
  static const _maxTranscriptChars = 24000;
  static const _maxInputChars = 65536;
  final _input = TextEditingController();
  final List<String> _entries = [];
  late SceneMcpAdapter _adapter;

  @override
  void initState() {
    super.initState();
    _adapter = _makeAdapter();
  }

  SceneMcpAdapter _makeAdapter() => SceneMcpAdapter(
        documentProvider: () => widget.controller.doc,
        executeTool: widget.controller.executeTool,
        maxMessageBytes: _maxInputChars,
      );

  @override
  void didUpdateWidget(covariant SceneMcpConsole oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A swapped controller must not leave the adapter executing against the
    // old editor while reading the document from the new one — that would
    // apply MCP edits to the wrong scene.
    if (!identical(oldWidget.controller, widget.controller)) {
      _adapter = _makeAdapter();
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _sample(String method, [String? name]) {
    _input.text = jsonEncode({
      'jsonrpc': '2.0',
      'id': 1,
      'method': method,
      if (name != null)
        'params': {'name': name, 'arguments': <String, Object?>{}},
    });
  }

  void _send() {
    final request = _input.text;
    if (request.trim().isEmpty) {
      // Blank input is not sent to the adapter: report it in the transcript
      // without manufacturing a parse error, and never touch the document.
      _append('(empty input — nothing sent)');
      return;
    }
    final response = _adapter.handleRaw(request);
    if (response != null && _isToolCall(request)) {
      _recordDiagnostic(request, response);
    }
    _append(
      'Request: ${_bound(request)}\n'
      'Response: ${_bound(response ?? '(notification: no response)')}',
    );
  }

  bool _isToolCall(String request) {
    try {
      final decoded = jsonDecode(request);
      return decoded is Map && decoded['method'] == 'tools/call';
    } on FormatException {
      return false;
    }
  }

  void _recordDiagnostic(String request, String response) {
    final store = widget.diagnostics;
    if (store == null) return;
    String? tool;
    try {
      final decodedRequest = jsonDecode(request);
      if (decodedRequest is Map) {
        final params = decodedRequest['params'];
        if (params is Map && params['name'] is String)
          tool = params['name'] as String;
      }
      final decodedResponse = jsonDecode(response);
      if (decodedResponse is! Map) return;
      final rpcError = decodedResponse['error'];
      final result = decodedResponse['result'];
      final structuredError =
          result is Map && result['structuredContent'] is Map
              ? (result['structuredContent'] as Map)['error']
              : null;
      final errorCode = rpcError is Map
          ? (rpcError['data'] is Map
              ? (rpcError['data'] as Map)['code']
              : rpcError['code'])
          : (structuredError is Map ? structuredError['code'] : null);
      final message = rpcError is Map
          ? (rpcError['data'] is Map
              ? (rpcError['data'] as Map)['message']
              : rpcError['message'])
          : (structuredError is Map ? structuredError['message'] : null);
      final payload = <String, Object?>{
        'ok': rpcError == null && !(result is Map && result['isError'] == true),
        if (rpcError != null || (result is Map && result['isError'] == true))
          'error': <String, Object?>{
            'code':
                errorCode ?? (result is Map ? result['code'] : null) ?? 'error',
            'message': message ??
                (result is Map ? result['message'] : null) ??
                'MCP call failed',
          },
      };
      store.record(
          SceneBridgeToolResult(null, payload, source: 'MCP', toolLabel: tool));
    } on FormatException {
      // Invalid JSON cannot be a valid tools/call request; keep transcript only.
    }
  }

  /// Truncate oversized payloads so a single exchange stays well under the
  /// transcript cap.
  String _bound(String value) => value.length <=
          (_maxTranscriptChars - 200) ~/ 2
      ? value
      : '${value.substring(0, (_maxTranscriptChars - 200) ~/ 2)}\n… (truncated)';

  /// Append one transcript entry and drop the oldest entries until the
  /// joined transcript fits the cap — the list can never grow unbounded.
  void _append(String entry) {
    setState(() {
      _entries.add(entry);
      while (_entries.length > 1 &&
          _entries.join('\n').length > _maxTranscriptChars) {
        _entries.removeAt(0);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final transcript = _entries.join('\n\n');
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: SingleChildScrollView(
            child: Column(children: [
          Wrap(spacing: 4, children: [
            TextButton(
                onPressed: () => _sample('tools/list'),
                child: const Text('tools/list')),
            TextButton(
                onPressed: () => _sample('tools/call', 'get_scene_summary'),
                child: const Text('get_scene_summary')),
            TextButton(onPressed: _send, child: const Text('Send')),
            TextButton(
                onPressed: () => setState(_entries.clear),
                child: const Text('Clear')),
            TextButton(
                onPressed: transcript.isEmpty
                    ? null
                    : () => Clipboard.setData(ClipboardData(text: transcript)),
                child: const Text('Copy')),
          ]),
          Text(
              'Tools: ${SceneMcpAdapter.toolDefinitions.map((tool) => tool['name']).join(', ')}',
              maxLines: 3,
              overflow: TextOverflow.ellipsis),
          TextField(
              controller: _input,
              key: const Key('mcp_request'),
              maxLength: _maxInputChars,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                  labelText: 'JSON-RPC request', counterText: '')),
          const Align(
              alignment: Alignment.centerLeft, child: Text('Transcript')),
          SelectableText(transcript, key: const Key('mcp_transcript')),
        ])),
      ),
    );
  }
}
