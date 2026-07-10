import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Persisted training progress: best star rating (1-3) per lesson id.
class TrainingProgress {
  /// Test seam: bypass path_provider in unit tests.
  static String? overrideDir;

  static Future<File> _file() async {
    final base = overrideDir ?? (await getApplicationDocumentsDirectory()).path;
    return File('$base/training_progress.json');
  }

  static Future<Map<String, int>> load() async {
    try {
      final raw = jsonDecode(await (await _file()).readAsString()) as Map;
      return {
        for (final e in raw.entries)
          if (e.value is int) e.key as String: e.value as int
      };
    } catch (_) {
      return {}; // first run / corrupt file
    }
  }

  /// Stars from how many wrong presses the run took.
  static int starsFor(int wrongCount) =>
      wrongCount == 0 ? 3 : (wrongCount <= 3 ? 2 : 1);

  /// Records [stars] for [lessonId], keeping the best. Returns the new map.
  static Future<Map<String, int>> record(String lessonId, int stars) async {
    final progress = await load();
    if (stars > (progress[lessonId] ?? 0)) {
      progress[lessonId] = stars;
      await (await _file()).writeAsString(jsonEncode(progress));
    }
    return progress;
  }
}
