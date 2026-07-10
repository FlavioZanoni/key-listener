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
}
