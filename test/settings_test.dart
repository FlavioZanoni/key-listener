import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/settings.dart';

void main() {
  test('settings round-trip and default on corrupt file', () async {
    final tmp = Directory.systemTemp.createTempSync('settings_test');
    Settings.overrideDir = tmp.path;
    addTearDown(() => tmp.deleteSync(recursive: true));

    expect((await Settings.load()).keyboard, KeyboardSize.auto); // defaults

    final s = Settings(keyboard: KeyboardSize.k61, octaveStrict: true);
    await s.save();
    final loaded = await Settings.load();
    expect(loaded.keyboard, KeyboardSize.k61);
    expect(loaded.octaveStrict, true);

    File('${tmp.path}/settings.json').writeAsStringSync('garbage');
    expect((await Settings.load()).octaveStrict, false);
  });

  test('micFactor round-trip and clamping', () async {
    final tmp = Directory.systemTemp.createTempSync('settings_test');
    Settings.overrideDir = tmp.path;
    addTearDown(() => tmp.deleteSync(recursive: true));

    expect((await Settings.load()).micFactor, 1.0); // default

    final s = Settings(micFactor: 1.8);
    await s.save();
    expect((await Settings.load()).micFactor, 1.8);

    // Out-of-range values are clamped on construction.
    expect(Settings(micFactor: 0.1).micFactor, 0.4);
    expect(Settings(micFactor: 5.0).micFactor, 2.5);
  });

  test('legacy micSensitivity string migrates to micFactor', () async {
    final tmp = Directory.systemTemp.createTempSync('settings_test');
    Settings.overrideDir = tmp.path;
    addTearDown(() => tmp.deleteSync(recursive: true));

    File('${tmp.path}/settings.json').writeAsStringSync(
        '{"keyboard":"k88","micSensitivity":"high"}');
    expect((await Settings.load()).micFactor, 0.7);

    File('${tmp.path}/settings.json').writeAsStringSync(
        '{"keyboard":"k88","micSensitivity":"low"}');
    expect((await Settings.load()).micFactor, 1.4);

    File('${tmp.path}/settings.json').writeAsStringSync(
        '{"keyboard":"k88","micSensitivity":"normal"}');
    expect((await Settings.load()).micFactor, 1.0);
  });
}
