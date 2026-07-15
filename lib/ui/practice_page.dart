import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../audio/midi_synth.dart';
import '../engine/practice_engine.dart';
import '../input/auto_note_input.dart';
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

  /// Per-session override of the octave-strict setting (used by lessons that
  /// specifically teach octaves); null falls back to [Settings.octaveStrict].
  final bool? octaveStrict;

  PracticePage(
      {super.key,
      required this.song,
      required this.track,
      required this.mode,
      this.octaveStrict,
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

  /// Sounding notes we started: (endMs, program, pitch), released when the
  /// clock passes their end (or on rewind/dispose).
  final List<(int, int, int)> _activeNotes = [];
  late final Map<int, int> _trackPrograms = {
    for (final t in widget.song.tracks) t.index: t.program
  };

  /// Non-practiced tracks (the "other hand"), sorted by startMs: sounded as
  /// accompaniment when enabled, never shown - extra falling notes read as
  /// distracting clutter, not context.
  late final List<NoteEvent> _otherNotes;

  /// The song's other instruments play by default - the piece should sound
  /// like the piece (user's explicit call). With the mic live this costs
  /// detection accuracy (speaker audio buries the player's piano; measured
  /// as zero events under a dense ring), mitigated by the quieter mix and
  /// the expected-pitch-class skip below - and moot over USB MIDI.
  bool _accompany = true;
  int _otherCursor = 0; // next _otherNotes entry to sound
  int _ownCursor = 0; // next practiced note to sound (listen mode)
  double _lastAutoPos = double.negativeInfinity;

  late final AutoNoteInput _input;

  @override
  void initState() {
    super.initState();
    _input = AutoNoteInput(
      micSensitivity: widget.settings.micFactor,
      midiEnabled: widget.settings.useMidi,
    );
    // Fixed keyboard sizes fold unreachable practiced notes into range
    // instead of widening the keyboard past its real key count.
    final song = switch (widget.settings.keyboard) {
      KeyboardSize.auto => widget.song,
      KeyboardSize.k61 => widget.song.foldTrackIntoRange(widget.track, 36, 96),
      KeyboardSize.k88 => widget.song.foldTrackIntoRange(widget.track, 21, 108),
    };
    _engine = PracticeEngine(
      song: song,
      track: widget.track,
      mode: widget.mode,
      input: _input,
      octaveStrict: widget.octaveStrict ?? widget.settings.octaveStrict,
    );
    _otherNotes = [
      for (final n in widget.song.notes)
        if (n.track != widget.track) n
    ];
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

  double _prevPosMs = double.negativeInfinity;
  DateTime _posChangedAt = DateTime.now();
  bool _wasMidi = false;

  void _onTick(Duration elapsed) {
    final delta = (elapsed - _lastElapsed).inMicroseconds / 1000.0;
    _lastElapsed = elapsed;
    if (_input.midiActive != _wasMidi) {
      _wasMidi = _input.midiActive;
      _toast(_wasMidi
          ? 'MIDI keyboard connected: ${_input.midiDeviceName ?? 'USB MIDI'}'
          : 'MIDI keyboard disconnected - using the microphone');
    }
    _engine.tick(delta);
    if (_engine.positionMs != _prevPosMs) {
      _prevPosMs = _engine.positionMs;
      _posChangedAt = DateTime.now();
    }
    _autoPlay();
  }

  /// Wait mode has been frozen on the same notes for a while: the player is
  /// stuck - time to show diagnostics instead of silence.
  bool get _stuck =>
      widget.mode == PracticeMode.wait &&
      _engine.running &&
      !_engine.finished &&
      !_engine.listen &&
      _engine.expectedPitches.isNotEmpty &&
      DateTime.now().difference(_posChangedAt).inSeconds >= 5;

  /// Sounds app-played notes as they cross the hit line - the other tracks
  /// as accompaniment, and (in listen mode) the practiced track itself -
  /// through the soundfont synth with each track's real instrument,
  /// velocity, and duration.
  void _autoPlay() {
    final pos = _engine.positionMs;
    if (pos < _lastAutoPos) {
      // Rewound (A–B loop / replay): rewind the cursors, silence the rest.
      _otherCursor = _rewound(_otherNotes, pos);
      _ownCursor = _rewound(_engine.notes, pos);
      _releaseAllNotes();
    }
    _lastAutoPos = pos;
    final active = _engine.running && !_engine.finished;

    // Release notes whose written duration has elapsed.
    _activeNotes.removeWhere((a) {
      if (a.$1 > pos) return false;
      MidiSynth.instance.noteOff(a.$2, a.$3);
      return true;
    });

    // ponytail: with the mic live, accompaniment sharing a pitch class
    // with an expected note is skipped - our own speaker audio would
    // satisfy the detector's harmonic check. Echo cancellation would be
    // the real fix. MIDI input and listen mode have no such conflict, so
    // there the music plays complete.
    final micLive = !_input.midiActive;
    final expectedClasses = micLive && !_engine.listen
        ? {for (final p in _engine.expectedPitches) p % 12}
        : const <int>{};

    while (_otherCursor < _otherNotes.length &&
        _otherNotes[_otherCursor].startMs <= pos) {
      final n = _otherNotes[_otherCursor++];
      // Listen mode always plays the full arrangement, toggle or not.
      if (active &&
          (_accompany || _engine.listen) &&
          !expectedClasses.contains(n.pitch % 12)) {
        _sound(n, quiet: micLive && !_engine.listen);
      }
    }

    while (_ownCursor < _engine.notes.length &&
        _engine.notes[_ownCursor].startMs <= pos) {
      final n = _engine.notes[_ownCursor++];
      if (active && _engine.listen) _sound(n);
    }
  }

  void _sound(NoteEvent n, {bool quiet = false}) {
    final program = _trackPrograms[n.track] ?? 0;
    // Quiet: don't bury the player's piano in the mic signal - the phone
    // plays and listens at once.
    final velocity = quiet ? (n.velocity * 0.6).round() : n.velocity;
    MidiSynth.instance.noteOn(program, n.pitch, velocity);
    if (!_input.midiActive) _engine.noteAutoPlayed(n.pitch);
    _activeNotes.add((n.endMs, program, n.pitch));
  }

  void _releaseAllNotes() {
    for (final a in _activeNotes) {
      MidiSynth.instance.noteOff(a.$2, a.$3);
    }
    _activeNotes.clear();
  }

  /// First index of [list] with `startMs >= pos` (lists sorted by startMs).
  static int _rewound(List<NoteEvent> list, double pos) {
    var lo = 0, hi = list.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (list[mid].startMs < pos) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _engine.dispose();
    _click?.dispose();
    _clickAccent?.dispose();
    _releaseAllNotes();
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
      // Fixed sizes are exact: the practiced track was folded into range at
      // load, so nothing lands off-keyboard.
      case KeyboardSize.k61: // C2..C7
        return (36, 96);
      case KeyboardSize.k88: // A0..C8
        return (21, 108);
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
                if (_stuck) _stuckPanel() else _almostHint(),
                if (_engine.positionMs < 0 && _engine.running) _countIn(),
                if (_engine.finished) _results(context),
              ],
            );
          },
        );
      }),
    );
  }

  /// Count-in: big seconds countdown while the lead-in elapses, so the
  /// start doesn't catch the player mid-shuffle.
  Widget _countIn() {
    final secs = (-_engine.positionMs / 1000).ceil();
    return IgnorePointer(
      child: Center(
        child: Text(
          '$secs',
          style: const TextStyle(
            fontSize: 120,
            fontWeight: FontWeight.w800,
            color: Colors.white24,
          ),
        ),
      ),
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

  /// Flowkey-style section practice: a sheet with a piano-roll overview of
  /// the practiced track and a range selector; the chosen section loops
  /// until cleared.
  Future<void> _openSectionPicker() async {
    final durationMs = _engine.notes.isEmpty
        ? 0.0
        : _engine.notes.last.endMs.toDouble();
    if (durationMs <= 0) return;
    final result = await showModalBottomSheet<(double, double)>(
      context: context,
      backgroundColor: const Color(0xFF16203A),
      isScrollControlled: true,
      builder: (context) => _SectionPicker(
        notes: _engine.notes,
        durationMs: durationMs,
        initial: _engine.loopEndMs != null
            ? RangeValues(_engine.loopStartMs!, _engine.loopEndMs!)
            : RangeValues(0, durationMs),
        hasLoop: _engine.loopEndMs != null,
      ),
    );
    if (result == null || !mounted) return;
    final (a, b) = result;
    if (a < 0) {
      setState(_engine.clearLoop);
      _toast('Loop cleared - playing the whole song');
    } else {
      setState(() => _engine.setLoop(a, b));
      _toast('Practicing ${_mmss(a)} to ${_mmss(b)} on repeat');
    }
  }

  static String _mmss(double ms) {
    final s = (ms / 1000).round();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  /// Brief confirmation of what a HUD toggle just did - the icons alone
  /// aren't self-explanatory for new users.
  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message, textAlign: TextAlign.center),
        duration: const Duration(milliseconds: 1500),
        behavior: SnackBarBehavior.floating,
        width: 320,
      ));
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
            IconButton(
              tooltip: 'Restart',
              onPressed: _restart,
              icon: const Icon(Icons.replay, color: Colors.white70),
            ),
            if (_engine.hasBeats)
              IconButton(
                tooltip: 'Metronome',
                onPressed: () {
                  setState(() => _engine.metronomeOn = !_engine.metronomeOn);
                  _toast(_engine.metronomeOn
                      ? 'Metronome on'
                      : 'Metronome off');
                },
                icon: Icon(Icons.timer_outlined,
                    color: _engine.metronomeOn
                        ? Colors.cyanAccent
                        : Colors.white30),
              ),
            IconButton(
              tooltip: 'Listen (the app plays the song)',
              onPressed: () {
                setState(() {
                  _engine.setListen(!_engine.listen);
                });
                _toast(_engine.listen
                    ? 'Listen mode - the app plays the song'
                    : 'Your turn - restarting from the top');
              },
              icon: Icon(Icons.headphones,
                  color:
                      _engine.listen ? Colors.cyanAccent : Colors.white30),
            ),
            if (_otherNotes.isNotEmpty)
              IconButton(
                tooltip: 'Play the other instruments',
                onPressed: () {
                  setState(() => _accompany = !_accompany);
                  _toast(_accompany
                      ? 'Other instruments on'
                      : 'Other instruments off');
                },
                icon: Icon(Icons.piano,
                    color: _accompany ? Colors.cyanAccent : Colors.white30),
              ),
            IconButton(
              tooltip: 'Practice a section on repeat',
              onPressed: _openSectionPicker,
              icon: Icon(Icons.repeat,
                  color: _engine.loopEndMs != null
                      ? Colors.cyanAccent
                      : Colors.white30),
            ),
            TextButton(
              onPressed: () {
                setState(() {
                  _engine.speed = switch (_engine.speed) {
                    1.0 => 0.5,
                    0.5 => 0.75,
                    _ => 1.0,
                  };
                });
                _toast('Speed ${(_engine.speed * 100).round()}%');
              },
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
            _inputChip(),
            const SizedBox(width: 8),
            if (widget.mode == PracticeMode.continuous) ...[
              if (_gradeFlash() case final flash?) ...[
                flash,
                const SizedBox(width: 8),
              ],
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

  /// Shown when the mic is picking the expected note up at just under the
  /// detection threshold. Without this, a slightly-too-strict threshold is
  /// indistinguishable from a dead mic: the blind pitch display mutes
  /// expected notes (to avoid duplicate events), so near-miss playing
  /// produces no feedback anywhere.
  Widget _almostHint() {
    final detector = _input.micDetector;
    if (detector == null ||
        widget.mode != PracticeMode.wait ||
        _engine.listen ||
        !_engine.running ||
        _engine.finished ||
        _engine.expectedPitches.isEmpty) {
      return const SizedBox.shrink();
    }
    var best = 0.0;
    for (final s in detector.lastScores.values) {
      if (s > best) best = s;
    }
    final ratio = best / detector.onThreshold;
    // Broadband room noise scores ~1/3 of the default threshold; only show
    // for genuinely-almost signals.
    if (ratio < 0.55 || ratio >= 1.0) return const SizedBox.shrink();
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          // Just below the heard-note indicator pill.
          padding: const EdgeInsets.only(top: 58),
          child: Text(
            'Almost heard you - play firmer, or recalibrate in Settings',
            style: TextStyle(
                color: Colors.amberAccent.withValues(alpha: 0.9),
                fontSize: 13),
          ),
        ),
      ),
    );
  }

  /// Diagnostics shown after being frozen on the same notes for a while:
  /// what the game wants, what the mic hears, and how strong the signal is
  /// relative to the trigger - plus an escape hatch. Turns "it's stuck and
  /// silent" into something the player (and a bug report) can act on.
  Widget _stuckPanel() {
    final expected = _engine.expectedPitches.toList()..sort();
    final expectedNames =
        expected.map(widget.settings.noteName).join(' + ');
    final strict = _engine.octaveStrict;

    final heard = _engine.lastHeardPitch;
    final heardAt = _engine.lastHeardAt;
    final heardAge =
        heardAt == null ? null : DateTime.now().difference(heardAt).inSeconds;
    final heardLine = heard == null
        ? 'Mic has heard: nothing yet'
        : 'Mic last heard: ${widget.settings.noteName(heard)}'
            '${heardAge != null && heardAge >= 1 ? ' (${heardAge}s ago)' : ''}';

    final detector = _input.micDetector;
    final String signalLine;
    if (detector != null) {
      var best = 0.0;
      for (final s in detector.lastScores.values) {
        if (s > best) best = s;
      }
      final pct =
          (best / detector.onThreshold * 100).clamp(0, 999).round();
      signalLine = '$heardLine · signal $pct% of trigger';
    } else {
      final device = _input.midiDeviceName;
      signalLine = device != null
          ? '$heardLine · MIDI: $device'
          : 'MIDI: no keyboard found - check the USB cable';
    }

    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.only(top: 58),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.black54,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.amberAccent.withValues(alpha: 0.4)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Waiting for: $expectedNames'
                  '${strict ? '  (exact octave required)' : ''}',
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  signalLine,
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
                TextButton(
                  onPressed: () {
                    _engine.skipDue();
                    _posChangedAt = DateTime.now();
                  },
                  child: const Text('Skip this note'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Full session reset: same song, track, mode, and settings.
  void _restart() {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => PracticePage(
            song: widget.song,
            track: widget.track,
            mode: widget.mode,
            octaveStrict: widget.octaveStrict,
            settings: widget.settings),
      ),
    );
  }

  /// Brief "Perfect / Good / Off time" flash after each judged hit.
  Widget? _gradeFlash() {
    final grade = _engine.lastGrade;
    final at = _engine.lastGradeAt;
    if (grade == null ||
        at == null ||
        DateTime.now().difference(at).inMilliseconds > 800) {
      return null;
    }
    final (label, color) = switch (grade) {
      HitGrade.perfect => ('Perfect', Colors.cyanAccent),
      HitGrade.good => ('Good', Colors.greenAccent),
      HitGrade.ok => ('Off time', Colors.amberAccent),
    };
    return Text(label,
        style: TextStyle(fontWeight: FontWeight.w700, color: color));
  }

  /// Always-visible input status: MIDI (cyan) when the USB keyboard is
  /// connected, Mic (grey) otherwise - so you know the cable works without
  /// having to play something first. Tap for the device name.
  Widget _inputChip() {
    final midi = _input.midiActive;
    return Tooltip(
      message: midi
          ? 'Keyboard connected: ${_input.midiDeviceName ?? 'USB MIDI'}'
          : 'No USB keyboard found - listening through the microphone',
      triggerMode: TooltipTriggerMode.tap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white10,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(children: [
          Icon(midi ? Icons.usb : Icons.mic,
              size: 16, color: midi ? Colors.cyanAccent : Colors.white38),
          const SizedBox(width: 6),
          Text(midi ? 'MIDI' : 'Mic',
              style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: midi ? Colors.cyanAccent : Colors.white38)),
        ]),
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

  /// Mode-appropriate summary line: continuous is scored against the clock,
  /// wait mode can't miss (the clock waits) so accuracy would always read
  /// 100% - report stumbles instead. Listen mode reports nothing.
  String _summaryLine() {
    final total = _engine.notes.length;
    if (_engine.listen) return 'That was the whole piece - now you play it!';
    if (widget.mode == PracticeMode.continuous) {
      final accuracy = total == 0 ? 0 : (_engine.hits * 100 ~/ total);
      return '$accuracy% · ${_engine.hits}/$total notes'
          ' · ${_engine.score} pts · best streak ${_engine.bestStreak}';
    }
    final stumbles =
        _engine.struggles.values.fold(0, (sum, count) => sum + count);
    return stumbles == 0
        ? 'All $total notes · flawless!'
        : 'All $total notes · $stumbles stumble${stumbles == 1 ? '' : 's'}';
  }

  String? _gradeLine() {
    if (widget.mode != PracticeMode.continuous ||
        _engine.listen ||
        _engine.gradeCounts.isEmpty) {
      return null;
    }
    int n(HitGrade g) => _engine.gradeCounts[g] ?? 0;
    return '${n(HitGrade.perfect)} perfect · ${n(HitGrade.good)} good'
        ' · ${n(HitGrade.ok)} off time';
  }

  Widget _results(BuildContext context) {
    final total = _engine.notes.length;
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
              Text(_summaryLine()),
              if (_gradeLine() case final line?) ...[
                const SizedBox(height: 6),
                Text(line,
                    style:
                        const TextStyle(color: Colors.white60, fontSize: 13)),
              ],
              if (!_engine.listen && _engine.struggles.isNotEmpty) ...[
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
                  onPressed: _restart,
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

/// Bottom sheet for picking a song section to loop: a piano-roll overview
/// of the practiced track with a range slider underneath. Pops with the
/// chosen (startMs, endMs), with (-1, -1) meaning "clear the loop", or
/// null on cancel.
class _SectionPicker extends StatefulWidget {
  final List<NoteEvent> notes;
  final double durationMs;
  final RangeValues initial;
  final bool hasLoop;

  const _SectionPicker({
    required this.notes,
    required this.durationMs,
    required this.initial,
    required this.hasLoop,
  });

  @override
  State<_SectionPicker> createState() => _SectionPickerState();
}

class _SectionPickerState extends State<_SectionPicker> {
  static const double _minSectionMs = 2000;

  late RangeValues _range = widget.initial;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Practice a section on repeat',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 2),
            const Text(
              'Drag the handles around the part you want to learn',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 90,
              width: double.infinity,
              child: CustomPaint(
                painter: _MiniRollPainter(
                  notes: widget.notes,
                  durationMs: widget.durationMs,
                  range: _range,
                ),
              ),
            ),
            RangeSlider(
              values: _range,
              min: 0,
              max: widget.durationMs,
              activeColor: Colors.cyanAccent,
              labels: RangeLabels(_PracticePageState._mmss(_range.start),
                  _PracticePageState._mmss(_range.end)),
              onChanged: (v) => setState(() {
                if (v.end - v.start >= _minSectionMs) _range = v;
              }),
            ),
            Row(
              children: [
                if (widget.hasLoop)
                  TextButton(
                    onPressed: () =>
                        Navigator.of(context).pop((-1.0, -1.0)),
                    child: const Text('Remove loop'),
                  ),
                const Spacer(),
                Text(
                  '${_PracticePageState._mmss(_range.start)} to '
                  '${_PracticePageState._mmss(_range.end)}',
                  style:
                      const TextStyle(fontSize: 12, color: Colors.white54),
                ),
                const SizedBox(width: 16),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => Navigator.of(context)
                      .pop((_range.start, _range.end)),
                  child: const Text('Loop this part'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Whole-song piano roll of the practiced track: time left to right, pitch
/// bottom to top, with everything outside the selected range dimmed.
class _MiniRollPainter extends CustomPainter {
  final List<NoteEvent> notes;
  final double durationMs;
  final RangeValues range;

  _MiniRollPainter({
    required this.notes,
    required this.durationMs,
    required this.range,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (durationMs <= 0 || notes.isEmpty) return;

    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6)),
      Paint()..color = const Color(0xFF0B1020),
    );

    var minPitch = 127, maxPitch = 0;
    for (final n in notes) {
      if (n.pitch < minPitch) minPitch = n.pitch;
      if (n.pitch > maxPitch) maxPitch = n.pitch;
    }
    final span = (maxPitch - minPitch + 1).clamp(12, 128);
    final rowH = size.height / span;
    final pxPerMs = size.width / durationMs;

    final notePaint = Paint()..color = Colors.cyanAccent;
    for (final n in notes) {
      canvas.drawRect(
        Rect.fromLTWH(
          n.startMs * pxPerMs,
          size.height - (n.pitch - minPitch + 1) * rowH,
          (n.durationMs * pxPerMs).clamp(1.5, size.width),
          rowH.clamp(1.5, 6.0),
        ),
        notePaint,
      );
    }

    // Dim everything outside the selection, then edge lines on it.
    final dim = Paint()..color = Colors.black.withValues(alpha: 0.65);
    final startX = range.start * pxPerMs;
    final endX = range.end * pxPerMs;
    canvas.drawRect(Rect.fromLTRB(0, 0, startX, size.height), dim);
    canvas.drawRect(Rect.fromLTRB(endX, 0, size.width, size.height), dim);
    final edge = Paint()
      ..color = Colors.cyanAccent
      ..strokeWidth = 2;
    canvas.drawLine(Offset(startX, 0), Offset(startX, size.height), edge);
    canvas.drawLine(Offset(endX, 0), Offset(endX, size.height), edge);
  }

  @override
  bool shouldRepaint(covariant _MiniRollPainter old) =>
      old.range != range ||
      old.durationMs != durationMs ||
      !identical(old.notes, notes);
}
