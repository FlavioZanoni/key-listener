import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

enum KeyboardSize { auto, k61, k88 }

/// Legacy three-way sensitivity presets, mapped to a [Settings.micFactor]
/// value when reading an old settings file.
const Map<String, double> _legacyMicSensitivityFactors = {
  'high': 0.7, // detects more easily: quiet playing, distant mic
  'normal': 1.0,
  'low': 1.4, // stricter: noisy room, false triggers
};

const double _micFactorMin = 0.4;
const double _micFactorMax = 2.5;

/// App settings, persisted as a small JSON file in the documents dir.
class Settings {
  KeyboardSize keyboard;
  bool octaveStrict; // require the exact octave for a hit, not just the key
  bool yamahaNaming; // middle C displayed as C3 (Yamaha) instead of C4
  bool showNoteNames; // note letters on the falling blocks
  bool useMidi; // use a USB MIDI keyboard when connected (off forces mic)

  /// Multiplies the mic detector's thresholds: lower detects more easily
  /// (quiet playing, distant mic), higher is stricter (noisy room).
  double micFactor;

  Settings({
    this.keyboard = KeyboardSize.auto,
    this.octaveStrict = false,
    this.yamahaNaming = false,
    this.showNoteNames = true,
    this.useMidi = true,
    double micFactor = 1.0,
  }) : micFactor = micFactor.clamp(_micFactorMin, _micFactorMax);

  /// Octave-number shift for display: Yamaha labels everything one lower.
  int get octaveShift => yamahaNaming ? -1 : 0;

  String noteName(int midi) {
    const names = [
      'C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B', //
    ];
    return '${names[midi % 12]}${midi ~/ 12 - 1 + octaveShift}';
  }

  /// Test seam: bypass path_provider in unit tests.
  static String? overrideDir;

  static Future<File> _file() async {
    final base = overrideDir ?? (await getApplicationDocumentsDirectory()).path;
    return File('$base/settings.json');
  }

  static Future<Settings> load() async {
    try {
      final raw = jsonDecode(await (await _file()).readAsString()) as Map;
      double micFactor = 1.0;
      final rawFactor = raw['micFactor'];
      if (rawFactor is num) {
        micFactor = rawFactor.toDouble();
      } else {
        // Backward compat: migrate the old enum-based setting.
        final legacy = _legacyMicSensitivityFactors[raw['micSensitivity']];
        if (legacy != null) micFactor = legacy;
      }
      return Settings(
        keyboard: KeyboardSize.values.asNameMap()[raw['keyboard']] ??
            KeyboardSize.auto,
        octaveStrict: raw['octaveStrict'] == true,
        yamahaNaming: raw['yamahaNaming'] == true,
        showNoteNames: raw['showNoteNames'] != false,
        useMidi: raw['useMidi'] != false,
        micFactor: micFactor,
      );
    } catch (_) {
      return Settings(); // first run / corrupt file: defaults
    }
  }

  Future<void> save() async {
    await (await _file()).writeAsString(jsonEncode({
      'keyboard': keyboard.name,
      'octaveStrict': octaveStrict,
      'yamahaNaming': yamahaNaming,
      'showNoteNames': showNoteNames,
      'useMidi': useMidi,
      'micFactor': micFactor,
    }));
  }
}
