import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../scene/scene_code_bridge.dart';

/// Single UI consumer of [SceneBridgeController.drainToolResults].
///
/// The workspace screen owns one store for its whole lifetime — not the
/// Output tab page — so results are drained on every bridge notification
/// even while another tab is visible and the controller queue never grows
/// past one notify cycle. Consumption is event-driven (bridge
/// [ChangeNotifier] callbacks only): no timer, no polling, nothing runs
/// while the bridge is idle.
///
/// The retained list is bounded at [maxEntries]: when the cap is exceeded
/// the OLDEST entries are dropped first, so memory stays flat no matter how
/// long a run produces bridge traffic. [clear] empties it on run reset,
/// user Clear, and project switch; [dispose] detaches from the bridge.
class BridgeDiagnosticsStore extends ChangeNotifier {
  BridgeDiagnosticsStore({this.maxEntries = 40}) : assert(maxEntries > 0);

  /// Maximum retained entries; the oldest are dropped beyond this.
  final int maxEntries;

  final List<SceneBridgeToolResult> _entries = <SceneBridgeToolResult>[];
  SceneBridgeController? _bridge;

  /// Retained entries, oldest first (unmodifiable snapshot).
  List<SceneBridgeToolResult> get entries =>
      List<SceneBridgeToolResult>.unmodifiable(_entries);

  bool get isEmpty => _entries.isEmpty;
  bool get isNotEmpty => _entries.isNotEmpty;

  /// Number of `ok` entries currently retained.
  int get okCount {
    var n = 0;
    for (final entry in _entries) {
      if (entry.ok) n++;
    }
    return n;
  }

  /// Number of structured-error entries currently retained.
  int get errorCount => _entries.length - okCount;

  /// Start consuming [bridge]'s results (idempotent per bridge).
  void attach(SceneBridgeController bridge) {
    if (identical(_bridge, bridge)) return;
    detach();
    _bridge = bridge;
    bridge.addListener(_pump);
    // Drain anything queued before the consumer existed.
    _pump();
  }

  /// Stop listening. Safe to call repeatedly; [dispose] calls it, and it
  /// must run before the bridge itself is disposed.
  void detach() {
    final bridge = _bridge;
    if (bridge == null) return;
    bridge.removeListener(_pump);
    _bridge = null;
  }

  /// Drain whatever the bridge queued since the last pump into the bounded
  /// list. Invoked from the bridge's own notification — never on a timer.
  void _pump() {
    final bridge = _bridge;
    if (bridge == null) return;
    final drained = bridge.drainToolResults();
    if (drained.isEmpty) return;
    _entries.addAll(drained);
    final overflow = _entries.length - maxEntries;
    if (overflow > 0) {
      _entries.removeRange(0, overflow);
    }
    notifyListeners();
  }

  /// Add a locally-produced structured diagnostic to the same bounded history.
  void record(SceneBridgeToolResult entry) {
    _entries.add(entry);
    final overflow = _entries.length - maxEntries;
    if (overflow > 0) _entries.removeRange(0, overflow);
    notifyListeners();
  }

  /// Drop every retained entry (run reset, user Clear, project switch).
  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    detach();
    super.dispose();
  }
}

/// Compact structured view of the drained bridge results: summary counts
/// (`ok` vs `error`), one status/error-code chip plus a concise message per
/// entry, a Clear button, and a chevron that collapses the entry list.
///
/// Renders nothing while the store is empty. Every row is a fixed chip plus
/// an `Expanded` message, so the layout cannot overflow a 360 px phone, and
/// the section lives inside the Output tab's scroll view, so keyboard
/// insets only shorten the viewport.
class BridgeDiagnosticsSection extends StatefulWidget {
  const BridgeDiagnosticsSection({super.key, required this.store});

  final BridgeDiagnosticsStore store;

  @override
  State<BridgeDiagnosticsSection> createState() =>
      _BridgeDiagnosticsSectionState();
}

class _BridgeDiagnosticsSectionState extends State<BridgeDiagnosticsSection> {
  /// The entry list starts expanded so a fresh diagnostic is immediately
  /// readable; the header chevron collapses it to the summary row.
  bool _expanded = true;

  static const Color _panelBg = Color(0xFF181822);
  static const Color _panelBorder = Color(0xFF2E2E3C);
  static const Color _title = Color(0xFFE9ECEF);
  static const Color _muted = Color(0xFFADB5BD);
  static const Color _body = Color(0xFFCED4DA);
  static const Color _okFg = Color(0xFF69DB7C);
  static const Color _errFg = Color(0xFFFF8787);

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        if (store.isEmpty) return const SizedBox.shrink();
        final ok = store.okCount;
        final err = store.errorCount;
        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(10, 4, 4, 8),
          decoration: BoxDecoration(
            color: _panelBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _panelBorder),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.bolt, size: 14, color: _muted),
                  const SizedBox(width: 6),
                  const Text(
                    'Bridge',
                    style: TextStyle(
                      color: _title,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$ok ok · $err error',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: err > 0 ? _errFg : _okFg,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: store.clear,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: const Size(0, 32),
                    ),
                    child: const Text(
                      'Clear',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                  IconButton(
                    tooltip: _expanded
                        ? 'Collapse bridge entries'
                        : 'Expand bridge entries',
                    icon: Icon(
                      _expanded ? Icons.expand_less : Icons.expand_more,
                      size: 18,
                      color: _muted,
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 28, minHeight: 28),
                    onPressed: () => setState(() => _expanded = !_expanded),
                  ),
                ],
              ),
              if (_expanded) ...[
                const SizedBox(height: 2),
                for (final entry in store.entries) _entryRow(entry),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _entryRow(SceneBridgeToolResult entry) {
    final ok = entry.ok;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: ok ? const Color(0xFF17351F) : const Color(0xFF33171E),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: ok ? const Color(0xFF2F9E44) : const Color(0xFFFF6B6B),
                width: 0.8,
              ),
            ),
            child: Text(
              '${entry.source == 'Python' ? '' : '${entry.source} '}${entry.codeLabel}',
              maxLines: 1,
              style: TextStyle(
                color: ok ? _okFg : _errFg,
                fontSize: 10,
                fontWeight: FontWeight.w700,
                fontFamily: 'monospace',
                height: 1.2,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              entry.message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: _body,
                fontSize: 11,
                height: 1.3,
                fontFamily: 'monospace',
              ),
            ),
          ),
        ],
      ),
    );
  }
}
