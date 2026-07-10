// Pure-Dart tests for the mic pitch detection pipeline. These feed
// synthetic PCM16 sine waves through MicPitchInput's `streamFactory` seam,
// so no platform channel (mic permission, actual recorder) is ever touched.

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/input/mic_pitch_input.dart';
import 'package:key_listener/input/note_input.dart';

const int _sampleRate = 44100;

/// Generates little-endian PCM16 mono samples for a pure sine wave.
Uint8List _sineWavePcm16(double frequencyHz, double durationSeconds, {double amplitude = 0.5}) {
  final sampleCount = (durationSeconds * _sampleRate).round();
  final bytes = Uint8List(sampleCount * 2);
  final byteData = ByteData.sublistView(bytes);
  for (var i = 0; i < sampleCount; i++) {
    final t = i / _sampleRate;
    final value = amplitude * sin(2 * pi * frequencyHz * t);
    final intValue = (value * 32767).round().clamp(-32768, 32767);
    byteData.setInt16(i * 2, intValue, Endian.little);
  }
  return bytes;
}

/// Generates little-endian PCM16 mono silence (all zero samples).
Uint8List _silencePcm16(double durationSeconds) {
  final sampleCount = (durationSeconds * _sampleRate).round();
  return Uint8List(sampleCount * 2);
}

/// Splits [data] into fixed-size chunks, mimicking how a real mic stream
/// delivers audio in small buffers rather than one giant blob.
List<Uint8List> _chunked(Uint8List data, {int chunkBytes = 4096}) {
  final chunks = <Uint8List>[];
  for (var offset = 0; offset < data.length; offset += chunkBytes) {
    final end = min(offset + chunkBytes, data.length);
    chunks.add(Uint8List.sublistView(data, offset, end));
  }
  return chunks;
}

/// Starts [input], lets it consume its (finite, synthetic) source stream,
/// waits for the async detection pipeline to drain, then stops it and
/// returns whatever notes were emitted.
Future<List<DetectedNote>> _collectNotes(
  MicPitchInput input, {
  Duration wait = const Duration(milliseconds: 500),
}) async {
  final events = <DetectedNote>[];
  final subscription = input.notes.listen(events.add);
  await input.start();
  await Future<void>.delayed(wait);
  await input.stop();
  await subscription.cancel();
  return events;
}

void main() {
  group('MicPitchInput', () {
    test('detects a sustained 440Hz tone as a single A4 (MIDI 69) note', () async {
      final data = _sineWavePcm16(440.0, 0.5);
      final chunks = _chunked(data);

      final input = MicPitchInput(streamFactory: () => Stream.fromIterable(chunks));
      final events = await _collectNotes(input);

      expect(events.length, 1);
      expect(events.single.pitch, 69);
    });

    test('detects A4 then C5 across an intervening silence gap', () async {
      final tone1 = _sineWavePcm16(440.0, 0.5);
      final gap = _silencePcm16(0.3);
      final tone2 = _sineWavePcm16(523.25, 0.5);
      final data = Uint8List.fromList([...tone1, ...gap, ...tone2]);
      final chunks = _chunked(data);

      final input = MicPitchInput(streamFactory: () => Stream.fromIterable(chunks));
      final events = await _collectNotes(input);

      expect(events.length, 2);
      expect(events[0].pitch, 69);
      expect(events[1].pitch, 72);
    });

    test('pure silence produces no events', () async {
      final data = _silencePcm16(1.0);
      final chunks = _chunked(data);

      final input = MicPitchInput(streamFactory: () => Stream.fromIterable(chunks));
      final events = await _collectNotes(input);

      expect(events, isEmpty);
    });
  });
}
