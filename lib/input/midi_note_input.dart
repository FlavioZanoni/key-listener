import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_midi_command/flutter_midi_command.dart';

import 'note_input.dart';

/// USB MIDI [NoteInput]: reads note-on/off directly from a class-compliant
/// keyboard (e.g. a Yamaha PSR's USB-TO-HOST port through a USB-C/OTG
/// cable). Exact pitches, negligible latency, immune to room acoustics -
/// when available, strictly better than microphone detection.
///
/// Auto-connects to the first MIDI device with input ports and re-scans on
/// every setup change, so plugging the keyboard in after the session
/// started still works.
class MidiNoteInput extends NoteInput {
  // ignore: prefer_initializing_formals
  MidiNoteInput({Stream<Uint8List>? dataForTest}) : _dataForTest = dataForTest;

  /// Test seam: raw MIDI bytes instead of the platform plugin.
  final Stream<Uint8List>? _dataForTest;

  final MidiCommand _midi = MidiCommand();
  final _controller = StreamController<DetectedNote>.broadcast();
  final Set<int> _sounding = {};
  StreamSubscription<dynamic>? _dataSub;
  StreamSubscription<dynamic>? _setupSub;
  MidiDevice? _device;
  int? _status; // MIDI running status across packets

  /// Connected device name for status UI; null while unconnected.
  String? get deviceName => _device?.connected == true ? _device!.name : null;

  @override
  Stream<DetectedNote> get notes => _controller.stream;

  @override
  Set<int> get sounding => Set.unmodifiable(_sounding);

  @override
  bool get exact => true;

  @override
  Future<void> start() async {
    final test = _dataForTest;
    if (test != null) {
      _dataSub = test.listen(_parse);
      return;
    }
    await _connectFirst();
    _dataSub = _midi.onMidiPacketReceived?.listen((p) => _parse(p.data));
    _setupSub = _midi.onMidiSetupChanged?.listen((_) async {
      // Keyboard plugged in (or came back) after start: connect to it.
      if (_device == null || !_device!.connected) await _connectFirst();
    });
  }

  Future<void> _connectFirst() async {
    final devices = await _midi.devices;
    for (final d in devices ?? const <MidiDevice>[]) {
      if (d.inputPorts.isEmpty) continue;
      try {
        await _midi.connectToDevice(d);
        _device = d;
        return;
      } catch (_) {
        // Try the next device; a failed candidate isn't fatal.
      }
    }
  }

  @override
  Future<void> stop() async {
    await _dataSub?.cancel();
    await _setupSub?.cancel();
    _dataSub = null;
    _setupSub = null;
    final device = _device;
    _device = null;
    if (device != null) _midi.disconnectDevice(device);
    if (_dataForTest == null) _midi.dispose();
    _sounding.clear();
  }

  @override
  Future<void> dispose() async {
    if (!_controller.isClosed) await _controller.close();
  }

  /// Minimal MIDI stream parser: note-on/off with running status support.
  /// ponytail: a message split across packets is dropped - USB MIDI
  /// delivers whole messages per packet in practice.
  void _parse(Uint8List data) {
    var i = 0;
    while (i < data.length) {
      final b = data[i];
      if (b >= 0xF8) {
        i++; // realtime (clock etc.): ignore, keeps running status
        continue;
      }
      if (b >= 0x80) {
        _status = b >= 0xF0 ? null : b; // system common cancels it
        i++;
        continue;
      }
      final status = _status;
      if (status == null) {
        i++; // stray data byte
        continue;
      }
      final kind = status & 0xF0;
      final twoBytes = kind != 0xC0 && kind != 0xD0;
      if (twoBytes && i + 1 >= data.length) break;
      final pitch = b;
      final velocity = twoBytes ? data[i + 1] : 0;
      i += twoBytes ? 2 : 1;

      if (kind == 0x90 && velocity > 0) {
        _sounding.add(pitch);
        if (!_controller.isClosed) {
          _controller.add(DetectedNote(pitch, DateTime.now(), verified: true));
        }
      } else if (kind == 0x80 || (kind == 0x90 && velocity == 0)) {
        _sounding.remove(pitch);
      }
    }
  }
}
