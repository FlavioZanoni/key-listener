import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/engine/practice_engine.dart';
import 'package:key_listener/input/note_input.dart';
import 'package:key_listener/models/song.dart';
import 'package:key_listener/ui/falling_notes_view.dart' show NoteState;

class FakeInput extends NoteInput {
  FakeInput({this.exact = false});

  final _controller = StreamController<DetectedNote>.broadcast();
  Set<int> lastExpected = const {};

  @override
  final bool exact;

  /// Keys currently held (exact inputs report these live).
  Set<int> held = {};

  @override
  Set<int> get sounding => held;

  @override
  void setExpected(Set<int> pitches) => lastExpected = pitches;

  @override
  Stream<DetectedNote> get notes => _controller.stream;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {
    await _controller.close();
  }

  /// [onsetAgoMs] backdates the note's estimated onset, simulating mic
  /// detection latency (DetectedNote.at is onset time, not emission time).
  Future<void> play(int pitch,
      {int onsetAgoMs = 0, bool verified = false}) async {
    _controller.add(DetectedNote(
        pitch, DateTime.now().subtract(Duration(milliseconds: onsetAgoMs)),
        verified: verified));
    await Future<void>.delayed(Duration.zero);
  }
}

Song twoNoteSong() => Song(
      title: 't',
      tracks: const [SongTrack(index: 0, name: 'melody', noteCount: 2)],
      notes: const [
        NoteEvent(pitch: 60, startMs: 1000, durationMs: 400, track: 0),
        NoteEvent(pitch: 62, startMs: 2000, durationMs: 400, track: 0),
      ],
      beats: const [
        Beat(0, accent: true),
        Beat(500),
        Beat(1000),
        Beat(1500),
        Beat(2000, accent: true),
      ],
    );

class ThrowingInput extends NoteInput {
  final thrownError = StateError('microphone permission denied');
  final _controller = StreamController<DetectedNote>.broadcast();

  @override
  Stream<DetectedNote> get notes => _controller.stream;

  @override
  Future<void> start() async => throw thrownError;

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}

void main() {
  test('wait mode freezes at a due note and resumes on correct pitch',
      () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
    );
    await engine.start();

    engine.tick(10000); // way past the first note
    expect(engine.positionMs, 1000); // frozen at it
    expect(engine.expectedPitches, {60});

    await input.play(65); // wrong note: still frozen
    engine.tick(500);
    expect(engine.positionMs, 1000);

    await input.play(60); // correct: clock resumes to next note
    engine.tick(10000);
    expect(engine.positionMs, 2000);
    expect(engine.noteStates[0], NoteState.hit);
    expect(engine.expectedPitches, {62});

    await input.play(62);
    engine.tick(10000);
    expect(engine.finished, true);
    expect(engine.hits, 2);
  });

  test('speed scales the clock; A-B loop jumps back and resets notes',
      () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.continuous,
      input: input,
    );
    await engine.start();

    engine.speed = 0.5;
    engine.tick(1000); // -2500 + 500
    expect(engine.positionMs, -2000);
    engine.speed = 1.0;

    // Loop from 500 to 1500: note 0 (at 1000) replays, note 1 (2000) never.
    // An early section's 1s pre-roll clamps back to the lead-in.
    engine.setLoop(500, 1500);
    expect(engine.positionMs, -2500);
    engine.tick(2500 + 950); // -> 950, inside hit window of note 0
    await input.play(60);
    expect(engine.noteStates[0], NoteState.hit);

    engine.tick(600); // crosses B -> jumps back to A
    expect(engine.positionMs, 500);
    expect(engine.noteStates[0], NoteState.upcoming); // reset for the replay
    expect(engine.finished, false); // loop never lets the song end

    engine.clearLoop();
    expect(engine.loopStartMs, isNull);
  });

  test('octave-lenient matching accepts the right key an octave off', () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
    );
    await engine.start();

    engine.tick(10000); // frozen at note 0 (pitch 60, C4)
    await input.play(72); // C5: right key, octave high (harmonic error)
    expect(engine.noteStates[0], NoteState.hit);
    expect(engine.pressedPitches, {60}); // flash lands on the note's own key

    // Strict mode rejects the same thing.
    final strict = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
      octaveStrict: true,
    );
    await strict.start();
    strict.tick(10000);
    await input.play(72);
    expect(strict.noteStates[0], NoteState.upcoming);
  });

  test('an exact input (MIDI) demands the exact octave, lenient setting or not',
      () async {
    // The mic guesses octaves; a MIDI keyboard reports the key that was
    // physically pressed. Crediting C5 for a C4 both accepted a wrong note
    // and lit two keys at once - the one held plus the song's octave.
    final input = FakeInput(exact: true);
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: input, // octaveStrict left off: the default setting
    );
    await engine.start();
    expect(engine.strictOctave, true);

    engine.tick(10000); // frozen at note 0 (pitch 60, C4)
    // The input hint stays exact too - no octave twins to listen for.
    expect(input.lastExpected, {60});

    await input.play(72); // C5 on the keyboard: a different key, not a hit
    expect(engine.noteStates[0], NoteState.upcoming);
    expect(engine.pressedPitches, isEmpty);

    await input.play(60);
    expect(engine.noteStates[0], NoteState.hit);
    expect(engine.pressedPitches, {60});
  });

  test('metronome fires on beat crossings and pauses with the wait-mode clock',
      () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
    );
    await engine.start();
    final ticks = <bool>[];
    engine.onBeat = ticks.add;

    engine.tick(100); // still in the lead-in, metronome off by default
    engine.metronomeOn = true;

    // Cross lead-in + beats at 0 and 500; clock then freezes at 1000.
    engine.tick(2500); // -2400 -> 100: crosses beat 0 (accent)
    engine.tick(500); // -> 600: crosses beat 500
    engine.tick(5000); // freezes at 1000: beat 1000 crossed once
    engine.tick(5000); // still frozen: no repeat tick
    expect(ticks, [true, false, false]);

    await input.play(60); // unfreeze
    engine.tick(600); // -> 1600: beat 1500
    expect(ticks.length, 4);
  });

  test('continuous mode scores window hits and marks passed notes missed',
      () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.continuous,
      input: input,
    );
    await engine.start();

    // Land within ±250ms of the first note (starts at -2500 lead-in).
    engine.tick(2500 + 1100); // positionMs = 1100
    await input.play(60);
    expect(engine.noteStates[0], NoteState.hit);
    expect(engine.score, greaterThan(0));
    expect(engine.streak, 1);

    // Let the second note scroll past unplayed.
    engine.tick(5000);
    expect(engine.noteStates[1], NoteState.missed);
    expect(engine.streak, 0);
    expect(engine.finished, true);
  });

  test('A-B looping does not inflate hits past the note count', () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.continuous,
      input: input,
    );
    await engine.start();

    engine.setLoop(500, 1500); // early section: pre-roll clamps to lead-in
    engine.tick(2500 + 1000); // -> 1000, on note 0
    await input.play(60);
    expect(engine.hits, 1);

    for (var lap = 0; lap < 3; lap++) {
      engine.tick(600); // crosses B, jumps to A: note 0 hit un-counted
      engine.tick(500); // -> 1000
      await input.play(60);
    }
    expect(engine.hits, 1); // replayed, not accumulated
  });

  test('late-arriving detection with backdated onset still hits', () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.continuous,
      input: input,
    );
    await engine.start();

    // Clock is 400ms past the note: outside the ±250ms window as judged
    // at arrival, but the onset 350ms ago lands it back inside.
    engine.tick(2500 + 1400); // positionMs = 1400, note 0 at 1000
    await input.play(60, onsetAgoMs: 350);
    expect(engine.noteStates[0], NoteState.hit);

    // Grace period: the note was NOT already marked missed at 1400ms.
    // (Implicitly proven by the hit above; guard the constant relation.)
    expect(PracticeEngine.missGraceMs,
        greaterThanOrEqualTo(300)); // covers real mic latency
  });

  test('hits are graded by timing accuracy in continuous mode', () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.continuous,
      input: input,
    );
    await engine.start();

    engine.tick(2500 + 1010); // 10ms late: perfect
    await input.play(60);
    expect(engine.lastGrade, HitGrade.perfect);

    engine.tick(990 + 200); // note 1 at 2000, played 200ms late: ok
    await input.play(62);
    expect(engine.lastGrade, HitGrade.ok);
    expect(engine.gradeCounts[HitGrade.perfect], 1);
    expect(engine.gradeCounts[HitGrade.ok], 1);
  });

  test('wait-mode slow chords are accepted but count a stumble', () async {
    final chordSong = Song(
      title: 'chord',
      tracks: const [SongTrack(index: 0, name: 't', noteCount: 2)],
      notes: const [
        NoteEvent(pitch: 60, startMs: 1000, durationMs: 400, track: 0),
        NoteEvent(pitch: 64, startMs: 1000, durationMs: 400, track: 0),
      ],
    );
    final input = FakeInput();
    final engine = PracticeEngine(
      song: chordSong,
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
    );
    await engine.start();
    engine.tick(10000); // frozen at the chord
    expect(engine.expectedPitches, {60, 64});

    // First member long before the second (simulated by backdating the
    // first onset far into the past): accepted, but it costs a stumble -
    // never a reset, which would lock out a beginner who can't span the
    // chord yet.
    await input.play(60, onsetAgoMs: 1000);
    expect(engine.hits, 1);
    await input.play(64); // 1000ms after the first
    expect(engine.hits, 2);
    expect(engine.struggles.values.fold(0, (a, b) => a + b), 1);
    engine.tick(10000);
    expect(engine.finished, true);

    // A chord struck together costs nothing.
    final input2 = FakeInput();
    final engine2 = PracticeEngine(
      song: chordSong,
      tracks: {0},
      mode: PracticeMode.wait,
      input: input2,
    );
    await engine2.start();
    engine2.tick(10000);
    await input2.play(60);
    await input2.play(64);
    expect(engine2.hits, 2);
    expect(engine2.struggles, isEmpty);
  });

  test('setLoop jumps just before the section and wraps at its end',
      () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.continuous,
      input: input,
    );
    await engine.start();
    engine.tick(2500); // consume the lead-in

    engine.setLoop(1800, 2500);
    expect(engine.positionMs, 800); // 1s pre-roll
    expect(engine.loopStartMs, 1800);

    engine.tick(2000); // past the loop end: wraps back
    expect(engine.positionMs, lessThan(2500));

    engine.clearLoop();
    expect(engine.loopStartMs, isNull);
    expect(engine.loopEndMs, isNull);
  });

  test('exact input (MIDI) never auto-completes a partially played chord',
      () async {
    final chordSong = Song(
      title: 'chord',
      tracks: const [SongTrack(index: 0, name: 't', noteCount: 2)],
      notes: const [
        NoteEvent(pitch: 60, startMs: 1000, durationMs: 400, track: 0),
        NoteEvent(pitch: 64, startMs: 1000, durationMs: 400, track: 0),
      ],
    );
    final input = FakeInput(exact: true);
    final engine = PracticeEngine(
      song: chordSong,
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
    );
    await engine.start();
    engine.tick(10000); // frozen at the chord

    // One key down: nothing is credited until the whole chord is held.
    input.held = {60};
    await input.play(60, verified: true);
    expect(engine.hits, 0);
    expect(engine.expectedPitches, {60, 64});

    // Well past chordGraceMs: with the mic this would complete the chord
    // (masked-chord grace), but MIDI hears every key - the missing member
    // must actually be pressed.
    await Future<void>.delayed(
        const Duration(milliseconds: PracticeEngine.chordGraceMs + 200));
    engine.tick(30);
    expect(engine.hits, 0);
    expect(engine.finished, false);

    // Released the first key before pressing the second: still no credit.
    input.held = {64};
    await input.play(64, verified: true);
    expect(engine.hits, 0);

    // Both keys physically down together: the chord completes.
    input.held = {60, 64};
    await input.play(60, verified: true);
    expect(engine.hits, 2);
    engine.tick(10000);
    expect(engine.finished, true);
  });

  test('blind detections right after a hit do not count as wrong notes',
      () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.continuous,
      input: input,
    );
    await engine.start();

    engine.tick(2500 + 1000);
    await input.play(60); // hit
    expect(engine.streak, 1);
    await input.play(67); // attack-transient misfire right after the hit
    expect(engine.streak, 1); // suppressed: streak survives
    expect(engine.wrongPitches, isEmpty);
  });

  test('app-sounded accompaniment pitches are not judged wrong', () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
    );
    await engine.start();
    engine.tick(10000); // frozen at note 0

    engine.noteAutoPlayed(55); // the app just sounded G3 (accompaniment)
    await input.play(55); // the mic hears our own speaker
    expect(engine.struggles, isEmpty); // not attributed as a fumble
    expect(engine.wrongPitches, isEmpty);
  });

  test('detector hint spans octave neighbours unless octave-strict', () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
    );
    await engine.start();
    engine.tick(10000); // frozen at note 0 (pitch 60)
    // Lenient: the detector listens an octave either side too, so playing
    // in a different octave than the MIDI file still produces events.
    expect(input.lastExpected, {48, 60, 72});

    final strictInput = FakeInput();
    final strict = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: strictInput,
      octaveStrict: true,
    );
    await strict.start();
    strict.tick(10000);
    expect(strictInput.lastExpected, {60});
  });

  test('an unmatched verified note is never judged wrong', () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.continuous,
      input: input,
    );
    await engine.start();

    engine.tick(2500 + 1000);
    await input.play(60); // octave variant A verifies and hits
    expect(engine.streak, 1);
    // The octave twin verifies a moment later (both were in the detector
    // hint) but the note is already hit: duplicate, not a wrong note.
    await input.play(72, verified: true);
    expect(engine.streak, 1);
    expect(engine.wrongPitches, isEmpty);
  });

  test('skipDue unblocks a waited note without crediting it', () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
    );
    await engine.start();
    engine.tick(10000); // frozen at note 0
    expect(engine.expectedPitches, {60});

    engine.skipDue();
    expect(engine.hits, 0);
    expect(engine.struggles[60], 1);
    engine.tick(10000); // clock moves on to note 1
    expect(engine.expectedPitches, {62});
  });

  test('listen mode free-runs without judging', () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
    );
    engine.setListen(true);
    await engine.start();

    engine.tick(10000); // wait mode would freeze at 1000; listen free-runs
    expect(engine.positionMs, 7500);
    expect(engine.misses, 0);
    engine.tick(10000);
    expect(engine.finished, true);
    // Nothing is judged: no misses and no score. Notes do get marked hit as
    // the clock passes them, which is what lights the falling blocks and
    // advances the cursor, so `hits` is internal bookkeeping here rather
    // than a claim that the player played anything.
    expect(engine.score, 0);
    expect(engine.misses, 0);
  });

  test('turning listen off rewinds instead of bulk-judging missed notes',
      () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.continuous,
      input: input,
    );
    engine.setListen(true);
    await engine.start();

    engine.tick(2500 + 1800); // listened past note 0
    engine.setListen(false); // back to playing: fresh run from the top
    expect(engine.positionMs, -2500);
    engine.tick(100);
    expect(engine.misses, 0); // nothing retroactively judged
    expect(engine.noteStates[0], NoteState.upcoming);
  });

  test('a wrong note off the hit\'s harmonics still counts right after a hit',
      () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.continuous,
      input: input,
    );
    await engine.start();

    engine.tick(2500 + 1000);
    await input.play(60); // hit
    expect(engine.streak, 1);
    await input.play(61); // fat-finger a semitone off: NOT a harmonic
    expect(engine.streak, 0); // real wrong note: counts
    expect(engine.wrongPitches, {61});
  });

  test('listen mode marks notes as hit as they pass, cursor advances',
      () async {
    final song = Song(
      title: 't',
      tracks: const [SongTrack(index: 0, name: 'melody', noteCount: 4)],
      notes: const [
        NoteEvent(pitch: 60, startMs: 1000, durationMs: 400, track: 0),
        NoteEvent(pitch: 62, startMs: 1500, durationMs: 400, track: 0),
        NoteEvent(pitch: 64, startMs: 2000, durationMs: 400, track: 0),
        NoteEvent(pitch: 65, startMs: 2500, durationMs: 400, track: 0),
      ],
    );
    final input = FakeInput();
    final engine = PracticeEngine(
      song: song,
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
    );
    engine.setListen(true);
    await engine.start();

    // Run the clock past every note. Starting from lead-in (-2500),
    // tick past the last note (2500) plus a bit. Lead-in 2500ms +
    // song to 2900ms = 5400ms total.
    engine.tick(5500);
    expect(engine.positionMs, greaterThan(2500));
    expect(engine.noteStates[0], NoteState.hit);
    expect(engine.noteStates[1], NoteState.hit);
    expect(engine.noteStates[2], NoteState.hit);
    expect(engine.noteStates[3], NoteState.hit);
    // Cursor has advanced so expectedPitches is not frozen
    expect(engine.expectedPitches, isEmpty);
  });

  test('toggling listen off rewinds and resets hits counter', () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: input,
    );
    engine.setListen(true);
    await engine.start();

    // Run past both notes: lead-in 2500ms + song to 2100ms = 4600ms total
    engine.tick(4600);
    expect(engine.noteStates[0], NoteState.hit);
    expect(engine.noteStates[1], NoteState.hit);

    engine.setListen(false); // toggle off: rewind and reset
    expect(engine.positionMs, -2500);
    expect(engine.noteStates[0], NoteState.upcoming);
    expect(engine.noteStates[1], NoteState.upcoming);
  });

  test('input startup failure records an error but does not throw', () async {
    final engine = PracticeEngine(
      song: twoNoteSong(),
      tracks: {0},
      mode: PracticeMode.wait,
      input: ThrowingInput(),
    );

    // start() must not throw even though input.start() does
    await engine.start();

    expect(engine.inputError, isNotNull);
    expect(engine.inputError, contains('microphone permission denied'));
    expect(engine.running, true);
  });
}
