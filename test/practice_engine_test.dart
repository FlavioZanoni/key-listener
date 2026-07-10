import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/engine/practice_engine.dart';
import 'package:key_listener/input/note_input.dart';
import 'package:key_listener/models/song.dart';
import 'package:key_listener/ui/falling_notes_view.dart' show NoteState;

class FakeInput extends NoteInput {
  final _controller = StreamController<DetectedNote>.broadcast();

  @override
  Stream<DetectedNote> get notes => _controller.stream;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  Future<void> play(int pitch) async {
    _controller.add(DetectedNote(pitch, DateTime(2026)));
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

void main() {
  test('wait mode freezes at a due note and resumes on correct pitch',
      () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      track: 0,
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
      track: 0,
      mode: PracticeMode.continuous,
      input: input,
    );
    await engine.start();

    engine.speed = 0.5;
    engine.tick(1000); // -2500 + 500
    expect(engine.positionMs, -2000);
    engine.speed = 1.0;

    // Loop from 500 to 1500: note 0 (at 1000) replays, note 1 (2000) never.
    engine.tick(2500); // -> 500
    expect(engine.toggleLoopPoint(), false); // A at 500
    engine.tick(1000); // -> 1500
    expect(engine.toggleLoopPoint(), true); // B at 1500, loop active

    engine.tick(600); // crosses B -> jumps back to A
    expect(engine.positionMs, 500);
    expect(engine.noteStates[0], NoteState.upcoming); // reset for the replay

    await input.play(60); // miss window? position 500, note at 1000 -> no
    engine.tick(450); // -> 950, inside hit window of note 0
    await input.play(60);
    expect(engine.noteStates[0], NoteState.hit);
    expect(engine.finished, false); // loop never lets the song end

    engine.toggleLoopPoint(); // clear
    expect(engine.loopStartMs, isNull);
  });

  test('octave-lenient matching accepts the right key an octave off', () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      track: 0,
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
      track: 0,
      mode: PracticeMode.wait,
      input: input,
      octaveStrict: true,
    );
    await strict.start();
    strict.tick(10000);
    await input.play(72);
    expect(strict.noteStates[0], NoteState.upcoming);
  });

  test('metronome fires on beat crossings and pauses with the wait-mode clock',
      () async {
    final input = FakeInput();
    final engine = PracticeEngine(
      song: twoNoteSong(),
      track: 0,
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
      track: 0,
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
}
