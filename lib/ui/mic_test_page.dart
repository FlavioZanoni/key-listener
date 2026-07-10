import 'dart:async';

import 'package:flutter/material.dart';

import '../input/mic_note_detector.dart';
import '../input/note_input.dart';
import '../settings.dart';

/// Live view of what the detector hears: mic level, the harmonic score of a
/// chosen target note vs. the detection threshold, and detected events.
/// Lets the user diagnose mic placement / sensitivity without guessing.
class MicTestPage extends StatefulWidget {
  final Settings settings;

  const MicTestPage({super.key, required this.settings});

  @override
  State<MicTestPage> createState() => _MicTestPageState();
}

class _MicTestPageState extends State<MicTestPage> {
  late final MicNoteDetector _detector;
  StreamSubscription<DetectedNote>? _sub;
  Timer? _refresh;
  int _target = 60;
  String _lastEvent = '—';
  Color _lastEventColor = Colors.white38;
  String? _error;

  static const _targets = [48, 55, 60, 64, 67, 72];

  @override
  void initState() {
    super.initState();
    _detector = MicNoteDetector(
        sensitivity: widget.settings.micSensitivity.factor);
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
    _refresh = Timer.periodic(
        const Duration(milliseconds: 100), (_) => setState(() {}));
  }

  @override
  void dispose() {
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
                    Text('Play the target note and watch the bars. '
                        'If the score bar rarely crosses the line, move the '
                        'phone closer or raise mic sensitivity in Settings '
                        '(current: ${widget.settings.micSensitivity.name}).'),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final p in _targets)
                          ChoiceChip(
                            label: Text(widget.settings.noteName(p)),
                            selected: _target == p,
                            onSelected: (_) => setState(() {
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
