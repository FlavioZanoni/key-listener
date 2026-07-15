import 'package:flutter/material.dart';

import '../engine/practice_engine.dart';
import '../settings.dart';
import '../training/lessons.dart';
import '../training/progress.dart';
import 'practice_page.dart';

/// Guided-path training: levels of generated lessons, star ratings, and the
/// first un-starred lesson highlighted as the recommended next step.
class TrainingPage extends StatefulWidget {
  final Settings settings;

  const TrainingPage({super.key, required this.settings});

  @override
  State<TrainingPage> createState() => _TrainingPageState();
}

class _TrainingPageState extends State<TrainingPage> {
  Map<String, int> _progress = {};

  @override
  void initState() {
    super.initState();
    TrainingProgress.load().then((p) {
      if (mounted) setState(() => _progress = p);
    });
  }

  String? get _nextLessonId =>
      TrainingProgress.nextLessonId(curriculum, _progress);

  /// Once every lesson has a star, the highlighted tile is a review pick
  /// (weakest lesson) rather than a fresh "next" - the badge copy reflects
  /// that.
  bool get _isReviewPick => TrainingProgress.allStarred(curriculum, _progress);

  Future<void> _openLesson(Lesson lesson) async {
    final play = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(lesson.title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Text(lesson.theory, style: const TextStyle(height: 1.4)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Back'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop(true),
            icon: const Icon(Icons.play_arrow),
            label: const Text('Play'),
          ),
        ],
      ),
    );
    if (play != true || !mounted) return;

    final result = await Navigator.of(context).push<PracticeResult>(
      MaterialPageRoute(
        builder: (_) => PracticePage(
          song: lesson.build(),
          track: 0,
          mode: lesson.continuous ? PracticeMode.continuous : PracticeMode.wait,
          octaveStrict: lesson.octaveStrict ? true : null,
          settings: widget.settings,
        ),
      ),
    );
    // Null = backed out mid-song (no results screen). A finished run always
    // records stars - continuous lessons legitimately end with misses, and
    // requiring hits == total would block their progression forever.
    if (result == null) return;

    final stars = TrainingProgress.starsFor(result.wrongCount);
    final progress = await TrainingProgress.record(lesson.id, stars);
    if (mounted) setState(() => _progress = progress);
  }

  @override
  Widget build(BuildContext context) {
    final next = _nextLessonId;
    final nextLabel = _isReviewPick ? 'review' : 'next';
    return Scaffold(
      appBar: AppBar(
        title: const Text('Training'),
        backgroundColor: Colors.transparent,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          children: [
            for (final level in curriculum) ...[
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 8),
                child: Text(level.title,
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(color: Colors.white70)),
              ),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final lesson in level.lessons)
                    _LessonTile(
                      lesson: lesson,
                      stars: _progress[lesson.id] ?? 0,
                      isNext: lesson.id == next,
                      nextLabel: nextLabel,
                      onTap: () => _openLesson(lesson),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}

class _LessonTile extends StatelessWidget {
  final Lesson lesson;
  final int stars;
  final bool isNext;
  final String nextLabel;
  final VoidCallback onTap;

  const _LessonTile({
    required this.lesson,
    required this.stars,
    required this.isNext,
    required this.nextLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 200,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF16203A),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isNext ? Colors.cyanAccent : Colors.white12,
            width: isNext ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(lesson.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Row(
              children: [
                for (var i = 0; i < 3; i++)
                  Icon(
                    i < stars ? Icons.star : Icons.star_border,
                    size: 18,
                    color: i < stars ? Colors.amberAccent : Colors.white24,
                  ),
                if (isNext) ...[
                  const Spacer(),
                  Text(nextLabel,
                      style: const TextStyle(
                          color: Colors.cyanAccent, fontSize: 12)),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
