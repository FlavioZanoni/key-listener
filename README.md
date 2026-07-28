# Key Listener

A free, open source Android app for learning piano and keyboard with any MIDI file, in the style of Synthesia or Simply Piano. Load a `.mid` file, pick the track you want to learn, and play along on your real instrument while notes fall toward an on-screen keyboard.

No subscription, no account, no ads. Your keyboard, your MIDI files, your phone.

## Features

- **Falling-notes view** for any standard MIDI file, with the track you choose rendered on screen while the rest of the arrangement plays as accompaniment
- **Two-hand songs**: many arrangements put the left and right hand on separate tracks. Flip on "Two hands" in song select, pick a track for each, and both fall together in different colours. A hand selector in the practice screen switches between left, right, and both at any time; the hand you are not playing keeps playing as accompaniment
- **Real instrument sounds** through a bundled General MIDI soundfont, so songs sound like the actual music (velocities, instruments, and note durations from the file are respected)
- **Two practice modes**: wait mode (the song pauses until you play the right notes) and continuous mode (scored with timing grades, streaks, and a results screen)
- **Two ways to hear you play**:
  - **USB MIDI** (recommended): connect your keyboard's USB port to your phone and detection is instant and exact. Plug in mid-session and the app switches over automatically.
  - **Microphone**: score-informed pitch detection (FFT harmonic verification of the expected notes plus a general pitch tracker for wrong-note feedback), with a built-in calibration flow
- **Listen mode** that plays the full arrangement so you can hear how the piece should go
- **Practice tools** behind one labelled settings sheet, so nothing depends on remembering what an icon meant: A-B looping, playback speed (50/75/100%), metronome, restart, count-in
- **Built-in lessons** with progress tracking, covering note reading, both hands, rhythm, and octaves
- **Keyboard size setting** (61-key, 88-key, or auto). With a fixed size the app never draws extra keys; notes your instrument cannot reach are folded into range by octaves
- Octave-lenient matching by default, so a song written outside your keyboard's range is still playable

## Getting started

1. Install the APK from the [releases page](../../releases), or build from source (below).
2. Open the app and pick a `.mid` file from your phone.
3. Choose the track you want to learn (for most piano arrangements that is the piano or melody track). Tracks are listed per instrument, so files that pack several instruments into one track chunk still let you pick just yours.
4. Pick wait mode to learn, continuous mode to test yourself, or the headphones button to just listen.

### Connecting your keyboard over USB MIDI (recommended)

If your keyboard has a USB port (often labeled USB-TO-HOST), connect it to your phone with a USB cable plus a USB-OTG or USB-C adapter. The app detects it automatically, no setup needed, and detection becomes essentially perfect. Most keyboards made in the last 15 years are class-compliant and work out of the box.

### Using the microphone instead

No cable? The app can listen to your instrument through the phone microphone. Run the calibration on the mic test page first, and play at the same volume you calibrated at. See the known issues below before relying on this.

## Known issues and honest limitations

- **Mic detection is not great.** It works reasonably well in a quiet room on clear single notes and simple chords, but it is the hard version of the problem and it will miss notes and occasionally flag wrong ones.
- **Mic detection while the accompaniment is playing is genuinely unreliable.** The phone is playing music out of its speaker while trying to hear your instrument over it. Dense arrangements can drown out your playing almost completely. The app quiets the accompaniment mix and avoids doubling the notes you are about to play, but physics wins. If you practice by mic, consider muting the other instruments (the piano button in the top bar), or better:
- **Use USB MIDI.** Seriously. A cable costs a few dollars and removes every detection problem at once: you get the full accompaniment mix and exact, instant note detection at the same time. The mic path exists as a fallback, not as the recommended experience.
- Very low bass notes played close together are physically hard to tell apart by mic (an FFT resolution limit); wait mode has a grace mechanism so chords with merged bass notes still complete.
- Stacked octaves (the same note in two octaves at once) cannot always be distinguished by mic.
- SMPTE-timed MIDI files are not supported (almost all files use metrical timing and load fine).

## Building from source

Requires Flutter (stable channel, 3.44 or newer).

```sh
flutter pub get
flutter test
flutter build apk --release
```

The APK lands in `build/app/outputs/flutter-apk/app-release.apk`. Releases are also built automatically by the GitHub Actions workflow in `.github/workflows/release.yml` whenever a `v*` tag is pushed.

Note: do not upgrade the Android Gradle Plugin to 9.x for now; the `file_picker` plugin is not compatible with it yet (the Kotlin build warning during the build is expected and harmless).

## How detection works (short version)

The mic path is score-informed: the app knows which notes are expected next and verifies their harmonic series in the FFT spectrum instead of guessing blind. A general pitch tracker (YIN) runs alongside to catch wrong notes and act as a fallback. Notes must show a fresh attack to count again (so a ringing note cannot satisfy the next expectation), and detection latency is compensated so timing grades judge when you pressed the key, not when the phone finished analyzing the audio.

The MIDI path just reads note-on and note-off events from the cable. That is why it is recommended.

## Credits

- Soundfont: TimGM6mb by Tim Brechbill (a General MIDI soundfont, also distributed with MuseScore)
- MIDI parsing: [dart_midi_pro](https://pub.dev/packages/dart_midi_pro), synth: [flutter_midi_pro](https://pub.dev/packages/flutter_midi_pro) (FluidSynth), USB MIDI: [flutter_midi_command](https://pub.dev/packages/flutter_midi_command)
