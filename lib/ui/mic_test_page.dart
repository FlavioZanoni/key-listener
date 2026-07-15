import 'dart:async';

import 'package:flutter/material.dart';

import '../input/mic_note_detector.dart';
import '../input/note_input.dart';
import '../settings.dart';

/// Live view of what the detector hears: mic level, the harmonic score of a
/// chosen target note vs. the detection threshold, and detected events.
/// Lets the user diagnose mic placement / sensitivity without guessing, or
/// run a guided calibration that sets sensitivity automatically.
class MicTestPage extends StatefulWidget {
  final Settings settings;

  const MicTestPage({super.key, required this.settings});

  @override
  State<MicTestPage> createState() => _MicTestPageState();
}

/// Pitches sampled during calibration: middle C plus an octave either side,
/// since users are often an octave off (and Yamaha keyboards label middle C
/// as C3, one lower than the standard C4).
const _calibrationTargets = {48, 60, 72};

/// A strike's peak score must clear this floor to be recorded at all.
/// Broadband room noise scores ≈1 under the detector's normalization
/// (max-of-3-bins over the spectral median), so the floor sits above that
/// but low enough that NORMAL playing registers - 2.0 forced users to
/// pound the keys, calibrating the threshold to fortissimo and making
/// ordinary playing invisible in songs.
const _calibrationFloor = 1.4;

/// A strike also ends when its score falls this far below its own peak,
/// even while still above the floor - otherwise the natural ring of one
/// strike bridges into the next and consecutive strikes merge into one.
const _strikeEndFraction = 0.6;

/// Number of firm strikes to collect before computing a new sensitivity.
const _calibrationStrikeCount = 3;

/// Places the on-threshold at ~62% of a firm strike's score.
// Threshold lands at ~45% of a normal strike's level (was 62%), leaving
// headroom for softer in-song playing and accompaniment noise.
const _calibrationTargetRatio = 3.0 * 2.2;

class _MicTestPageState extends State<MicTestPage> {
  late MicNoteDetector _detector;
  StreamSubscription<DetectedNote>? _sub;
  Timer? _refresh;
  int _target = 60;
  String _lastEvent = ' - ';
  Color _lastEventColor = Colors.white38;
  String? _error;

  static const _targets = [48, 55, 60, 64, 67, 72];

  // Calibration state.
  bool _calibrating = false;
  Timer? _calibrationTimer;
  final List<double> _strikes = [];
  double _peakSinceFloor = 0;
  bool _aboveFloor = false;
  String? _calibrationResult;

  @override
  void initState() {
    super.initState();
    _startDetector();
  }

  void _startDetector() {
    _detector = MicNoteDetector(sensitivity: widget.settings.micFactor);
    _detector.setExpected({_target});
    _sub = _detector.notes.listen((n) {
      _lastEvent = n.verified
          ? 'Verified ${widget.settings.noteName(n.pitch)} ✓'
          : 'Heard ${widget.settings.noteName(n.pitch)}';
      _lastEventColor = n.verified ? Colors.greenAccent : Colors.amberAccent;
    });
    _detector
        .start()
        .catchError((e) => setState(() => _error = e.toString()));
    _refresh ??= Timer.periodic(
        const Duration(milliseconds: 100), (_) => setState(() {}));
  }

  Future<void> _restartDetector({required Set<int> expected}) async {
    await _sub?.cancel();
    await _detector.stop();
    if (!mounted) return;
    _detector = MicNoteDetector(sensitivity: widget.settings.micFactor);
    _detector.setExpected(expected);
    _sub = _detector.notes.listen((n) {
      _lastEvent = n.verified
          ? 'Verified ${widget.settings.noteName(n.pitch)} ✓'
          : 'Heard ${widget.settings.noteName(n.pitch)}';
      _lastEventColor = n.verified ? Colors.greenAccent : Colors.amberAccent;
    });
    await _detector.start().catchError((e) {
      if (mounted) setState(() => _error = e.toString());
    });
  }

  Future<void> _startCalibration() async {
    setState(() {
      _calibrating = true;
      _strikes.clear();
      _peakSinceFloor = 0;
      _aboveFloor = false;
      _calibrationResult = null;
      _error = null;
    });
    // Sample only once the fresh detector is live: the old instance's
    // frozen lastScores would otherwise read as a phantom first strike.
    await _restartDetector(expected: _calibrationTargets);
    if (!mounted || !_calibrating) return;
    _calibrationTimer = Timer.periodic(
        const Duration(milliseconds: 50), (_) => _sampleCalibration());
  }

  void _sampleCalibration() {
    if (!_calibrating) return;
    var maxScore = 0.0;
    for (final p in _calibrationTargets) {
      final s = _detector.lastScores[p] ?? 0;
      if (s > maxScore) maxScore = s;
    }

    // A strike ends when the score falls below the floor OR well below its
    // own peak - the relative cut keeps one strike's ring from bridging
    // into the next press and merging them.
    final strikeOver = _aboveFloor &&
        (maxScore < _calibrationFloor ||
            maxScore < _peakSinceFloor * _strikeEndFraction);
    if (strikeOver) {
      _aboveFloor = false;
      _strikes.add(_peakSinceFloor);
      _peakSinceFloor = 0;
      if (_strikes.length >= _calibrationStrikeCount) {
        _finishCalibration();
        return;
      }
    } else if (maxScore >= _calibrationFloor) {
      _aboveFloor = true;
      if (maxScore > _peakSinceFloor) _peakSinceFloor = maxScore;
    }
    setState(() {});
  }

  Future<void> _finishCalibration() async {
    _calibrationTimer?.cancel();
    _calibrationTimer = null;

    final sorted = List<double>.from(_strikes)..sort();
    final median = sorted[sorted.length ~/ 2];
    final newFactor =
        (median / _calibrationTargetRatio).clamp(0.4, 2.5);

    widget.settings.micFactor = newFactor;
    await widget.settings.save();
    if (!mounted) return;

    setState(() {
      _calibrating = false;
      _calibrationResult = 'Sensitivity set to ${newFactor.toStringAsFixed(1)} '
          ' -  threshold now sits comfortably under your piano\'s level.';
    });

    await _restartDetector(expected: {_target});
  }

  void _cancelCalibration() {
    _calibrationTimer?.cancel();
    _calibrationTimer = null;
    setState(() {
      _calibrating = false;
      _strikes.clear();
      _peakSinceFloor = 0;
      _aboveFloor = false;
    });
    _restartDetector(expected: {_target});
  }

  @override
  void dispose() {
    _calibrationTimer?.cancel();
    _refresh?.cancel();
    _sub?.cancel();
    _detector.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final score = _detector.lastScores[_target] ?? 0;
    final threshold = _detector.onThreshold;
    final sounding = _detector.sounding.contains(_target);
    return Scaffold(
      appBar: AppBar(
          title: const Text('Mic test'), backgroundColor: Colors.transparent),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 8),
          child: _error != null
              ? Center(
                  child: Text('Mic error: $_error',
                      style: const TextStyle(color: Colors.redAccent)))
              : ListView(
                  children: [
                    _calibrationSection(),
                    const Divider(height: 32, color: Colors.white24),
                    Text('Play the target note and watch the bars. '
                        'If the score bar rarely crosses the line, move the '
                        'phone closer or lower the mic sensitivity factor in '
                        'Settings (current: '
                        '${widget.settings.micFactor.toStringAsFixed(1)}).'),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final p in _targets)
                          ChoiceChip(
                            label: Text(widget.settings.noteName(p)),
                            selected: _target == p,
                            onSelected: _calibrating
                                ? null
                                : (_) => setState(() {
                                      _target = p;
                                      _detector.setExpected({p});
                                    }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    _bar('Mic level',
                        (_detector.lastRms * 8).clamp(0.0, 1.0), null),
                    const SizedBox(height: 12),
                    _bar(
                      'Note score (${score.toStringAsFixed(1)} / '
                      'needs ${threshold.toStringAsFixed(1)})',
                      (score / (threshold * 2)).clamp(0.0, 1.0),
                      0.5, // the threshold sits mid-bar
                      color: score >= threshold
                          ? Colors.greenAccent
                          : Colors.cyanAccent,
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        Icon(Icons.circle,
                            size: 14,
                            color: sounding
                                ? Colors.greenAccent
                                : Colors.white24),
                        const SizedBox(width: 8),
                        Text(sounding ? 'Sounding now' : 'Not sounding',
                            style: const TextStyle(color: Colors.white70)),
                        const Spacer(),
                        Text(_lastEvent,
                            style: TextStyle(
                                color: _lastEventColor,
                                fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _calibrationSection() {
    if (_calibrating) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Strike ${_strikes.length + 1} of $_calibrationStrikeCount…',
              style: const TextStyle(
                  fontWeight: FontWeight.w700, color: Colors.cyanAccent)),
          const SizedBox(height: 8),
          const Text(
            'Play middle C - the C nearest the middle of your keyboard - '
            '3 times, at your normal playing volume. Keep the phone where '
            'it sits when you practice.',
            style: TextStyle(color: Colors.white70),
          ),
          const SizedBox(height: 12),
          _bar('Strike strength', (_peakSinceFloor).clamp(0.0, 1.0), null,
              color: Colors.amberAccent),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: _cancelCalibration,
            child: const Text('Cancel'),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FilledButton.icon(
          onPressed: _startCalibration,
          icon: const Icon(Icons.tune),
          label: const Text('Calibrate'),
        ),
        if (_calibrationResult != null) ...[
          const SizedBox(height: 8),
          Text(_calibrationResult!,
              style: const TextStyle(color: Colors.greenAccent)),
        ],
      ],
    );
  }

  Widget _bar(String label, double value, double? marker, {Color? color}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(color: Colors.white60)),
        const SizedBox(height: 6),
        SizedBox(
          height: 18,
          child: LayoutBuilder(builder: (context, constraints) {
            return Stack(children: [
              Container(
                decoration: BoxDecoration(
                  color: Colors.white10,
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
              FractionallySizedBox(
                widthFactor: value,
                heightFactor: 1,
                child: Container(
                  decoration: BoxDecoration(
                    color: color ?? Colors.cyanAccent,
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
              ),
              if (marker != null)
                Positioned(
                  left: constraints.maxWidth * marker,
                  top: 0,
                  bottom: 0,
                  child: Container(width: 2, color: Colors.white70),
                ),
            ]);
          }),
        ),
      ],
    );
  }
}
