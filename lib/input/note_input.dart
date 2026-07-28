/// A detected note-on from whatever input source is active.
class DetectedNote {
  final int pitch; // MIDI note number

  /// Estimated physical onset time, i.e. when the key was actually struck -
  /// not when this event was emitted. Detection pipelines need several hops
  /// of confirmation before they can report a note-on, so [at] is backdated
  /// by that pipeline's latency to approximate the real onset instant.
  final DateTime at;

  /// True when the note was confirmed score-informed (harmonic verification
  /// of a pitch the game expected), false for blind pitch detection.
  final bool verified;

  const DetectedNote(this.pitch, this.at, {this.verified = false});
}

/// Seam for note sources. Today: microphone detection.
/// Later: USB/BLE MIDI via flutter_midi_command, same interface.
abstract class NoteInput {
  /// Emits one event per distinct note heard (debounced note-ons).
  Stream<DetectedNote> get notes;

  Future<void> start();

  Future<void> stop();

  /// Releases resources held for the lifetime of this input (its stream
  /// controller). Unlike [stop], an input cannot be restarted after this.
  Future<void> dispose() async {}

  /// Score-informed hint: the pitches the game currently expects. Inputs
  /// that can use it (harmonic verification) override this; others ignore it.
  void setExpected(Set<int> pitches) {}

  /// Pitches currently sounding (sustain), when the input can tell.
  Set<int> get sounding => const {};

  /// True when this input reports exact, complete note events (MIDI cable).
  /// Detection leniencies that paper over mic limitations (masked-chord
  /// completion) must not run on an exact input: they would credit notes
  /// the player never pressed.
  bool get exact => false;
}
