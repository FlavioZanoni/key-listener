import 'dart:ui';

/// Precomputed horizontal geometry for rendering a piano keyboard (and the
/// falling-notes lanes above it) across a given pixel [width].
///
/// The pitch range passed to the constructor is snapped/padded outward so
/// that both [minPitch] and [maxPitch] land on white keys - this keeps the
/// rendered keyboard looking like a real instrument (it never starts or ends
/// mid-cluster on a black key).
///
/// This class does no widget/painting work itself; it is pure geometry so it
/// can be shared between [PianoKeyboard] (the keys) and [FallingNotesView]
/// (the lanes notes fall down), guaranteeing their horizontal positions line
/// up exactly.
class KeyboardLayout {
  /// Pitch classes (0 = C .. 11 = B) that are white keys.
  static const List<int> _whitePitchClasses = [0, 2, 4, 5, 7, 9, 11];

  /// Number of white keys with a lower pitch class within the same octave,
  /// indexed by pitch class. Used to compute a pitch's absolute white-key
  /// index without scanning.
  static const Map<int, int> _whitesBeforePc = {
    0: 0,
    1: 1,
    2: 1,
    3: 2,
    4: 2,
    5: 3,
    6: 4,
    7: 4,
    8: 5,
    9: 5,
    10: 6,
    11: 6,
  };

  /// Lowest pitch rendered, guaranteed to be a white key.
  late final int minPitch;

  /// Highest pitch rendered, guaranteed to be a white key.
  late final int maxPitch;

  /// Width, in pixels, of a single white key slot.
  late final double whiteKeyWidth;

  KeyboardLayout({
    required int minPitch,
    required int maxPitch,
    required double width,
  }) {
    var lo = minPitch;
    while (isBlack(lo)) {
      lo--;
    }
    var hi = maxPitch;
    while (isBlack(hi)) {
      hi++;
    }
    this.minPitch = lo;
    this.maxPitch = hi;

    final totalWhiteKeys =
        _whiteIndexAbsolute(hi) - _whiteIndexAbsolute(lo) + 1;
    whiteKeyWidth = totalWhiteKeys > 0 ? width / totalWhiteKeys : width;
  }

  /// Whether [pitch] (a MIDI note number) is a black key.
  bool isBlack(int pitch) {
    final pc = pitch % 12;
    return pc != 0 && !_whitePitchClasses.contains(pc);
  }

  /// Absolute white-key index of [pitch] (assumed to be white), counting
  /// from octave 0 (MIDI pitch 0..11), independent of this layout's range.
  int _whiteIndexAbsolute(int pitch) {
    final octave = pitch ~/ 12;
    final pc = pitch % 12;
    return octave * 7 + _whitesBeforePc[pc]!;
  }

  int get _baseWhiteIndex => _whiteIndexAbsolute(minPitch);

  /// The horizontal band a note-block for [pitch] should occupy, and that
  /// the corresponding key should be drawn at.
  ///
  /// White keys occupy a full white-key slot. Black keys are narrower
  /// (~60% of a white key's width) and centered on the boundary between the
  /// white keys immediately below and above them, matching standard piano
  /// geometry (this naturally produces the usual C#/D# and F#/G#/A#
  /// clusters, since there is no black key between E/F or B/C).
  ///
  /// Only `left`/`width` are meaningful; `top`/`height` are a 0..1
  /// placeholder for callers to scale against their own vertical extent.
  Rect keyBand(int pitch) {
    if (!isBlack(pitch)) {
      final index = _whiteIndexAbsolute(pitch) - _baseWhiteIndex;
      return Rect.fromLTWH(index * whiteKeyWidth, 0, whiteKeyWidth, 1);
    }

    // Black key: centered on the boundary between the neighboring whites.
    final belowIndex = _whiteIndexAbsolute(pitch - 1) - _baseWhiteIndex;
    final boundaryX = (belowIndex + 1) * whiteKeyWidth;
    final blackWidth = whiteKeyWidth * 0.6;
    return Rect.fromLTWH(boundaryX - blackWidth / 2, 0, blackWidth, 1);
  }
}
