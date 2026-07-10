import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:key_listener/models/song.dart';
import 'package:key_listener/ui/falling_notes_view.dart';
import 'package:key_listener/ui/keyboard_layout.dart';
import 'package:key_listener/ui/piano_keyboard.dart';

void main() {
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
}
