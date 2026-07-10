import 'dart:async';

import 'package:flutter/foundation.dart';

import '../input/note_input.dart';
import '../models/song.dart';
import '../ui/falling_notes_view.dart' show NoteState;

enum PracticeMode { wait, continuous }

/// Drives one practice session: song clock, hit/miss judging, score.
/// The page owns a Ticker and calls [tick]; UI reads fields and repaints
/// on notifyListeners.
class PracticeEngine extends ChangeNotifier {
  static const int leadInMs = 2500; // count-in before the first note
  static const int hitWindowMs = 250; // continuous mode: ± window
  static const int chordWindowMs = 50; // notes this close are "due together"
  static const int flashMs = 250; // key flash duration

  final PracticeMode mode;
  final NoteInput input;

  /// When false (default), a heard note matches an expected note if the key
  /// (pitch class) is right, regardless of octave. Phone mics + YIN often
  /// report the right key an octave off (harmonics, low-frequency rolloff),
  /// and non-piano MIDIs may sit in octaves a 61-key keyboard can't reach.
  final bool octaveStrict;
  final List<NoteEvent> notes; // practiced track only, sorted by startMs
  final List<NoteState> noteStates;

  double positionMs = -leadInMs.toDouble();
  bool running = false;
  bool finished = false;

  /// Playback-rate multiplier for the song clock (0.5 = half speed).
  double speed = 1.0;

  /// A–B practice loop, in song ms. Active when both are set.
  double? loopStartMs;
  double? loopEndMs;

  /// Per-pitch struggle counts for the end-of-song report: continuous-mode
  /// misses, and wait-mode wrong presses attributed to the note being waited
  /// on.
  final Map<int, int> struggles = {};

  int score = 0;
  int streak = 0;
  int bestStreak = 0;
  int hits = 0;
  int misses = 0;

  int? lastHeardPitch; // live mic feedback for the HUD
  DateTime? lastHeardAt; // when it was heard, for fading the indicator

  /// Metronome: fired from [tick] whenever the clock crosses a beat.
  /// In wait mode the clock freezes, so the ticking pauses with it.
  bool metronomeOn = false;
  void Function(bool accent)? onBeat;
  final List<Beat> _beats;
  int _nextBeat = 0;

  final Map<int, double> _pressedUntil = {}; // pitch -> positionMs expiry
  final Map<int, double> _wrongUntil = {};
  StreamSubscription<DetectedNote>? _sub;
  int _cursor = 0; // first note that can still change state
  final int _songEndMs;

  PracticeEngine({
    required Song song,
    required int track,
    required this.mode,
    required this.input,
    this.octaveStrict = false,
  })  : notes = song.notesOfTrack(track),
        noteStates = [],
        _beats = song.beats,
        _songEndMs = song.durationMs {
    noteStates.addAll(List.filled(notes.length, NoteState.upcoming));
  }

  bool get hasBeats => _beats.isNotEmpty;

  Set<int> get pressedPitches =>
      {for (final e in _pressedUntil.entries) if (e.value > positionMs) e.key};
  Set<int> get wrongPitches =>
      {for (final e in _wrongUntil.entries) if (e.value > positionMs) e.key};

  /// Indices of upcoming notes currently due (wait mode: the blocking set).
  List<int> get _dueIndices {
    final due = <int>[];
    double? first;
    for (var i = _cursor; i < notes.length; i++) {
      if (noteStates[i] != NoteState.upcoming) continue;
      if (notes[i].startMs > positionMs) break;
      first ??= notes[i].startMs.toDouble();
      if (notes[i].startMs - first <= chordWindowMs) due.add(i);
    }
    return due;
  }

  Set<int> get expectedPitches => {for (final i in _dueIndices) notes[i].pitch};

  /// Expected pitches currently heard sounding (sustain) by the input.
  Set<int> get soundingPitches => input.sounding;

  /// Score-informed hint for the input: what it should listen for right now.
  void _pushExpected() {
    if (mode == PracticeMode.wait) {
      input.setExpected(expectedPitches);
      return;
    }
    final exp = <int>{};
    for (var i = _cursor; i < notes.length; i++) {
      if (notes[i].startMs > positionMs + hitWindowMs) break;
      if (noteStates[i] == NoteState.upcoming &&
          (notes[i].startMs - positionMs).abs() <= hitWindowMs) {
        exp.add(notes[i].pitch);
      }
    }
    input.setExpected(exp);
  }

  double get progress =>
      _songEndMs == 0 ? 0 : (positionMs / _songEndMs).clamp(0.0, 1.0);

  Future<void> start() async {
    _sub = input.notes.listen(_onNote);
    await input.start();
    running = true;
    notifyListeners();
  }

  void pauseResume() {
    running = !running;
    notifyListeners();
  }

  /// Sets the loop points: first call marks A at the playhead, second marks
  /// B and starts looping, third clears. Returns the new loop state.
  bool toggleLoopPoint() {
    if (loopStartMs == null) {
      loopStartMs = positionMs;
      return false;
    }
    if (loopEndMs == null) {
      if (positionMs < loopStartMs! + 1000) {
        loopStartMs = null; // too short to loop: treat as a mis-tap, clear
        return false;
      }
      loopEndMs = positionMs;
      return true;
    }
    loopStartMs = null;
    loopEndMs = null;
    return false;
  }

  void _jumpTo(double targetMs) {
    positionMs = targetMs;
    for (var i = 0; i < notes.length; i++) {
      if (notes[i].endMs >= targetMs) noteStates[i] = NoteState.upcoming;
    }
    _cursor = 0;
    _advanceCursor();
    _nextBeat = 0;
    while (_nextBeat < _beats.length &&
        _beats[_nextBeat].timeMs < targetMs) {
      _nextBeat++;
    }
    _pressedUntil.clear();
    _wrongUntil.clear();
  }

  /// Advance the clock by [deltaMs] of wall time. Called from a Ticker.
  void tick(double deltaMs) {
    if (!running || finished) return;

    var next = positionMs + deltaMs * speed;

    final loopEnd = loopEndMs;
    if (loopEnd != null && next >= loopEnd) {
      _jumpTo(loopStartMs ?? 0);
      notifyListeners();
      return;
    }

    if (mode == PracticeMode.wait) {
      // Freeze the clock at the earliest unplayed note.
      for (var i = _cursor; i < notes.length; i++) {
        if (noteStates[i] != NoteState.upcoming) continue;
        if (notes[i].startMs <= next) next = notes[i].startMs.toDouble();
        break;
      }
    } else {
      // Continuous: judge notes that scrolled past the hit window as missed.
      for (var i = _cursor; i < notes.length; i++) {
        if (notes[i].startMs > next - hitWindowMs) break;
        if (noteStates[i] == NoteState.upcoming) {
          noteStates[i] = NoteState.missed;
          misses++;
          streak = 0;
          struggles[notes[i].pitch] = (struggles[notes[i].pitch] ?? 0) + 1;
        }
      }
    }

    final beatCrossed = _crossBeats(next);
    positionMs = next;
    _advanceCursor();
    _pushExpected();
    if (beatCrossed != null && metronomeOn) onBeat?.call(beatCrossed);

    if (positionMs > _songEndMs + 1000 && _allJudged) {
      finished = true;
      running = false;
      unawaited(input.stop());
    }
    notifyListeners();
  }

  /// Advances the beat cursor to [next] and reports the last beat crossed
  /// (its accent), or null if none. Collapsing multiple beats in one frame
  /// into a single tick is deliberate — a frame is ~16ms, this only happens
  /// on jank, and stacked clicks sound worse than a dropped one.
  bool? _crossBeats(double next) {
    bool? accent;
    while (_nextBeat < _beats.length && _beats[_nextBeat].timeMs <= next) {
      if (_beats[_nextBeat].timeMs > positionMs) {
        accent = _beats[_nextBeat].accent;
      }
      _nextBeat++;
    }
    return accent;
  }

  bool get _allJudged =>
      mode == PracticeMode.continuous || _cursor >= notes.length;

  void _advanceCursor() {
    while (_cursor < notes.length &&
        noteStates[_cursor] != NoteState.upcoming) {
      _cursor++;
    }
  }

  bool _pitchMatches(int expected, int heard) =>
      expected == heard || (!octaveStrict && expected % 12 == heard % 12);

  void _onNote(DetectedNote heard) {
    lastHeardPitch = heard.pitch;
    lastHeardAt = heard.at;
    if (!running || finished) {
      notifyListeners();
      return;
    }

    int? matched;
    if (mode == PracticeMode.wait) {
      for (final i in _dueIndices) {
        if (_pitchMatches(notes[i].pitch, heard.pitch)) {
          matched = i;
          break;
        }
      }
    } else {
      for (var i = _cursor; i < notes.length; i++) {
        if (notes[i].startMs > positionMs + hitWindowMs) break;
        if (noteStates[i] == NoteState.upcoming &&
            _pitchMatches(notes[i].pitch, heard.pitch) &&
            (notes[i].startMs - positionMs).abs() <= hitWindowMs) {
          matched = i;
          break;
        }
      }
    }

    if (matched != null) {
      noteStates[matched] = NoteState.hit;
      hits++;
      streak++;
      if (streak > bestStreak) bestStreak = streak;
      score += 100 + 10 * (streak - 1).clamp(0, 20);
      // Flash the note's own key, so the feedback lands where the falling
      // block is even when the heard octave differs.
      _pressedUntil[notes[matched].pitch] = positionMs + flashMs;
      _advanceCursor();
      _pushExpected();
    } else {
      _wrongUntil[heard.pitch] = positionMs + flashMs;
      if (mode == PracticeMode.continuous) streak = 0;
      if (mode == PracticeMode.wait) {
        // Attribute the fumble to the note being waited on.
        final due = _dueIndices;
        if (due.isNotEmpty) {
          final p = notes[due.first].pitch;
          struggles[p] = (struggles[p] ?? 0) + 1;
        }
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _sub?.cancel();
    unawaited(input.stop());
    super.dispose();
  }
}
