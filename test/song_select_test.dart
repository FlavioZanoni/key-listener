import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/recents.dart';
import 'package:key_listener/models/song.dart';
import 'package:key_listener/ui/song_select_page.dart';

void main() {
  _handSeatingTests();
  testWidgets(
      'song select with recents AND a loaded song coexists without '
      'scroll-controller conflicts (landscape phone size)', (tester) async {
    tester.view.physicalSize = const Size(2400, 1080); // 800x360 logical
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(
      home: SongSelectPage(initialRecents: [
        RecentSong('old song', '/nonexistent/old.mid'),
        RecentSong('older song', '/nonexistent/older.mid'),
      ]),
    ));
    await tester.pump();
    expect(find.text('old song'), findsOneWidget);

    // Load the demo song: both scrollables (recents + track chips) now exist.
    await tester.tap(find.text('Demo'));
    await tester.pump();

    expect(find.text('Start'), findsOneWidget);
    expect(find.text('Wait for me'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('with one-track song, two-hands toggle does not appear',
      (tester) async {
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(
      home: SongSelectPage(),
    ));
    await tester.pump();

    await tester.tap(find.text('Demo'));
    await tester.pump();

    // Demo song has one track, so no two-hands toggle should appear.
    expect(find.text('Two hands'), findsNothing);
    // Only the single track selector should be shown.
    expect(find.text('Track to practice'), findsOneWidget);
  });

  testWidgets('multi-track song offers two hands, and a track claimed by one '
      'hand cannot be picked for the other', (tester) async {
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    // Shaped like a downloaded hands-split arrangement: a busy right hand,
    // a busier left hand, and a third track that is neither.
    final song = Song(
      title: 'two hands',
      tracks: const [
        SongTrack(index: 0, name: 'Right', noteCount: 2),
        SongTrack(index: 1, name: 'Left', noteCount: 3),
        SongTrack(index: 2, name: 'Strings', noteCount: 1),
      ],
      notes: const [
        NoteEvent(pitch: 72, startMs: 0, durationMs: 100, track: 0),
        NoteEvent(pitch: 74, startMs: 100, durationMs: 100, track: 0),
        NoteEvent(pitch: 48, startMs: 0, durationMs: 100, track: 1),
        NoteEvent(pitch: 50, startMs: 100, durationMs: 100, track: 1),
        NoteEvent(pitch: 52, startMs: 200, durationMs: 100, track: 1),
        NoteEvent(pitch: 60, startMs: 0, durationMs: 100, track: 2),
      ],
    );

    await tester.pumpWidget(MaterialApp(home: SongSelectPage(initialSong: song)));
    await tester.pumpAndSettle();

    expect(find.text('Two hands'), findsOneWidget);
    expect(find.text('Right hand'), findsNothing); // off by default
    expect(find.text('Left hand'), findsNothing);

    await tester.tap(find.widgetWithText(FilterChip, 'Two hands'));
    await tester.pumpAndSettle();

    expect(find.text('Right hand'), findsOneWidget);
    expect(find.text('Left hand'), findsOneWidget);

    // Each hand's chip list disables whichever track the other hand holds,
    // so the same track can never end up as both hands.
    final disabled = tester
        .widgetList<ChoiceChip>(find.byType(ChoiceChip))
        .where((c) => c.onSelected == null);
    expect(disabled.length, 2); // the right-hand track in the left list, and vice versa
    expect(tester.takeException(), isNull);
  });
}

void _handSeatingTests() {
  testWidgets('the lower track becomes the left hand even when it has more '
      'notes than the right', (tester) async {
    tester.view.physicalSize = const Size(2400, 1080);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    // Shaped like a real hand-split arrangement (Frieren "Time Flows Ever
    // Onward"): both tracks are named for the same piano, and the LEFT hand
    // carries more notes than the right. Seating by note count alone put
    // both hands on the wrong side.
    final song = Song(
      title: 'hands',
      tracks: const [
        SongTrack(index: 0, name: 'CFX Concert Grand #2', noteCount: 3),
        SongTrack(index: 1, name: 'CFX Concert Grand', noteCount: 5),
      ],
      notes: const [
        // track 0: high, fewer notes -> the right hand
        NoteEvent(pitch: 76, startMs: 0, durationMs: 100, track: 0),
        NoteEvent(pitch: 79, startMs: 100, durationMs: 100, track: 0),
        NoteEvent(pitch: 81, startMs: 200, durationMs: 100, track: 0),
        // track 1: low, more notes -> the left hand
        NoteEvent(pitch: 40, startMs: 0, durationMs: 100, track: 1),
        NoteEvent(pitch: 43, startMs: 100, durationMs: 100, track: 1),
        NoteEvent(pitch: 45, startMs: 200, durationMs: 100, track: 1),
        NoteEvent(pitch: 47, startMs: 300, durationMs: 100, track: 1),
        NoteEvent(pitch: 48, startMs: 400, durationMs: 100, track: 1),
      ],
    );

    await tester.pumpWidget(MaterialApp(home: SongSelectPage(initialSong: song)));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, 'Two hands'));
    await tester.pumpAndSettle();

    // The selected chip under "Right hand" must be the high track, and the
    // one under "Left hand" the low track.
    final selected = tester
        .widgetList<ChoiceChip>(find.byType(ChoiceChip))
        .where((c) => c.selected)
        .map((c) => ((c.label as Text).data) ?? '')
        .toList();
    expect(selected.length, 2);
    expect(selected.first, contains('#2')); // right hand = the high track
    expect(selected.last, 'CFX Concert Grand (5)'); // left hand = the low one
    expect(tester.takeException(), isNull);
  });
}
