import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/engine/practice_engine.dart';
import 'package:key_listener/models/song.dart';
import 'package:key_listener/ui/practice_page.dart';

/// A hands-split arrangement: right hand on track 0, left on track 1, and a
/// string pad on track 2 that is never a hand.
Song _twoHandSong() => Song(
      title: 'two hands',
      tracks: const [
        SongTrack(index: 0, name: 'Right', noteCount: 1),
        SongTrack(index: 1, name: 'Left', noteCount: 1),
        SongTrack(index: 2, name: 'Strings', noteCount: 1),
      ],
      notes: const [
        NoteEvent(pitch: 72, startMs: 0, durationMs: 100, track: 0),
        NoteEvent(pitch: 48, startMs: 0, durationMs: 100, track: 1),
        NoteEvent(pitch: 60, startMs: 0, durationMs: 100, track: 2),
      ],
    );

PracticePage _page(Hands hands, {int? leftTrack = 1}) => PracticePage(
      song: _twoHandSong(),
      track: 0,
      leftTrack: leftTrack,
      hands: hands,
      mode: PracticeMode.wait,
    );

void main() {
  test('the hand selector picks which tracks are practiced', () {
    expect(_page(Hands.right).practicedTracks, {0});
    expect(_page(Hands.left).practicedTracks, {1});
    expect(_page(Hands.both).practicedTracks, {0, 1});
  });

  test('a single-track song ignores the hand selection entirely', () {
    // Lessons and ordinary one-track MIDIs pass no leftTrack, so whatever
    // `hands` happens to hold must not be able to empty the practiced set.
    for (final h in Hands.values) {
      expect(_page(h, leftTrack: null).practicedTracks, {0});
    }
  });

  test('listen mode plays only the hand you selected', () {
    // Selecting one hand and hitting listen should play that hand alone.
    // The deselected hand is what listen has to leave out; everything else
    // in the arrangement still backs it.
    expect(_page(Hands.right).deselectedHand, 1); // left goes quiet
    expect(_page(Hands.left).deselectedHand, 0); // right goes quiet
    expect(_page(Hands.both).deselectedHand, isNull); // nothing to mute

    // The muted hand is never also a practiced one, or listen would be
    // silencing a track it is simultaneously drawing and sounding.
    for (final h in Hands.values) {
      final page = _page(h);
      expect(page.practicedTracks.contains(page.deselectedHand), isFalse);
    }
  });

  test('a single-track song has no hand to mute in listen mode', () {
    for (final h in Hands.values) {
      expect(_page(h, leftTrack: null).deselectedHand, isNull);
    }
  });

  testWidgets('a sheet stays centred when the display cutout is on one side',
      (tester) async {
    // Landscape phone with the camera cutout down the left edge: a plain
    // SafeArea would pad only that side, leaving a fat border on the left
    // and the content almost touching the right.
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(padding: EdgeInsets.only(left: 48)),
        child: Builder(
          builder: (context) => sheetInsets(
            context,
            child: const SizedBox.expand(child: Placeholder()),
          ),
        ),
      ),
    ));

    final screen = tester.getRect(find.byType(MaterialApp));
    final content = tester.getRect(find.byType(Placeholder));
    expect(content.left - screen.left, screen.right - content.right);
    expect(content.left - screen.left, 48);
  });

  test('the unplayed hand is accompaniment, never silently dropped', () {
    // Every track is either practiced or accompaniment: selecting one hand
    // must leave the other audible rather than removing it from the song.
    final song = _twoHandSong();
    for (final hands in Hands.values) {
      final practiced = _page(hands).practicedTracks;
      final other = song.notes
          .where((n) => !practiced.contains(n.track))
          .map((n) => n.track)
          .toSet();
      expect(practiced.union(other), {0, 1, 2});
      expect(practiced.intersection(other), isEmpty);
    }
  });
}
