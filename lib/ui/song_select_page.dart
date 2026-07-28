import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';

import '../engine/practice_engine.dart';
import '../input/auto_note_input.dart';
import '../midi/midi_loader.dart';
import '../models/song.dart';
import '../recents.dart';
import '../settings.dart';
import 'mic_test_page.dart';
import 'practice_page.dart';
import 'training_page.dart';

class SongSelectPage extends StatefulWidget {
  /// Test seam: widget tests run in a fake-async zone where the real file IO
  /// behind [Recents.list] never completes, so they inject recents directly.
  @visibleForTesting
  final List<RecentSong>? initialRecents;

  /// Test seam, same reason as [initialRecents]: every route to a loaded song
  /// goes through file IO that never completes under fake-async, so tests of
  /// the track pickers inject the song instead.
  @visibleForTesting
  final Song? initialSong;

  const SongSelectPage({super.key, this.initialRecents, this.initialSong});

  @override
  State<SongSelectPage> createState() => _SongSelectPageState();
}

class _SongSelectPageState extends State<SongSelectPage> {
  static const _openFileChannel = MethodChannel('key_listener/open_file');

  Song? _song;
  int _track = 0;
  int? _leftTrack;
  bool _twoHands = false;
  PracticeMode _mode = PracticeMode.wait;
  String? _error;
  List<RecentSong> _recents = [];
  Settings _settings = Settings();
  // Explicit controllers: two controller-less scrollables would both bind
  // to the ambient PrimaryScrollController and break scrolling entirely.
  final _recentsScroll = ScrollController();
  final _tracksScroll = ScrollController();

  /// Connected USB MIDI keyboard name, null when none. Kept live via
  /// onMidiSetupChanged so the status chip reacts to plugging the cable.
  String? _midiName;
  StreamSubscription<void>? _midiSetupSub;

  /// The keyboard is connected and the user hasn't forced the mic.
  bool get _midiOn => _midiName != null && _settings.useMidi;

  @override
  void initState() {
    super.initState();
    _refreshMidi();
    try {
      _midiSetupSub = MidiCommand()
          .onMidiSetupChanged
          ?.listen((_) => _refreshMidi(), onError: (_) {});
    } catch (_) {} // platform channel unavailable (tests)
    _recents = widget.initialRecents ?? [];
    final injected = widget.initialSong;
    if (injected != null) {
      _song = injected;
      _track = _defaultTrack(injected);
    }
    if (widget.initialRecents == null) {
      Recents.list().then((r) {
        if (mounted) setState(() => _recents = r);
      });
      Settings.load().then((s) {
        if (mounted) setState(() => _settings = s);
      });
    }
    // "Open with Key Listener" from a file manager: initial launch intent
    // plus files tapped while the app is already running.
    _openFileChannel.setMethodCallHandler((call) async {
      if (call.method == 'openFile') _loadFromIntent(call.arguments);
    });
    _openFileChannel
        .invokeMethod<dynamic>('getInitialFile')
        .then(_loadFromIntent, onError: (_) {});
  }

  @override
  void dispose() {
    _openFileChannel.setMethodCallHandler(null);
    _midiSetupSub?.cancel();
    _recentsScroll.dispose();
    _tracksScroll.dispose();
    super.dispose();
  }

  /// Rebuilds the settings dialog (when open) on MIDI setup changes, since
  /// it lives on its own route and the page's setState can't reach it.
  VoidCallback? _midiChanged;

  Future<void> _refreshMidi() async {
    final name = await AutoNoteInput.connectedKeyboard();
    if (!mounted) return;
    setState(() {
      // Plugging the cable in expresses intent: flip the switch back on
      // even if MIDI was previously turned off.
      if (name != null && _midiName == null && !_settings.useMidi) {
        _settings.useMidi = true;
        _settings.save();
      }
      _midiName = name;
    });
    _midiChanged?.call();
  }

  /// Input status chip: which input a session started right now would use.
  Widget _inputChip() {
    final midi = _midiOn;
    return Tooltip(
      message: midi
          ? 'Keyboard connected: $_midiName'
          : _midiName != null
              ? 'USB MIDI is turned off in Settings'
              : 'No USB keyboard found - the microphone will listen '
                  '(connect a USB cable for exact detection)',
      triggerMode: TooltipTriggerMode.tap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white10,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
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

  void _loadFromIntent(dynamic args) {
    if (!mounted || args is! Map) return;
    final bytes = args['bytes'];
    final name = args['name'];
    if (bytes is! Uint8List || name is! String) return;
    // Pop back to this page if a practice session is open.
    Navigator.of(context).popUntil((r) => r.isFirst);
    _loadBytes(bytes, name);
  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['mid', 'midi'],
        withData: true,
      );
      final file = result?.files.firstOrNull;
      if (file == null || file.bytes == null) return;
      _loadBytes(file.bytes!, file.name);
    } catch (e) {
      setState(() => _error = 'Could not open file: $e');
    }
  }

  Future<void> _openRecent(RecentSong recent) async {
    try {
      _loadBytes(await File(recent.path).readAsBytes(), recent.name);
    } catch (e) {
      setState(() => _error = 'Could not open recent song: $e');
    }
  }

  void _loadBytes(Uint8List bytes, String name) {
    final title = name.replaceAll(RegExp(r'\.midi?$', caseSensitive: false), '');
    try {
      final song = MidiLoader.load(bytes, title: title);
      setState(() {
        _song = song;
        _track = _defaultTrack(song);
        _leftTrack = null;
        _twoHands = false;
        _error = null;
      });
      Recents.add(title, bytes).then((r) {
        if (mounted) setState(() => _recents = r);
      }).catchError((_) {
        // Recents is a nicety; fail quietly if it can't write.
      });
    } catch (e) {
      setState(() => _error = 'Could not read MIDI file: $e');
    }
  }

  void _loadDemo() {
    setState(() {
      _song = _demoSong();
      _track = 0;
      _error = null;
    });
  }

  /// Default to the track with the most notes - usually the melody.
  int _defaultTrack(Song song) {
    var best = 0;
    for (final t in song.tracks) {
      if (t.noteCount > song.tracks[best].noteCount) best = t.index;
    }
    return best;
  }

  /// Default left hand: the busiest track that is not already the right hand.
  /// Picking by note count rather than position because hand tracks are named
  /// inconsistently across files, but the two hands are almost always the two
  /// busiest tracks.
  int _secondMostNotesTrack(Song song) {
    final others = song.tracks.where((t) => t.index != _track).toList()
      ..sort((a, b) => b.noteCount.compareTo(a.noteCount));
    return others.isEmpty ? _track : others.first.index;
  }

  /// Mean pitch of a track. Note count cannot tell the hands apart: real
  /// arrangements often name both tracks identically ("CFX Concert Grand"
  /// and "CFX Concert Grand #2") and the left hand frequently carries MORE
  /// notes than the right, which would seat the hands backwards. Pitch is
  /// what actually separates them.
  double _meanPitch(Song song, int track) {
    var sum = 0, count = 0;
    for (final n in song.notes) {
      if (n.track == track) {
        sum += n.pitch;
        count++;
      }
    }
    return count == 0 ? 0 : sum / count;
  }

  /// Seats the two chosen tracks on the correct hands, lower pitch left.
  void _orderHandsByPitch(Song song) {
    final left = _leftTrack;
    if (left == null || left == _track) return;
    if (_meanPitch(song, left) > _meanPitch(song, _track)) {
      _leftTrack = _track;
      _track = left;
    }
  }

  void _start() {
    final song = _song;
    if (song == null) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PracticePage(
          song: song,
          track: _track,
          leftTrack: _twoHands ? _leftTrack : null,
          mode: _mode,
          settings: _settings,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: _leftPane(context)),
              const SizedBox(width: 24),
              Expanded(
                child: _song == null
                    ? const Center(
                        child: Text(
                          'No song loaded',
                          style: TextStyle(color: Colors.white38),
                        ),
                      )
                    : _songConfigPane(context, _song!),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openSettings() async {
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          // Live-update the dialog when a keyboard is plugged in while it
          // is open (the switch flips on by itself).
          _midiChanged = () => setDialogState(() {});

          void update(void Function() change) {
            setDialogState(change);
            setState(() {});
            _settings.save();
          }

          return AlertDialog(
            title: const Text('Settings'),
            content: SingleChildScrollView(
                child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Keyboard size',
                    style: TextStyle(color: Colors.white60)),
                const SizedBox(height: 8),
                SegmentedButton<KeyboardSize>(
                  segments: const [
                    ButtonSegment(
                        value: KeyboardSize.auto, label: Text('Auto')),
                    ButtonSegment(
                        value: KeyboardSize.k61, label: Text('61 keys')),
                    ButtonSegment(
                        value: KeyboardSize.k88, label: Text('88 keys')),
                  ],
                  selected: {_settings.keyboard},
                  onSelectionChanged: (s) =>
                      update(() => _settings.keyboard = s.first),
                ),
                const SizedBox(height: 16),
                const Text('Middle C is called',
                    style: TextStyle(color: Colors.white60)),
                const SizedBox(height: 8),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('C4 (standard)')),
                    ButtonSegment(value: true, label: Text('C3 (Yamaha)')),
                  ],
                  selected: {_settings.yamahaNaming},
                  onSelectionChanged: (s) =>
                      update(() => _settings.yamahaNaming = s.first),
                ),
                const SizedBox(height: 16),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('USB MIDI keyboard'),
                  subtitle: Text(
                      _midiName != null
                          ? 'Connected: $_midiName'
                          : 'No keyboard detected - connect a USB cable '
                              '(USB-TO-HOST port) and it is used '
                              'automatically',
                      style: const TextStyle(
                          fontSize: 12, color: Colors.white54)),
                  value: _midiOn,
                  // Nothing to turn on without a cable.
                  onChanged: _midiName == null
                      ? null
                      : (v) => update(() => _settings.useMidi = v),
                ),
                // Mic settings only matter when the mic will listen.
                if (!_midiOn) ...[
                  const SizedBox(height: 8),
                  Text(
                      'Mic sensitivity (${_settings.micFactor.toStringAsFixed(1)})',
                      style: const TextStyle(color: Colors.white60)),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      const Text('quiet playing',
                          style:
                              TextStyle(fontSize: 11, color: Colors.white38)),
                      Expanded(
                        child: Slider(
                          value: _settings.micFactor,
                          min: 0.4,
                          max: 2.5,
                          divisions: 21,
                          label: _settings.micFactor.toStringAsFixed(1),
                          onChanged: (v) =>
                              update(() => _settings.micFactor = v),
                        ),
                      ),
                      const Text('stricter (noisy room)',
                          style:
                              TextStyle(fontSize: 11, color: Colors.white38)),
                    ],
                  ),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      Navigator.of(this.context).push(MaterialPageRoute(
                        builder: (_) => MicTestPage(settings: _settings),
                      ));
                    },
                    icon: const Icon(Icons.tune),
                    label: const Text('Calibrate with your piano'),
                  ),
                ],
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Note names on falling blocks'),
                  value: _settings.showNoteNames,
                  onChanged: (v) => update(() => _settings.showNoteNames = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Strict octave matching'),
                  subtitle: const Text(
                      'Off: the right key counts in any octave, for the mic '
                      'only - it often hears notes an octave off. A MIDI '
                      'keyboard always needs the exact key.',
                      style: TextStyle(fontSize: 12, color: Colors.white54)),
                  value: _settings.octaveStrict,
                  onChanged: (v) => update(() => _settings.octaveStrict = v),
                ),
              ],
            )),
            actions: [
              if (!_midiOn)
                TextButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    Navigator.of(this.context).push(MaterialPageRoute(
                      builder: (_) => MicTestPage(settings: _settings),
                    ));
                  },
                  icon: const Icon(Icons.mic),
                  label: const Text('Mic test'),
                ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Done'),
              ),
            ],
          );
        },
      ),
    );
    _midiChanged = null; // dialog closed: nothing left to live-update
  }

  /// Branding, load actions, and the recents list.
  Widget _leftPane(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              // scaleDown: the input chip shares this row; the title must
              // shrink rather than wrap (a second line overflows the pane
              // on landscape phones).
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  'Key Listener',
                  style: Theme.of(context)
                      .textTheme
                      .displaySmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
            ),
            _inputChip(),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Settings',
              onPressed: _openSettings,
              icon: const Icon(Icons.settings_outlined, color: Colors.white54),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Load a MIDI file, play along on your keyboard.',
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: Colors.white60),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: _pickFile,
              icon: const Icon(Icons.library_music),
              label: const Text('Open .mid file'),
            ),
            FilledButton.tonalIcon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => TrainingPage(settings: _settings),
                ),
              ),
              icon: const Icon(Icons.school),
              label: const Text('Training'),
            ),
            TextButton.icon(
              onPressed: _loadDemo,
              icon: const Icon(Icons.music_note),
              label: const Text('Demo'),
            ),
          ],
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _error!,
              style: const TextStyle(color: Colors.redAccent),
            ),
          ),
        if (_recents.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text('Recent', style: TextStyle(color: Colors.white60)),
          const SizedBox(height: 4),
          Flexible(
            child: Scrollbar(
              controller: _recentsScroll,
              thumbVisibility: true,
              child: ListView(
                controller: _recentsScroll,
                primary: false,
                shrinkWrap: true,
                padding: const EdgeInsets.only(right: 12),
                children: [
                  for (final r in _recents)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.history, size: 18),
                      title: Text(r.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      onTap: () => _openRecent(r),
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// Song info at the top, track chips in their own scrollable area, and
  /// mode + Start pinned at the bottom so they're always reachable.
  Widget _songConfigPane(BuildContext context, Song song) {
    final canUseTwo = song.tracks.length >= 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Text(
          song.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        Text(
          '${song.notes.length} notes · '
          '${(song.durationMs / 60000).floor()}:${((song.durationMs % 60000) ~/ 1000).toString().padLeft(2, '0')}',
          style: const TextStyle(color: Colors.white60),
        ),
        const SizedBox(height: 12),
        if (canUseTwo)
          Row(
            children: [
              // The label stays put whether or not the toggle is on, so the
              // chips below are never unlabelled. A chip rather than a Switch
              // because this pane is only ~356px wide in the app's normal
              // landscape orientation, and a labelled Switch overflowed it.
              Flexible(
                child: Text(
                  _twoHands ? 'Tracks to practice' : 'Track to practice',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              FilterChip(
                visualDensity: VisualDensity.compact,
                label: const Text('Two hands'),
                selected: _twoHands,
                onSelected: (v) {
                  setState(() {
                    _twoHands = v;
                    if (v && _leftTrack == null) {
                      _leftTrack = _secondMostNotesTrack(song);
                      _orderHandsByPitch(song);
                    }
                  });
                },
              ),
            ],
          )
        else
          const Text('Track to practice'),
        const SizedBox(height: 8),
        Expanded(
          child: Scrollbar(
            controller: _tracksScroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _tracksScroll,
              primary: false,
              padding: const EdgeInsets.only(right: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_twoHands && canUseTwo) ...[
                    const Text('Right hand', style: TextStyle(color: Colors.white60)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final t in song.tracks)
                          ChoiceChip(
                            label: Text('${t.name} (${t.noteCount})'),
                            selected: _track == t.index,
                            onSelected: (_leftTrack == t.index)
                                ? null
                                : (_) => setState(() => _track = t.index),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    const Text('Left hand', style: TextStyle(color: Colors.white60)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final t in song.tracks)
                          ChoiceChip(
                            label: Text('${t.name} (${t.noteCount})'),
                            selected: _leftTrack == t.index,
                            onSelected: (_track == t.index)
                                ? null
                                : (_) => setState(() => _leftTrack = t.index),
                          ),
                      ],
                    ),
                  ] else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final t in song.tracks)
                          ChoiceChip(
                            label: Text('${t.name} (${t.noteCount})'),
                            selected: _track == t.index,
                            onSelected: (_) => setState(() => _track = t.index),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        SegmentedButton<PracticeMode>(
          segments: const [
            ButtonSegment(
              value: PracticeMode.wait,
              icon: Icon(Icons.pause_circle_outline),
              label: Text('Wait for me'),
            ),
            ButtonSegment(
              value: PracticeMode.continuous,
              icon: Icon(Icons.speed),
              label: Text('Full speed'),
            ),
          ],
          selected: {_mode},
          onSelectionChanged: (s) => setState(() => _mode = s.first),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _start,
          icon: const Icon(Icons.play_arrow),
          label: const Text('Start'),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// Ode to Joy melody, 120 BPM quarter notes - lets the app be tried
/// end-to-end before any .mid file is at hand.
Song _demoSong() {
  const q = 500; // quarter note ms at 120 BPM
  const pitches = [
    64, 64, 65, 67, 67, 65, 64, 62, 60, 60, 62, 64, 64, 62, 62, //
    64, 64, 65, 67, 67, 65, 64, 62, 60, 60, 62, 64, 62, 60, 60,
  ];
  final notes = <NoteEvent>[];
  var t = 0;
  for (var i = 0; i < pitches.length; i++) {
    // phrase-end notes (14/15, 28/29) are longer, like the real melody
    final isLong = i % 15 == 13 || i % 15 == 14;
    final dur = isLong ? (i % 15 == 13 ? q + q ~/ 2 : q ~/ 2) : q;
    notes.add(
      NoteEvent(pitch: pitches[i], startMs: t, durationMs: dur - 40, track: 0),
    );
    t += dur;
  }
  return Song(
    title: 'Ode to Joy (demo)',
    tracks: [SongTrack(index: 0, name: 'Melody', noteCount: notes.length)],
    notes: notes,
    beats: [for (var b = 0; b * q <= t; b++) Beat(b * q, accent: b % 4 == 0)],
  );
}
