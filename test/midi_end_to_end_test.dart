import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/engine/practice_engine.dart';
import 'package:key_listener/input/mic_note_detector.dart';
import 'package:key_listener/midi/midi_loader.dart';
import 'package:key_listener/models/song.dart';

/// Full-chain simulation: real MIDI file -> PracticeEngine (wait mode) ->
/// real MicNoteDetector fed synthesized piano audio of exactly the expected
/// notes. If wait mode can get stuck on a correctly-played MIDI song, this
/// fails on the desk instead of on the piano.

const sampleRate = 44100;

double _midiToHz(int midi) => 440 * math.pow(2, (midi - 69) / 12).toDouble();

Uint8List tone(List<int> pitches, double seconds, {double amp = 0.5}) {
  final n = (sampleRate * seconds).round();
  final bytes = ByteData(n * 2);
  for (var i = 0; i < n; i++) {
    final t = i / sampleRate;
    var s = 0.0;
    for (final pitch in pitches) {
      final f0 = _midiToHz(pitch);
      for (var k = 1; k <= 4; k++) {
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

/// The track the song-select page would pick by default (most notes).
int defaultTrack(Song song) {
  var best = song.tracks.first.index;
  for (final t in song.tracks) {
    if (t.noteCount >
        song.tracks.firstWhere((x) => x.index == best).noteCount) {
      best = t.index;
    }
  }
  return best;
}

Future<void> pump([int ms = 30]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  // (path, track picker). null picker = the song-select default (most
  // notes). The named picker exercises the azumanga "Grand Piano" track,
  // whose first note (G1) sits below a 61-key keyboard - the simulated
  // player plays anything below C2 an octave up, like a real learner.
  for (final (path, trackName) in [
    ('test/fixtures/azumanga_op.mid', null),
    ('test/fixtures/Time Flows Ever Onwards.mid', null),
    ('test/fixtures/azumanga_op.mid', 'Grand Piano'),
  ]) {
    test('wait mode advances through $path (${trackName ?? 'default track'})',
        () async {
      final file = File(path);
      if (!file.existsSync()) {
        markTestSkipped('fixture $path not present');
        return;
      }
      final song = MidiLoader.load(file.readAsBytesSync());
      final track = trackName == null
          ? defaultTrack(song)
          : song.tracks.firstWhere((t) => t.name == trackName).index;

      final controller = StreamController<Uint8List>();
      final detector = MicNoteDetector(streamFactory: () => controller.stream);
      final engine = PracticeEngine(
        song: song,
        tracks: {track},
        mode: PracticeMode.wait,
        input: detector,
      );
      final events = <String>[];
      detector.notes
          .listen((n) => events.add('${n.verified ? 'V' : 'b'}${n.pitch}'));
      await engine.start();

      const steps = 8; // first 8 stops of the song
      for (var step = 0; step < steps; step++) {
        engine.tick(1e7); // run to the next freeze point
        final expected = engine.expectedPitches.toList()..sort();
        expect(expected, isNotEmpty,
            reason: 'step $step: nothing expected - song ended early?');
        final hitsBefore = engine.hits;

        // "Play" the expected notes (61-key player: below C2 goes an
        // octave up), with a beat of silence around.
        final played = [for (final p in expected) p < 36 ? p + 12 : p];
        controller.add(silence(0.12));
        controller.add(tone(played, 0.5));
        controller.add(silence(0.25));

        // Give the async pipeline time to chew through the audio; keep
        // ticking like the app's Ticker does (chord grace runs in tick).
        var waited = 0;
        while (engine.hits < hitsBefore + expected.length && waited < 3000) {
          await pump();
          engine.tick(30);
          waited += 30;
        }

        expect(
          engine.hits,
          hitsBefore + expected.length,
          reason: 'step $step stuck: expected $expected '
              '(track $track, position ${engine.positionMs}ms), '
              'detector events so far: ${events.join(' ')}',
        );
      }
      await controller.close();
      await engine.input.stop();
      engine.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));
  }
}
