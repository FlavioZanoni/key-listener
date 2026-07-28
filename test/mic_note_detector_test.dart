import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/input/mic_note_detector.dart';
import 'package:key_listener/input/note_input.dart';

const sampleRate = 44100;

double _midiToHz(int midi) => 440 * math.pow(2, (midi - 69) / 12).toDouble();

/// Piano-ish tone: fundamental + 1/k-weighted harmonics, exponential decay.
Uint8List tone(List<int> pitches, double seconds,
    {double amp = 0.4, int harmonics = 4}) {
  final n = (sampleRate * seconds).round();
  final bytes = ByteData(n * 2);
  for (var i = 0; i < n; i++) {
    final t = i / sampleRate;
    var s = 0.0;
    for (final pitch in pitches) {
      final f0 = _midiToHz(pitch);
      for (var k = 1; k <= harmonics; k++) {
        s += math.sin(2 * math.pi * f0 * k * t) / k;
      }
    }
    s *= amp / pitches.length * math.exp(-t * 1.2);
    bytes.setInt16(i * 2, (s.clamp(-1.0, 1.0) * 32767).round(), Endian.little);
  }
  return bytes.buffer.asUint8List();
}

Uint8List silence(double seconds) =>
    Uint8List((sampleRate * seconds).round() * 2);

Future<List<DetectedNote>> run(
    MicNoteDetector detector, List<Uint8List> chunks) async {
  final events = <DetectedNote>[];
  final sub = detector.notes.listen(events.add);
  await detector.start();
  await Future<void>.delayed(Duration.zero);
  await detector.stop();
  await Future<void>.delayed(Duration.zero);
  await sub.cancel();
  return events;
}

void main() {
  MicNoteDetector make(List<Uint8List> chunks) => MicNoteDetector(
        streamFactory: () => Stream.fromIterable(chunks),
      );

  test('verifies a single expected note', () async {
    final d = make([tone([60], 0.6), silence(0.3)]);
    d.setExpected({60});
    final events = await run(d, []);
    final verified = events.where((e) => e.verified).toList();
    expect(verified.map((e) => e.pitch), [60]);
  });

  test('verifies a full chord in one spectrum', () async {
    final d = make([tone([60, 64, 67], 0.7), silence(0.3)]);
    d.setExpected({60, 64, 67});
    final events = await run(d, []);
    final verified = events.where((e) => e.verified).map((e) => e.pitch);
    expect(verified.toSet(), {60, 64, 67});
  });

  test('does not verify an expected note that was not played, and reports '
      'the wrong note blind', () async {
    final d = make([tone([65], 0.6), silence(0.3)]); // F4 played, C4 expected
    d.setExpected({60});
    final events = await run(d, []);
    expect(events.where((e) => e.verified), isEmpty);
    expect(events.map((e) => e.pitch), contains(65));
  });

  test('sustain: sounding while the note rings, released after silence',
      () async {
    final d = MicNoteDetector(streamFactory: () async* {
      yield tone([60], 0.6);
      // Snapshot mid-note is checked after this chunk is processed below.
    });
    d.setExpected({60});
    final sub = d.notes.listen((_) {});
    await d.start();
    await Future<void>.delayed(Duration.zero);
    await d.stop(); // pipeline drained: note was ringing at stream end
    expect(d.sounding, contains(60));
    await sub.cancel();

    // Feed the tail: silence releases the note.
    final d2 = make([tone([60], 0.4), silence(0.5)]);
    d2.setExpected({60});
    await run(d2, []);
    expect(d2.sounding, isEmpty);
  });

  test('restriking the same key emits again; a held key does not', () async {
    // Two back-to-back attacks of the same note (second starts at full
    // amplitude while the first has decayed): the onset + per-pitch score
    // jump must re-arm and emit twice.
    final d = make([
      tone([60], 0.5),
      tone([60], 0.5),
      silence(0.3),
    ]);
    d.setExpected({60});
    final events = await run(d, []);
    final verified = events.where((e) => e.verified).map((e) => e.pitch);
    expect(verified.toList(), [60, 60]);
  });

  test('adjacent semitone does not falsely verify', () async {
    final d = make([tone([61], 0.6), silence(0.3)]); // C#4 played
    d.setExpected({60});
    final events = await run(d, []);
    expect(events.where((e) => e.verified), isEmpty);
  });

  test('a lone octave-down note does not falsely verify the octave above',
      () async {
    // C3 (f0 ~= 130.81Hz) played: every partial of expected C4 coincides
    // with an even harmonic of C3, but C3's own fundamental now out-peaks
    // C4's, so C4 must not verify.
    final d = make([tone([48], 0.6), silence(0.3)]);
    d.setExpected({60});
    final events = await run(d, []);
    expect(events.where((e) => e.verified && e.pitch == 60), isEmpty);
  });

  test('the octave-down note itself still verifies (regression guard)',
      () async {
    final d = make([tone([48], 0.6), silence(0.3)]); // C3 played
    d.setExpected({48});
    final events = await run(d, []);
    final verified = events.where((e) => e.verified).map((e) => e.pitch);
    expect(verified, contains(48));
  });

  test('blind YIN reports an expected pitch the harmonic verifier missed',
      () async {
    // A pure sine has one partial, so harmonic verification (present >= 2)
    // can never confirm it - the blind path must still report it so the
    // engine can accept the note instead of appearing deaf.
    final d = make([tone([60], 0.6, harmonics: 1), silence(0.3)]);
    d.setExpected({60});
    final events = await run(d, []);
    expect(events.where((e) => e.verified), isEmpty);
    expect(events.where((e) => !e.verified).map((e) => e.pitch),
        contains(60));
  });

  test('a note already ringing when it becomes expected cannot satisfy it',
      () async {
    // Regression: with the octave-lenient hint {48,60,72}, a held C3's even
    // harmonics fully cover C4's partials and the sub-octave guard is
    // skipped (48 is expected) - only the rising-edge arm blocks it.
    final controller = StreamController<Uint8List>();
    final d = MicNoteDetector(streamFactory: () => controller.stream);
    final events = <DetectedNote>[];
    final sub = d.notes.listen(events.add);
    d.setExpected({48}); // current note: C3
    await d.start();

    controller.add(tone([48], 0.5, amp: 0.6)); // strike and hold C3
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(events.where((e) => e.verified).map((e) => e.pitch), [48]);

    // Song advances: C4 due, octave-lenient hint. C3 keeps ringing (same
    // tone, decayed continuation - no new attack).
    d.setExpected({48, 60, 72});
    controller.add(tone([48], 0.5, amp: 0.33));
    controller.add(silence(0.2));
    await controller.close();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await d.stop();
    await sub.cancel();

    expect(events.where((e) => e.verified && e.pitch == 60), isEmpty,
        reason: 'a ringing C3 must not verify the newly-expected C4');
  });

  test('a note played at its own pitch still verifies (regression guard)',
      () async {
    final d = make([tone([60], 0.6), silence(0.3)]); // C4 played
    d.setExpected({60});
    final events = await run(d, []);
    final verified = events.where((e) => e.verified).map((e) => e.pitch);
    expect(verified, contains(60));
  });

  test('verified note-on timestamps are backdated for detection latency',
      () async {
    final d = make([tone([60], 0.6), silence(0.3)]);
    d.setExpected({60});

    final events = <DetectedNote>[];
    final receivedAt = <DateTime>[];
    final sub = d.notes.listen((e) {
      events.add(e);
      receivedAt.add(DateTime.now());
    });
    await d.start();
    await Future<void>.delayed(Duration.zero);
    await d.stop();
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();

    final verifiedIndex = events.indexWhere((e) => e.verified);
    expect(verifiedIndex, greaterThanOrEqualTo(0));
    // Loose bound: only checking the timestamp was backdated, not the
    // precise latency value, to avoid flakiness.
    final lag = receivedAt[verifiedIndex].difference(events[verifiedIndex].at);
    expect(lag, greaterThan(const Duration(milliseconds: 50)));
  });

  test('dispose closes the notes stream, and works after stop', () async {
    final d = make([tone([60], 0.3), silence(0.2)]);
    d.setExpected({60});
    await d.start();
    await Future<void>.delayed(Duration.zero);
    await d.stop();

    var done = false;
    d.notes.listen(null, onDone: () => done = true);
    await d.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(done, true);
  });
}
