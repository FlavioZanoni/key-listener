import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'lessons.dart';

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

  /// Picks the recommended next lesson: the first with zero stars, so a
  /// learner works through the curriculum in order. Once every lesson has
  /// at least one star, "next" becomes "review your weakest" — the lesson
  /// with the lowest star count, first among ties. Returns null only when
  /// [curriculum] has no lessons at all.
  static String? nextLessonId(
      List<LessonLevel> curriculum, Map<String, int> progress) {
    Lesson? weakest;
    var weakestStars = 4; // above the 1-3 range, so any real lesson beats it
    for (final level in curriculum) {
      for (final lesson in level.lessons) {
        final stars = progress[lesson.id] ?? 0;
        if (stars == 0) return lesson.id;
        if (stars < weakestStars) {
          weakestStars = stars;
          weakest = lesson;
        }
      }
    }
    return weakest?.id;
  }

  /// True once every lesson in [curriculum] has at least one star — the
  /// point at which [nextLessonId] switches from "next" to "review".
  static bool allStarred(
      List<LessonLevel> curriculum, Map<String, int> progress) {
    for (final level in curriculum) {
      for (final lesson in level.lessons) {
        if ((progress[lesson.id] ?? 0) == 0) return false;
      }
    }
    return true;
  }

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
