import 'package:flutter_midi_pro/flutter_midi_pro.dart';

/// Real-instrument note playback through a bundled General MIDI soundfont
/// (assets/sf2/TimGM6mb.sf2) - songs sound like the actual music instead of
/// a synthetic tone stack. One app-wide instance: the soundfont loads once,
/// and each GM program (instrument) gets its own MIDI channel.
class MidiSynth {
  MidiSynth._();
  static final MidiSynth instance = MidiSynth._();

  final MidiPro _midi = MidiPro();
  Future<int>? _sfIdFuture;
  final Map<int, int> _programChannel = {};
  int _nextChannel = 0;

  Future<int> _sfId() => _sfIdFuture ??= () async {
        await _midi.init();
        return _midi.loadSoundfontAsset(assetPath: 'assets/sf2/TimGM6mb.sf2');
      }();

  Future<int> _channelFor(int program, int sfId) async {
    final existing = _programChannel[program];
    if (existing != null) return existing;
    var channel = _nextChannel++;
    if (channel == 9) channel = _nextChannel++; // GM percussion: never use
    // ponytail: >15 distinct instruments all share the last channel -
    // no real song needs that many simultaneous programs.
    if (channel > 15) channel = 15;
    _programChannel[program] = channel; // claim before the await (no races)
    await _midi.selectInstrument(
        sfId: sfId, program: program, channel: channel);
    return channel;
  }

  Future<void> noteOn(int program, int key, int velocity) async {
    final sf = await _sfId();
    final channel = await _channelFor(program, sf);
    await _midi.playNote(
        channel: channel, key: key, velocity: velocity.clamp(1, 127), sfId: sf);
  }

  bool _drumsReady = false;

  /// One-shot GM percussion hit (channel 9, bank 128) - metronome clicks.
  /// Drum samples self-terminate, so there is no matching noteOff.
  Future<void> percussion(int key, {int velocity = 110}) async {
    final sf = await _sfId();
    if (!_drumsReady) {
      _drumsReady = true;
      await _midi.selectInstrument(
          sfId: sf, channel: 9, bank: 128, program: 0);
    }
    await _midi.playNote(channel: 9, key: key, velocity: velocity, sfId: sf);
  }

  Future<void> noteOff(int program, int key) async {
    final channel = _programChannel[program];
    if (channel == null || _sfIdFuture == null) return;
    final sf = await _sfId();
    await _midi.stopNote(channel: channel, key: key, sfId: sf);
  }
}
