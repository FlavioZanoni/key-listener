import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/input/midi_note_input.dart';
import 'package:key_listener/input/note_input.dart';

Future<List<DetectedNote>> run(
    MidiNoteInput input, List<List<int>> packets) async {
  final events = <DetectedNote>[];
  final sub = input.notes.listen(events.add);
  await input.start();
  await Future<void>.delayed(Duration.zero);
  await sub.cancel();
  return events;
}

MidiNoteInput make(List<List<int>> packets) => MidiNoteInput(
    dataForTest: Stream.fromIterable(
        [for (final p in packets) Uint8List.fromList(p)]));

void main() {
  test('note-on emits a verified note and tracks sounding', () async {
    final input = make([
      [0x90, 60, 100], // C4 down
    ]);
    final events = await run(input, []);
    expect(events.single.pitch, 60);
    expect(events.single.verified, true);
    expect(input.sounding, {60});
  });

  test('note-off and velocity-0 note-on both release', () async {
    final input = make([
      [0x90, 60, 100, 0x90, 64, 90],
      [0x80, 60, 0], // explicit note-off
      [0x90, 64, 0], // vel-0 note-off
    ]);
    await run(input, []);
    expect(input.sounding, isEmpty);
  });

  test('running status: repeated notes without status bytes', () async {
    final input = make([
      [0x90, 60, 100, 62, 100, 64, 100], // three note-ons, one status byte
    ]);
    final events = await run(input, []);
    expect(events.map((e) => e.pitch), [60, 62, 64]);
  });

  test('realtime bytes and other channels do not break parsing', () async {
    final input = make([
      [0xF8, 0x91, 48, 80, 0xF8], // clock, note-on channel 2, clock
      [0xB0, 64, 127], // control change: ignored
      [0x90, 52, 70],
    ]);
    final events = await run(input, []);
    expect(events.map((e) => e.pitch), [48, 52]);
  });

  test('dispose closes the notes stream, and works after stop', () async {
    final input = make([
      [0x90, 60, 100],
    ]);
    await input.start();
    await Future<void>.delayed(Duration.zero);
    await input.stop();

    expect(input.notes.isBroadcast, true);
    var done = false;
    input.notes.listen(null, onDone: () => done = true);
    await input.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(done, true);
  });
}
