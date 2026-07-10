import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/song.dart';
import 'keyboard_layout.dart';

/// Visual state of a single falling note block, driven entirely by the
/// caller (this view does no scoring/engine logic of its own).
enum NoteState { upcoming, hit, missed }

/// A generous upper bound on how long a single held note can be, in
/// milliseconds, used only to decide how far back to look when culling
/// notes that have scrolled out of view. The song model carries no tempo
/// information, so this is a pragmatic assumption rather than a derived
/// value - it only affects performance (how much of the note list is
/// scanned), never correctness of what's drawn.
const int _kAssumedMaxNoteDurationMs = 30000;

/// Approximate spacing (in ms) between the faint horizontal grid lines.
/// The song model doesn't carry a tempo/time-signature, so this is a fixed
/// visual rhythm rather than a true beat grid.
const double _kGridLineSpacingMs = 500;

/// Renders notes falling from the top of the view down to a hit line at the
/// bottom of the view (where the piano keyboard sits, just below this
/// widget). Purely presentational: no state management, no audio, no engine
/// logic - [notes], [noteStates] and [positionMs] are all supplied by the
/// caller and this widget just draws them.
class FallingNotesView extends StatelessWidget {
  /// Notes of the practiced track, sorted ascending by [NoteEvent.startMs].
  final List<NoteEvent> notes;

  /// Visual state for each note, parallel to [notes].
  final List<NoteState> noteStates;

  /// Current song position, in ms. A note with `startMs == positionMs` sits
  /// exactly on the hit line (bottom of this view) right now.
  final double positionMs;

  final KeyboardLayout layout;

  /// How far ahead (in ms) the top of the view looks, i.e. the time window
  /// mapped across this view's height.
  final double lookAheadMs;

  /// Draw the note letter (C, D#, ...) on each falling block.
  final bool showNoteNames;

  /// Notes of the non-practiced tracks (the "other hand"), sorted by
  /// startMs. Drawn dimmed behind the practiced notes, never judged.
  final List<NoteEvent> otherNotes;

  const FallingNotesView({
    super.key,
    required this.notes,
    required this.noteStates,
    required this.positionMs,
    required this.layout,
    this.lookAheadMs = 3000,
    this.showNoteNames = false,
    this.otherNotes = const [],
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        return CustomPaint(
          size: size,
          painter: _FallingNotesPainter(
            notes: notes,
            noteStates: noteStates,
            positionMs: positionMs,
            layout: layout,
            lookAheadMs: lookAheadMs,
            showNoteNames: showNoteNames,
            otherNotes: otherNotes,
          ),
        );
      },
    );
  }
}

class _FallingNotesPainter extends CustomPainter {
  final List<NoteEvent> notes;
  final List<NoteState> noteStates;
  final double positionMs;
  final KeyboardLayout layout;
  final double lookAheadMs;
  final bool showNoteNames;
  final List<NoteEvent> otherNotes;

  static const _noteLetters = [
    'C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B', //
  ];

  /// One label painter per pitch class, laid out lazily and reused across
  /// notes and frames.
  static final List<TextPainter?> _labelCache =
      List<TextPainter?>.filled(12, null);

  _FallingNotesPainter({
    required this.notes,
    required this.noteStates,
    required this.positionMs,
    required this.layout,
    required this.lookAheadMs,
    required this.showNoteNames,
    required this.otherNotes,
  });

  /// First index whose `startMs` is `>= target`, via binary search over the
  /// (sorted-by-startMs) note list.
  int _lowerBound(double target) {
    var lo = 0;
    var hi = notes.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (notes[mid].startMs < target) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0 || notes.isEmpty) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);

    final pxPerMs = size.height / lookAheadMs;
    double timeToY(num ms) =>
        size.height - (ms - positionMs) * pxPerMs;

    _drawGrid(canvas, size, pxPerMs, timeToY);
    _drawLaneGuides(canvas, size);

    final windowTopMs = positionMs + lookAheadMs;
    _drawOtherNotes(canvas, size, windowTopMs, timeToY);
    // Notes are sorted by startMs; start scanning a bit before "now" so
    // long-held notes that began earlier but are still sounding (or only
    // just missed) are still found, without walking the whole list.
    final startIndex =
        _lowerBound(positionMs - _kAssumedMaxNoteDurationMs);

    for (var i = startIndex; i < notes.length; i++) {
      final note = notes[i];
      if (note.startMs > windowTopMs) break; // sorted ascending: done.
      if (note.endMs < positionMs) continue; // fully scrolled past.

      final state = i < noteStates.length ? noteStates[i] : NoteState.upcoming;
      _drawNote(canvas, size, note, state, timeToY);
    }

    canvas.restore();
  }

  void _drawGrid(
    Canvas canvas,
    Size size,
    double pxPerMs,
    double Function(num) timeToY,
  ) {
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.05)
      ..strokeWidth = 1;

    final windowTopMs = positionMs + lookAheadMs;
    final firstLine =
        (positionMs / _kGridLineSpacingMs).floor() * _kGridLineSpacingMs;
    for (var t = firstLine; t <= windowTopMs; t += _kGridLineSpacingMs) {
      final y = timeToY(t);
      if (y < 0 || y > size.height) continue;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
  }

  void _drawLaneGuides(Canvas canvas, Size size) {
    final guidePaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.04)
      ..strokeWidth = 1;
    for (var p = layout.minPitch; p <= layout.maxPitch; p++) {
      if (p % 12 != 0) continue; // C keys only.
      final band = layout.keyBand(p);
      final x = band.left;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), guidePaint);
    }
  }

  /// The non-practiced tracks, as flat dim blocks behind everything else:
  /// context for what the other hand is doing, visually unmistakable from
  /// the notes the player must hit.
  void _drawOtherNotes(
    Canvas canvas,
    Size size,
    double windowTopMs,
    double Function(num) timeToY,
  ) {
    if (otherNotes.isEmpty) return;
    final fill = Paint()..color = Colors.white.withValues(alpha: 0.10);
    for (final note in otherNotes) {
      if (note.startMs > windowTopMs) break; // sorted ascending: done.
      if (note.endMs < positionMs) continue;
      final band = layout.keyBand(note.pitch);
      final rect = Rect.fromLTRB(band.left, timeToY(note.endMs),
          band.left + band.width, timeToY(note.startMs));
      if (rect.bottom < 0 || rect.top > size.height) continue;
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect.deflate(1.5), const Radius.circular(5)),
        fill,
      );
    }
  }

  void _drawNote(
    Canvas canvas,
    Size size,
    NoteEvent note,
    NoteState state,
    double Function(num) timeToY,
  ) {
    final band = layout.keyBand(note.pitch);
    final bottom = timeToY(note.startMs);
    final top = timeToY(note.endMs);
    final rect = Rect.fromLTRB(band.left, top, band.left + band.width, bottom);
    if (rect.bottom < 0 || rect.top > size.height) return;

    final isBlackKey = layout.isBlack(note.pitch);
    final colors = _colorsFor(state, isBlackKey);

    final rrect = RRect.fromRectAndRadius(
      rect.deflate(1.5),
      const Radius.circular(5),
    );

    if (state != NoteState.missed) {
      final glowPaint = Paint()
        ..color = colors.$1.withValues(alpha: 0.35)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
      canvas.drawRRect(rrect.inflate(3), glowPaint);
    }

    final fillPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [colors.$1, colors.$2],
      ).createShader(rect);
    canvas.drawRRect(rrect, fillPaint);

    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = colors.$1.withValues(alpha: 0.8);
    canvas.drawRRect(rrect, borderPaint);

    if (showNoteNames) _drawNoteName(canvas, note.pitch, rect);
  }

  /// Note letter near the bottom of the block (the end that hits the keys),
  /// skipped when the block is too small to fit it legibly.
  void _drawNoteName(Canvas canvas, int pitch, Rect rect) {
    final tp = _labelCache[pitch % 12] ??= (TextPainter(
      text: TextSpan(
        text: _noteLetters[pitch % 12],
        style: const TextStyle(
          color: Colors.white,
          fontSize: 13,
          fontWeight: FontWeight.w700,
          shadows: [Shadow(color: Colors.black54, blurRadius: 3)],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout());
    if (rect.width < tp.width + 4 || rect.height < tp.height + 6) return;
    tp.paint(
      canvas,
      Offset(rect.center.dx - tp.width / 2, rect.bottom - tp.height - 4),
    );
  }

  (Color, Color) _colorsFor(NoteState state, bool isBlackKey) {
    switch (state) {
      case NoteState.upcoming:
        return isBlackKey
            ? (const Color(0xFF6A3FBF), const Color(0xFF3A2073))
            : (const Color(0xFF29B6F6), const Color(0xFF0D47A1));
      case NoteState.hit:
        return (
          const Color(0xFF69F0AE).withValues(alpha: 0.7),
          const Color(0xFF00C853).withValues(alpha: 0.5),
        );
      case NoteState.missed:
        return (const Color(0xFF6E4B4B), const Color(0xFF3A2A2A));
    }
  }

  @override
  bool shouldRepaint(covariant _FallingNotesPainter oldDelegate) {
    return oldDelegate.positionMs != positionMs ||
        oldDelegate.lookAheadMs != lookAheadMs ||
        oldDelegate.showNoteNames != showNoteNames ||
        oldDelegate.layout != layout ||
        !listEquals(oldDelegate.notes, notes) ||
        !listEquals(oldDelegate.noteStates, noteStates) ||
        !listEquals(oldDelegate.otherNotes, otherNotes);
  }
}
