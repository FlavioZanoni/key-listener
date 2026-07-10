import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'keyboard_layout.dart';

/// Renders a Synthesia-style piano keyboard: white keys with black keys
/// layered on top, in a modern dark aesthetic.
///
/// Purely presentational - it owns no state, plays no audio, and knows
/// nothing about song/engine logic. Callers drive which keys are
/// highlighted by passing [expected] (the "play me now" hint, glowing
/// cyan), [pressed] (currently held down, flashing green), and [wrong]
/// (incorrectly pressed, flashing red).
class PianoKeyboard extends StatelessWidget {
  final KeyboardLayout layout;
  final Set<int> expected;
  final Set<int> pressed;
  final Set<int> wrong;

  /// Added to the C-label octave number. 0 = scientific (middle C is C4),
  /// -1 = Yamaha convention (middle C is C3).
  final int octaveShift;

  const PianoKeyboard({
    super.key,
    required this.layout,
    required this.expected,
    required this.pressed,
    this.wrong = const {},
    this.octaveShift = 0,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        return CustomPaint(
          size: size,
          painter: _PianoKeyboardPainter(
            layout: layout,
            expected: expected,
            pressed: pressed,
            wrong: wrong,
            octaveShift: octaveShift,
          ),
        );
      },
    );
  }
}

class _PianoKeyboardPainter extends CustomPainter {
  final KeyboardLayout layout;
  final Set<int> expected;
  final Set<int> pressed;
  final Set<int> wrong;
  final int octaveShift;

  static const Color _expectedColor = Color(0xFF22E5FF);
  static const Color _pressedColor = Color(0xFF00E676);
  static const Color _wrongColor = Color(0xFFFF3B3B);

  static const double _blackKeyHeightFraction = 0.62;
  static const Radius _keyCornerRadius = Radius.circular(4);

  _PianoKeyboardPainter({
    required this.layout,
    required this.expected,
    required this.pressed,
    required this.wrong,
    required this.octaveShift,
  });

  Color? _overlayColorFor(int pitch) {
    if (pressed.contains(pitch)) return _pressedColor;
    if (wrong.contains(pitch)) return _wrongColor;
    if (expected.contains(pitch)) return _expectedColor;
    return null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    final whitePitches = <int>[];
    final blackPitches = <int>[];
    for (var p = layout.minPitch; p <= layout.maxPitch; p++) {
      if (layout.isBlack(p)) {
        blackPitches.add(p);
      } else {
        whitePitches.add(p);
      }
    }

    for (final p in whitePitches) {
      _drawWhiteKey(canvas, size, p);
    }
    for (final p in blackPitches) {
      _drawBlackKey(canvas, size, p);
    }

    canvas.restore();
  }

  void _drawGlow(Canvas canvas, RRect rrect, Color color, {double sigma = 10}) {
    final glowPaint = Paint()
      ..color = color.withValues(alpha: 0.55)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma);
    canvas.drawRRect(rrect.inflate(6), glowPaint);
  }

  void _drawWhiteKey(Canvas canvas, Size size, int pitch) {
    final band = layout.keyBand(pitch);
    final rect = Rect.fromLTWH(band.left, 0, band.width, size.height);
    final rrect = RRect.fromRectAndCorners(
      rect,
      bottomLeft: _keyCornerRadius,
      bottomRight: _keyCornerRadius,
    );

    final overlay = _overlayColorFor(pitch);
    if (overlay != null) {
      _drawGlow(canvas, rrect, overlay);
    }

    final top = overlay == null
        ? const Color(0xFFF5F5F5)
        : Color.lerp(const Color(0xFFF5F5F5), overlay, 0.55)!;
    final bottom = overlay == null
        ? const Color(0xFFD8D8D8)
        : Color.lerp(const Color(0xFFD8D8D8), overlay, 0.4)!;

    final paint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [top, bottom],
      ).createShader(rect);
    canvas.drawRRect(rrect, paint);

    // Thin dark separator on the right edge.
    final separator = Paint()
      ..color = const Color(0xFF1A1A1A)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawLine(rect.topRight, rect.bottomRight, separator);

    if (pitch % 12 == 0) {
      _drawLabel(canvas, rect, 'C${(pitch ~/ 12) - 1 + octaveShift}');
    }
  }

  void _drawBlackKey(Canvas canvas, Size size, int pitch) {
    final band = layout.keyBand(pitch);
    final height = size.height * _blackKeyHeightFraction;
    final rect = Rect.fromLTWH(band.left, 0, band.width, height);
    final radius = Radius.circular(band.width * 0.12);
    final rrect = RRect.fromRectAndCorners(
      rect,
      bottomLeft: radius,
      bottomRight: radius,
    );

    final overlay = _overlayColorFor(pitch);
    if (overlay != null) {
      _drawGlow(canvas, rrect, overlay);
    }

    final top = overlay == null
        ? const Color(0xFF3A3A3E)
        : Color.lerp(const Color(0xFF3A3A3E), overlay, 0.6)!;
    final bottom = overlay == null
        ? const Color(0xFF050505)
        : Color.lerp(const Color(0xFF050505), overlay, 0.35)!;

    final paint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [top, bottom],
      ).createShader(rect);
    canvas.drawRRect(rrect, paint);

    // A subtle glossy highlight strip near the top.
    final highlightRect = Rect.fromLTWH(
      rect.left + rect.width * 0.15,
      rect.top + rect.height * 0.06,
      rect.width * 0.7,
      rect.height * 0.18,
    );
    final highlightPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.08);
    canvas.drawRRect(
      RRect.fromRectAndRadius(highlightRect, const Radius.circular(3)),
      highlightPaint,
    );
  }

  void _drawLabel(Canvas canvas, Rect keyRect, String text) {
    final textPainter = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(
          color: Color(0xFF9A9A9A),
          fontSize: 10,
          fontWeight: FontWeight.w500,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: keyRect.width);

    final offset = Offset(
      keyRect.left + (keyRect.width - textPainter.width) / 2,
      keyRect.bottom - textPainter.height - 6,
    );
    textPainter.paint(canvas, offset);
  }

  @override
  bool shouldRepaint(covariant _PianoKeyboardPainter oldDelegate) {
    return oldDelegate.layout != layout ||
        oldDelegate.octaveShift != octaveShift ||
        !setEquals(oldDelegate.expected, expected) ||
        !setEquals(oldDelegate.pressed, pressed) ||
        !setEquals(oldDelegate.wrong, wrong);
  }
}
