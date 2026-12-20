# DiceTherapy for iOS (AUv3)

AUv3 instrument (`aumu`) with MIDI output, plus a container app that plays it on its own.
The full plan is in [`../docs/ios-auv3-plan.md`](../docs/ios-auv3-plan.md). **Current state: Phase 4** (rolled
patterns play in time with the host or the app's own clock on the 16 built-in voices, ported from the web app,
and go out as MIDI. Live MIDI input still plays the Phase 1 test tone).

## Layout

```
project.yml            XcodeGen spec (the source of truth for the Xcode project)
App/                   container app: AVAudioSession, AVAudioEngine hosting the AU in-process, test keyboard,
                       VirtualMIDIOut (CoreMIDI virtual source "DiceTherapy" = standalone MIDI out)
AUExtension/           extension: Info.plist (AudioComponents) + AudioUnitViewController (AU factory + view)
Shared/
  AudioUnit/           DTAudioUnit (ObjC++ AUAudioUnit), AudioUnitInfo.swift (component description)
  Kernel/              C++ real-time code: DTKernel (events, render), PatternPlayer (clock, steps, MIDI out,
                       lane output modes), PatternExchange (lock-free pattern handover), VoiceBank (16 lanes x 4
                       instances) with MelodyVoices / DrumVoices (ports of js/audio), Mixer (pan, sends, delay,
                       duck, compressor), Automation + DspBits (Web Audio-like envelopes, biquad), TestToneVoice
  DSP/daisysp/         vendored DaisySP files (MIT); see VENDORED.md for the commit
UI/                    SwiftUI views shared by app and extension: TestToneView (volume), SequencerView
                       (SequencerModel owns the Session: Roll, Play/Stop, tempo, playhead)
Tests/Kernel/          PatternPlayer and VoiceBank/Mixer tests, plain C++, run on the Mac
Packages/DiceSequencer/
  Sources/DTPattern/   DTPattern.h: the flat pattern (plain C) the kernel plays; filled by Session
  Sources/DiceSequencer/
    Core/              Dice (random source; seedable mulberry32), JS-compatible numeric helpers
    Data/              scales, tunings, world rhythms
    Theory/            consonance, spelling, scale context, chords
    Sequencer/         timeline, roles, drums, lanes, rhythm, melody, Session
    Model/             Snapshot (web format v2, write only for now), Session -> DTPattern
  Tests/               golden tests against the web app (Resources/golden.json)
```

Shared/ and UI/ are compiled into both targets; both targets link the DiceSequencer package. The app registers `DTAudioUnit` with
`AUAudioUnit.registerSubclass` so it runs in-process. Hosts load the extension.

## Identity

| | |
|---|---|
| App bundle ID | `com.domenicocipriani.dicetherapy` |
| Extension bundle ID | `com.domenicocipriani.dicetherapy.auv3` |
| AU type / subtype / manufacturer | `aumu` / `dthr` / `Dcip` |
| Team | `942QZZDHJ8` |
| Minimum iOS | 16.0 |

The component description is in two places: `AUExtension/Info.plist` and `Shared/AudioUnit/AudioUnitInfo.swift`.
Keep them in sync. When you change the AU's interface, bump `version` in both so hosts refresh their cache.

## Build

The project file is generated from `project.yml`. After you add or remove files, or edit `project.yml`, regenerate it:

```sh
cd ios
~/.local/opt/xcodegen/bin/xcodegen generate   # XcodeGen 2.42.0
```

On this machine (macOS 14, Xcode 15.4), Homebrew can't install XcodeGen, and XcodeGen 2.43+ writes the
Xcode 16 project format, which Xcode 15.4 can't open. So the 2.42.0 release binary is in `~/.local/opt/xcodegen`.

Command-line check build (no signing):

```sh
xcodebuild -project DiceTherapy.xcodeproj -target DiceTherapy -sdk iphoneos -arch arm64 -configuration Debug \
  SYMROOT="$PWD/build" CODE_SIGNING_ALLOWED=NO build
```

`SYMROOT` is needed since the package: a `-target` build otherwise puts the package's products in its own
build folder, where the app can't find them.

## Sequencer and golden tests

`Packages/DiceSequencer` is a line-by-line port of the web app's `js/sequencer`, `js/theory`, `js/data` and
`js/core/util.js`. All randomness goes through `Dice`, in the same order as the JS calls `Math.random`, so a
seeded `Dice` makes exactly the web app's pattern. Where JavaScript arithmetic differs from Swift's, the port
uses helpers that follow JavaScript (`jsRound`, `jsRem`, `stableSorted`).

```sh
node --no-warnings tools/golden/generate.mjs     # from the repo root: run the JS, write golden.json
cd ios/Packages/DiceSequencer && swift test      # run the Swift port on the same cases and compare
```

The cases: 24 plain rolls, 24 rolls with other pattern lengths, rhythm-source and microtonal settings,
12 runs through every editing method, and every scale once. Each compares the snapshot, the spelling and
chord labels, and (except the scale cases) the flat pattern and note coverage. **Change the JS sequencer, then
regenerate the golden file and port the change**: the tests fail until both agree.

## Kernel tests

`PatternPlayer` and `PatternExchange` use no Apple headers, so they are tested on the Mac with plain clang:

```sh
cd ios && mkdir -p build && clang++ -std=c++17 -O1 -Wall -Wextra -IShared/Kernel \
  -IPackages/DiceSequencer/Sources/DTPattern/include Tests/Kernel/pattern_player_test.cpp \
  -o build/pattern_player_test && build/pattern_player_test
```

The voices, the mixer and their DSP pieces too (DaisySP's oscillator is compiled in). The test also prints the
render speed and writes `build/voices_demo.wav`: each lane alone for two bars, then all together.

```sh
cd ios && clang++ -std=c++17 -O2 -Wall -Wextra -IShared/Kernel -IShared/DSP/daisysp -IShared/DSP/daisysp/Utility \
  -IPackages/DiceSequencer/Sources/DTPattern/include Tests/Kernel/voice_bank_test.cpp \
  Shared/DSP/daisysp/Synthesis/oscillator.cpp -o build/voice_bank_test && build/voice_bank_test
```

## Running on a device

To run on a device, open `DiceTherapy.xcodeproj` and select the **DiceTherapy** scheme. Xcode 15.4 first
asks you to install the iOS 17.5 platform (Settings > Platforms). Run the app once so iOS registers the extension.

## Phase 1 test on the device

1. Run the DiceTherapy app: the on-screen keyboard plays the saw test tone, and the slider is the master volume.
   **Standalone MIDI out:** in another app (a synth app, AUM, Drambo...), choose **DiceTherapy** as the MIDI
   input. The keys you play in DiceTherapy then play that synth too. Keep DiceTherapy running in the background (background audio is on).
2. In **AUM**: add DiceTherapy as an instrument (Domenico Cipriani: DiceTherapy) and route a keyboard to it.
   Notes play the test tone.
3. In AUM's MIDI routing, DiceTherapy appears as a MIDI source ("DiceTherapy Out"). Route it to another synth:
   the notes you play pass through to it.

## Phase 3 test on the device

1. **App:** Roll, then Play. All 16 lanes play the test tone at the tempo set by the slider, and the step ruler follows.
   Roll while playing: the new pattern takes over on the next step. Another app that takes the **DiceTherapy**
   virtual source gets every lane on its own channel (lane k = channel k: melody lanes 1–8, drums 9–16, drums all on
   C3 = note 48) in time with the audio.
2. **AUM:** load DiceTherapy, tap Roll in its window, start AUM's transport. The pattern plays at AUM's tempo
   (or Link's), lined up to AUM's bars. Changing the tempo, stopping, restarting and looping should all follow.
   Stopping sends note-offs and All Notes Off.
3. **MIDI out:** route "DiceTherapy Out" to a multitimbral synth or several synths on channels 1–16. With a
   microtonal scale (24-TET, Partch JI), notes carry a pitch bend: the receiving synth needs its bend range at ±2
   semitones, which DiceTherapy sends as RPN 0 on every start.

## Phase 4 test on the device

1. **App:** Roll, then Play. Each lane now has its own instrument, as in the browser: saw bass, square, triangle lead
   (vibrato on long notes), FM bell, acid, pluck, pad, organ, and the synthesised kit. The kick ducks the synths, and
   the dotted-8th delay follows the tempo. Roll the same kind of pattern in the browser and compare by ear.
2. **No clicks or dropouts** at small buffer sizes (AUM at 64–128 frames), and none when stopping mid-note.
3. **CPU:** Instruments' Time Profiler on the oldest supported device, all 16 lanes busy: well under 10%.
4. **Output modes** (`-[DTAudioUnit setOutput:forLane:]`, no UI yet): a lane set to MIDI plays only on MIDI out,
   one set to Internal sends no MIDI. Default: Both.
