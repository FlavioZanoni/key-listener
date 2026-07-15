import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/models/song.dart';

void main() {
  test('foldTrackIntoRange octave-shifts only the given track into range', () {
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
    final folded = song.foldTrackIntoRange(0, 36, 96);
    final own = folded.notesOfTrack(0);
    expect(own.map((n) => n.pitch), [43, 60, 96]); // G1→G2, C8→C7
    expect(own.every((n) => n.pitch >= 36 && n.pitch <= 96), isTrue);
    // Timing/velocity preserved.
    expect(own.first.startMs, 0);
    expect(own.first.durationMs, 100);
    // Other tracks untouched.
    expect(folded.notesOfTrack(1).single.pitch, 20);
  });
}
