import 'dart:typed_data';

import 'package:dart_midi_pro/dart_midi_pro.dart';

import 'package:key_listener/models/song.dart';

/// Converts a Standard MIDI File (SMF) into the app's [Song] model.
class MidiLoader {
  /// Parse SMF [bytes] into a [Song]. [title] is typically the file name.
  ///
  /// Throws a [FormatException] if the file uses SMPTE-based time division
  /// (frames-per-second timing) instead of ticks-per-quarter-note, since that
  /// scheme is not supported.
  static Song load(Uint8List bytes, {String title = 'Untitled'}) {
    final midiFile = MidiParser().parseMidiFromBuffer(bytes);
    final ticksPerBeat = midiFile.header.ticksPerBeat;

    if (ticksPerBeat == null) {
      throw const FormatException(
        'MidiLoader: this file uses SMPTE (frames-per-second) time '
        'division, which is not supported. Only ticks-per-quarter-note '
        '(metrical) MIDI files can be loaded.',
      );
    }

    final tempoMap = _TempoMap.build(midiFile.tracks, ticksPerBeat);

    // First pass: build notes per track.
    final rawNotesByTrack = <List<_RawNote>>[];
    final trackNames = <String>[];

    for (var trackIndex = 0; trackIndex < midiFile.tracks.length; trackIndex++) {
      final track = midiFile.tracks[trackIndex];
      rawNotesByTrack.add(_parseTrack(track, tempoMap));
      trackNames.add(_trackName(track, trackIndex));
    }

    // Second pass: group notes by (trackIndex, channel) and drop empty groups.
    // For each group, check if multiple channels exist in the chunk.
    final songTracks = <SongTrack>[];
    final allNotes = <NoteEvent>[];
    var nextIndex = 0;

    for (var trackIndex = 0; trackIndex < rawNotesByTrack.length; trackIndex++) {
      final rawNotes = rawNotesByTrack[trackIndex];
      if (rawNotes.isEmpty) continue;

      final midiTrack = midiFile.tracks[trackIndex];

      // Channels that have notes in this chunk, in channel order so the
      // track picker lists them predictably rather than in first-note order.
      final channelsInTrack = <int>{
        for (final raw in rawNotes) raw.channel
      }.toList()
        ..sort();

      // For each channel, create a SongTrack and add its notes.
      for (final channel in channelsInTrack) {
        final channelNotes = rawNotes.where((n) => n.channel == channel).toList();
        if (channelNotes.isEmpty) continue;

        final finalIndex = nextIndex++;

        // Disambiguate name if this chunk has multiple channels.
        var trackName = trackNames[trackIndex];
        if (channelsInTrack.length > 1) {
          // 1-based channel number for human readability.
          trackName = '$trackName (ch ${channel + 1})';
        }

        songTracks.add(SongTrack(
          index: finalIndex,
          name: trackName,
          noteCount: channelNotes.length,
          program: _trackProgram(midiTrack, channel),
        ));

        for (final raw in channelNotes) {
          allNotes.add(NoteEvent(
            pitch: raw.pitch,
            startMs: raw.startMs,
            durationMs: raw.durationMs,
            track: finalIndex,
            velocity: raw.velocity,
          ));
        }
      }
    }

    allNotes.sort((a, b) => a.startMs.compareTo(b.startMs));

    return Song(
      title: title,
      tracks: songTracks,
      notes: allNotes,
      beats: _buildBeats(midiFile.tracks, tempoMap, ticksPerBeat),
    );
  }

  /// Quarter-note beat grid across the whole song, with bar-start accents
  /// derived from TimeSignature meta events (default 4/4).
  static List<Beat> _buildBeats(
      List<List<MidiEvent>> tracks, _TempoMap tempoMap, int ticksPerBeat) {
    // Collect time-signature changes: (tick, bar length in ticks).
    final sigs = <(int, int)>[];
    var endTick = 0;
    for (final track in tracks) {
      var tick = 0;
      for (final event in track) {
        tick += event.deltaTime;
        if (event is TimeSignatureEvent && event.denominator > 0) {
          final barTicks =
              (event.numerator * 4 * ticksPerBeat) ~/ event.denominator;
          if (barTicks > 0) sigs.add((tick, barTicks));
        }
      }
      if (tick > endTick) endTick = tick;
    }
    sigs.sort((a, b) => a.$1.compareTo(b.$1));
    if (sigs.isEmpty || sigs.first.$1 != 0) {
      sigs.insert(0, (0, 4 * ticksPerBeat)); // MIDI default: 4/4
    }

    final beats = <Beat>[];
    var sigIndex = 0;
    // Cap the grid so a malformed file with a huge end tick can't allocate
    // an unbounded list on the UI isolate (50k beats ≈ 7 hours at 120 BPM).
    final maxTick = endTick.clamp(0, 50000 * ticksPerBeat);
    for (var tick = 0; tick <= maxTick; tick += ticksPerBeat) {
      while (sigIndex + 1 < sigs.length && sigs[sigIndex + 1].$1 <= tick) {
        sigIndex++;
      }
      final (sigStart, barTicks) = sigs[sigIndex];
      beats.add(Beat(
        tempoMap.tickToMs(tick),
        accent: (tick - sigStart) % barTicks == 0,
      ));
    }
    return beats;
  }

  /// Finds a human-readable name for [track], falling back to a generic
  /// 1-based "Track N" label (matching common DAW conventions) when there is
  /// no TrackName meta event.
  static String _trackName(List<MidiEvent> track, int trackIndex) {
    for (final event in track) {
      if (event is TrackNameEvent && event.text.trim().isNotEmpty) {
        return event.text.trim();
      }
    }
    return 'Track ${trackIndex + 1}';
  }

  /// Walks a single track, matching NoteOn/NoteOff pairs (by channel+pitch,
  /// FIFO order) and converting their absolute-tick positions to milliseconds
  /// via [tempoMap]. Unterminated notes are closed at the track's last event
  /// tick.
  static List<_RawNote> _parseTrack(List<MidiEvent> track, _TempoMap tempoMap) {
    final notes = <_RawNote>[];
    // pending[channel][pitch] = FIFO queue of (absolute tick, velocity) for
    // each unmatched NoteOn.
    final pending = <int, Map<int, List<(int, int)>>>{};
    var tick = 0;

    void closeEarliest(int channel, int pitch, int endTick) {
      final queue = pending[channel]?[pitch];
      if (queue == null || queue.isEmpty) return; // stray NoteOff, ignore
      final (startTick, velocity) = queue.removeAt(0);
      final startMs = tempoMap.tickToMs(startTick);
      final endMs = tempoMap.tickToMs(endTick);
      final durationMs = endMs - startMs;
      notes.add(_RawNote(
        pitch: pitch,
        startMs: startMs,
        durationMs: durationMs < 0 ? 0 : durationMs,
        velocity: velocity,
        channel: channel,
      ));
    }

    for (final event in track) {
      tick += event.deltaTime;

      if (event is NoteOnEvent) {
        // Channel 10 (index 9) is percussion by the General MIDI standard:
        // its "pitches" are drum-kit slots, not notes. Playing them as
        // piano tones renders hi-hat patterns as a wall of bass notes, and
        // a drum track can win the "most notes" default-track pick.
        if (event.channel == 9) continue;
        if (event.velocity == 0) {
          // NoteOn with velocity 0 is a NoteOff in disguise.
          closeEarliest(event.channel, event.noteNumber, tick);
        } else {
          final byPitch = pending.putIfAbsent(event.channel, () => {});
          byPitch
              .putIfAbsent(event.noteNumber, () => [])
              .add((tick, event.velocity));
        }
      } else if (event is NoteOffEvent) {
        closeEarliest(event.channel, event.noteNumber, tick);
      }
    }

    // Anything still pending never got a NoteOff: close it at the track's
    // last event time.
    final lastTick = tick;
    for (final channelEntry in pending.entries) {
      final channel = channelEntry.key;
      for (final entry in channelEntry.value.entries) {
        final pitch = entry.key;
        for (final (startTick, velocity) in entry.value) {
          final startMs = tempoMap.tickToMs(startTick);
          final endMs = tempoMap.tickToMs(lastTick);
          final durationMs = endMs - startMs;
          notes.add(_RawNote(
            pitch: pitch,
            startMs: startMs,
            durationMs: durationMs < 0 ? 0 : durationMs,
            velocity: velocity,
            channel: channel,
          ));
        }
      }
    }

    return notes;
  }

  /// General MIDI program (instrument) for a given channel in [track]:
  /// first ProgramChange on that channel wins. Falls back to the first
  /// ProgramChange in the track, then piano (0).
  static int _trackProgram(List<MidiEvent> track, int channel) {
    // Nullable, not a 0 sentinel: program 0 is Acoustic Grand Piano, the most
    // common patch there is, so `firstProgram == 0` cannot mean "unset".
    int? firstProgram;
    for (final event in track) {
      if (event is ProgramChangeMidiEvent) {
        firstProgram ??= event.programNumber;
        if (event.channel == channel) return event.programNumber;
      }
    }
    return firstProgram ?? 0;
  }
}

/// A parsed note before track-index remapping.
class _RawNote {
  final int pitch;
  final int startMs;
  final int durationMs;
  final int velocity;
  final int channel; // MIDI channel 0-15

  const _RawNote({
    required this.pitch,
    required this.startMs,
    required this.durationMs,
    required this.velocity,
    required this.channel,
  });
}

/// One tempo change: the microseconds-per-quarter-note in effect starting at
/// [tick] (absolute, from the start of the file).
class _TempoChange {
  final int tick;
  final int microsecondsPerBeat;

  const _TempoChange(this.tick, this.microsecondsPerBeat);
}

/// Maps absolute MIDI ticks to absolute milliseconds by integrating across
/// however many tempo changes occurred before that tick.
///
/// SMF format 1 conventionally puts all SetTempo events in track 0, but we
/// scan every track defensively (format 0 files interleave everything in a
/// single track, and some non-conformant files scatter tempo events).
class _TempoMap {
  /// Sorted ascending by tick; always has an entry at tick 0.
  final List<_TempoChange> _changes;
  final int ticksPerBeat;

  _TempoMap._(this._changes, this.ticksPerBeat);

  factory _TempoMap.build(List<List<MidiEvent>> tracks, int ticksPerBeat) {
    final changes = <_TempoChange>[];
    for (final track in tracks) {
      var tick = 0;
      for (final event in track) {
        tick += event.deltaTime;
        if (event is SetTempoEvent) {
          changes.add(_TempoChange(tick, event.microsecondsPerBeat));
        }
      }
    }
    changes.sort((a, b) => a.tick.compareTo(b.tick));

    if (changes.isEmpty || changes.first.tick != 0) {
      // Default tempo per the MIDI spec: 500000 us/quarter note (120 BPM).
      changes.insert(0, const _TempoChange(0, 500000));
    }

    return _TempoMap._(changes, ticksPerBeat);
  }

  /// Converts an absolute tick count to absolute milliseconds from the start
  /// of the file, integrating microseconds-per-tick across every tempo
  /// segment up to [targetTick].
  int tickToMs(int targetTick) {
    var micros = 0.0;

    for (var i = 0; i < _changes.length; i++) {
      final segmentStart = _changes[i].tick;
      if (targetTick <= segmentStart) break;

      final segmentEnd = i + 1 < _changes.length ? _changes[i + 1].tick : targetTick;
      final end = segmentEnd < targetTick ? segmentEnd : targetTick;

      final microsPerTick = _changes[i].microsecondsPerBeat / ticksPerBeat;
      micros += (end - segmentStart) * microsPerTick;
    }

    return (micros / 1000).round();
  }
}
