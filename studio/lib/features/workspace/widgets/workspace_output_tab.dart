import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../run/run_session.dart';
import 'bridge_diagnostics.dart';

/// Dedicated full-screen live output console tab for code and game runs.
/// Supports basic ANSI SGR colors, distinct stderr blocks, and `@nexus:` tags.
class WorkspaceOutputTab extends StatelessWidget {
  const WorkspaceOutputTab({
    super.key,
    required this.state,
    required this.onStop,
    required this.onClear,
    this.diagnostics,
  });

  final RunSessionState state;
  final VoidCallback onStop;
  final VoidCallback onClear;

  /// Bounded store of drained bridge tool results (owned by the workspace
  /// screen, attached for its whole lifetime). Rendered as a compact
  /// structured section above the raw output; null disables the section.
  final BridgeDiagnosticsStore? diagnostics;

  static final RegExp _ansiRe = RegExp(r'\x1B\[([0-9;]*)m');

  static const Map<int, Color> _fgColors = {
    30: Color(0xFF4E4E56),
    31: Color(0xFFFF6B6B),
    32: Color(0xFF69DB7C),
    33: Color(0xFFFFD43B),
    34: Color(0xFF74C0FC),
    35: Color(0xFFE599F7),
    36: Color(0xFF66D9E8),
    37: Color(0xFFF1F3F5),
    90: Color(0xFF868E96),
    91: Color(0xFFFF8787),
    92: Color(0xFF8CE99A),
    93: Color(0xFFFFE066),
    94: Color(0xFFA5D8FF),
    95: Color(0xFFEEBEFA),
    96: Color(0xFF99E9F2),
    97: Color(0xFFFFFFFF),
  };

  /// Parses ANSI SGR color/bold codes into styled [TextSpan]s.
  static List<TextSpan> parseAnsiSpans(String input, TextStyle baseStyle) {
    final spans = <TextSpan>[];
    var currentStyle = baseStyle;
    var index = 0;

    for (final match in _ansiRe.allMatches(input)) {
      if (match.start > index) {
        spans.add(TextSpan(
          text: input.substring(index, match.start),
          style: currentStyle,
        ));
      }
      final rawCodes = match.group(1) ?? '';
      if (rawCodes.isEmpty) {
        currentStyle = baseStyle;
      } else {
        for (final part in rawCodes.split(';')) {
          final code = int.tryParse(part) ?? 0;
          if (code == 0) {
            currentStyle = baseStyle;
          } else if (code == 1) {
            currentStyle = currentStyle.copyWith(fontWeight: FontWeight.bold);
          } else if (code == 22) {
            currentStyle = currentStyle.copyWith(fontWeight: FontWeight.normal);
          } else if (code == 39) {
            currentStyle = currentStyle.copyWith(color: baseStyle.color);
          } else if (_fgColors.containsKey(code)) {
            currentStyle = currentStyle.copyWith(color: _fgColors[code]);
          }
        }
      }
      index = match.end;
    }

    if (index < input.length) {
      spans.add(TextSpan(
        text: input.substring(index),
        style: currentStyle,
      ));
    }
    return spans;
  }

  /// Lightweight fallback coloring for plain (non-ANSI) output lines.
  static List<TextSpan> parseColoredSpans(String input, TextStyle baseStyle) {
    if (_ansiRe.hasMatch(input)) {
      return parseAnsiSpans(input, baseStyle);
    }
    final spans = <TextSpan>[];
    final lines = input.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (i > 0) spans.add(TextSpan(text: '\n', style: baseStyle));
      if (line.isEmpty) continue;
      spans.add(colorizeLine(line, baseStyle));
    }
    return spans;
  }

  static TextSpan colorizeLine(String line, TextStyle baseStyle) {
    final t = line.trimLeft();
    final lower = t.toLowerCase();

    if (lower.startsWith('traceback') ||
        lower.contains('error:') ||
        lower.startsWith('error ') ||
        lower.contains('exception:')) {
      return TextSpan(
        text: line,
        style: baseStyle.copyWith(color: const Color(0xFFFF6B6B)),
      );
    }
    if (t.startsWith('@nexus:')) {
      return TextSpan(
        text: line,
        style: baseStyle.copyWith(
          color: const Color(0xFFE599F7),
          fontWeight: FontWeight.w600,
        ),
      );
    }
    if (t.startsWith('Nexus scene:') ||
        t.startsWith('Active camera:') ||
        t.startsWith('camera.space:') ||
        t.startsWith('nodes:')) {
      return TextSpan(
        text: line,
        style: baseStyle.copyWith(
          color: const Color(0xFF66D9E8),
          fontWeight: FontWeight.w600,
        ),
      );
    }
    if (t.startsWith('culled:') || lower.startsWith('warning')) {
      return TextSpan(
        text: line,
        style: baseStyle.copyWith(color: const Color(0xFFFFD43B)),
      );
    }
    if ((t.startsWith('+') && t.endsWith('+')) ||
        (t.startsWith('|') && t.endsWith('|'))) {
      return TextSpan(
        text: line,
        style: baseStyle.copyWith(color: const Color(0xFF69DB7C)),
      );
    }
    if (t == 'PYTHON_OK' || t == 'NEXUS_OK' || t.startsWith('OK ')) {
      return TextSpan(
        text: line,
        style: baseStyle.copyWith(
          color: const Color(0xFF69DB7C),
          fontWeight: FontWeight.w600,
        ),
      );
    }
    return TextSpan(text: line, style: baseStyle);
  }

  String get _phaseLabel => switch (state.phase) {
        RunPhase.idle => 'Ready',
        RunPhase.checking => 'Checking runtime…',
        RunPhase.starting => 'Starting…',
        RunPhase.running => 'Running…',
        RunPhase.stopping => 'Stopping…',
        RunPhase.finished => 'Finished (exit 0)',
        RunPhase.failed => state.errorMessage ?? 'Failed',
        RunPhase.cancelled => state.errorMessage ?? 'Stopped',
      };

  Color _phaseColor(ColorScheme scheme) => switch (state.phase) {
        RunPhase.idle => scheme.outline,
        RunPhase.checking ||
        RunPhase.starting ||
        RunPhase.running =>
          const Color(0xFF74C0FC),
        RunPhase.stopping => const Color(0xFFFFD43B),
        RunPhase.finished => const Color(0xFF69DB7C),
        RunPhase.failed => const Color(0xFFFF6B6B),
        RunPhase.cancelled => const Color(0xFFFFB74D),
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = TextStyle(
      fontFamily: 'monospace',
      fontSize: 13,
      height: 1.45,
      color: scheme.onSurface,
    );
    final rawAll = [
      if (state.stdout.isNotEmpty) state.stdout,
      if (state.stderr.isNotEmpty) '[stderr]\n${state.stderr}',
      if (state.errorMessage != null &&
          (state.phase == RunPhase.failed ||
              state.phase == RunPhase.cancelled) &&
          state.stdout.isEmpty &&
          state.stderr.isEmpty)
        state.errorMessage!,
    ].join('\n');

    const maxChars = 48000;
    final shownStdout = state.stdout.length <= maxChars
        ? state.stdout
        : '…[earlier output truncated]\n${state.stdout.substring(state.stdout.length - maxChars)}';
    final dur = state.duration;
    final phaseColor = _phaseColor(scheme);
    final isBusy = state.phase.isBusy;

    return ColoredBox(
      color: const Color(0xFF101016),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF181822),
              border: Border(
                bottom: BorderSide(color: scheme.outlineVariant),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: phaseColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _phaseLabel,
                    style: TextStyle(
                      color: phaseColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                // Optional meta texts are Flexible + scale-down: at 360 px
                // with every indicator present (Stop + exit + duration +
                // both actions) a fixed Row overflows the phone width, so
                // they shrink instead of pushing the header off-screen.
                if (state.exitCode != null)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          'exit ${state.exitCode}',
                          style: mono.copyWith(
                              fontSize: 11, color: scheme.outline),
                        ),
                      ),
                    ),
                  ),
                if (dur != null)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${dur.inMilliseconds} ms',
                          style: mono.copyWith(
                              fontSize: 11, color: scheme.outline),
                        ),
                      ),
                    ),
                  ),
                if (isBusy)
                  TextButton.icon(
                    onPressed: onStop,
                    icon: const Icon(Icons.stop, size: 16),
                    label: const Text('Stop'),
                  ),
                IconButton(
                  tooltip: 'Copy output',
                  icon: const Icon(Icons.copy, size: 18),
                  visualDensity: VisualDensity.compact,
                  onPressed: rawAll.isEmpty
                      ? null
                      : () {
                          Clipboard.setData(ClipboardData(text: rawAll));
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                            const SnackBar(content: Text('Output copied')),
                          );
                        },
                ),
                IconButton(
                  tooltip: 'Clear output',
                  icon: const Icon(Icons.delete_outline, size: 18),
                  visualDensity: VisualDensity.compact,
                  onPressed:
                      isBusy || state.phase == RunPhase.idle ? null : onClear,
                ),
              ],
            ),
          ),
          Expanded(
            child: rawAll.isEmpty && (diagnostics?.isEmpty ?? true)
                ? Center(
                    child: Text(
                      isBusy
                          ? 'Running… output will appear here.'
                          : 'Tap Run to view live colored output here.',
                      style: TextStyle(color: scheme.outline),
                    ),
                  )
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (diagnostics != null)
                          BridgeDiagnosticsSection(store: diagnostics!),
                        if (shownStdout.isNotEmpty)
                          SelectableText.rich(
                            TextSpan(
                              children: parseColoredSpans(
                                shownStdout,
                                mono.copyWith(color: const Color(0xFFE9ECEF)),
                              ),
                            ),
                          ),
                        if (state.stderr.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: const Color(0xFF2B1416),
                              border: Border.all(
                                color: const Color(0xFFFF6B6B)
                                    .withValues(alpha: 0.45),
                              ),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: SelectableText(
                              state.stderr,
                              style: mono.copyWith(
                                color: const Color(0xFFFF8787),
                              ),
                            ),
                          ),
                        ],
                        if (state.errorMessage != null &&
                            state.stdout.isEmpty &&
                            state.stderr.isEmpty &&
                            (state.phase == RunPhase.failed ||
                                state.phase == RunPhase.cancelled))
                          SelectableText(
                            state.errorMessage!,
                            style: mono.copyWith(color: phaseColor),
                          ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
