import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pitch_detector_dart/pitch_detector.dart';
import 'package:record/record.dart';

import 'note_input.dart';

/// Microphone-based [NoteInput] that listens to a real piano through the
/// device mic and detects which note was played via pitch detection.
///
/// Pipeline: raw little-endian PCM16 mono bytes -> normalized double
/// samples in `[-1, 1]` -> sliding 2048-sample window (1024-sample hop) ->
/// YIN pitch detection (`pitch_detector_dart`) -> frequency-to-MIDI ->
/// debounce/note-on logic.
///
/// The chunking/detection/debounce pipeline is pure Dart and does not touch
/// any platform channel, so it can be fully exercised in unit tests by
/// supplying [streamFactory] instead of using the real microphone.
class MicPitchInput extends NoteInput {
  MicPitchInput({Stream<Uint8List> Function()? streamFactory, this.sampleRate = 44100})
    : _streamFactory = streamFactory, // ignore: prefer_initializing_formals
      _pitchDetector = PitchDetector(
        audioSampleRate: sampleRate.toDouble(),
        bufferSize: _windowSize,
      );

  /// Window size, in samples, fed to the pitch detector on each pass.
  static const int _windowSize = 2048;

  /// Hop size, in samples, between successive detection windows.
  static const int _hopSize = 1024;

  /// Minimum consecutive agreeing frames before a note is considered "on".
  static const int _requiredAgreeingFrames = 3;

  /// Minimum consecutive silent/unpitched frames since the last emitted
  /// note required to let the *same* note retrigger.
  static const int _retriggerGapFrames = 2;

  /// Minimum detector confidence to trust a frame's pitch estimate.
  /// Real piano through a phone mic hovers well below synthetic-sine
  /// confidence, especially as notes decay — 0.85 dropped too many frames
  /// and kept resetting the agreeing-frames counter.
  static const double _probabilityThreshold = 0.75;

  /// Minimum RMS, over normalized `[-1, 1]` samples, to consider a frame as
  /// carrying signal at all; below this it's treated as silence/noise.
  static const double _rmsThreshold = 0.01;

  /// Maximum cents deviation from the nearest MIDI note to accept a frame.
  static const double _maxCentsDeviation = 50;

  /// Piano range: A0..C8.
  static const int _minMidi = 21;
  static const int _maxMidi = 108;

  final Stream<Uint8List> Function()? _streamFactory;
  final int sampleRate;
  final PitchDetector _pitchDetector;

  final StreamController<DetectedNote> _controller = StreamController<DetectedNote>.broadcast();

  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _subscription;

  // Rolling sample buffer (already converted to normalized doubles) and a
  // leftover byte for when a chunk boundary splits a 16-bit sample in two.
  final List<double> _samples = <double>[];
  int? _leftoverByte;

  // Debounce state.
  int? _runNote;
  int _runCount = 0;
  bool _runEmitted = false;
  int _runGap = 0;
  int? _lastEmittedMidi;
  int _silenceStreak = 0;

  // Window processing is dispatched onto this chain so windows are always
  // handled in order, even though pitch detection is technically async.
  Future<void> _processingChain = Future<void>.value();

  @override
  Stream<DetectedNote> get notes => _controller.stream;

  @override
  Future<void> start() async {
    await stop();

    _resetPipelineState();

    final Stream<Uint8List> source;
    if (_streamFactory != null) {
      source = _streamFactory();
    } else {
      final recorder = AudioRecorder();
      _recorder = recorder;
      final hasPermission = await recorder.hasPermission();
      if (!hasPermission) {
        throw StateError('Microphone permission denied.');
      }
      source = await recorder.startStream(
        RecordConfig(encoder: AudioEncoder.pcm16bits, sampleRate: sampleRate, numChannels: 1),
      );
    }

    _subscription = source.listen(_onChunk, onError: _controller.addError, cancelOnError: false);
  }

  @override
  Future<void> stop() async {
    await _subscription?.cancel();
    _subscription = null;

    final recorder = _recorder;
    _recorder = null;
    if (recorder != null) {
      await recorder.stop();
      await recorder.dispose();
    }

    // Let any window already enqueued for processing finish.
    await _processingChain;
  }

  void _resetPipelineState() {
    _samples.clear();
    _leftoverByte = null;
    _runNote = null;
    _runCount = 0;
    _runEmitted = false;
    _runGap = 0;
    _lastEmittedMidi = null;
    _silenceStreak = 0;
    _processingChain = Future<void>.value();
  }

  void _onChunk(Uint8List chunk) {
    _ingestBytes(chunk);

    while (_samples.length >= _windowSize) {
      final window = _samples.sublist(0, _windowSize);
      _samples.removeRange(0, _hopSize);
      _processingChain = _processingChain.then((_) => _processWindow(window));
    }
  }

  /// Converts incoming little-endian PCM16 bytes into normalized doubles in
  /// `[-1, 1]` and appends them to the rolling [_samples] buffer, carrying
  /// over a dangling byte across chunk boundaries if needed.
  void _ingestBytes(Uint8List chunk) {
    final builder = BytesBuilder(copy: false);
    if (_leftoverByte != null) {
      builder.addByte(_leftoverByte!);
      _leftoverByte = null;
    }
    builder.add(chunk);
    final combined = builder.toBytes();

    final sampleCount = combined.length ~/ 2;
    final byteData = ByteData.sublistView(combined);
    for (var i = 0; i < sampleCount; i++) {
      final raw = byteData.getInt16(i * 2, Endian.little);
      _samples.add(raw / 32768.0);
    }

    if (combined.length.isOdd) {
      _leftoverByte = combined[combined.length - 1];
    }
  }

  Future<void> _processWindow(List<double> window) async {
    if (_controller.isClosed) return;

    int? midi;

    if (_computeRms(window) >= _rmsThreshold) {
      final result = await _pitchDetector.getPitchFromFloatBuffer(window);
      if (result.pitched && result.probability >= _probabilityThreshold) {
        midi = _frequencyToMidi(result.pitch);
      }
    }

    _applyDebounce(midi);
  }

  /// Note-on debounce: requires [_requiredAgreeingFrames] consecutive frames
  /// agreeing on the same MIDI note, and only (re)emits when that note
  /// differs from the last emitted note, or there was a silence/unpitched
  /// gap of at least [_retriggerGapFrames] frames since the run started.
  void _applyDebounce(int? midi) {
    if (midi == null) {
      _silenceStreak++;
      _runNote = null;
      _runCount = 0;
      _runEmitted = false;
      return;
    }

    final gapBeforeThisFrame = _silenceStreak;
    _silenceStreak = 0;

    if (midi == _runNote) {
      _runCount++;
    } else {
      _runNote = midi;
      _runCount = 1;
      _runEmitted = false;
      _runGap = gapBeforeThisFrame;
    }

    if (_runCount >= _requiredAgreeingFrames && !_runEmitted) {
      final retriggered = _runGap >= _retriggerGapFrames;
      if (_runNote != _lastEmittedMidi || retriggered) {
        _lastEmittedMidi = _runNote;
        _runEmitted = true;
        if (!_controller.isClosed) {
          _controller.add(DetectedNote(_runNote!, DateTime.now()));
        }
      }
    }
  }

  static double _computeRms(List<double> samples) {
    var sumSquares = 0.0;
    for (final s in samples) {
      sumSquares += s * s;
    }
    return math.sqrt(sumSquares / samples.length);
  }

  /// Converts a frequency in Hz to the nearest MIDI note number, rejecting
  /// results more than [_maxCentsDeviation] cents away or outside the piano
  /// range ([_minMidi]..[_maxMidi]).
  static int? _frequencyToMidi(double frequencyHz) {
    if (frequencyHz <= 0 || frequencyHz.isNaN || frequencyHz.isInfinite) {
      return null;
    }

    final midiFloat = 69 + 12 * (math.log(frequencyHz / 440) / math.ln2);
    final rounded = midiFloat.round();
    final cents = (midiFloat - rounded) * 100;

    if (cents.abs() > _maxCentsDeviation) return null;
    if (rounded < _minMidi || rounded > _maxMidi) return null;

    return rounded;
  }
}
