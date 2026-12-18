import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../scene/scene_edit_controller.dart';
import '../scene/scene_mcp_adapter.dart';

/// An active-only local console. No transport or work survives its disposal.
class SceneMcpConsole extends StatefulWidget {
  const SceneMcpConsole({super.key, required this.controller});
  final SceneEditController controller;

  @override
  State<SceneMcpConsole> createState() => _SceneMcpConsoleState();
}

class _SceneMcpConsoleState extends State<SceneMcpConsole> {
  static const _maxTranscriptChars = 24000;
  static const _maxInputChars = 65536;
  final _input = TextEditingController();
  final List<String> _entries = [];
  late final SceneMcpAdapter _adapter;

  @override
  void initState() {
    super.initState();
    _adapter = SceneMcpAdapter(
      documentProvider: () => widget.controller.doc,
      executeTool: widget.controller.executeTool,
      maxMessageBytes: _maxInputChars,
    );
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _sample(String method, [String? name]) {
    _input.text = jsonEncode({
      'jsonrpc': '2.0', 'id': 1, 'method': method,
      if (name != null) 'params': {'name': name, 'arguments': <String, Object?>{}},
    });
  }

  void _send() {
    final request = _input.text;
    final response = _adapter.handleRaw(request);
    String bounded(String value) => value.length <= (_maxTranscriptChars - 200) ~/ 2
        ? value
        : '${value.substring(0, (_maxTranscriptChars - 200) ~/ 2)}\n… (truncated)';
    setState(() {
      _entries.add('Request: ${bounded(request)}\nResponse: ${bounded(response ?? '(notification: no response)')}');
      while (_entries.length > 1 && _entries.join('\n').length > _maxTranscriptChars) {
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
        child: SingleChildScrollView(child: Column(children: [
          Wrap(spacing: 4, children: [
            TextButton(onPressed: () => _sample('tools/list'), child: const Text('tools/list')),
            TextButton(onPressed: () => _sample('tools/call', 'get_scene_summary'), child: const Text('get_scene_summary')),
            TextButton(onPressed: _send, child: const Text('Send')),
            TextButton(onPressed: () => setState(_entries.clear), child: const Text('Clear')),
            TextButton(onPressed: transcript.isEmpty ? null : () => Clipboard.setData(ClipboardData(text: transcript)), child: const Text('Copy')),
          ]),
          Text('Tools: ${SceneMcpAdapter.toolDefinitions.map((tool) => tool['name']).join(', ')}', maxLines: 3, overflow: TextOverflow.ellipsis),
          TextField(controller: _input, key: const Key('mcp_request'), maxLength: _maxInputChars, minLines: 2, maxLines: 4, decoration: const InputDecoration(labelText: 'JSON-RPC request', counterText: '')),
          const Align(alignment: Alignment.centerLeft, child: Text('Transcript')),
          SelectableText(transcript, key: const Key('mcp_transcript')),
        ])),
      ),
    );
  }
}
