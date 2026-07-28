import 'dart:async';

import 'package:flutter_midi_command/flutter_midi_command.dart';

import 'mic_note_detector.dart';
import 'midi_note_input.dart';
import 'note_input.dart';

/// Picks the best available input automatically: a USB MIDI keyboard when
/// one is plugged in (exact, instant), the microphone otherwise - and hot-
/// swaps to MIDI if the cable arrives mid-session. No setting to remember.
class AutoNoteInput extends NoteInput {
  AutoNoteInput({
    required this.micSensitivity,
    this.midiEnabled = true,
    Future<bool> Function()? probeForTest,
    Stream<void>? setupChangesForTest,
    NoteInput Function()? midiFactoryForTest,
    NoteInput Function()? micFactoryForTest,
  })  : _probe = probeForTest,
        _setupChanges = setupChangesForTest,
        _midiFactory = midiFactoryForTest,
        _micFactory = micFactoryForTest;

  final double micSensitivity;

  /// False forces the microphone even with a keyboard connected
  /// (Settings.useMidi off).
  final bool midiEnabled;
  final Future<bool> Function()? _probe;
  final Stream<void>? _setupChanges;
  final NoteInput Function()? _midiFactory;
  final NoteInput Function()? _micFactory;

  final _controller = StreamController<DetectedNote>.broadcast();
  NoteInput? _active;

  /// Mirrors [_active] but survives [stop] clearing it, so [dispose] can
  /// still reach the child input to close its controller even when the
  /// caller stops before disposing (the documented sequence).
  NoteInput? _lastActive;
  StreamSubscription<DetectedNote>? _pipe;
  StreamSubscription<void>? _setupSub;
  Set<int> _lastExpected = const {};
  bool _swapping = false;
  bool _stopped = false;

  /// The mic detector when the mic is active (drives signal diagnostics).
  MicNoteDetector? get micDetector =>
      _active is MicNoteDetector ? _active as MicNoteDetector : null;

  /// Connected MIDI device name when MIDI is active, else null.
  String? get midiDeviceName =>
      _active is MidiNoteInput ? (_active as MidiNoteInput).deviceName : null;

  /// True when a MIDI keyboard is the active input.
  bool get midiActive => _active is MidiNoteInput;

  @override
  Stream<DetectedNote> get notes => _controller.stream;

  @override
  Set<int> get sounding => _active?.sounding ?? const {};

  @override
  bool get exact => _active?.exact ?? false;

  @override
  void setExpected(Set<int> pitches) {
    _lastExpected = pitches;
    _active?.setExpected(pitches);
  }

  Future<bool> _midiKeyboardPresent() async {
    if (_probe != null) return _probe();
    final devices = await MidiCommand().devices;
    return devices?.any((d) => d.inputPorts.isNotEmpty) ?? false;
  }

  NoteInput _makeMidi() => _midiFactory?.call() ?? MidiNoteInput();
  NoteInput _makeMic() =>
      _micFactory?.call() ?? MicNoteDetector(sensitivity: micSensitivity);

  /// Name of the first connected MIDI keyboard, or null - for status UI
  /// outside a practice session.
  static Future<String?> connectedKeyboard() async {
    try {
      final devices = await MidiCommand().devices;
      return devices?.where((d) => d.inputPorts.isNotEmpty).firstOrNull?.name;
    } catch (_) {
      return null; // platform channel unavailable (tests, unsupported OS)
    }
  }

  @override
  Future<void> start() async {
    _stopped = false;
    if (!midiEnabled) {
      await _activate(_makeMic());
      return;
    }
    await _activate(await _midiKeyboardPresent() ? _makeMidi() : _makeMic());
    final setup = _setupChanges ?? MidiCommand().onMidiSetupChanged;
    _setupSub = setup?.listen((_) async {
      // A keyboard appeared while on mic: switch to it live.
      if (_stopped || _swapping || midiActive) return;
      _swapping = true;
      try {
        if (await _midiKeyboardPresent() && !_stopped && !midiActive) {
          await _active?.stop();
          await _pipe?.cancel();
          await _activate(_makeMidi());
        }
      } finally {
        _swapping = false;
      }
    });
  }

  Future<void> _activate(NoteInput input) async {
    _active = input;
    _lastActive = input;
    input.setExpected(_lastExpected);
    _pipe = input.notes.listen((n) {
      if (!_controller.isClosed) _controller.add(n);
    }, onError: (Object e) {
      if (!_controller.isClosed) _controller.addError(e);
    });
    await input.start();
  }

  @override
  Future<void> stop() async {
    _stopped = true;
    await _setupSub?.cancel();
    _setupSub = null;
    await _pipe?.cancel();
    _pipe = null;
    await _active?.stop();
    _active = null;
  }

  @override
  Future<void> dispose() async {
    await _lastActive?.dispose();
    if (!_controller.isClosed) await _controller.close();
  }
}
