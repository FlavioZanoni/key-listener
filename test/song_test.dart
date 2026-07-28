import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/models/song.dart';

void main() {
  test('foldTracksIntoRange octave-shifts only the given track into range', () {
    final song = Song(
      title: 't',
      tracks: const [
        SongTrack(index: 0, name: 'a', noteCount: 3),
        SongTrack(index: 1, name: 'b', noteCount: 1),
      ],
      notes: const [
        NoteEvent(pitch: 31, startMs: 0, durationMs: 100, track: 0), // G1
        NoteEvent(pitch: 60, startMs: 100, durationMs: 100, track: 0),
        NoteEvent(pitch: 108, startMs: 200, durationMs: 100, track: 0), // C8
        NoteEvent(pitch: 20, startMs: 0, durationMs: 100, track: 1),
      ],
    );

    // 61-key range: C2..C7 (36..96).
    final folded = song.foldTracksIntoRange({0}, 36, 96);
    final own = folded.notesOfTrack(0);
    expect(own.map((n) => n.pitch), [43, 60, 96]); // G1→G2, C8→C7
    expect(own.every((n) => n.pitch >= 36 && n.pitch <= 96), isTrue);
    // Timing/velocity preserved.
    expect(own.first.startMs, 0);
    expect(own.first.durationMs, 100);
    // Other tracks untouched.
    expect(folded.notesOfTrack(1).single.pitch, 20);
  });

  test('notesOfTracks returns union of notes from multiple tracks sorted by startMs', () {
    final song = Song(
      title: 't',
      tracks: const [
        SongTrack(index: 0, name: 'a', noteCount: 2),
        SongTrack(index: 1, name: 'b', noteCount: 2),
        SongTrack(index: 2, name: 'c', noteCount: 1),
      ],
      notes: const [
        NoteEvent(pitch: 60, startMs: 100, durationMs: 100, track: 0),
        NoteEvent(pitch: 64, startMs: 50, durationMs: 100, track: 1),
        NoteEvent(pitch: 67, startMs: 150, durationMs: 100, track: 1),
        NoteEvent(pitch: 72, startMs: 200, durationMs: 100, track: 0),
        NoteEvent(pitch: 48, startMs: 0, durationMs: 100, track: 2),
      ],
    );

    // Get notes from tracks 0 and 1.
    final notes = song.notesOfTracks({0, 1});

    expect(notes, hasLength(4));
    // Should be sorted by startMs: 50, 100, 150, 200.
    expect(notes.map((n) => n.pitch), [64, 60, 67, 72]);
    expect(notes.map((n) => n.startMs), [50, 100, 150, 200]);

    // Track 2 note should not be included.
    expect(notes.any((n) => n.track == 2), isFalse);
  });

  test('foldTracksIntoRange octave-shifts only the given tracks into range', () {
    final song = Song(
      title: 't',
      tracks: const [
        SongTrack(index: 0, name: 'a', noteCount: 2),
        SongTrack(index: 1, name: 'b', noteCount: 2),
        SongTrack(index: 2, name: 'c', noteCount: 1),
      ],
      notes: const [
        NoteEvent(pitch: 31, startMs: 0, durationMs: 100, track: 0), // G1
        NoteEvent(pitch: 108, startMs: 100, durationMs: 100, track: 0), // C8
        NoteEvent(pitch: 20, startMs: 50, durationMs: 100, track: 1),
        NoteEvent(pitch: 90, startMs: 150, durationMs: 100, track: 1),
        NoteEvent(pitch: 48, startMs: 200, durationMs: 100, track: 2),
      ],
    );

    // 61-key range: C2..C7 (36..96).
    // Fold tracks 0 and 1 into range, leave track 2 alone.
    final folded = song.foldTracksIntoRange({0, 1}, 36, 96);

    // Track 0 notes folded.
    final track0 = folded.notesOfTrack(0);
    expect(track0.map((n) => n.pitch), [43, 96]); // G1→G2, C8→C7

    // Track 1 notes folded.
    final track1 = folded.notesOfTrack(1);
    expect(track1.map((n) => n.pitch), [44, 90]); // 20→44 (octave up twice)

    // Track 2 untouched.
    final track2 = folded.notesOfTrack(2);
    expect(track2.single.pitch, 48);
  });
}
