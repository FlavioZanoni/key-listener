import 'dart:async';

import 'package:flutter/foundation.dart';

import '../input/note_input.dart';
import '../models/song.dart';
import '../ui/falling_notes_view.dart' show NoteState;

enum PracticeMode { wait, continuous }

/// Timing quality of a continuous-mode hit, judged at the note's estimated
/// physical onset (mic latency compensated).
enum HitGrade { perfect, good, ok }

/// Drives one practice session: song clock, hit/miss judging, score.
/// The page owns a Ticker and calls [tick]; UI reads fields and repaints
/// on notifyListeners.
class PracticeEngine extends ChangeNotifier {
  static const int leadInMs = 2500; // count-in before the first note
  static const int hitWindowMs = 250; // continuous mode: ± window
  static const int chordWindowMs = 50; // notes this close are "due together"
  static const int flashMs = 250; // key flash duration

  /// Grade thresholds on |onset - note start|, continuous mode.
  static const int perfectMs = 90;
  static const int goodMs = 180;

  /// Continuous mode judges a note missed only this long after its hit
  /// window closes, leaving room for a late-arriving (mic latency) hit.
  static const int missGraceMs = 300;

  /// Wait mode: chord members must land within this of the first one,
  /// otherwise the chord resets - arpeggiating through it doesn't count.
  static const int chordSpreadMs = 300;

  /// Wait mode: once at least half a chord's members are verified and no
  /// further hit arrives for this long, the rest complete automatically.
  /// Close chord members can mask each other beyond the FFT's resolution
  /// (a F#2+G#2 dyad is one blurred bump at this window size) - the player
  /// is clearly playing the chord; the mic just can't prove every member.
  static const int chordGraceMs = 700;

  /// Ignore blind (unverified) detections of the hit note's own harmonic
  /// pitch classes this long after a hit: those are the note's attack
  /// transients. Unrelated classes (a genuine fat-finger a semitone off)
  /// are NOT suppressed - swallowing real wrong notes corrupts lesson
  /// stars.
  static const int blindSuppressMs = 250;

  final PracticeMode mode;
  final NoteInput input;

  /// When false (default), a heard note matches an expected note if the key
  /// (pitch class) is right, regardless of octave. Phone mics + YIN often
  /// report the right key an octave off (harmonics, low-frequency rolloff),
  /// and non-piano MIDIs may sit in octaves a 61-key keyboard can't reach.
  final bool octaveStrict;

  /// Whether matching demands the exact pitch right now. Octave leniency is
  /// a workaround for the microphone guessing the octave wrong; a USB MIDI
  /// keyboard reports the key that was physically pressed, so being lenient
  /// there just credits wrong notes - and lit two keys at once, the one held
  /// plus the song's octave flashed by the hit. Live, not fixed at
  /// construction: [input] can hot-swap to MIDI mid-session.
  bool get strictOctave => octaveStrict || input.exact;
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

  /// Continuous-mode timing feedback: counts per grade, plus the latest
  /// grade for the HUD flash.
  final Map<HitGrade, int> gradeCounts = {};
  HitGrade? lastGrade;
  DateTime? lastGradeAt;

  /// Listen-through mode: the clock free-runs, nothing is judged, and the
  /// page sounds the notes so the learner can hear the piece first.
  bool get listen => _listen;
  bool _listen = false;

  /// Turning listen OFF rewinds to the top for a clean run: notes that
  /// scrolled past unjudged during listening would otherwise all be
  /// bulk-judged as missed on the next tick.
  void setListen(bool value) {
    if (value == _listen) return;
    _listen = value;
    if (!value) {
      _jumpTo(-leadInMs.toDouble());
      finished = false;
    }
    notifyListeners();
  }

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

  DateTime? _lastHitAt; // wall time of the last hit (blind suppression)
  int? _lastHitPitch;
  final Map<int, DateTime> _autoPlayedUntil = {}; // pitch class -> expiry

  // Wait-mode chord simultaneity tracking.
  final List<int> _chordHitIndices = [];
  DateTime? _chordFirstHitAt;

  /// Non-null when the input failed to start (e.g. microphone permission
  /// denied). The session still runs so the player can listen and skip.
  String? inputError;

  PracticeEngine({
    required Song song,
    required Set<int> tracks,
    required this.mode,
    required this.input,
    this.octaveStrict = false,
  })  : notes = song.notesOfTracks(tracks),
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
      input.setExpected(_withOctaves(expectedPitches));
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
    input.setExpected(_withOctaves(exp));
  }

  /// Octave-lenient matching only works if the detector is listening in the
  /// octave the player actually uses - MIDI songs often sit an octave away
  /// from a 61-key keyboard's comfortable range. So the detector hint
  /// includes each expected pitch's octave neighbours; whichever variant
  /// verifies, [_pitchMatches] maps it back to the song's note. Strict mode
  /// listens for the exact pitches only.
  Set<int> _withOctaves(Set<int> pitches) {
    if (strictOctave) return pitches;
    return {
      for (final p in pitches) ...[
        p,
        if (p - 12 >= 21) p - 12,
        if (p + 12 <= 108) p + 12,
      ],
    };
  }

  double get progress =>
      _songEndMs == 0 ? 0 : (positionMs / _songEndMs).clamp(0.0, 1.0);

  Future<void> start() async {
    _sub = input.notes.listen(_onNote);
    try {
      await input.start();
    } catch (e) {
      inputError = e.toString();
    }
    running = true;
    notifyListeners();
  }

  void pauseResume() {
    running = !running;
    notifyListeners();
  }

  /// Loop an explicit [startMs]..[endMs] section (the visual section
  /// picker), jumping the playhead a moment before the section so it
  /// doesn't start mid-shuffle.
  void setLoop(double startMs, double endMs) {
    loopStartMs = startMs;
    loopEndMs = endMs;
    _jumpTo(startMs - 1000 < 0 ? -leadInMs.toDouble() : startMs - 1000);
    _pushExpected();
    notifyListeners();
  }

  void clearLoop() {
    loopStartMs = null;
    loopEndMs = null;
    notifyListeners();
  }

  void _jumpTo(double targetMs) {
    positionMs = targetMs;
    for (var i = 0; i < notes.length; i++) {
      if (notes[i].endMs >= targetMs) {
        // Un-count replayed notes so looping can't inflate hits/accuracy.
        if (noteStates[i] == NoteState.hit) hits--;
        if (noteStates[i] == NoteState.missed) misses--;
        noteStates[i] = NoteState.upcoming;
      }
    }
    // Score and grades can't be attributed per note, so a backward jump
    // resets them outright - a loop lap is practice, not accumulation.
    // bestStreak survives as "best this session".
    score = 0;
    streak = 0;
    gradeCounts.clear();
    _chordHitIndices.clear();
    _chordFirstHitAt = null;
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

    if (listen) {
      // Listen-through: light each note as the clock reaches it, so blocks
      // turn as they cross the hit line and the cursor keeps advancing.
      // Nothing is judged; the count is bumped only to stay symmetric with
      // _jumpTo, which decrements per note it resets. Skipping it here sent
      // `hits` negative on rewind, and listen mode never displays it anyway.
      for (var i = _cursor; i < notes.length; i++) {
        if (notes[i].startMs > next) break;
        if (noteStates[i] == NoteState.upcoming) {
          noteStates[i] = NoteState.hit;
          hits++;
        }
      }
    } else if (mode == PracticeMode.wait) {
      // Freeze the clock at the earliest unplayed note.
      for (var i = _cursor; i < notes.length; i++) {
        if (noteStates[i] != NoteState.upcoming) continue;
        if (notes[i].startMs <= next) next = notes[i].startMs.toDouble();
        break;
      }
      // Masked-chord grace papers over the mic's FFT resolution limit; an
      // exact input (MIDI) hears every key, so every key must be pressed.
      if (!input.exact) _completeMaskedChord();
    } else {
      // Continuous: judge notes as missed once they're past the hit window
      // plus a grace for mic detection latency (a late-arriving event may
      // still be an on-time hit once its onset is backdated).
      for (var i = _cursor; i < notes.length; i++) {
        if (notes[i].startMs > next - hitWindowMs - missGraceMs) break;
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
  /// into a single tick is deliberate - a frame is ~16ms, this only happens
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
      listen || mode == PracticeMode.continuous || _cursor >= notes.length;

  /// Majority-heard chords complete after [chordGraceMs] of no further
  /// hits: the unresolvable members count as played (full credit - the
  /// masking is the detector's limitation, not the player's mistake).
  void _completeMaskedChord() {
    if (_chordHitIndices.isEmpty || _lastHitAt == null) return;
    final due = _dueIndices;
    if (due.isEmpty) return;
    final total = due.length + _chordHitIndices.length;
    if (_chordHitIndices.length * 2 < total) return;
    if (DateTime.now().difference(_lastHitAt!).inMilliseconds < chordGraceMs) {
      return;
    }
    for (final i in due) {
      noteStates[i] = NoteState.hit;
      hits++;
      _pressedUntil[notes[i].pitch] = positionMs + flashMs;
    }
    _chordHitIndices.clear();
    _chordFirstHitAt = null;
    _advanceCursor();
    _pushExpected();
  }

  /// Skip the notes currently waited on (wait mode): marks them judged with
  /// no credit so the song can continue. The escape hatch for a note the
  /// player can't play or the mic won't hear - being hard-stuck teaches
  /// nothing.
  void skipDue() {
    if (mode != PracticeMode.wait) return;
    for (final i in _dueIndices) {
      noteStates[i] = NoteState.missed;
      struggles[notes[i].pitch] = (struggles[notes[i].pitch] ?? 0) + 1;
    }
    _chordHitIndices.clear();
    _chordFirstHitAt = null;
    _advanceCursor();
    _pushExpected();
    notifyListeners();
  }

  /// The app itself sounded [pitch] (accompaniment / listen mode): ignore
  /// blind mic detections of that pitch class briefly, so speaker audio
  /// picked up by the mic isn't judged as a wrong note.
  void noteAutoPlayed(int pitch) {
    // Matches how long a synthesized tone stays audible to the mic; a
    // longer window would swallow the player's genuine wrong notes.
    _autoPlayedUntil[pitch % 12] =
        DateTime.now().add(const Duration(milliseconds: 800));
  }

  void _advanceCursor() {
    while (_cursor < notes.length &&
        noteStates[_cursor] != NoteState.upcoming) {
      _cursor++;
    }
  }

  bool _pitchMatches(int expected, int heard) =>
      expected == heard || (!strictOctave && expected % 12 == heard % 12);

  void _onNote(DetectedNote heard) {
    lastHeardPitch = heard.pitch;
    lastHeardAt = heard.at;
    if (!running || finished || listen) {
      notifyListeners();
      return;
    }

    // heard.at is the estimated physical onset (the detector backdates its
    // pipeline latency); the song clock has moved on since. Judge timing at
    // where the clock was when the key was actually struck.
    final latencyMs =
        DateTime.now().difference(heard.at).inMilliseconds.clamp(0, 500);
    final onsetPos = positionMs - latencyMs * speed;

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
            (notes[i].startMs - onsetPos).abs() <= hitWindowMs) {
          matched = i;
          break;
        }
      }
    }

    // Exact input (MIDI) knows which keys are physically held, so a wait-
    // mode chord completes only when every member is down at the same
    // time. The mic path can't do this: it has no reliable note-offs.
    if (matched != null && mode == PracticeMode.wait && input.exact) {
      final due = _dueIndices;
      if (due.length > 1) {
        _waitChordExact(due, matched, heard.at);
        notifyListeners();
        return;
      }
    }

    if (matched != null) {
      if (mode == PracticeMode.wait) {
        _recordWaitHit(matched, heard.at);
      } else {
        noteStates[matched] = NoteState.hit;
        hits++;
        final err = (onsetPos - notes[matched].startMs).abs();
        final grade = err <= perfectMs
            ? HitGrade.perfect
            : err <= goodMs
                ? HitGrade.good
                : HitGrade.ok;
        gradeCounts[grade] = (gradeCounts[grade] ?? 0) + 1;
        lastGrade = grade;
        lastGradeAt = DateTime.now();
        score += switch (grade) {
              HitGrade.perfect => 150,
              HitGrade.good => 100,
              HitGrade.ok => 50,
            } +
            10 * (streak).clamp(0, 20);
      }
      streak++;
      if (streak > bestStreak) bestStreak = streak;
      _lastHitAt = DateTime.now();
      _lastHitPitch = notes[matched].pitch;
      // Flash the note's own key, so the feedback lands where the falling
      // block is even when the heard octave differs.
      _pressedUntil[notes[matched].pitch] = positionMs + flashMs;
      _advanceCursor();
      _pushExpected();
    } else if (heard.verified) {
      // A verified note is one we asked the detector to find (an expected
      // pitch or its octave twin). Unmatched, it's a duplicate or late
      // arrival - never evidence of a wrong note. Ignore silently.
    } else {
      // Blind (unverified) detections right after a hit that sit on the hit
      // note's harmonic pitch classes (unison/octave +0, fifth +7, third
      // +4 - where partials 2..5 land) are its attack transients; ones
      // matching app-sounded pitches are the speaker. Neither is the
      // player playing a wrong note. Anything else - e.g. a fat-finger a
      // semitone off - is real and must flash and count.
      final hitClass = _lastHitPitch != null ? _lastHitPitch! % 12 : null;
      final heardClass = heard.pitch % 12;
      final harmonicOfHit = hitClass != null &&
          {0, 4, 7}.contains((heardClass - hitClass) % 12);
      final wasJustHit = harmonicOfHit &&
          _lastHitAt != null &&
          DateTime.now().difference(_lastHitAt!).inMilliseconds <
              blindSuppressMs;
      final autoExpiry = _autoPlayedUntil[heard.pitch % 12];
      final wasAutoPlayed =
          autoExpiry != null && DateTime.now().isBefore(autoExpiry);
      if (!wasJustHit && !wasAutoPlayed) {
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
    }
    notifyListeners();
  }

  /// Wait-mode chord over an exact input: nothing is credited until every
  /// due pitch has a distinct key held for it right now (releasing one
  /// early means it must be pressed again). Held keys light up on the
  /// keyboard via [soundingPitches], so partial progress is still visible.
  void _waitChordExact(List<int> due, int matched, DateTime at) {
    _chordFirstHitAt ??= at;
    final held = Set.of(input.sounding);
    for (final i in due) {
      int? claimed;
      for (final p in held) {
        if (_pitchMatches(notes[i].pitch, p)) {
          claimed = p;
          break;
        }
      }
      if (claimed == null) return; // not all keys down yet: keep waiting
      held.remove(claimed);
    }

    // Same slow-chord bookkeeping as the mic path: accepted, one stumble.
    if (at.difference(_chordFirstHitAt!).inMilliseconds > chordSpreadMs) {
      final rootPitch = notes[due.first].pitch;
      struggles[rootPitch] = (struggles[rootPitch] ?? 0) + 1;
    }
    for (final i in due) {
      noteStates[i] = NoteState.hit;
      hits++;
      _pressedUntil[notes[i].pitch] = positionMs + flashMs;
    }
    streak += due.length;
    if (streak > bestStreak) bestStreak = streak;
    _lastHitAt = DateTime.now();
    _lastHitPitch = notes[matched].pitch;
    _chordFirstHitAt = null;
    _chordHitIndices.clear();
    _advanceCursor();
    _pushExpected();
  }

  /// Wait-mode hit bookkeeping with chord-simultaneity feedback: a chord
  /// member landing more than [chordSpreadMs] after the first one counts a
  /// stumble against the chord, but the note is still accepted. Wait mode
  /// is the learning mode - hard-reverting slow chords locks a beginner
  /// who can't yet span the chord out of the song entirely.
  void _recordWaitHit(int matched, DateTime at) {
    if (_chordHitIndices.isNotEmpty &&
        at.difference(_chordFirstHitAt!).inMilliseconds > chordSpreadMs) {
      final rootPitch = notes[_chordHitIndices.first].pitch;
      struggles[rootPitch] = (struggles[rootPitch] ?? 0) + 1;
    }
    noteStates[matched] = NoteState.hit;
    hits++;
    if (_dueIndices.isEmpty) {
      // Chord (or single note) complete.
      _chordHitIndices.clear();
      _chordFirstHitAt = null;
    } else {
      _chordFirstHitAt ??= at;
      _chordHitIndices.add(matched);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    unawaited(input.stop());
    unawaited(input.dispose());
    super.dispose();
  }
}
