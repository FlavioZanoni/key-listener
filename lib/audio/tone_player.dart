import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:path_provider/path_provider.dart';

/// Plays short synthesized piano-like tones for MIDI note numbers.
///
/// There is no reference piano audio bundled with the app, so this
/// synthesizes a simple additive-harmonic tone per pitch, caches it as a
/// small WAV file in the temp dir, and plays it through a round-robin pool
/// of low-latency [AudioPlayer]s (SoundPool on Android: preloaded, instant,
/// built for rapid short overlapping clips — a MediaPlayer-per-note approach
/// adds 50-150ms prepare latency and clicks whenever a busy player is
/// restarted, which mangles dense accompaniment).
class TonePlayer {
  TonePlayer();

  static const int _sampleRate = 22050;
  static const int _poolSize = 12;

  /// Per-pitch temp WAV file, written once. A Future so concurrent first
  /// plays of the same pitch don't race the write.
  final Map<int, Future<String>> _files = <int, Future<String>>{};
  Directory? _tmpDir;

  final List<AudioPlayer> _pool = List<AudioPlayer>.generate(
    _poolSize,
    (_) => AudioPlayer(playerId: 'tone_player_${_identityCounter++}'),
  );
  int _nextPlayer = 0;
  Future<void>? _poolInit;

  static int _identityCounter = 0;

  Future<void> _initPool() => _poolInit ??= Future.wait([
        for (final p in _pool) ...[
          p.setPlayerMode(PlayerMode.lowLatency),
          p.setReleaseMode(ReleaseMode.stop),
        ],
      ]);

  Future<String> _fileFor(int midi) =>
      _files.putIfAbsent(midi, () async {
        final dir = _tmpDir ??= await getTemporaryDirectory();
        final file = File('${dir.path}/key_listener_tone_$midi.wav');
        await file.writeAsBytes(
            synthesizePianoWav(midi, sampleRate: _sampleRate));
        return file.path;
      });

  bool _disposed = false;

  /// Plays a short synthesized piano-like tone for [midi] (21..108).
  ///
  /// Fire-and-forget; safe to call rapidly for melodies and chords.
  Future<void> play(int midi, {double volume = 1.0}) async {
    await _initPool();
    final path = await _fileFor(midi);
    // The page may have been popped while we awaited the file write;
    // touching a disposed player throws.
    if (_disposed) return;

    final AudioPlayer player = _pool[_nextPlayer];
    _nextPlayer = (_nextPlayer + 1) % _pool.length;

    await player.stop();
    if (_disposed) return;
    await player.play(DeviceFileSource(path),
        volume: volume.clamp(0.0, 1.0));
  }

  Future<void> dispose() async {
    _disposed = true;
    for (final AudioPlayer player in _pool) {
      await player.dispose();
    }
  }

  /// Synthesizes a mono PCM16 WAV clip for [midi] as raw bytes.
  ///
  /// Exposed (public, static) so the synthesis logic can be exercised in
  /// unit tests without touching the audioplayers plugin, which is
  /// unavailable outside a running app.
  static Uint8List synthesizePianoWav(int midi, {int sampleRate = _sampleRate}) {
    final double f0 = 440.0 * math.pow(2.0, (midi - 69) / 12.0);
    const double duration = 1.2;
    final int sampleCount = (duration * sampleRate).round();

    // Higher pitches should decay faster to sound more piano-like.
    // Map midi 21..108 to a decay time roughly 1.4s (low) .. 0.35s (high).
    final double t = ((midi - 21) / (108 - 21)).clamp(0.0, 1.0);
    final double decayTime = 1.4 - t * (1.4 - 0.35);

    const int harmonics = 5;
    const double attackSeconds = 0.005;
    final int attackSamples = (attackSeconds * sampleRate).round();

    final Float64List samples = Float64List(sampleCount);
    double peak = 0.0;

    for (int n = 0; n < sampleCount; n++) {
      final double time = n / sampleRate;
      double value = 0.0;
      for (int k = 1; k <= harmonics; k++) {
        // Higher harmonics decay faster than the fundamental — a struck
        // piano string darkens as it rings. Equal-rate decay sounds like a
        // buzzy organ instead.
        final double harmonicDecay = decayTime / (1 + 0.5 * (k - 1));
        value += (1.0 / k) *
            math.exp(-time / harmonicDecay) *
            math.sin(2 * math.pi * f0 * k * time);
      }
      double sample = value;

      if (n < attackSamples && attackSamples > 0) {
        sample *= n / attackSamples;
      }

      samples[n] = sample;
      final double abs = sample.abs();
      if (abs > peak) peak = abs;
    }

    // Normalize to avoid clipping, leaving a little headroom.
    final double normFactor = peak > 0 ? (0.9 / peak) : 1.0;

    final Int16List pcm = Int16List(sampleCount);
    for (int n = 0; n < sampleCount; n++) {
      final double normalized = (samples[n] * normFactor).clamp(-1.0, 1.0);
      pcm[n] = (normalized * 32767).round();
    }

    return _buildWavBytes(pcm, sampleRate);
  }

  static Uint8List _buildWavBytes(Int16List pcm, int sampleRate) {
    const int bitsPerSample = 16;
    const int numChannels = 1;
    final int byteRate = sampleRate * numChannels * bitsPerSample ~/ 8;
    final int blockAlign = numChannels * bitsPerSample ~/ 8;
    final int dataSize = pcm.length * 2;
    final int riffSize = 36 + dataSize;

    final ByteData header = ByteData(44);
    // "RIFF"
    header.setUint8(0, 0x52);
    header.setUint8(1, 0x49);
    header.setUint8(2, 0x46);
    header.setUint8(3, 0x46);
    header.setUint32(4, riffSize, Endian.little);
    // "WAVE"
    header.setUint8(8, 0x57);
    header.setUint8(9, 0x41);
    header.setUint8(10, 0x56);
    header.setUint8(11, 0x45);
    // "fmt "
    header.setUint8(12, 0x66);
    header.setUint8(13, 0x6d);
    header.setUint8(14, 0x74);
    header.setUint8(15, 0x20);
    header.setUint32(16, 16, Endian.little); // fmt chunk size (PCM)
    header.setUint16(20, 1, Endian.little); // audio format = PCM
    header.setUint16(22, numChannels, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, byteRate, Endian.little);
    header.setUint16(32, blockAlign, Endian.little);
    header.setUint16(34, bitsPerSample, Endian.little);
    // "data"
    header.setUint8(36, 0x64);
    header.setUint8(37, 0x61);
    header.setUint8(38, 0x74);
    header.setUint8(39, 0x61);
    header.setUint32(40, dataSize, Endian.little);

    final Uint8List bytes = Uint8List(44 + dataSize);
    bytes.setRange(0, 44, header.buffer.asUint8List());

    final ByteData pcmView = ByteData.view(pcm.buffer);
    bytes.setRange(44, 44 + dataSize, pcmView.buffer.asUint8List(pcmView.offsetInBytes, dataSize));

    return bytes;
  }
}
