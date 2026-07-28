import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fftea/fftea.dart';
import 'package:flutter/foundation.dart';
import 'package:pitch_detector_dart/pitch_detector.dart';
import 'package:record/record.dart';

import 'note_input.dart';

/// Score-informed microphone note detector (the "Simply Piano trick").
///
/// Instead of blindly asking "what pitch is this?", it knows which pitches
/// the game currently expects ([setExpected]) and checks the mic spectrum
/// for energy at each expected note's fundamental + harmonic partials.
/// This verifies chords note-by-note in the same spectrum, is robust to
/// noise, and sidesteps octave errors entirely for expected notes.
///
/// Pipeline per 1024-sample hop over a 4096-sample window:
///   Hann window -> FFT -> magnitudes
///   -> spectral-flux onset detection (re-arms repeated notes)
///   -> per expected pitch: harmonic score + hysteresis -> verified
///      note-ons ([DetectedNote.verified]) and a live [sounding] set
///   -> YIN on the window tail for *unexpected* pitches -> blind note-ons
///      (wrong-note feedback and the heard-note HUD).
class MicNoteDetector extends NoteInput {
  /// [sensitivity] scales the detection thresholds: <1 detects more easily
  /// (quiet playing, distant mic), >1 is stricter (noisy rooms).
  MicNoteDetector(
      {Stream<Uint8List> Function()? streamFactory,
      this.sampleRate = 44100,
      this.sensitivity = 1.0})
      // ignore: prefer_initializing_formals
      : _streamFactory = streamFactory,
        _yin = PitchDetector(
          audioSampleRate: sampleRate.toDouble(),
          bufferSize: _yinWindow,
        );

  final double sensitivity;

  static const int _windowSize = 4096; // ~93ms @44.1k: resolves low notes
  static const int _hopSize = 1024;
  static const int _yinWindow = 2048; // YIN cost grows fast with window size

  /// Harmonic partials summed per pitch, weighted 1/k.
  static const int _partials = 5;

  /// A pitch scores as sounding when its harmonic energy exceeds this many
  /// times the frame's mean spectral magnitude (per partial, on average).
  /// Scaled by [sensitivity]; base values tuned down from synthetic-tone
  /// levels since real pianos through phone mics score lower.
  static const double _baseOnRatio = 3.0;

  /// Sustain hysteresis: a sounding note stays "on" well below the on
  /// threshold, so natural piano decay doesn't cut the hold short.
  static const double _baseOffRatio = 1.2;

  double get _onRatio => _baseOnRatio * sensitivity;
  double get _offRatio => _baseOffRatio * sensitivity;

  /// A re-struck key re-arms when its own harmonic score jumps by this
  /// factor during an onset (vs. blanket re-arming on any loud transient,
  /// which caused phantom duplicate hits from coughs/clicks).
  static const double _retriggerBoost = 1.4;

  /// An expected pitch must also beat its semitone neighbours by this factor
  /// to count, so wideband transients don't light every expected note up.
  static const double _neighborMargin = 1.15;

  static const int _onFrames = 2; // consecutive frames to trigger note-on
  static const int _offFrames = 5; // consecutive frames to end sustain

  /// Spectral-flux onset: flux must exceed the running average by this
  /// factor to count as a new attack (re-arming repeated notes).
  static const double _onsetFactor = 2.5;

  static const double _rmsThreshold = 0.008;
  static const double _yinProbability = 0.75;

  /// A locally-prominent peak at the octave below [pitch]'s fundamental,
  /// this loud relative to [pitch]'s own fundamental, means the lower note
  /// is what's actually sounding: every partial of [pitch] coincides with
  /// an even harmonic of the note an octave down, so the harmonic scorer
  /// alone can't tell them apart. Used to reject a false note-on.
  static const double _subOctaveRatio = 0.5;

  final Stream<Uint8List> Function()? _streamFactory;
  final int sampleRate;
  final PitchDetector _yin;
  final FFT _fft = FFT(_windowSize);
  final Float64List _hann = Float64List.fromList(List.generate(
      _windowSize,
      (i) =>
          0.5 - 0.5 * math.cos(2 * math.pi * i / (_windowSize - 1))));

  final _controller = StreamController<DetectedNote>.broadcast();

  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _subscription;
  Future<void> _processingChain = Future<void>.value();

  final List<double> _samples = <double>[];
  int? _leftoverByte;

  Set<int> _expected = const {};
  final Set<int> _sounding = {};
  final Set<int> _emitted = {}; // note-on sent; re-armed by release or onset
  final Map<int, int> _above = {};
  final Map<int, int> _below = {};

  /// Rising-edge gate: a pitch may only emit a note-on if it has been heard
  /// quiet - or had a fresh attack - since it became expected. Energy that
  /// was already ringing when the expectation arrived (a previous note's
  /// harmonics, e.g. a held C4 fully covering an expected C5) can never
  /// satisfy it, no matter how well it scores.
  final Map<int, bool> _armed = {};

  /// Short raw-score history per pitch (~6 hops ≈ 140ms). A restrike's
  /// energy ramp is smeared across overlapping windows, so retrigger
  /// compares against the oldest entry, not the previous frame.
  final Map<int, List<double>> _scoreHistory = {};
  int _onsetAge = 1 << 20; // frames since the last onset

  Float64List? _prevMags;
  double _fluxAvg = 0;
  bool _live = false; // true once any audio frame has been processed

  // Blind-YIN debounce (wrong-note feedback).
  int? _yinRunNote;
  int _yinRunCount = 0;
  bool _yinRunEmitted = false;

  // Live diagnostics, read by the mic-test screen.
  double lastRms = 0;
  final Map<int, double> lastScores = {}; // normalized score per expected
  double get onThreshold => _onRatio;

  /// FFT-path detection latency: onset to confirmed note-on takes
  /// `_onFrames` confirming hops of `_hopSize` samples, plus roughly half
  /// the analysis window (the window's centre - where its energy is
  /// concentrated - lags the true onset by about `_windowSize / 2`
  /// samples). ≈70ms at 44.1kHz. [DetectedNote.at] is backdated by this so
  /// downstream hit-timing judges against the estimated physical onset, not
  /// the moment detection finished.
  Duration get _fftLatency => Duration(
      microseconds: (((_onFrames - 1) * _hopSize + _windowSize / 2) /
              sampleRate *
              Duration.microsecondsPerSecond)
          .round());

  /// Blind-YIN detection latency: a run needs 3 agreeing hops to emit, but
  /// the first hop's analysis window already contains the onset, so only 2
  /// hops of genuine additional delay apply, plus roughly half the YIN
  /// window.
  Duration get _yinLatency => Duration(
      microseconds: ((2 * _hopSize + _yinWindow / 2) /
              sampleRate *
              Duration.microsecondsPerSecond)
          .round());

  @override
  Stream<DetectedNote> get notes => _controller.stream;

  @override
  Set<int> get sounding => Set.unmodifiable(_sounding);

  @override
  void setExpected(Set<int> pitches) {
    if (setEquals(pitches, _expected)) return;
    _expected = Set.of(pitches);
    // Fresh expectations start disarmed so an already-ringing note from the
    // previous step can't instantly satisfy the new one. Before the first
    // audio frame nothing can be ringing, so pre-session expectations start
    // armed.
    for (final p in _expected) {
      _above[p] = 0;
      _below[p] = 0;
      _armed[p] = !_live;
    }
    _emitted.retainAll(_expected);
    _sounding.retainAll(_expected);
    lastScores.removeWhere((p, _) => !_expected.contains(p));
  }

  @override
  Future<void> start() async {
    await stop();
    _resetState();

    final Stream<Uint8List> source;
    if (_streamFactory != null) {
      source = _streamFactory();
    } else {
      final recorder = AudioRecorder();
      _recorder = recorder;
      if (!await recorder.hasPermission()) {
        throw StateError('Microphone permission denied.');
      }
      source = await recorder.startStream(RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: sampleRate,
          numChannels: 1,
          // defaultSource routes through speech DSP on many phones, and its
          // noise suppressor removes sustained tones - i.e. piano notes.
          // voiceRecognition is the universal "give me raw audio" source.
          androidConfig: const AndroidRecordConfig(
              audioSource: AndroidAudioSource.voiceRecognition)));
    }
    _subscription = source.listen(_onChunk,
        onError: _controller.addError, cancelOnError: false);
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
    await _processingChain;
  }

  @override
  Future<void> dispose() async {
    if (!_controller.isClosed) await _controller.close();
  }

  void _resetState() {
    _samples.clear();
    _leftoverByte = null;
    _sounding.clear();
    _emitted.clear();
    _above.clear();
    _below.clear();
    // A (re)start opens a fresh mic session: nothing can already be
    // ringing, so every expected pitch starts armed.
    _armed.clear();
    for (final p in _expected) {
      _armed[p] = true;
    }
    _scoreHistory.clear();
    _onsetAge = 1 << 20;
    _prevMags = null;
    _fluxAvg = 0;
    _live = false;
    _yinRunNote = null;
    _yinRunCount = 0;
    _yinRunEmitted = false;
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

  void _ingestBytes(Uint8List chunk) {
    final builder = BytesBuilder(copy: false);
    if (_leftoverByte != null) {
      builder.addByte(_leftoverByte!);
      _leftoverByte = null;
    }
    builder.add(chunk);
    final combined = builder.toBytes();
    final byteData = ByteData.sublistView(combined);
    for (var i = 0; i + 1 < combined.length; i += 2) {
      _samples.add(byteData.getInt16(i, Endian.little) / 32768.0);
    }
    if (combined.length.isOdd) _leftoverByte = combined[combined.length - 1];
  }

  Future<void> _processWindow(List<double> window) async {
    if (_controller.isClosed) return;
    _live = true;

    var sumSquares = 0.0;
    for (final s in window) {
      sumSquares += s * s;
    }
    lastRms = math.sqrt(sumSquares / window.length);
    final silent = lastRms < _rmsThreshold;

    if (silent) {
      for (final p in _expected) {
        lastScores[p] = 0;
      }
      _handleSilentFrame();
      return;
    }

    // Windowed FFT magnitudes.
    final buf = Float64List(_windowSize);
    for (var i = 0; i < _windowSize; i++) {
      buf[i] = window[i] * _hann[i];
    }
    final mags = _fft.realFft(buf).discardConjugates().magnitudes();

    var magSum = 0.0;
    for (final m in mags) {
      magSum += m;
    }
    final mean = magSum / mags.length;
    if (mean <= 0) {
      _handleSilentFrame();
      return;
    }
    // Noise floor: the median ignores the note's own peaks (unlike the
    // mean, which a loud note inflates, punishing its own score). The
    // mean-based lower bound keeps near-silent spectra from dividing by ~0.
    final sorted = Float64List.fromList(mags)..sort();
    final meanMag = math.max(sorted[sorted.length ~/ 2], mean * 0.1);

    _onsetAge = _detectOnset(mags) ? 0 : _onsetAge + 1;

    // Bins that expected pitches' partials legitimately occupy (±2). The
    // neighbor guard must not count a chord-mate's energy as evidence
    // against a note - that's what blocked real chords (a played F#2
    // "failing to beat" the G2 bins lit by its own chord partner).
    final hotBins = <int>{};
    final binWidth = sampleRate / _windowSize;
    for (final p in _expected) {
      final f0 = 440 * math.pow(2, (p - 69) / 12);
      for (var k = 1; k <= _partials; k++) {
        final b = (f0 * k / binWidth).round();
        for (var i = b - 2; i <= b + 2; i++) {
          hotBins.add(i);
        }
      }
    }

    for (final pitch in _expected) {
      final (rawScore, present) = _harmonicScore(pitch, mags, meanMag);
      final score = rawScore / meanMag / _partialWeightSum;

      // Re-arm a repeated key only when a recent onset coincides with a
      // jump in THIS pitch's own raw harmonic energy (the restrike).
      // Unrelated transients (coughs, metronome clicks) leave held notes
      // alone. Raw energy, not the normalized score: the normalized score
      // stays flat when the whole frame gets louder together.
      final hist = _scoreHistory.putIfAbsent(pitch, () => []);
      final baseline = hist.isEmpty ? 0.0 : hist.first;
      if (_onsetAge <= 3 &&
          _emitted.contains(pitch) &&
          baseline > 0 &&
          rawScore > baseline * _retriggerBoost) {
        _emitted.remove(pitch);
        _above[pitch] = 0;
        hist.clear(); // baseline jumps to the new level: re-arm only once
      }
      hist.add(rawScore);
      if (hist.length > 6) hist.removeAt(0);
      lastScores[pitch] = score;

      // Rising-edge arm: quiet since the expectation was set, or a fresh
      // attack (onset + this pitch's own raw energy jumping over its
      // recent level). A pitch with no history yet stays disarmed until
      // one of those - steady leftover ringing must never arm it.
      if (!(_armed[pitch] ?? false)) {
        if (score < _onRatio) {
          _armed[pitch] = true;
        } else if (_onsetAge <= 3 &&
            baseline > 0 &&
            rawScore > baseline * _retriggerBoost) {
          _armed[pitch] = true;
        }
      }

      // `present >= 2` kills harmonic-coincidence false positives: a single
      // shared partial (e.g. F4's 3rd harmonic == C4's 4th) can't verify a
      // note on its own.
      var isOn = score >= _onRatio &&
          present >= 2 &&
          _beatsNeighbors(pitch, mags, present, hotBins);

      // Sub-octave rejection: every partial of `pitch` coincides with an
      // even harmonic of the note an octave down, so a lone lower note can
      // score `pitch` as sounding. If the octave-down fundamental is itself
      // a prominent peak and loud enough to plausibly be what's actually
      // ringing, don't verify `pitch` off of it. Skipped for octave chords
      // (pitch - 12 also expected) since the two can't be disambiguated
      // this way.
      // ponytail: this only catches the lower-octave-ALONE case; an octave
      // played on top of its lower neighbour still slips through - that
      // needs even/odd-harmonic-ratio analysis, not just peak comparison.
      if (isOn && !_expected.contains(pitch - 12)) {
        final f0 = 440 * math.pow(2, (pitch - 69) / 12);
        final binWidth = sampleRate / _windowSize;
        final f0Bin = (f0 / binWidth).round();
        final subBin = (f0 / 2 / binWidth).round();
        if (f0Bin >= 1 &&
            f0Bin < mags.length - 1 &&
            subBin >= 1 &&
            subBin < mags.length - 1) {
          final f0Mag = math.max(
              mags[f0Bin - 1], math.max(mags[f0Bin], mags[f0Bin + 1]));
          final subMag = math.max(
              mags[subBin - 1], math.max(mags[subBin], mags[subBin + 1]));
          if (_isLocalPeak(mags, subBin, subMag) &&
              subMag > f0Mag * _subOctaveRatio) {
            isOn = false;
          }
        }
      }

      final staysOn =
          _sounding.contains(pitch) && score >= _offRatio && present >= 1;

      if (isOn) {
        _above[pitch] = (_above[pitch] ?? 0) + 1;
        _below[pitch] = 0;
      } else if (!staysOn) {
        _below[pitch] = (_below[pitch] ?? 0) + 1;
        _above[pitch] = 0;
      }

      if ((_above[pitch] ?? 0) >= _onFrames &&
          (_armed[pitch] ?? false) &&
          !_emitted.contains(pitch)) {
        _emitted.add(pitch);
        _sounding.add(pitch);
        if (!_controller.isClosed) {
          _controller.add(DetectedNote(
              pitch, DateTime.now().subtract(_fftLatency),
              verified: true));
        }
      }

      if (_sounding.contains(pitch) && (_below[pitch] ?? 0) >= _offFrames) {
        _sounding.remove(pitch);
        _emitted.remove(pitch); // released: next press may retrigger
      }
    }

    await _runBlindYin(window);
  }

  void _handleSilentFrame() {
    _prevMags = null;
    for (final p in _expected) {
      _armed[p] = true; // heard quiet: the next rise is a real attack
      _below[p] = (_below[p] ?? 0) + 1;
      _above[p] = 0;
      if (_sounding.contains(p) && (_below[p] ?? 0) >= _offFrames) {
        _sounding.remove(p);
        _emitted.remove(p);
      }
    }
    _yinRunNote = null;
    _yinRunCount = 0;
    _yinRunEmitted = false;
  }

  /// The expected pitch must out-score its semitone neighbours, compared
  /// only over partials whose FFT bins are genuinely distinct (≥2 bins
  /// apart, so the ±1-bin peak windows don't overlap). At bass pitches a
  /// semitone is narrower than one bin - a naive full comparison samples
  /// the note against itself and blocks low notes from ever verifying.
  bool _beatsNeighbors(
      int pitch, Float64List mags, int present, Set<int> hotBins) {
    final binWidth = sampleRate / _windowSize;
    final f0 = 440 * math.pow(2, (pitch - 69) / 12);
    for (final neighborPitch in [pitch - 1, pitch + 1]) {
      final fn = 440 * math.pow(2, (neighborPitch - 69) / 12);
      var own = 0.0, other = 0.0, distinct = 0, poisoned = 0;
      for (var k = 1; k <= _partials; k++) {
        final b0 = (f0 * k / binWidth).round();
        final bn = (fn * k / binWidth).round();
        if (b0 < 1 || b0 >= mags.length - 1) break;
        if (bn < 1 || bn >= mags.length - 1) continue;
        if ((b0 - bn).abs() < 2) continue; // same/adjacent bin: no info
        if (hotBins.contains(bn)) {
          // A chord-mate's partial legitimately lights this bin: energy
          // here is expected playing, not evidence of a wrong neighbour.
          poisoned++;
          continue;
        }
        distinct++;
        own += math.max(mags[b0 - 1], math.max(mags[b0], mags[b0 + 1])) / k;
        other += math.max(mags[bn - 1], math.max(mags[bn], mags[bn + 1])) / k;
      }
      if (distinct == 0) {
        // No clean evidence against this neighbour. Chord poisoning: stand
        // aside (prominence + arming still guard). Pure bin-resolution
        // limit (deepest bass, nothing else expected): demand stronger
        // overall evidence instead.
        // ponytail: below ~C2 an adjacent key sits inside the same FFT
        // bins for every partial - truly indistinguishable at this window
        // size; resolving it needs a longer (slower) window for bass.
        if (poisoned == 0 && present < 3) return false;
        continue;
      }
      if (own < other * _neighborMargin) return false;
    }
    return true;
  }

  bool _detectOnset(Float64List mags) {
    final prev = _prevMags;
    _prevMags = mags;
    if (prev == null) return true; // first sounding frame is an attack

    var flux = 0.0;
    for (var i = 0; i < mags.length; i++) {
      final d = mags[i] - prev[i];
      if (d > 0) flux += d;
    }
    if (_fluxAvg == 0) {
      // Warm-up: seed the running average, otherwise every early frame
      // beats a near-zero average and fires spurious onsets.
      _fluxAvg = flux;
      return false;
    }
    final wasAvg = _fluxAvg;
    _fluxAvg = _fluxAvg * 0.9 + flux * 0.1;
    return flux > wasAvg * _onsetFactor;
  }

  static final double _partialWeightSum =
      List.generate(_partials, (k) => 1 / (k + 1)).reduce((a, b) => a + b);

  /// A partial counts as present only when it stands this far above its
  /// local spectral surroundings - a real harmonic is a peak; smooth
  /// leakage from other notes is not, whatever the global level.
  static const double _peakProminence = 4.0;

  /// Sum of magnitudes near each harmonic of [pitch] weighted 1/k, plus how
  /// many partials are individually present (locally prominent peaks). A
  /// ±1-bin neighbourhood absorbs tuning error and piano inharmonicity.
  (double, int) _harmonicScore(int pitch, Float64List mags, double meanMag) {
    final f0 = 440 * math.pow(2, (pitch - 69) / 12);
    final binWidth = sampleRate / _windowSize;
    var score = 0.0;
    var present = 0;
    for (var k = 1; k <= _partials; k++) {
      final bin = (f0 * k / binWidth).round();
      if (bin < 1 || bin >= mags.length - 1) break;
      final m = math.max(mags[bin - 1], math.max(mags[bin], mags[bin + 1]));
      score += m / k;
      if (_isLocalPeak(mags, bin, m)) present++;
    }
    return (score, present);
  }

  /// True when [m] (the magnitude near [bin]) towers over the median of the
  /// surrounding bins (±10, excluding the peak's own ±2).
  static bool _isLocalPeak(Float64List mags, int bin, double m) {
    final bg = <double>[];
    for (var i = bin - 10; i <= bin + 10; i++) {
      if (i < 1 || i >= mags.length || (i - bin).abs() <= 2) continue;
      bg.add(mags[i]);
    }
    if (bg.isEmpty) return false;
    bg.sort();
    return m > bg[bg.length ~/ 2] * _peakProminence + 1e-12;
  }

  /// Blind YIN over the window tail: wrong-note feedback, the heard-note
  /// HUD, and - crucially - a fallback path for expected notes the
  /// harmonic verifier misses (quiet playing, accompaniment noise, a
  /// threshold calibrated stricter than the player's touch). The engine
  /// treats a blind pitch-class match as a hit, and its post-hit
  /// suppression absorbs the duplicate when both paths fire.
  Future<void> _runBlindYin(List<double> window) async {
    final tail = window.sublist(window.length - _yinWindow);
    final result = await _yin.getPitchFromFloatBuffer(tail);

    int? midi;
    if (result.pitched && result.probability >= _yinProbability) {
      midi = _frequencyToMidi(result.pitch);
    }

    if (midi == null) {
      _yinRunNote = null;
      _yinRunCount = 0;
      _yinRunEmitted = false;
      return;
    }

    if (midi == _yinRunNote) {
      _yinRunCount++;
    } else {
      _yinRunNote = midi;
      _yinRunCount = 1;
      _yinRunEmitted = false;
    }
    if (_yinRunCount >= 3 && !_yinRunEmitted) {
      _yinRunEmitted = true;
      if (!_controller.isClosed) {
        _controller
            .add(DetectedNote(midi, DateTime.now().subtract(_yinLatency)));
      }
    }
  }

  static int? _frequencyToMidi(double hz) {
    if (hz <= 0 || hz.isNaN || hz.isInfinite) return null;
    final midiFloat = 69 + 12 * (math.log(hz / 440) / math.ln2);
    final rounded = midiFloat.round();
    if (((midiFloat - rounded) * 100).abs() > 50) return null;
    if (rounded < 21 || rounded > 108) return null;
    return rounded;
  }
}
