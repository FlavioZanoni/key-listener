import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/input/auto_note_input.dart';
import 'package:key_listener/input/note_input.dart';

class FakeInput extends NoteInput {
  FakeInput(this.label);
  final String label;
  final controller = StreamController<DetectedNote>.broadcast();
  bool started = false;
  bool stopped = false;
  bool disposed = false;
  Set<int> expected = const {};

  @override
  Stream<DetectedNote> get notes => controller.stream;
  @override
  Future<void> start() async => started = true;
  @override
  Future<void> stop() async => stopped = true;
  @override
  Future<void> dispose() async => disposed = true;
  @override
  void setExpected(Set<int> pitches) => expected = pitches;
}

void main() {
  test('picks MIDI when a keyboard is present, mic otherwise', () async {
    final midi = FakeInput('midi');
    final mic = FakeInput('mic');

    final withKeyboard = AutoNoteInput(
      micSensitivity: 1,
      probeForTest: () async => true,
      setupChangesForTest: const Stream.empty(),
      midiFactoryForTest: () => midi,
      micFactoryForTest: () => mic,
    );
    await withKeyboard.start();
    expect(midi.started, true);
    expect(mic.started, false);

    final without = AutoNoteInput(
      micSensitivity: 1,
      probeForTest: () async => false,
      setupChangesForTest: const Stream.empty(),
      midiFactoryForTest: () => FakeInput('midi2'),
      micFactoryForTest: () => mic,
    );
    await without.start();
    expect(mic.started, true);
  });

  test('midiEnabled false forces the mic even with a keyboard present',
      () async {
    final midi = FakeInput('midi');
    final mic = FakeInput('mic');
    final setup = StreamController<void>();

    final auto = AutoNoteInput(
      micSensitivity: 1,
      midiEnabled: false,
      probeForTest: () async => true,
      setupChangesForTest: setup.stream,
      midiFactoryForTest: () => midi,
      micFactoryForTest: () => mic,
    );
    await auto.start();
    expect(mic.started, true);
    expect(midi.started, false);

    // A setup change must not swap either: the user turned MIDI off.
    setup.add(null);
    await Future<void>.delayed(Duration.zero);
    expect(midi.started, false);
    expect(auto.midiActive, false);
  });

  test('hot-swaps mic -> MIDI when the keyboard appears, keeping expected '
      'pitches and the event pipe', () async {
    final midi = FakeInput('midi');
    final mic = FakeInput('mic');
    final setup = StreamController<void>();
    var present = false;

    final auto = AutoNoteInput(
      micSensitivity: 1,
      probeForTest: () async => present,
      setupChangesForTest: setup.stream,
      midiFactoryForTest: () => midi,
      micFactoryForTest: () => mic,
    );
    final events = <int>[];
    auto.notes.listen((n) => events.add(n.pitch));
    await auto.start();
    auto.setExpected({60});
    expect(mic.started, true);

    present = true; // cable plugged in
    setup.add(null);
    await Future<void>.delayed(Duration.zero);

    expect(mic.stopped, true);
    expect(midi.started, true);
    expect(midi.expected, {60}); // expectation carried over
    midi.controller.add(DetectedNote(60, DateTime.now(), verified: true));
    await Future<void>.delayed(Duration.zero);
    expect(events, [60]); // pipe follows the new input

    await auto.stop();
    expect(midi.stopped, true);
  });

  test('dispose after stop disposes the last active child and closes '
      'the notes stream, without throwing', () async {
    final midi = FakeInput('midi');

    final auto = AutoNoteInput(
      micSensitivity: 1,
      probeForTest: () async => true,
      setupChangesForTest: const Stream.empty(),
      midiFactoryForTest: () => midi,
      micFactoryForTest: () => FakeInput('mic'),
    );
    await auto.start();
    await auto.stop();

    var done = false;
    auto.notes.listen(null, onDone: () => done = true);
    await auto.dispose();
    await Future<void>.delayed(Duration.zero);

    expect(midi.disposed, true);
    expect(done, true);
  });
}
