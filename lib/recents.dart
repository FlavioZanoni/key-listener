import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

class RecentSong {
  final String name; // display title
  final String path; // stored copy of the .mid inside app documents

  const RecentSong(this.name, this.path);
}

/// Persistent "recently opened" list. Each opened MIDI is copied into the
/// app's documents dir so recents stay openable even if the original file
/// moves or its content-URI permission expires.
class Recents {
  static const _max = 15;

  /// Test seam: set to bypass path_provider (platform channel) in unit tests.
  static String? overrideDir;

  /// Serializes read-modify-write of the index so overlapping [add] calls
  /// can't lose updates.
  static Future<void> _pending = Future.value();

  static Future<Directory> _dir() async {
    final base = overrideDir ?? (await getApplicationDocumentsDirectory()).path;
    return Directory('$base/recents').create(recursive: true);
  }

  static Future<File> _index() async => File('${(await _dir()).path}/index.json');

  static Future<List<RecentSong>> list() async {
    try {
      final raw = jsonDecode(await (await _index()).readAsString()) as List;
      return [
        for (final e in raw)
          if (e is Map && e['name'] is String && e['path'] is String)
            RecentSong(e['name'] as String, e['path'] as String)
      ].where((r) => File(r.path).existsSync()).toList();
    } catch (_) {
      return []; // first run / corrupt index: start clean
    }
  }

  /// Stores [bytes] and puts [name] at the top of the list (deduped by name).
  static Future<List<RecentSong>> add(String name, Uint8List bytes) {
    final result = _pending.then((_) => _add(name, bytes));
    _pending = result.then((_) {}, onError: (_) {});
    return result;
  }

  static Future<List<RecentSong>> _add(String name, Uint8List bytes) async {
    final dir = await _dir();
    // Filename from a deterministic hash of the title: unicode-safe and
    // collision-free where an ASCII sanitizer wouldn't be.
    final file = File('${dir.path}/${_fnv1a(name)}.mid');
    await file.writeAsBytes(bytes);

    final all = [
      RecentSong(name, file.path),
      ...(await list()).where((r) => r.name != name),
    ];
    final updated = all.take(_max).toList();

    // Delete backing files that fell off the cap, unless a surviving entry
    // still points at that path (can't happen with today's dedup-by-name,
    // but stay safe rather than assume it forever).
    final kept = updated.map((r) => r.path).toSet();
    for (final dropped in all.skip(_max)) {
      if (kept.contains(dropped.path)) continue;
      try {
        await File(dropped.path).delete();
      } catch (_) {} // housekeeping only: a failed delete must not break add
    }

    await (await _index()).writeAsString(
        jsonEncode([for (final r in updated) {'name': r.name, 'path': r.path}]));
    return updated;
  }

  /// FNV-1a 64-bit over UTF-16 code units, hex-encoded. Stable across app
  /// versions (unlike String.hashCode, which is not guaranteed to be).
  static String _fnv1a(String s) {
    var hash = 0xcbf29ce484222325;
    for (final unit in s.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return hash.toRadixString(16);
  }
}
