import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/audio/tone_player.dart';

const int _sampleRate = 22050;

/// Reads a WAV header field helper (little-endian).
int _u32(Uint8List bytes, int offset) => ByteData.sublistView(bytes, offset, offset + 4).getUint32(0, Endian.little);

int _u16(Uint8List bytes, int offset) => ByteData.sublistView(bytes, offset, offset + 2).getUint16(0, Endian.little);

String _ascii(Uint8List bytes, int offset, int length) => String.fromCharCodes(bytes.sublist(offset, offset + length));

/// Extracts the PCM16 samples (mono) from a WAV byte buffer with the
/// standard 44-byte header produced by [TonePlayer.synthesizePianoWav].
Int16List _pcmSamples(Uint8List wav) {
  final int dataSize = _u32(wav, 40);
  final ByteData data = ByteData.sublistView(wav, 44, 44 + dataSize);
  final Int16List samples = Int16List(dataSize ~/ 2);
  for (int i = 0; i < samples.length; i++) {
    samples[i] = data.getInt16(i * 2, Endian.little);
  }
  return samples;
}

void main() {
  group('TonePlayer.synthesizePianoWav header', () {
    test('produces a valid PCM16 mono WAV header', () {
      final Uint8List wav = TonePlayer.synthesizePianoWav(60, sampleRate: _sampleRate);

      expect(_ascii(wav, 0, 4), 'RIFF');
      expect(_ascii(wav, 8, 4), 'WAVE');
      expect(_ascii(wav, 12, 4), 'fmt ');
      expect(_ascii(wav, 36, 4), 'data');

      final int dataSize = _u32(wav, 40);
      expect(dataSize, wav.length - 44);
      expect(_u32(wav, 4), wav.length - 8); // RIFF chunk size

      expect(_u16(wav, 20), 1); // PCM format
      expect(_u16(wav, 22), 1); // mono
      expect(_u32(wav, 24), _sampleRate); // declared sample rate
      expect(_u16(wav, 34), 16); // bits per sample

      final int byteRate = _u32(wav, 28);
      expect(byteRate, _sampleRate * 1 * 16 ~/ 8);
      final int blockAlign = _u16(wav, 32);
      expect(blockAlign, 1 * 16 ~/ 8);
    });

    test('is roughly 1.2s long at the declared sample rate', () {
      final Uint8List wav = TonePlayer.synthesizePianoWav(60, sampleRate: _sampleRate);
      final Int16List samples = _pcmSamples(wav);
      final double seconds = samples.length / _sampleRate;
      expect(seconds, closeTo(1.2, 0.05));
    });
  });

  group('TonePlayer.synthesizePianoWav envelope', () {
    test('samples are non-silent overall', () {
      final Uint8List wav = TonePlayer.synthesizePianoWav(60, sampleRate: _sampleRate);
      final Int16List samples = _pcmSamples(wav);
      final int peak = samples.fold<int>(0, (m, s) => s.abs() > m ? s.abs() : m);
      expect(peak, greaterThan(1000));
    });

    test('first samples are near zero due to the attack ramp', () {
      final Uint8List wav = TonePlayer.synthesizePianoWav(60, sampleRate: _sampleRate);
      final Int16List samples = _pcmSamples(wav);
      // Very first sample should be at (or extremely close to) zero.
      expect(samples[0].abs(), lessThan(200));
    });

    test('tail amplitude is much lower than the peak amplitude (decay)', () {
      final Uint8List wav = TonePlayer.synthesizePianoWav(60, sampleRate: _sampleRate);
      final Int16List samples = _pcmSamples(wav);

      // Peak amplitude, sampled over an early window (skip the attack ramp).
      final int earlyStart = (0.02 * _sampleRate).round();
      final int earlyEnd = (0.15 * _sampleRate).round();
      int peak = 0;
      for (int i = earlyStart; i < earlyEnd; i++) {
        final int abs = samples[i].abs();
        if (abs > peak) peak = abs;
      }

      // Amplitude near the tail of the clip.
      final int tailStart = samples.length - (0.1 * _sampleRate).round();
      int tailPeak = 0;
      for (int i = tailStart; i < samples.length; i++) {
        final int abs = samples[i].abs();
        if (abs > tailPeak) tailPeak = abs;
      }

      expect(tailPeak, lessThan(peak * 0.5));
    });

    test('higher pitches decay faster than lower pitches', () {
      final Uint8List lowWav = TonePlayer.synthesizePianoWav(24, sampleRate: _sampleRate);
      final Uint8List highWav = TonePlayer.synthesizePianoWav(96, sampleRate: _sampleRate);
      final Int16List low = _pcmSamples(lowWav);
      final Int16List high = _pcmSamples(highWav);

      double rmsAt(Int16List samples, double startSec, double endSec) {
        final int start = (startSec * _sampleRate).round();
        final int end = (endSec * _sampleRate).round();
        double sumSq = 0;
        for (int i = start; i < end && i < samples.length; i++) {
          sumSq += samples[i] * samples[i].toDouble();
        }
        final int count = (end - start).clamp(1, 1 << 30);
        return sumSq / count;
      }

      final double lowMid = rmsAt(low, 0.4, 0.5);
      final double highMid = rmsAt(high, 0.4, 0.5);

      // The high note should have decayed relatively closer to silence by
      // this point than the low note.
      expect(highMid, lessThan(lowMid));
    });
  });

  group('TonePlayer.synthesizePianoWav pitch', () {
    test('A4 (midi 69) has a dominant period close to sampleRate/440', () {
      final Uint8List wav = TonePlayer.synthesizePianoWav(69, sampleRate: _sampleRate);
      final Int16List samples = _pcmSamples(wav);

      // Look at an early-to-mid window where amplitude is well above the
      // attack ramp and decay hasn't destroyed the signal.
      final int start = (0.05 * _sampleRate).round();
      final int end = (0.3 * _sampleRate).round();
      final List<int> window = samples.sublist(start, end);

      // Count zero-crossings (rising, i.e. negative-to-positive) to
      // estimate the fundamental period.
      int crossings = 0;
      for (int i = 1; i < window.length; i++) {
        if (window[i - 1] < 0 && window[i] >= 0) {
          crossings++;
        }
      }

      final double windowSeconds = window.length / _sampleRate;
      final double estimatedFreq = crossings / windowSeconds;

      // Loose tolerance: within 15% of 440 Hz.
      expect(estimatedFreq, closeTo(440.0, 440.0 * 0.15));

      final double expectedPeriodSamples = _sampleRate / 440.0;
      final double estimatedPeriodSamples = _sampleRate / estimatedFreq;
      expect(estimatedPeriodSamples, closeTo(expectedPeriodSamples, expectedPeriodSamples * 0.15));
    });
  });
}
