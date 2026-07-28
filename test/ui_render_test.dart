import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:key_listener/models/song.dart';
import 'package:key_listener/ui/falling_notes_view.dart';
import 'package:key_listener/ui/keyboard_layout.dart';
import 'package:key_listener/ui/piano_keyboard.dart';

void main() {
  _labelAnchorTests();
  // Fixed-size landscape phone viewport.
  const landscapeSize = Size(800, 400);

  Widget wrap(Widget child) {
    return MediaQuery(
      data: const MediaQueryData(size: landscapeSize),
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: landscapeSize.width,
            height: landscapeSize.height,
            child: child,
          ),
        ),
      ),
    );
  }

  testWidgets('PianoKeyboard renders without throwing', (tester) async {
    final layout = KeyboardLayout(
      minPitch: 60, // C4
      maxPitch: 72, // C5
      width: landscapeSize.width,
    );

    await tester.pumpWidget(
      wrap(
        PianoKeyboard(
          layout: layout,
          expected: const {60, 64},
          pressed: const {62},
          wrong: const {65},
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets('FallingNotesView renders without throwing', (tester) async {
    final layout = KeyboardLayout(
      minPitch: 60,
      maxPitch: 72,
      width: landscapeSize.width,
    );

    final notes = <NoteEvent>[
      const NoteEvent(pitch: 60, startMs: 0, durationMs: 500, track: 0),
      const NoteEvent(pitch: 62, startMs: 500, durationMs: 500, track: 0),
      const NoteEvent(pitch: 64, startMs: 1000, durationMs: 1000, track: 0),
      const NoteEvent(pitch: 65, startMs: 2000, durationMs: 300, track: 0),
      const NoteEvent(pitch: 67, startMs: 2500, durationMs: 300, track: 0),
    ];
    final states = [
      NoteState.hit,
      NoteState.hit,
      NoteState.upcoming,
      NoteState.upcoming,
      NoteState.missed,
    ];

    await tester.pumpWidget(
      wrap(
        FallingNotesView(
          notes: notes,
          noteStates: states,
          positionMs: 900,
          layout: layout,
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets('FallingNotesView handles empty note list', (tester) async {
    final layout = KeyboardLayout(
      minPitch: 60,
      maxPitch: 72,
      width: landscapeSize.width,
    );

    await tester.pumpWidget(
      wrap(
        FallingNotesView(
          notes: const [],
          noteStates: const [],
          positionMs: 0,
          layout: layout,
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets('FallingNotesView renders left-hand notes with leftTracks parameter',
      (tester) async {
    final layout = KeyboardLayout(
      minPitch: 60,
      maxPitch: 72,
      width: landscapeSize.width,
    );

    final notes = <NoteEvent>[
      const NoteEvent(pitch: 60, startMs: 0, durationMs: 500, track: 0),
      const NoteEvent(pitch: 62, startMs: 500, durationMs: 500, track: 1),
      const NoteEvent(pitch: 64, startMs: 1000, durationMs: 1000, track: 0),
    ];
    final states = [
      NoteState.upcoming,
      NoteState.upcoming,
      NoteState.upcoming,
    ];

    // Test with empty leftTracks (all right-hand).
    await tester.pumpWidget(
      wrap(
        FallingNotesView(
          notes: notes,
          noteStates: states,
          positionMs: 0,
          layout: layout,
          leftTracks: const <int>{},
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(CustomPaint), findsWidgets);

    // Test with track 1 as left-hand.
    await tester.pumpWidget(
      wrap(
        FallingNotesView(
          notes: notes,
          noteStates: states,
          positionMs: 0,
          layout: layout,
          leftTracks: const <int>{1},
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets('FallingNotesView renders beats grid when beats list is provided',
      (tester) async {
    final layout = KeyboardLayout(
      minPitch: 60,
      maxPitch: 72,
      width: landscapeSize.width,
    );

    final notes = <NoteEvent>[
      const NoteEvent(pitch: 60, startMs: 0, durationMs: 500, track: 0),
      const NoteEvent(pitch: 62, startMs: 500, durationMs: 500, track: 0),
      const NoteEvent(pitch: 64, startMs: 1000, durationMs: 1000, track: 0),
    ];
    final states = [
      NoteState.hit,
      NoteState.upcoming,
      NoteState.upcoming,
    ];

    // Test with empty beats (uses fixed-spacing grid).
    await tester.pumpWidget(
      wrap(
        FallingNotesView(
          notes: notes,
          noteStates: states,
          positionMs: 0,
          layout: layout,
          beats: const <Beat>[],
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(CustomPaint), findsWidgets);

    // Test with real beats (includes accented bar lines).
    final beats = [
      const Beat(0, accent: true),
      const Beat(500, accent: false),
      const Beat(1000, accent: true),
      const Beat(1500, accent: false),
      const Beat(2000, accent: true),
    ];

    await tester.pumpWidget(
      wrap(
        FallingNotesView(
          notes: notes,
          noteStates: states,
          positionMs: 0,
          layout: layout,
          beats: beats,
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets(
      'FallingNotesView renders with both leftTracks and beats parameters',
      (tester) async {
    final layout = KeyboardLayout(
      minPitch: 60,
      maxPitch: 72,
      width: landscapeSize.width,
    );

    final notes = <NoteEvent>[
      const NoteEvent(pitch: 60, startMs: 0, durationMs: 500, track: 0),
      const NoteEvent(pitch: 62, startMs: 500, durationMs: 500, track: 1),
      const NoteEvent(pitch: 64, startMs: 1000, durationMs: 1000, track: 0),
      const NoteEvent(pitch: 65, startMs: 1500, durationMs: 300, track: 1),
    ];
    final states = [
      NoteState.upcoming,
      NoteState.upcoming,
      NoteState.hit,
      NoteState.missed,
    ];

    final beats = [
      const Beat(0, accent: true),
      const Beat(500, accent: false),
      const Beat(1000, accent: true),
      const Beat(1500, accent: false),
    ];

    await tester.pumpWidget(
      wrap(
        FallingNotesView(
          notes: notes,
          noteStates: states,
          positionMs: 0,
          layout: layout,
          leftTracks: const <int>{1},
          beats: beats,
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byType(CustomPaint), findsWidgets);
  });
}

void _labelAnchorTests() {
  const viewH = 240.0;
  const labelH = 15.0;

  test('a note letter never straddles the bottom edge of the view', () {
    // A note mid-way through crossing the hit line: its start edge (the
    // block bottom) has already gone past the keyboard, which is exactly
    // the case that used to slice the glyph in half and leave a stray
    // fragment floating over the keys.
    const crossing = Rect.fromLTRB(100, 180, 140, 260);
    final y = noteLabelY(crossing, viewH, labelH);
    expect(y, isNotNull);
    expect(y! + labelH, lessThanOrEqualTo(viewH));
    expect(y, greaterThanOrEqualTo(crossing.top));
  });

  test('a long note whose start has scrolled past still gets its letter', () {
    // Block starts far below the view and ends above it: previously the
    // letter was anchored off-screen and never drawn at all.
    const held = Rect.fromLTRB(100, -400, 140, 900);
    final y = noteLabelY(held, viewH, labelH);
    expect(y, isNotNull);
    expect(y! + labelH, lessThanOrEqualTo(viewH));
    expect(y, greaterThanOrEqualTo(0));
  });

  test('no letter when the visible sliver is too short to hold one', () {
    // Only a few pixels of block left on screen: better to draw nothing
    // than a clipped fragment.
    expect(noteLabelY(const Rect.fromLTRB(100, 236, 140, 300), viewH, labelH),
        isNull);
    expect(noteLabelY(const Rect.fromLTRB(100, 10, 140, 22), viewH, labelH),
        isNull);
  });
}
