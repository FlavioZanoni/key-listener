import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/recents.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('recents_test');
    Recents.overrideDir = tmp.path;
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  Uint8List bytes(int fill) => Uint8List.fromList(List.filled(8, fill));

  test('unicode titles that sanitize identically do not collide', () async {
    await Recents.add('教程', bytes(1));
    final list = await Recents.add('练习', bytes(2));

    expect(list.map((r) => r.name), ['练习', '教程']);
    expect(list[0].path, isNot(list[1].path));
    expect(await File(list[1].path).readAsBytes(), bytes(1)); // 教程 intact
  });

  test('re-adding a song moves it to the top without duplicating', () async {
    await Recents.add('a', bytes(1));
    await Recents.add('b', bytes(2));
    final list = await Recents.add('a', bytes(1));
    expect(list.map((r) => r.name), ['a', 'b']);
  });

  test('list is capped and survives a corrupt index', () async {
    for (var i = 0; i < 20; i++) {
      await Recents.add('song $i', bytes(i));
    }
    expect((await Recents.list()).length, 15);

    File('${tmp.path}/recents/index.json').writeAsStringSync('not json');
    expect(await Recents.list(), isEmpty);
  });

  test('dropped songs have their files deleted, kept songs do not', () async {
    final paths = <String, String>{};
    for (var i = 0; i < 20; i++) {
      final list = await Recents.add('song $i', bytes(i));
      paths['song $i'] = list.first.path;
    }

    final kept = await Recents.list();
    expect(kept.length, 15);

    for (final name in kept.map((r) => r.name)) {
      expect(File(paths[name]!).existsSync(), isTrue, reason: name);
    }
    for (var i = 0; i < 5; i++) {
      expect(File(paths['song $i']!).existsSync(), isFalse, reason: 'song $i');
    }
  });

  test('concurrent adds lose no updates', () async {
    await Future.wait([
      Recents.add('x', bytes(1)),
      Recents.add('y', bytes(2)),
      Recents.add('z', bytes(3)),
    ]);
    expect((await Recents.list()).map((r) => r.name).toSet(), {'x', 'y', 'z'});
  });
}
