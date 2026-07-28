import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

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

  /// The practiced track. When the song has separate hand tracks this is the
  /// right hand.
  final int track;

  /// The left-hand track for songs that split the hands across two tracks,
  /// null for ordinary single-track songs. Fixed at song select; [hands] is
  /// what changes during a session.
  final int? leftTrack;

  /// Which hand(s) are currently being practiced. Ignored when [leftTrack]
  /// is null, since there is only one hand to play.
  final Hands hands;

  final PracticeMode mode;
  final Settings settings;

  /// Per-session override of the octave-strict setting (used by lessons that
  /// specifically teach octaves); null falls back to [Settings.octaveStrict].
  final bool? octaveStrict;

  PracticePage(
      {super.key,
      required this.song,
      required this.track,
      this.leftTrack,
      this.hands = Hands.both,
      required this.mode,
      this.octaveStrict,
      Settings? settings})
      : settings = settings ?? Settings();

  /// The tracks actually being practiced right now, i.e. drawn as falling
  /// notes and judged. Everything else in the song becomes accompaniment.
  Set<int> get practicedTracks {
    final left = leftTrack;
    if (left == null) return {track};
    return switch (hands) {
      Hands.left => {left},
      Hands.right => {track},
      Hands.both => {track, left},
    };
  }

  /// The hand track the player deselected, or null when both hands (or a
  /// single-track song) are in play. It is accompaniment like any other
  /// unplayed track, so it still backs you while you practice the other
  /// hand, but listen mode leaves it out: picking one hand means you want
  /// to hear that hand on its own.
  int? get deselectedHand {
    final left = leftTrack;
    if (left == null) return null;
    return switch (hands) {
      Hands.left => track,
      Hands.right => left,
      Hands.both => null,
    };
  }

  @override
  State<PracticePage> createState() => _PracticePageState();
}

class _PracticePageState extends State<PracticePage>
    with SingleTickerProviderStateMixin {
  late final PracticeEngine _engine;
  late final Ticker _ticker;
  Duration _lastElapsed = Duration.zero;

  /// Sounding notes we started: (endMs, program, pitch, isPracticed).
  /// Released when the clock passes their end (or on rewind/dispose).
  /// Carries whether the note is from a practiced track or accompaniment,
  /// so listen mode can light the keyboard from practiced notes only.
  final List<(int, int, int, bool)> _activeNotes = [];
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
      KeyboardSize.k61 => widget.song.foldTracksIntoRange(widget.practicedTracks, 36, 96),
      KeyboardSize.k88 => widget.song.foldTracksIntoRange(widget.practicedTracks, 21, 108),
    };
    _engine = PracticeEngine(
      song: song,
      tracks: widget.practicedTracks,
      mode: widget.mode,
      input: _input,
      octaveStrict: widget.octaveStrict ?? widget.settings.octaveStrict,
    );
    // Every track not currently practiced, sorted by startMs - sounded as
    // accompaniment when enabled, never drawn (would clutter the practice track).
    _otherNotes = [
      for (final n in widget.song.notes)
        if (!widget.practicedTracks.contains(n.track)) n
    ];
    // Metronome: GM woodblock through the already-loaded soundfont
    // (high on the bar's first beat, low otherwise).
    _engine.onBeat = (accent) => MidiSynth.instance
        .percussion(accent ? 76 : 77, velocity: accent ? 127 : 100);
    _ticker = createTicker(_onTick)..start();
    _engine.start();
    _keepAwake(true);
  }

  /// Holds the display on for the whole session. Both hands are on the
  /// piano, so nothing touches the screen and Android's timeout would
  /// otherwise black it out mid-song.
  // ponytail: held for the session rather than released on pause. Pausing
  // and walking away leaves the screen lit until you back out, which costs
  // battery but never costs you the song.
  void _keepAwake(bool on) {
    const channel = MethodChannel('key_listener/screen');
    // Unsupported host (tests, desktop): a screen that dims is not worth
    // failing a practice session over.
    channel.invokeMethod<void>('keepAwake', on).catchError((_) {});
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
      // Rewound (A-B loop / replay): rewind the cursors, silence the rest.
      _otherCursor = _rewound(_otherNotes, pos);
      _ownCursor = _rewound(_engine.notes, pos);
      _releaseAllNotes();
    }
    _lastAutoPos = pos;
    final active = _engine.running && !_engine.finished;

    // Release notes whose written duration has elapsed, or when paused.
    _activeNotes.removeWhere((a) {
      if (a.$1 > pos && active) return false;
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
      // Listen mode plays the full arrangement, toggle or not, with one
      // exception: the hand you deselected stays silent. Picking a single
      // hand means you want to hear that hand on its own, so playing the
      // other one back at you defeats the point.
      final audible = _engine.listen
          ? n.track != widget.deselectedHand
          : _accompany;
      if (active &&
          audible &&
          !expectedClasses.contains(n.pitch % 12)) {
        _sound(n, quiet: micLive && !_engine.listen);
      }
    }

    while (_ownCursor < _engine.notes.length &&
        _engine.notes[_ownCursor].startMs <= pos) {
      final n = _engine.notes[_ownCursor++];
      if (active && _engine.listen) _sound(n, isPracticed: true);
    }
  }

  void _sound(NoteEvent n, {bool quiet = false, bool isPracticed = false}) {
    final program = _trackPrograms[n.track] ?? 0;
    // Quiet: don't bury the player's piano in the mic signal - the phone
    // plays and listens at once.
    final velocity = quiet ? (n.velocity * 0.6).round() : n.velocity;
    MidiSynth.instance.noteOn(program, n.pitch, velocity);
    if (!_input.midiActive) _engine.noteAutoPlayed(n.pitch);
    _activeNotes.add((n.endMs, program, n.pitch, isPracticed));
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
    _keepAwake(false);
    _ticker.dispose();
    _engine.dispose();
    _releaseAllNotes();
    super.dispose();
  }

  /// Compute which pitches should light the keyboard.
  /// In listen mode, light only practiced notes from the app's playback.
  /// Outside listen mode, light player input and microphone sustain feedback.
  Set<int> _litPitches() {
    if (_engine.listen) {
      // Light only notes the app is actively sounding from the practiced track.
      return {for (final a in _activeNotes) if (a.$4) a.$3};
    }
    // Normal mode: player input plus sustain feedback from the microphone.
    return _engine.pressedPitches.union(_engine.soundingPitches);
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
                        leftTracks: widget.leftTrack != null ? {widget.leftTrack!} : const {},
                        beats: widget.song.beats,
                      ),
                    ),
                    SizedBox(
                      height: keyboardHeight,
                      width: constraints.maxWidth,
                      child: PianoKeyboard(
                        layout: layout,
                        expected: _engine.expectedPitches,
                        pressed: _litPitches(),
                        wrong: _engine.wrongPitches,
                        octaveShift: widget.settings.octaveShift,
                      ),
                    ),
                  ],
                ),
                _hud(context),
                _inputErrorBanner(),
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

  /// Input startup error: microphone permission denied or hardware failure.
  /// Non-blocking banner suggesting Settings mic test or USB MIDI cable.
  Widget _inputErrorBanner() {
    final error = _engine.inputError;
    if (error == null) return const SizedBox.shrink();
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 12),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.amberAccent.withValues(alpha: 0.4)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.warning_amber, color: Colors.amberAccent, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Microphone could not start',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Try checking microphone permission in Settings or connect a USB MIDI keyboard',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white60,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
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
            if (widget.leftTrack != null) _handSelector(),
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
            IconButton(
              onPressed: () => _openSettingsSheet(context),
              icon: const Icon(Icons.tune, color: Colors.white70),
            ),
          ],
        ),
      ),
    );
  }

  static String _handLabel(Hands h) => switch (h) {
        Hands.left => 'Left hand',
        Hands.right => 'Right hand',
        Hands.both => 'Both hands',
      };

  /// Which hand(s) to practice, for songs whose hands live on two tracks.
  /// Carries its current value as text: this row is exactly where the
  /// "I can't remember what the icons do" complaint came from, and the
  /// selector is useless if you can't see which hand you are on.
  Widget _handSelector() {
    return PopupMenuButton<Hands>(
      tooltip: 'Which hand to practice',
      onSelected: (hand) {
        if (hand == widget.hands) return; // no-op: don't restart for nothing
        _toast('${_handLabel(hand)} - restarting from the top');
        _restart(newHands: hand);
      },
      itemBuilder: (context) => [
        for (final h in Hands.values)
          CheckedPopupMenuItem(
            value: h,
            checked: widget.hands == h,
            child: Text(_handLabel(h)),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.back_hand, color: Colors.white70, size: 20),
          const SizedBox(width: 6),
          Text(
            _handLabel(widget.hands),
            style: const TextStyle(
                color: Colors.white70, fontWeight: FontWeight.w600),
          ),
          const Icon(Icons.arrow_drop_down, color: Colors.white38, size: 20),
        ]),
      ),
    );
  }

  /// Settings bottom sheet with metronome, listen, other instruments, loop
  /// section, and speed controls. Opening pauses the session if running, and
  /// closing resumes it only if it was running before. Restart lives in the
  /// top bar instead: it is a one-tap action, not a setting.
  Future<void> _openSettingsSheet(BuildContext context) async {
    final wasRunning = _engine.running;
    if (wasRunning) _engine.pauseResume();

    await showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF16203A),
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => sheetInsets(
          context,
          // Landscape leaves very little height, so the rows scroll rather
          // than overflow, and the sheet never swallows the whole screen.
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.85,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(8, 14, 8, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Practice settings',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  if (_engine.hasBeats)
                    _settingsToggleRow(
                      icon: Icons.timer_outlined,
                      title: 'Metronome',
                      subtitle: 'Play a click track with the song',
                      value: _engine.metronomeOn,
                      onChanged: (val) {
                        setSheetState(() {
                          _engine.metronomeOn = val;
                          setState(() {});
                        });
                        _toast(val ? 'Metronome on' : 'Metronome off');
                      },
                    ),
                  _settingsToggleRow(
                    icon: Icons.headphones,
                    title: 'Listen',
                    subtitle:
                        'Let the app play the song while you follow along',
                    value: _engine.listen,
                    onChanged: (val) {
                      setSheetState(() {
                        _engine.setListen(val);
                        setState(() {});
                      });
                      _toast(val
                          ? 'Listen mode - the app plays the song'
                          : 'Your turn - restarting from the top');
                    },
                  ),
                  if (_otherNotes.isNotEmpty)
                    _settingsToggleRow(
                      icon: Icons.piano,
                      title: 'Other instruments',
                      subtitle: 'Play accompaniment with your practice notes',
                      value: _accompany,
                      onChanged: (val) {
                        setSheetState(() {
                          _accompany = val;
                          setState(() {});
                        });
                        _toast(val
                            ? 'Other instruments on'
                            : 'Other instruments off');
                      },
                    ),
                  _settingsRow(
                    icon: Icons.repeat,
                    title: 'Practice a section',
                    subtitle: 'Loop a part of the song to repeat it',
                    trailing: _engine.loopEndMs != null
                        ? Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.cyanAccent.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Text(
                              'Active',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.cyanAccent,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          )
                        : null,
                    onTap: () {
                      Navigator.pop(context);
                      _openSectionPicker();
                    },
                  ),
                  _settingsSpeedRow(),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (wasRunning && mounted) _engine.pauseResume();
  }

  Widget _settingsRow({
    required IconData icon,
    required String title,
    required String subtitle,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          // Row-level padding rather than sheet-level, so the tap ripple
          // reaches the edges instead of stopping short of them.
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          child: Row(
            children: [
              Icon(icon, size: 24, color: Colors.cyanAccent),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.white60,
                      ),
                    ),
                  ],
                ),
              ),
              // ignore: use_null_aware_elements
              if (trailing != null) trailing,
            ],
          ),
        ),
      ),
    );
  }

  Widget _settingsToggleRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return _settingsRow(
      icon: icon,
      title: title,
      subtitle: subtitle,
      trailing: Switch(
        value: value,
        onChanged: onChanged,
        activeThumbColor: Colors.cyanAccent,
        inactiveThumbColor: Colors.white30,
        inactiveTrackColor: Colors.white10,
      ),
    );
  }

  Widget _settingsSpeedRow() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.speed, size: 24, color: Colors.cyanAccent),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Speed',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 2),
                    const Text(
                      'Practice at a slower tempo to build muscle memory',
                      style: TextStyle(
                        fontSize: 12,
                        color: Colors.white60,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              for (final speed in [0.5, 0.75, 1.0])
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: TextButton(
                    onPressed: () {
                      setState(() => _engine.speed = speed);
                      _toast('Speed ${(speed * 100).round()}%');
                    },
                    style: TextButton.styleFrom(
                      backgroundColor: _engine.speed == speed
                          ? Colors.cyanAccent.withValues(alpha: 0.2)
                          : Colors.white10,
                      foregroundColor: _engine.speed == speed
                          ? Colors.cyanAccent
                          : Colors.white70,
                    ),
                    child: Text('${(speed * 100).round()}%'),
                  ),
                ),
            ],
          ),
        ],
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
    final strict = _engine.strictOctave;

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
  void _restart({Hands? newHands}) {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => PracticePage(
            song: widget.song,
            track: widget.track,
            leftTrack: widget.leftTrack,
            hands: newHands ?? widget.hands,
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
/// Keeps a bottom sheet clear of the system insets without going lopsided.
/// A plain SafeArea in landscape pads only the side the display cutout is on,
/// which reads as a fat border down one edge with the content nearly touching
/// the other. Both sides take the larger inset instead, so it stays centred.
@visibleForTesting
Widget sheetInsets(BuildContext context, {required Widget child}) {
  final inset = MediaQuery.of(context).padding;
  final side = inset.left > inset.right ? inset.left : inset.right;
  return Padding(
    padding: EdgeInsets.only(left: side, right: side, bottom: inset.bottom),
    child: child,
  );
}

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
    return sheetInsets(
      context,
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
