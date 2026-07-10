import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../engine/practice_engine.dart';
import '../input/mic_note_detector.dart';
import '../models/song.dart';
import '../settings.dart';
import 'falling_notes_view.dart';
import 'keyboard_layout.dart';
import 'piano_keyboard.dart';

/// Popped as the route result when a session's results screen is dismissed.
class PracticeResult {
  final int hits;
  final int total;
  final int wrongCount;

  const PracticeResult(this.hits, this.total, this.wrongCount);
}

class PracticePage extends StatefulWidget {
  final Song song;
  final int track;
  final PracticeMode mode;
  final Settings settings;

  PracticePage(
      {super.key,
      required this.song,
      required this.track,
      required this.mode,
      Settings? settings})
      : settings = settings ?? Settings();

  @override
  State<PracticePage> createState() => _PracticePageState();
}

class _PracticePageState extends State<PracticePage>
    with SingleTickerProviderStateMixin {
  late final PracticeEngine _engine;
  late final Ticker _ticker;
  Duration _lastElapsed = Duration.zero;
  AudioPool? _click;
  AudioPool? _clickAccent;

  @override
  void initState() {
    super.initState();
    _engine = PracticeEngine(
      song: widget.song,
      track: widget.track,
      mode: widget.mode,
      input: MicNoteDetector(
          sensitivity: widget.settings.micSensitivity.factor),
      octaveStrict: widget.settings.octaveStrict,
    );
    _engine.onBeat = (accent) => (accent ? _clickAccent : _click)?.start();
    _initMetronomeSounds();
    _ticker = createTicker(_onTick)..start();
    _engine.start();
  }

  Future<void> _initMetronomeSounds() async {
    final click =
        await AudioPool.createFromAsset(path: 'audio/click.wav', maxPlayers: 2);
    final accent = await AudioPool.createFromAsset(
        path: 'audio/click_accent.wav', maxPlayers: 2);
    if (!mounted) {
      // Page was closed before the assets finished decoding.
      click.dispose();
      accent.dispose();
      return;
    }
    _click = click;
    _clickAccent = accent;
  }

  void _onTick(Duration elapsed) {
    final delta = (elapsed - _lastElapsed).inMicroseconds / 1000.0;
    _lastElapsed = elapsed;
    _engine.tick(delta);
  }

  @override
  void dispose() {
    _ticker.dispose();
    _engine.dispose();
    _click?.dispose();
    _clickAccent?.dispose();
    super.dispose();
  }

  (int, int) _pitchRange() {
    var min = 127, max = 0;
    for (final n in _engine.notes) {
      if (n.pitch < min) min = n.pitch;
      if (n.pitch > max) max = n.pitch;
    }
    if (min > max) (min, max) = (60, 72); // empty track fallback

    switch (widget.settings.keyboard) {
      case KeyboardSize.auto:
        return (min, max);
      // Fixed sizes still widen if the song exceeds them, so no note is
      // ever off-keyboard.
      case KeyboardSize.k61: // C2..C7
        return (min < 36 ? min : 36, max > 96 ? max : 96);
      case KeyboardSize.k88: // A0..C8
        return (min < 21 ? min : 21, max > 108 ? max : 108);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (minPitch, maxPitch) = _pitchRange();
    return Scaffold(
      backgroundColor: const Color(0xFF0B1020),
      body: LayoutBuilder(builder: (context, constraints) {
        final layout = KeyboardLayout(
          minPitch: minPitch,
          maxPitch: maxPitch,
          width: constraints.maxWidth,
        );
        final keyboardHeight =
            (constraints.maxHeight * 0.30).clamp(120.0, 220.0);
        return ListenableBuilder(
          listenable: _engine,
          builder: (context, _) {
            return Stack(
              children: [
                Column(
                  children: [
                    Expanded(
                      child: FallingNotesView(
                        notes: _engine.notes,
                        noteStates: _engine.noteStates,
                        positionMs: _engine.positionMs,
                        layout: layout,
                        showNoteNames: widget.settings.showNoteNames,
                      ),
                    ),
                    SizedBox(
                      height: keyboardHeight,
                      width: constraints.maxWidth,
                      child: PianoKeyboard(
                        layout: layout,
                        expected: _engine.expectedPitches,
                        // Sustained notes stay lit for as long as the mic
                        // still hears them ringing.
                        pressed: _engine.pressedPitches
                            .union(_engine.soundingPitches),
                        wrong: _engine.wrongPitches,
                        octaveShift: widget.settings.octaveShift,
                      ),
                    ),
                  ],
                ),
                _hud(context),
                _heardIndicator(),
                if (_engine.finished) _results(context),
              ],
            );
          },
        );
      }),
    );
  }

  /// Big top-center readout of the last note heard by the mic: full opacity
  /// while a note is actively being detected, fading out after it stops.
  Widget _heardIndicator() {
    final heard = _engine.lastHeardPitch;
    if (heard == null) return const SizedBox.shrink();
    final heardAt = _engine.lastHeardAt;
    final active = heardAt != null &&
        DateTime.now().difference(heardAt).inMilliseconds < 500;
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: AnimatedOpacity(
            opacity: active ? 1.0 : 0.3,
            duration: const Duration(milliseconds: 250),
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.black45,
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: Colors.white12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.mic, size: 22, color: Colors.cyanAccent),
                  const SizedBox(width: 10),
                  Text(
                    widget.settings.noteName(heard),
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _hud(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close, color: Colors.white70),
            ),
            IconButton(
              onPressed: _engine.finished ? null : _engine.pauseResume,
              icon: Icon(
                  _engine.running ? Icons.pause : Icons.play_arrow,
                  color: Colors.white70),
            ),
            if (_engine.hasBeats)
              IconButton(
                tooltip: 'Metronome',
                onPressed: () =>
                    setState(() => _engine.metronomeOn = !_engine.metronomeOn),
                icon: Icon(Icons.timer_outlined,
                    color: _engine.metronomeOn
                        ? Colors.cyanAccent
                        : Colors.white30),
              ),
            IconButton(
              tooltip: _engine.loopEndMs != null
                  ? 'Clear loop'
                  : _engine.loopStartMs != null
                      ? 'Set loop end (B)'
                      : 'Set loop start (A)',
              onPressed: () => setState(_engine.toggleLoopPoint),
              icon: Icon(Icons.repeat,
                  color: _engine.loopEndMs != null
                      ? Colors.cyanAccent
                      : _engine.loopStartMs != null
                          ? Colors.amberAccent
                          : Colors.white30),
            ),
            TextButton(
              onPressed: () => setState(() {
                _engine.speed = switch (_engine.speed) {
                  1.0 => 0.5,
                  0.5 => 0.75,
                  _ => 1.0,
                };
              }),
              child: Text(
                '${(_engine.speed * 100).round()}%',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: _engine.speed == 1.0
                      ? Colors.white30
                      : Colors.cyanAccent,
                ),
              ),
            ),
            const Spacer(),
            if (widget.mode == PracticeMode.continuous) ...[
              _chip('${_engine.score}', Icons.stars),
              const SizedBox(width: 8),
              if (_engine.streak > 1)
                _chip('${_engine.streak}×', Icons.local_fire_department),
            ],
          ],
        ),
      ),
    );
  }

  Widget _chip(String text, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white10,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(children: [
        Icon(icon, size: 16, color: Colors.cyanAccent),
        const SizedBox(width: 6),
        Text(text, style: const TextStyle(fontWeight: FontWeight.w600)),
      ]),
    );
  }

  Widget _results(BuildContext context) {
    final total = _engine.notes.length;
    final accuracy = total == 0 ? 0 : (_engine.hits * 100 ~/ total);
    return Container(
      color: Colors.black54,
      alignment: Alignment.center,
      child: Card(
        color: const Color(0xFF16203A),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Song complete!',
                  style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 12),
              Text('$accuracy% · ${_engine.hits}/$total notes'
                  '${widget.mode == PracticeMode.continuous ? ' · ${_engine.score} pts · best streak ${_engine.bestStreak}' : ''}'),
              if (_engine.struggles.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  widget.mode == PracticeMode.continuous
                      ? 'Most missed'
                      : 'Took the most tries',
                  style: const TextStyle(color: Colors.white60, fontSize: 13),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final e in (_engine.struggles.entries.toList()
                          ..sort((a, b) => b.value.compareTo(a.value)))
                        .take(5))
                      Chip(
                        visualDensity: VisualDensity.compact,
                        backgroundColor: const Color(0xFF2A1E3F),
                        label: Text(
                            '${widget.settings.noteName(e.key)} ×${e.value}'),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 20),
              Row(mainAxisSize: MainAxisSize.min, children: [
                OutlinedButton(
                  onPressed: () => Navigator.of(context).pop(PracticeResult(
                    _engine.hits,
                    total,
                    _engine.struggles.values
                        .fold(0, (sum, count) => sum + count),
                  )),
                  child: const Text('Done'),
                ),
                const SizedBox(width: 12),
                FilledButton(
                  onPressed: () => Navigator.of(context).pushReplacement(
                    MaterialPageRoute(
                      builder: (_) => PracticePage(
                          song: widget.song,
                          track: widget.track,
                          mode: widget.mode,
                          settings: widget.settings),
                    ),
                  ),
                  child: const Text('Play again'),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}
