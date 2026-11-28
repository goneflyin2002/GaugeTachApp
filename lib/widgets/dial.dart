import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import '../models/gauge_models.dart';
import '../theme.dart';

/// A drawn copy of the gauge face, showing where the real needle is.
/// The gap in the sweep is centered at the bottom, like most tachs.
class GaugeDial extends StatelessWidget {
  final GaugeConfig config;
  final double needleDeg;
  final double readout;
  final String label;

  const GaugeDial({
    super.key,
    required this.config,
    required this.needleDeg,
    required this.readout,
    this.label = 'RPM',
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AspectRatio(
      aspectRatio: 1,
      child: CustomPaint(
        painter: _DialPainter(
          config: config,
          needleDeg: needleDeg,
          face: scheme.surfaceContainerHighest,
          ink: scheme.onSurface,
          dim: scheme.onSurfaceVariant,
          needle: GaugeColors.needle(Theme.of(context).brightness),
        ),
        child: Align(
          // Between the centre hub and the 0 / full-scale labels at the bottom.
          alignment: const Alignment(0, 0.3),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                readout.toStringAsFixed(0),
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()]),
              ),
              Text(label, style: Theme.of(context).textTheme.labelMedium),
            ],
          ),
        ),
      ),
    );
  }
}

class _DialPainter extends CustomPainter {
  final GaugeConfig config;
  final double needleDeg;
  final Color face, ink, dim, needle;

  _DialPainter({
    required this.config,
    required this.needleDeg,
    required this.face,
    required this.ink,
    required this.dim,
    required this.needle,
  });

  // Canvas angles: 0 = 3 o'clock, clockwise positive. 90 = straight down.
  double get _startDeg => 90 + (360 - config.sweep) / 2;
  double _rad(double faceDeg) => (_startDeg + faceDeg) * math.pi / 180;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;

    canvas.drawCircle(c, r, Paint()..color = face);

    // Track
    final track = Paint()
      ..color = dim.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = r * 0.02;
    canvas.drawArc(Rect.fromCircle(center: c, radius: r * 0.86), _rad(0),
        config.sweep * math.pi / 180, false, track);

    // Like a classic tach face: a mark every 100 rpm starting at Min RPM, a
    // longer one every 500, and a labelled one every 1000 (in thousands).
    // Every mark goes through the calibration, so the drawing bends the same
    // way the real needle does.
    final lo = config.minRpm, hi = config.maxRpm;
    final major = hi > 20000 ? 5000.0 : 1000.0;
    final minor = hi > 12000 ? major / 5 : major / 10;
    final tp = TextPainter(textDirection: TextDirection.ltr);
    final first = (lo / minor).ceil() * minor;
    final count = ((hi - first) / minor + 0.01).floor();
    for (var k = 0; k <= count; k++) {
      final v = first + k * minor;
      final isMajor = (v % major).abs() < 0.1 || (major - v % major).abs() < 0.1;
      final isHalf = !isMajor && ((v % (major / 2)).abs() < 0.1);
      final a = _rad(config.valueToDeg(v));
      final dir = Offset(math.cos(a), math.sin(a));
      final outer = c + dir * r * 0.92;
      final inner = c + dir * r * (isMajor ? 0.78 : (isHalf ? 0.82 : 0.86));
      canvas.drawLine(
          inner,
          outer,
          Paint()
            ..color = isMajor ? ink : dim
            ..strokeWidth = isMajor ? r * 0.025 : (isHalf ? r * 0.015 : r * 0.009)
            ..strokeCap = StrokeCap.round);
      if (isMajor) {
        tp.text = TextSpan(
          text: (v / 1000).toStringAsFixed(0),
          style: TextStyle(color: ink, fontSize: r * 0.11, fontWeight: FontWeight.w600),
        );
        tp.layout();
        final p = c + dir * r * 0.64;
        tp.paint(canvas, p - Offset(tp.width / 2, tp.height / 2));
      }
    }

    // The stop peg the needle rests on, just below the zero mark.
    final pegDeg = -config.zeroOffset.clamp(3.0, 12.0).toDouble();
    final pa = _rad(pegDeg);
    canvas.drawCircle(c + Offset(math.cos(pa), math.sin(pa)) * r * 0.80, r * 0.025,
        Paint()..color = dim);

    // Needle
    final a = _rad(needleDeg.clamp(-20.0, config.sweep + 20.0).toDouble());
    final dir = Offset(math.cos(a), math.sin(a));
    canvas.drawLine(
        c - dir * r * 0.12,
        c + dir * r * 0.82,
        Paint()
          ..color = needle
          ..strokeWidth = r * 0.03
          ..strokeCap = StrokeCap.round);
    canvas.drawCircle(c, r * 0.06, Paint()..color = ink);
  }

  @override
  bool shouldRepaint(_DialPainter old) =>
      old.needleDeg != needleDeg ||
      old.config != config ||
      old.face != face ||
      old.needle != needle;
}
