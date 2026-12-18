import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Compact virtual stick for play-mode Player steer (touch / low-end).
///
/// Outputs a unit-ish [Offset] in stage axes (x right, y down). Releases to zero.
///
/// Feel (low-end):
/// - Radial dead-zone (~18% of travel) so a resting thumb does not drift.
/// - Mild response curve above the dead-zone (gentler near center, full at rim).
/// - Coalesced updates (skips sub-pixel noise) to avoid setState spam.
class PlayTouchStick extends StatefulWidget {
  const PlayTouchStick({required this.scheme, required this.onSteer});

  final ColorScheme scheme;
  final ValueChanged<Offset> onSteer;

  @override
  State<PlayTouchStick> createState() => PlayTouchStickState();
}

class PlayTouchStickState extends State<PlayTouchStick> {
  static const double _size = 112;
  static const double _knob = 44;
  static const double _max = (_size - _knob) * 0.5;

  /// Fraction of [_max] treated as zero (thumb rest / noise).
  static const double _deadFrac = 0.18;

  /// Power curve above dead-zone: 1 = linear, >1 gentler near center.
  static const double _curve = 1.35;

  Offset _delta = Offset.zero;
  Offset _lastSteer = Offset.zero;

  void _setDelta(Offset local) {
    final center = const Offset(_size / 2, _size / 2);
    var d = local - center;
    final m = d.distance;
    if (m > _max && m > 1e-6) {
      d = d * (_max / m);
    }
    // Visual knob still follows the finger (clamped); steer is dead-zoned.
    if ((d - _delta).distanceSquared < 0.25) return;
    setState(() => _delta = d);

    final steer = _steerFromDelta(d);
    if ((steer - _lastSteer).distanceSquared < 1e-6) return;
    _lastSteer = steer;
    widget.onSteer(steer);
  }

  /// Map visual delta → unit steer with dead-zone + response curve.
  static Offset _steerFromDelta(Offset d) {
    final m = d.distance;
    final dead = _max * _deadFrac;
    if (m <= dead || _max <= 1e-6) {
      return Offset.zero;
    }
    // t in (0, 1] after removing dead-zone.
    final t = ((m - dead) / (_max - dead)).clamp(0.0, 1.0);
    final shaped = math.pow(t, _curve).toDouble();
    final inv = 1.0 / m;
    return Offset(
      (d.dx * inv * shaped).clamp(-1.0, 1.0),
      (d.dy * inv * shaped).clamp(-1.0, 1.0),
    );
  }

  void _clear() {
    final wasZero = _delta == Offset.zero && _lastSteer == Offset.zero;
    if (_delta != Offset.zero) {
      setState(() => _delta = Offset.zero);
    }
    _lastSteer = Offset.zero;
    if (!wasZero) {
      widget.onSteer(Offset.zero);
    } else {
      // Still notify once so play state can start damping if needed.
      widget.onSteer(Offset.zero);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bg = widget.scheme.surfaceContainerHighest.withValues(alpha: 0.55);
    final ring = widget.scheme.outline.withValues(alpha: 0.7);
    final knob = widget.scheme.primary.withValues(alpha: 0.9);
    return SizedBox(
      width: _size,
      height: _size,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (e) => _setDelta(e.localPosition),
        onPanUpdate: (e) => _setDelta(e.localPosition),
        onPanEnd: (_) => _clear(),
        onPanCancel: _clear,
        child: CustomPaint(
          painter: _StickPainter(
            delta: _delta,
            bg: bg,
            ring: ring,
            knob: knob,
            knobR: _knob / 2,
            deadR: _max * _deadFrac,
          ),
        ),
      ),
    );
  }
}

class _StickPainter extends CustomPainter {
  _StickPainter({
    required this.delta,
    required this.bg,
    required this.ring,
    required this.knob,
    required this.knobR,
    required this.deadR,
  });

  final Offset delta;
  final Color bg;
  final Color ring;
  final Color knob;
  final double knobR;
  final double deadR;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.shortestSide / 2;
    canvas.drawCircle(c, r, Paint()..color = bg);
    canvas.drawCircle(
      c,
      r - 1,
      Paint()
        ..color = ring
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    // Faint dead-zone ring (cheap, no blur) — helps thumb rest target.
    if (deadR > 2) {
      canvas.drawCircle(
        c,
        deadR,
        Paint()
          ..color = ring.withValues(alpha: 0.25)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
    canvas.drawCircle(c + delta, knobR, Paint()..color = knob);
  }

  @override
  bool shouldRepaint(covariant _StickPainter old) =>
      old.delta != delta ||
      old.bg != bg ||
      old.knob != knob ||
      old.deadR != deadR;
}
