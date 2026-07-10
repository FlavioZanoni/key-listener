import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:key_listener/training/lessons.dart';
import 'package:key_listener/training/progress.dart';

void main() {
  test('every lesson builds a valid song', () {
    for (final level in curriculum) {
      for (final lesson in level.lessons) {
        final song = lesson.build();
        expect(song.notes, isNotEmpty, reason: lesson.id);
        expect(lesson.theory, isNotEmpty, reason: lesson.id);
        for (var i = 1; i < song.notes.length; i++) {
          expect(song.notes[i].startMs >= song.notes[i - 1].startMs, true,
              reason: '${lesson.id}: notes sorted');
        }
        for (final n in song.notes) {
          expect(n.pitch, inInclusiveRange(21, 108), reason: lesson.id);
          expect(n.durationMs, greaterThan(0), reason: lesson.id);
        }
        expect(song.beats, isNotEmpty, reason: lesson.id);
      }
    }
  });

  test('lesson ids are unique', () {
    final ids = [
      for (final l in curriculum) ...l.lessons.map((x) => x.id),
    ];
    expect(ids.toSet().length, ids.length);
  });

  test('C major scale lesson follows W-W-H-W-W-W-H from C4', () {
    final lesson = curriculum
        .expand((l) => l.lessons)
        .firstWhere((l) => l.id == 'scale-c-major');
    final pitches = lesson.build().notes.map((n) => n.pitch).toList();
    expect(pitches.sublist(0, 8), [60, 62, 64, 65, 67, 69, 71, 72]);
    expect(pitches.length, 15); // up and down without repeating the top
  });

  test('triad shapes: major is 4+3, minor is 3+4', () {
    expect(majorTriad(60), [60, 64, 67]);
    expect(minorTriad(57), [57, 60, 64]);
  });

  test('chord lessons hold all chord notes at the same start time', () {
    final lesson = curriculum
        .expand((l) => l.lessons)
        .firstWhere((l) => l.id == 'c-f-g-chords');
    final song = lesson.build();
    final byStart = <int, List<int>>{};
    for (final n in song.notes) {
      byStart.putIfAbsent(n.startMs, () => []).add(n.pitch);
    }
    expect(byStart.values.every((chord) => chord.length == 3), true);
    expect(byStart.values.first.toSet(), {60, 64, 67});
  });

  test('progress: stars from wrong count, best kept, corrupt file survives',
      () async {
    final tmp = Directory.systemTemp.createTempSync('training_test');
    TrainingProgress.overrideDir = tmp.path;
    addTearDown(() => tmp.deleteSync(recursive: true));

    expect(TrainingProgress.starsFor(0), 3);
    expect(TrainingProgress.starsFor(3), 2);
    expect(TrainingProgress.starsFor(4), 1);

    await TrainingProgress.record('find-c', 2);
    var p = await TrainingProgress.record('find-c', 1); // worse: keep 2
    expect(p['find-c'], 2);
    p = await TrainingProgress.record('find-c', 3);
    expect(p['find-c'], 3);

    File('${tmp.path}/training_progress.json').writeAsStringSync('junk');
    expect(await TrainingProgress.load(), isEmpty);
  });
}
