/// A single note in a song, in absolute wall-clock time.
class NoteEvent {
  final int pitch; // MIDI note number (60 = middle C)
  final int startMs;
  final int durationMs;
  final int track; // index into Song.tracks
  final int velocity; // MIDI velocity 1..127 (dynamics)

  const NoteEvent({
    required this.pitch,
    required this.startMs,
    required this.durationMs,
    required this.track,
    this.velocity = 96,
  });

  int get endMs => startMs + durationMs;
}

class SongTrack {
  final int index;
  final String name;
  final int noteCount;

  /// General MIDI program (instrument patch) for playback; 0 = piano.
  final int program;

  const SongTrack({
    required this.index,
    required this.name,
    required this.noteCount,
    this.program = 0,
  });
}

/// One metronome beat derived from the file's tempo and time-signature map.
class Beat {
  final int timeMs;
  final bool accent; // first beat of a bar

  const Beat(this.timeMs, {this.accent = false});
}

class Song {
  final String title;
  final List<SongTrack> tracks;

  /// All notes across all tracks, sorted by startMs.
  final List<NoteEvent> notes;

  /// Quarter-note beats across the song, sorted by timeMs. May be empty
  /// for songs that don't carry timing (nothing to tick against).
  final List<Beat> beats;

  Song({
    required this.title,
    required this.tracks,
    required this.notes,
    this.beats = const [],
  });

  int get durationMs =>
      notes.isEmpty ? 0 : notes.map((n) => n.endMs).reduce((a, b) => a > b ? a : b);

  List<NoteEvent> notesOfTrack(int track) =>
      notes.where((n) => n.track == track).toList();

  /// Copy of this song with [track]'s notes octave-shifted into [lo]..[hi]
  /// (MIDI pitches, inclusive). Fixed keyboard sizes use this so the rendered
  /// keyboard stays its real size and no practiced note lands off-keyboard -
  /// a note the player's instrument can't reach is moved to the octave where
  /// they'd actually play it. Other tracks (audio-only accompaniment) are
  /// left untouched.
  Song foldTrackIntoRange(int track, int lo, int hi) {
    return Song(
      title: title,
      tracks: tracks,
      beats: beats,
      notes: [
        for (final n in notes)
          if (n.track != track || (n.pitch >= lo && n.pitch <= hi))
            n
          else
            NoteEvent(
              pitch: _foldPitch(n.pitch, lo, hi),
              startMs: n.startMs,
              durationMs: n.durationMs,
              track: n.track,
              velocity: n.velocity,
            ),
      ],
    );
  }

  // ponytail: assumes hi - lo >= 11 (an octave) - true for every keyboard
  // size; a narrower range would need clamping instead.
  static int _foldPitch(int pitch, int lo, int hi) {
    var p = pitch;
    while (p < lo) {
      p += 12;
    }
    while (p > hi) {
      p -= 12;
    }
    return p;
  }
}
