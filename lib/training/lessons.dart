import '../models/song.dart';

/// One training exercise: a short theory explanation plus a generated
/// mini-song played through the normal practice stack (wait mode).
class Lesson {
  final String id; // stable key for saved progress
  final String title;
  final String theory;
  final Song Function() build;

  /// True for lessons that specifically teach octaves and are otherwise
  /// gameable by playing the same key every time regardless of octave.
  final bool octaveStrict;

  /// True for lessons that run in PracticeMode.continuous (timed, falling
  /// notes scored against the clock) instead of the default wait mode.
  final bool continuous;

  const Lesson({
    required this.id,
    required this.title,
    required this.theory,
    required this.build,
    this.octaveStrict = false,
    this.continuous = false,
  });
}

class LessonLevel {
  final String title;
  final List<Lesson> lessons;

  const LessonLevel(this.title, this.lessons);
}

// -- Generators -------------------------------------------------------------

const int _noteMs = 600; // wait mode ignores tempo, this sets fall spacing

Song _melody(String title, List<int> pitches) {
  final notes = <NoteEvent>[
    for (var i = 0; i < pitches.length; i++)
      NoteEvent(
        pitch: pitches[i],
        startMs: i * _noteMs,
        durationMs: _noteMs - 100,
        track: 0,
      ),
  ];
  return _song(title, notes, pitches.length * _noteMs);
}

/// Chords: all notes of a group share a start time (held together).
Song _chords(String title, List<List<int>> chords, {int chordMs = 1200}) {
  final notes = <NoteEvent>[
    for (var i = 0; i < chords.length; i++)
      for (final pitch in chords[i])
        NoteEvent(
          pitch: pitch,
          startMs: i * chordMs,
          durationMs: chordMs - 200,
          track: 0,
        ),
  ];
  return _song(title, notes, chords.length * chordMs);
}

/// Like [_melody] but some slots are silent: a null entry is a rest that
/// still takes up its beat, so the surrounding notes stay on the grid.
Song _melodyWithRests(String title, List<int?> slots) {
  final notes = <NoteEvent>[
    for (var i = 0; i < slots.length; i++)
      if (slots[i] != null)
        NoteEvent(
          pitch: slots[i]!,
          startMs: i * _noteMs,
          durationMs: _noteMs - 100,
          track: 0,
        ),
  ];
  return _song(title, notes, slots.length * _noteMs);
}

Song _song(String title, List<NoteEvent> notes, int endMs) {
  notes.sort((a, b) => a.startMs.compareTo(b.startMs));
  return Song(
    title: title,
    tracks: [SongTrack(index: 0, name: 'Lesson', noteCount: notes.length)],
    notes: notes,
    beats: [
      for (var t = 0, i = 0; t <= endMs; t += _noteMs, i++)
        Beat(t, accent: i % 4 == 0),
    ],
  );
}

/// Major scale step pattern W-W-H-W-W-W-H as semitone offsets from the root.
const majorScale = [0, 2, 4, 5, 7, 9, 11, 12];

List<int> _scale(int root) => [for (final s in majorScale) root + s];

List<int> _upDown(List<int> up) => [...up, ...up.reversed.skip(1)];

List<int> majorTriad(int root) => [root, root + 4, root + 3 + 4];
List<int> minorTriad(int root) => [root, root + 3, root + 3 + 4];

// -- Curriculum -------------------------------------------------------------

final List<LessonLevel> curriculum = [
  LessonLevel('1 · Landmarks - the keyboard repeats', [
    Lesson(
      id: 'find-c',
      title: 'Find every C',
      theory:
          'The keyboard is one pattern repeated over and over: every 12 keys '
          'it starts again. That repeat is called an OCTAVE. C is your anchor '
          ' -  it sits just left of every group of TWO black keys. Find and '
          'play each C: they are all "the same note", just higher or lower.',
      build: () => _melody('Find every C', [60, 72, 48, 60, 72, 60, 48, 60]),
      octaveStrict: true,
    ),
    Lesson(
      id: 'two-black-group',
      title: 'C · D · E',
      theory:
          'The two-black-key group is home to C, D and E: C on its left, D '
          'in the middle, E on its right. Learn them here and you know them '
          'in every octave - the pattern never changes.',
      build: () =>
          _melody('C · D · E', _upDown([60, 62, 64]) + _upDown([72, 74, 76])),
    ),
    Lesson(
      id: 'three-black-group',
      title: 'F · G · A · B',
      theory:
          'The three-black-key group holds the other four white keys: F, G, '
          'A, B from left to right. Together with C-D-E that is all seven '
          'letter names - then the octave repeats.',
      build: () =>
          _melody('F · G · A · B', _upDown([65, 67, 69, 71]) + [72, 60]),
    ),
  ]),
  LessonLevel('2 · Five-finger positions', [
    Lesson(
      id: 'c-position',
      title: 'C position',
      theory:
          'Rest five fingers on C D E F G - thumb on C. This "five-finger '
          'position" is the building block of countless melodies. Walk up '
          'and back down without moving your hand.',
      build: () => _melody('C position', _upDown([60, 62, 64, 65, 67])),
    ),
    Lesson(
      id: 'c-position-octave-up',
      title: 'C position, octave up',
      theory:
          'Now the whole point of octaves: move your hand 12 keys right and '
          'play EXACTLY the same shape. New sound, same fingers, same '
          'pattern. Every block you learn transfers like this.',
      build: () =>
          _melody('C position, octave up', _upDown([72, 74, 76, 77, 79])),
      octaveStrict: true,
    ),
    Lesson(
      id: 'g-position',
      title: 'G position',
      theory:
          'The five-finger shape also moves to other STARTING notes, not '
          'just other octaves. Thumb on G: G A B C D. Same hand shape, new '
          'place.',
      build: () => _melody('G position', _upDown([67, 69, 71, 72, 74])),
    ),
  ]),
  LessonLevel('3 · The major scale - one movable pattern', [
    Lesson(
      id: 'scale-c-major',
      title: 'C major scale',
      theory:
          'A major scale is a fixed recipe of steps: Whole Whole Half, '
          'Whole Whole Whole Half. From C that lands on all white keys: '
          'C D E F G A B C. Play it up and down.',
      build: () => _melody('C major scale', _upDown(_scale(60))),
    ),
    Lesson(
      id: 'scale-c-two-octaves',
      title: 'C major, two octaves',
      theory:
          'Chain the pattern: where the scale ends (C), the next octave '
          'begins. Two octaves up and down - feel how the same shape just '
          'repeats.',
      build: () => _melody('C major, two octaves',
          _upDown([..._scale(60), ..._scale(72).skip(1)])),
      octaveStrict: true,
    ),
    Lesson(
      id: 'scale-g-major',
      title: 'G major scale',
      theory:
          'The recipe W-W-H-W-W-W-H works from ANY starting note. From G it '
          'needs one black key - F# - to keep the step sizes right. Same '
          'pattern, new key.',
      build: () => _melody('G major scale', _upDown(_scale(67))),
    ),
    Lesson(
      id: 'scale-f-major',
      title: 'F major scale',
      theory:
          'From F the recipe needs Bb (a black key) as its fourth note. '
          'Every major key is this same pattern with its own mix of white '
          'and black keys.',
      build: () => _melody('F major scale', _upDown(_scale(65))),
    ),
    Lesson(
      id: 'scale-d-major',
      title: 'D major scale',
      theory:
          'Two black keys this time: F# and C#. By now you are not '
          'memorizing keys - you are applying one recipe. That is the whole '
          'trick professionals use.',
      build: () => _melody('D major scale', _upDown(_scale(62))),
    ),
  ]),
  LessonLevel('4 · Chords - stacked building blocks', [
    Lesson(
      id: 'c-triad-broken',
      title: 'C major chord, broken',
      theory:
          'A major chord is three notes stacked with a fixed spacing: the '
          'root, then 4 half-steps up, then 3 more. From C: C E G. First '
          'play them one at a time - this "broken chord" is the shape your '
          'hand will hold.',
      build: () => _melody(
          'C major chord, broken', [60, 64, 67, 64, 60, 64, 67, 72, 67, 60]),
    ),
    Lesson(
      id: 'c-f-g-chords',
      title: 'C, F and G chords',
      theory:
          'Now press all three notes together. C, F and G major are the '
          'three chords behind thousands of songs. Same 4+3 spacing, three '
          'different roots.',
      build: () => _chords('C, F and G chords', [
        majorTriad(60), majorTriad(65), majorTriad(67), majorTriad(60), //
        majorTriad(65), majorTriad(67), majorTriad(60),
      ]),
    ),
    Lesson(
      id: 'minor-triads',
      title: 'Minor chords: Am and Dm',
      theory:
          'Flip the spacing - 3 half-steps then 4 - and the chord turns '
          'MINOR: sadder, darker. A minor is A C E; D minor is D F A. One '
          'tiny change, completely different mood.',
      build: () => _chords('Minor chords: Am and Dm', [
        minorTriad(57), minorTriad(62), minorTriad(57), //
        minorTriad(62), minorTriad(57),
      ]),
    ),
    Lesson(
      id: 'pop-progression',
      title: 'The pop progression: C G Am F',
      theory:
          'These four chords - C, G, A minor, F - power an absurd number of '
          'famous songs. Loop them until the changes feel automatic and you '
          'can already accompany half the radio.',
      build: () => _chords('The pop progression: C G Am F', [
        majorTriad(60), majorTriad(55), minorTriad(57), majorTriad(53), //
        majorTriad(60), majorTriad(55), minorTriad(57), majorTriad(53),
      ]),
    ),
  ]),
  LessonLevel('5 · Arpeggios - chords in motion', [
    Lesson(
      id: 'c-arpeggio',
      title: 'C arpeggio, two octaves',
      theory:
          'Play a chord one note at a time and keep climbing through the '
          'next octave: that is an arpeggio. C E G C E G C - the chord '
          'shape stretched across the keyboard.',
      build: () => _melody('C arpeggio, two octaves',
          _upDown([60, 64, 67, 72, 76, 79, 84])),
      octaveStrict: true,
    ),
    Lesson(
      id: 'g-f-arpeggios',
      title: 'G and F arpeggios',
      theory:
          'Arpeggios move like chords do: same 4+3 spacing from any root. '
          'G B D up and down, then F A C.',
      build: () => _melody('G and F arpeggios',
          _upDown([55, 59, 62, 67]) + _upDown([53, 57, 60, 65])),
    ),
    Lesson(
      id: 'am-arpeggio',
      title: 'A minor arpeggio',
      theory:
          'The minor shape (3+4) in motion: A C E A C E A. Compare its '
          'colour with the C major arpeggio - same keys area, different '
          'mood.',
      build: () =>
          _melody('A minor arpeggio', _upDown([57, 60, 64, 69, 72, 76, 81])),
    ),
    Lesson(
      id: 'alberti-bass',
      title: 'Alberti bass pattern',
      theory:
          'Break a chord in the order low-high-middle-high and repeat: '
          'C G E G. This "Alberti bass" is the classic left-hand engine of '
          'Mozart-era music - one chord shape, endless motion.',
      build: () => _melody('Alberti bass pattern', [
        60, 67, 64, 67, 60, 67, 64, 67, //
        65, 72, 69, 72, 65, 72, 69, 72,
        60, 67, 64, 67, 60,
      ]),
    ),
  ]),
  LessonLevel('6 · Play real melodies', [
    Lesson(
      id: 'twinkle',
      title: 'Twinkle Twinkle',
      theory:
          'Everything so far in one tune: it starts with a five-finger jump '
          '(C to G), walks down the scale, and never leaves C position + '
          'one note. Notice the patterns while you play.',
      build: () => _melody('Twinkle Twinkle', [
        60, 60, 67, 67, 69, 69, 67, //
        65, 65, 64, 64, 62, 62, 60,
      ]),
    ),
    Lesson(
      id: 'mary-lamb',
      title: 'Mary Had a Little Lamb',
      theory:
          'Three notes - E, D, C - carry the whole melody. Simple tunes are '
          'scale fragments in disguise; hear the pattern, not the notes.',
      build: () => _melody('Mary Had a Little Lamb', [
        64, 62, 60, 62, 64, 64, 64, //
        62, 62, 62, 64, 67, 67,
        64, 62, 60, 62, 64, 64, 64,
        64, 62, 62, 64, 62, 60,
      ]),
    ),
  ]),
  LessonLevel('7 · Left hand', [
    Lesson(
      id: 'bass-c-landmarks',
      title: 'Bass C landmarks',
      theory:
          'The left hand lives below middle C. On Yamaha keyboards middle C '
          'is labeled C3 - so the C an octave below that, C2, is your next '
          'landmark down. Find C3, then C2.',
      build: () => _melody('Bass C landmarks', [48, 36, 48, 36, 48]),
      octaveStrict: true,
    ),
    Lesson(
      id: 'left-hand-c-position',
      title: 'Left-hand C position',
      theory:
          'Pinky on C, thumb on G - the left hand mirrors the right. Same '
          'five-finger shape as C position, just down in the bass: C D E F G.',
      build: () =>
          _melody('Left-hand C position', _upDown([48, 50, 52, 53, 55])),
    ),
    Lesson(
      id: 'left-hand-c-scale',
      title: 'Left-hand C major scale',
      theory:
          'The same major-scale recipe, played by the left hand one octave '
          'below middle C. Get comfortable running it up and down here - '
          'you will use it to anchor bass lines.',
      build: () => _melody('Left-hand C major scale', _upDown(_scale(48))),
    ),
    Lesson(
      id: 'bass-roots',
      title: 'Bass roots C-G-Am-F',
      theory:
          'The left hand often just plays the chord\'s root - one note, low '
          'and steady, while the right hand plays the tune. C, G, A minor, F: '
          'the same four chords from the pop progression, reduced to roots.',
      build: () => _melody('Bass roots C-G-Am-F', [48, 43, 45, 41, 48, 43, 45, 41]),
    ),
  ]),
  LessonLevel('8 · Rhythm', [
    Lesson(
      id: 'rhythm-steady-quarters',
      title: 'Steady quarter notes',
      theory:
          'Now timing matters: this lesson runs on the clock instead of '
          'waiting for you. Play exactly when the falling block reaches the '
          'line. Turn on the metronome (the timer icon) to hear the beat.',
      build: () => _melody('Steady quarter notes', List.filled(16, 60)),
      continuous: true,
    ),
    Lesson(
      id: 'rhythm-quarters-rests',
      title: 'Quarters and rests',
      theory:
          'Not every beat gets a note. Play on beats 1 and 3 of each bar and '
          'stay silent - don\'t press anything - on beats 2 and 4. Counting '
          'through the rests is as much a skill as playing the notes.',
      build: () => _melodyWithRests(
          'Quarters and rests', List.generate(32, (i) => i.isEven ? 60 : null)),
      continuous: true,
    ),
    Lesson(
      id: 'rhythm-two-note',
      title: 'Two-note rhythm',
      theory:
          'Alternate between two notes in steady time: C, G, C, G. Keeping '
          'the rhythm even while the pitch changes is the real challenge '
          'here - don\'t let the jump throw off your timing.',
      build: () => _melody(
          'Two-note rhythm', List.generate(16, (i) => i.isEven ? 60 : 67)),
      continuous: true,
    ),
  ]),
];
