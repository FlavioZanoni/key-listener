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

  test('octaveStrict is set on exactly the intended lessons', () {
    final expected = {
      'find-c',
      'c-position-octave-up',
      'scale-c-two-octaves',
      'c-arpeggio',
      'bass-c-landmarks',
    };
    final actual = {
      for (final level in curriculum)
        for (final lesson in level.lessons)
          if (lesson.octaveStrict) lesson.id,
    };
    expect(actual, expected);
  });

  test('rhythm lessons run in continuous mode, others do not', () {
    final continuousIds = {
      'rhythm-steady-quarters',
      'rhythm-quarters-rests',
      'rhythm-two-note',
    };
    for (final level in curriculum) {
      for (final lesson in level.lessons) {
        expect(lesson.continuous, continuousIds.contains(lesson.id),
            reason: lesson.id);
      }
    }
  });

  test('left hand lessons stay in the bass octave', () {
    for (final id in [
      'bass-c-landmarks',
      'left-hand-c-position',
      'left-hand-c-scale',
      'bass-roots',
    ]) {
      final lesson =
          curriculum.expand((l) => l.lessons).firstWhere((l) => l.id == id);
      for (final n in lesson.build().notes) {
        expect(n.pitch, lessThanOrEqualTo(60), reason: id);
      }
    }
  });

  test('quarters-and-rests lesson has gaps: silent beats carry no note', () {
    final lesson = curriculum
        .expand((l) => l.lessons)
        .firstWhere((l) => l.id == 'rhythm-quarters-rests');
    final song = lesson.build();
    // 32 beat-slots (8 bars of 4), one note every other slot -> 16 notes,
    // half the timeline's beat-slots are silent.
    expect(song.notes.length, 16);
    expect(song.beats.length, greaterThan(song.notes.length));
    final starts = song.notes.map((n) => n.startMs).toSet();
    // The rest slots (odd-numbered, beats 2 and 4 of each bar) never got a
    // note: check a few of them explicitly.
    for (final restSlot in [1, 3, 5, 7]) {
      expect(starts.contains(restSlot * 600), false,
          reason: 'slot $restSlot should be silent');
    }
    final orderedStarts = song.notes.map((n) => n.startMs).toList();
    for (var i = 1; i < orderedStarts.length; i++) {
      // Each played note is a full silent beat away from the previous one.
      expect(orderedStarts[i] - orderedStarts[i - 1], 2 * 600,
          reason: 'gap at note $i');
    }
  });

  test('review path: picks first zero-star lesson, then the weakest once '
      'every lesson has a star', () {
    final ids = [
      for (final l in curriculum) ...l.lessons.map((x) => x.id),
    ];
    expect(TrainingProgress.nextLessonId(curriculum, {}), ids.first);
    expect(TrainingProgress.allStarred(curriculum, {}), false);

    // Give every lesson a star except one in the middle.
    final allButOne = {for (final id in ids) id: 3};
    allButOne[ids[2]] = 3;
    allButOne.remove(ids[5]);
    expect(TrainingProgress.nextLessonId(curriculum, allButOne), ids[5]);
    expect(TrainingProgress.allStarred(curriculum, allButOne), false);

    // Every lesson starred, one weaker than the rest: review picks it,
    // first among ties.
    final fullyStarred = {for (final id in ids) id: 3};
    fullyStarred[ids[1]] = 1;
    fullyStarred[ids[4]] = 1;
    expect(TrainingProgress.nextLessonId(curriculum, fullyStarred), ids[1]);
    expect(TrainingProgress.allStarred(curriculum, fullyStarred), true);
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
