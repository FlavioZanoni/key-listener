import 'dart:typed_data';

import 'package:dart_midi_pro/dart_midi_pro.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:key_listener/midi/midi_loader.dart';

const int _ticksPerBeat = 480;

/// Builds a minimal format-1 SMF fixture:
/// - track 0 ("tempo track"): starts at 120 BPM, changes to 60 BPM at
///    tick 960 (2 quarter notes in).
/// - track 1 ("Piano"): 3 notes.
///      * Note A: pitch 60, tick 0 -> 480 (closed via a velocity-0 NoteOn,
///        i.e. the "note-on used as note-off" convention). Entirely within
///        the 120 BPM segment: 480 ticks @ 120 BPM = 500 ms.
///      * Note C: pitch 67, tick 720 -> 1200. Straddles the tempo change at
///        tick 960, so converting it correctly requires integrating across
///        both tempo segments.
///      * Note B: pitch 64, tick 960 -> 1440, i.e. entirely after the tempo
///        change, closed via a real NoteOff event.
Uint8List _buildFixture() {
  final tempoTrack = <MidiEvent>[
    SetTempoEvent()
      ..deltaTime = 0
      ..microsecondsPerBeat = 500000, // 120 BPM
    SetTempoEvent()
      ..deltaTime = 960
      ..microsecondsPerBeat = 1000000, // 60 BPM, at tick 960
    EndOfTrackEvent()..deltaTime = 0,
  ];

  final noteTrack = <MidiEvent>[
    TrackNameEvent()
      ..deltaTime = 0
      ..text = 'Piano',
    NoteOnEvent()
      ..deltaTime = 0
      ..noteNumber = 60
      ..velocity = 100
      ..channel = 0, // Note A start (tick 0)
    NoteOnEvent()
      ..deltaTime = 480
      ..noteNumber = 60
      ..velocity = 0 // velocity-0 NoteOn == NoteOff
      ..channel = 0, // Note A end (tick 480)
    NoteOnEvent()
      ..deltaTime = 240
      ..noteNumber = 67
      ..velocity = 90
      ..channel = 0, // Note C start (tick 720)
    NoteOnEvent()
      ..deltaTime = 240
      ..noteNumber = 64
      ..velocity = 100
      ..channel = 0, // Note B start (tick 960)
    NoteOffEvent()
      ..deltaTime = 240
      ..noteNumber = 67
      ..velocity = 64
      ..channel = 0, // Note C end (tick 1200)
    NoteOffEvent()
      ..deltaTime = 240
      ..noteNumber = 64
      ..velocity = 64
      ..channel = 0, // Note B end (tick 1440)
    EndOfTrackEvent()..deltaTime = 0,
  ];

  final midiFile = MidiFile(
    [tempoTrack, noteTrack],
    MidiHeader(format: 1, numTracks: 2, ticksPerBeat: _ticksPerBeat),
  );

  final bytes = MidiWriter().writeMidiToBuffer(midiFile);
  return Uint8List.fromList(bytes);
}

void main() {
  group('MidiLoader.load', () {
    late Uint8List fixture;

    setUp(() {
      fixture = _buildFixture();
    });

    test('uses the provided title', () {
      final song = MidiLoader.load(fixture, title: 'My Song');
      expect(song.title, 'My Song');
    });

    test('defaults the title to Untitled', () {
      final song = MidiLoader.load(fixture);
      expect(song.title, 'Untitled');
    });

    test('drops the empty tempo track and keeps only the note track', () {
      final song = MidiLoader.load(fixture);
      expect(song.tracks, hasLength(1));
      expect(song.tracks.single.index, 0);
      expect(song.tracks.single.name, 'Piano');
      expect(song.tracks.single.noteCount, 3);
    });

    test('parses note count, pitches, and merges+sorts by startMs', () {
      final song = MidiLoader.load(fixture);
      expect(song.notes, hasLength(3));
      expect(song.notes.map((n) => n.pitch).toList(), [60, 67, 64]);
      // All notes came from the one surviving track, remapped to index 0.
      expect(song.notes.every((n) => n.track == 0), isTrue);
    });

    test('note A (before the tempo change, closed via velocity-0 NoteOn)', () {
      final song = MidiLoader.load(fixture);
      final a = song.notes[0];
      expect(a.pitch, 60);
      expect(a.startMs, 0);
      // 480 ticks @ 120 BPM (500000 us / 480 ticks per beat) = 500 ms.
      expect(a.durationMs, 500);
    });

    test('note C straddles the tempo change: integration across segments', () {
      final song = MidiLoader.load(fixture);
      final c = song.notes[1];
      expect(c.pitch, 67);
      // Starts 720 ticks in, fully within the 120 BPM segment: 750 ms.
      expect(c.startMs, 750);
      // Ends at tick 1200: 240 ticks left in the 120 BPM segment (250 ms)
      // plus 240 ticks in the new 60 BPM segment (500 ms) = 1500 ms total,
      // i.e. a duration of 750 ms computed by integrating two tempos.
      expect(c.durationMs, 750);
    });

    test('note B starts and ends entirely after the tempo change', () {
      final song = MidiLoader.load(fixture);
      final b = song.notes[2];
      expect(b.pitch, 64);
      // tick 960 is exactly the tempo-change boundary: 2 quarter notes at
      // 120 BPM = 1000 ms.
      expect(b.startMs, 1000);
      // 480 ticks @ 60 BPM (1000000 us / 480 ticks per beat) = 1000 ms.
      expect(b.durationMs, 1000);
    });

    test('throws a clear FormatException for SMPTE time division', () {
      final smpteHeaderFile = MidiFile(
        [
          [EndOfTrackEvent()..deltaTime = 0],
        ],
        MidiHeader(
          format: 0,
          numTracks: 1,
          framesPerSecond: 30,
          ticksPerFrame: 80,
        ),
      );
      final bytes = Uint8List.fromList(
        MidiWriter().writeMidiToBuffer(smpteHeaderFile),
      );

      expect(
        () => MidiLoader.load(bytes),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('MidiLoader.load Format 0 with multiple channels', () {
    /// Builds a format-0 SMF fixture with one track chunk carrying notes on
    /// two different channels with different ProgramChanges:
    /// - Channel 0: program 0 (piano), note at pitch 60 (C4)
    /// - Channel 1: program 33 (acoustic bass), note at pitch 36 (C2)
    // ignore: no_leading_underscores_for_local_identifiers
    Uint8List buildFormat0Fixture() {
      final mixedTrack = <MidiEvent>[
        TrackNameEvent()
          ..deltaTime = 0
          ..text = 'Mixed',
        ProgramChangeMidiEvent()
          ..deltaTime = 0
          ..channel = 0
          ..programNumber = 0, // Piano
        ProgramChangeMidiEvent()
          ..deltaTime = 0
          ..channel = 1
          ..programNumber = 33, // Acoustic Bass
        NoteOnEvent()
          ..deltaTime = 0
          ..noteNumber = 60
          ..velocity = 100
          ..channel = 0, // Channel 0 note start
        NoteOnEvent()
          ..deltaTime = 0
          ..noteNumber = 36
          ..velocity = 100
          ..channel = 1, // Channel 1 note start
        NoteOffEvent()
          ..deltaTime = 480
          ..noteNumber = 60
          ..velocity = 64
          ..channel = 0, // Channel 0 note end
        NoteOffEvent()
          ..deltaTime = 0
          ..noteNumber = 36
          ..velocity = 64
          ..channel = 1, // Channel 1 note end
        EndOfTrackEvent()..deltaTime = 0,
      ];

      final midiFile = MidiFile(
        [mixedTrack],
        MidiHeader(format: 0, numTracks: 1, ticksPerBeat: _ticksPerBeat),
      );

      final bytes = MidiWriter().writeMidiToBuffer(midiFile);
      return Uint8List.fromList(bytes);
    }

    late Uint8List fixture;

    setUp(() {
      fixture = buildFormat0Fixture();
    });

    test('splits a single track with multiple channels into separate SongTracks', () {
      final song = MidiLoader.load(fixture);

      // Should have 2 tracks (one per channel).
      expect(song.tracks, hasLength(2));

      // First track should be for channel 0 with piano program.
      expect(song.tracks[0].name, 'Mixed (ch 1)'); // 1-based channel
      expect(song.tracks[0].program, 0); // Piano
      expect(song.tracks[0].noteCount, 1);

      // Second track should be for channel 1 with acoustic bass program.
      expect(song.tracks[1].name, 'Mixed (ch 2)'); // 1-based channel
      expect(song.tracks[1].program, 33); // Acoustic Bass
      expect(song.tracks[1].noteCount, 1);
    });

    test('assigns notes to the correct track based on their channel', () {
      final song = MidiLoader.load(fixture);

      expect(song.notes, hasLength(2));

      // Channel 0 note should point to track 0.
      final note0 = song.notes.firstWhere((n) => n.pitch == 60);
      expect(note0.track, 0);

      // Channel 1 note should point to track 1.
      final note1 = song.notes.firstWhere((n) => n.pitch == 36);
      expect(note1.track, 1);
    });
  });
}
