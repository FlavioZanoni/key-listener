/// A single note in a song, in absolute wall-clock time.
class NoteEvent {
  final int pitch; // MIDI note number (60 = middle C)
  final int startMs;
  final int durationMs;
  final int track; // index into Song.tracks

  const NoteEvent({
    required this.pitch,
    required this.startMs,
    required this.durationMs,
    required this.track,
  });

  int get endMs => startMs + durationMs;
}

class SongTrack {
  final int index;
  final String name;
  final int noteCount;

  const SongTrack({
    required this.index,
    required this.name,
    required this.noteCount,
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
}
