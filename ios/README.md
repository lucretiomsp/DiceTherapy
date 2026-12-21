# DiceTherapy for iOS (AUv3)

AUv3 instrument (`aumu`) with MIDI output, plus a container app that plays it on its own.
The full plan is in [`../docs/ios-auv3-plan.md`](../docs/ios-auv3-plan.md). **Current state: Phase 6** (rolled
patterns play in time with the host or the app's own clock on the 16 built-in voices, ported from the web app,
and go out as MIDI. Mix parameters, pattern slots, undo/redo, presets, and the whole state saved with the host
project. The SwiftUI UI does everything the web UI does, from a small AU window to full screen. Live MIDI input
still plays the Phase 1 test tone).

## Layout

```
project.yml            XcodeGen spec (the source of truth for the Xcode project)
App/                   container app: AudioHost (AVAudioSession events, AVAudioEngine hosting the AU in-process,
                       the state file), VirtualMIDIOut (CoreMIDI virtual source "DiceTherapy" + an output port to one
                       destination = standalone MIDI out and clock), MIDIRouting (port choices, kept across launches)
AUExtension/           extension: Info.plist (AudioComponents) + AudioUnitViewController (AU factory + view)
Shared/
  AudioUnit/           DTAudioUnit (ObjC++ AUAudioUnit: kernel, parameter tree, fullState), DiceTherapyAudioUnit
                       (its Swift subclass: factory and user presets), AudioUnitInfo.swift (component description)
  Kernel/              C++ real-time code: DTKernel (events, render), PatternPlayer (clock, steps, MIDI out,
                       lane output modes), PatternExchange (lock-free pattern handover), VoiceBank (16 lanes x 4
                       instances) with MelodyVoices / DrumVoices (ports of js/audio), Mixer (pan, sends, delay,
                       duck, compressor), Automation + DspBits (Web Audio-like envelopes, biquad), TestToneVoice
  DSP/daisysp/         vendored DaisySP files (MIT); see VENDORED.md for the commit
UI/                    SwiftUI, shared by app and extension: SequencerModel (owns the Workspace; every user action;
                       keeps pattern, mute, mix and saved document in step with the AU; polls the playhead),
                       LaneInfo (what a lane shows, as values), MainView (the three layouts, shortcuts, Info sheet),
                       LanesPane / LaneRow / LaneGrid (Canvas step grid, tap and hold-drag), HeroView, DieButton,
                       SlotsPanel, ControlsPanel + OutputPanel (+ MIDIPortsView, app only), MIDIPortSettings,
                       TopBar, Theme (the web's colours and type)
Tests/Kernel/          PatternPlayer and VoiceBank/Mixer tests, plain C++, run on the Mac
Packages/DiceSequencer/
  Sources/DTPattern/   DTPattern.h: the flat pattern (plain C) the kernel plays; filled by Session
  Sources/DiceSequencer/
    Core/              Dice (random source; seedable mulberry32), JS-compatible numeric helpers
    Data/              scales, tunings, world rhythms
    Theory/            consonance, spelling, scale context, chords
    Sequencer/         timeline, roles, drums, lanes, rhythm, melody, Session
    Export/            Coypu script (js/export/coypu.js)
    Model/             Snapshot (web format v2) and Restore, History (undo/redo), PatternBank, Workspace +
                       SequencerDocument (what is saved), FactoryPresets, Session -> DTPattern
  Tests/               golden tests against the web app (Resources/golden.json), workspace/history tests
```

Shared/ and UI/ are compiled into both targets; both targets link the DiceSequencer package. The app registers
`DiceTherapyAudioUnit` with `AUAudioUnit.registerSubclass` so it runs in-process. Hosts load the extension.

## State, parameters and presets

- **Parameters** (`DTAudioUnit.h`): master volume (address 0), then per lane k at `100 + 4k + field`: Volume
  (0..2), Pan, Mute, Output (Internal / MIDI / Both, marked expert). Never renumber: hosts save automation by address.
  The lane's Mute parameter and the pattern's mute are the same thing: `SequencerModel` keeps them in step.
- **fullState** = AUAudioUnit's own dictionary + `diceTherapy.parameters` (every parameter by address) +
  `diceTherapy.document` (`SequencerDocument` JSON: the live session as a web snapshot v2, the 16-slot pattern bank,
  the checkpoint) + `diceTherapy.stateVersion`. Undo history is not saved.
- **Factory presets** are rolls with fixed seeds (`FactoryPreset.all`); loading one replaces the pattern in the active
  slot (undoable) and keeps the mix. **User presets** are whole states, in AUAudioUnit's preset store.
- The **standalone app** saves the same fullState to `Application Support/DiceTherapy/state.plist`.
- A **slot switch while playing** waits for the next bar line in the kernel (`DTPattern.section` / `startOnBar`).

## Identity

| | |
|---|---|
| App bundle ID | `com.domenicocipriani.dicetherapy` |
| Extension bundle ID | `com.domenicocipriani.dicetherapy.auv3` |
| AU type / subtype / manufacturer | `aumu` / `dthr` / `Dcip` (the extension, what hosts see) |
| The app's in-process copy | `aumu` / `dtha` / `Dcip`: its own subtype, or iOS may hand the app the extension's remote proxy (not a `DTAudioUnit`, so the sequencer never connects) |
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
12 runs through every editing method, 21 restores (a snapshot back, a slot under another scale or length, v1 and
partial documents, refused documents), and every scale once. Each compares the snapshot, the spelling and
chord labels, and (except the scale cases) the flat pattern, note coverage and the Coypu script. **Change the JS sequencer, then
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

The host matrix (Phase 8): the whole `DTKernel`, as hosts drive it. Sample rates 44.1/48/96 kHz, buffers of 1–4096 frames
(fixed or varying), tempo changes mid-bar, loop jumps, locates, stop with notes held, reset, a sample-rate change while
playing, render events inside a buffer, null buffers, several instances, and a fuzz run of all of it. It checks: no stuck
MIDI notes, the same MIDI and audio whatever the buffer size, MIDI in time order, audio finite, no denormals, never past
full scale. It also prints the memory footprint and the render speed at 96 kHz / 64 frames. Objective-C++ (the render
events come from AudioToolbox), so it needs the Mac SDK, nothing else:

```sh
cd ios && clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -IShared/Kernel -IShared/DSP/daisysp \
  -IShared/DSP/daisysp/Utility -IPackages/DiceSequencer/Sources/DTPattern/include \
  Tests/Kernel/host_matrix_test.mm Shared/DSP/daisysp/Synthesis/oscillator.cpp \
  Shared/DSP/daisysp/Control/adsr.cpp -framework AudioToolbox -framework Foundation \
  -o build/host_matrix_test && build/host_matrix_test
```

## Running on a device

To run on a device, open `DiceTherapy.xcodeproj` and select the **DiceTherapy** scheme. Xcode 15.4 first
asks you to install the iOS 17.5 platform (Settings > Platforms). Run the app once so iOS registers the extension.

## Phase 1 test on the device

1. (The app's test keyboard is gone since Phase 6; the sequencer now drives the virtual source, see Phase 3.)
   **Standalone MIDI out:** in another app (a synth app, AUM, Drambo...), choose **DiceTherapy** as the MIDI
   input. Keep DiceTherapy running in the background (background audio is on).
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
4. **Output modes** (Setup > Output, a lane's mix key, or each lane's Output parameter in the host): a lane set to MIDI plays only
   on MIDI out, one set to Internal sends no MIDI. Default: Internal (since Phase 5).

## Phase 5 test on the device

1. **AUM project:** load DiceTherapy, roll, edit (mute a lane, store a few slots, change lane volumes in AUM's
   parameter list), save the AUM session, close AUM, reopen the session: the same pattern, slots, mutes and mix.
2. **Slots:** while playing, tap another slot: it is outlined until the next bar line, then plays (the filled
   slot moves). Tap the slot you came from before the bar: the switch is cancelled.
3. **Undo / Redo / Save / Reload** across rolls, slot switches and presets.
4. **Automation:** automate a lane's Mute or Volume in the host (AUM, Logic, Cubasis): the lane follows on time;
   a Mute moved by the host also shows as muted in the pattern.
5. **Presets:** pick factory presets from the host's preset menu (Logic, Cubasis, AUM) and from the Presets menu;
   save a user preset, load it in another instance of DiceTherapy.
6. **Web JSON:** Output > Copy JSON in one instance, Paste JSON in another (or after a roll): the pattern comes
   back. The JSON is the web app's snapshot v2 (the golden tests check reading and writing against the JS), but the
   web app itself has no paste/copy UI yet: it only restores snapshots through the artifact viewer's hot reload.
7. **App:** quit the app (swipe it away) and reopen it: it comes back where it was.

## Phase 6 test on the device

The UI is only compile-checked here (no simulator on this machine). On a device:

1. **App, iPhone portrait:** the compact layout. The top strip has the die, the scale, Play, Regenerate and the undo
   keys; switch between **Lanes** and **Setup**. Tap steps on and off; touch and hold a note, then drag right or left
   to change its length (a light tap of haptics when the drag starts); a quick swipe on the lanes scrolls.
2. **App, landscape and iPad:** the wide layout, with the sidebar (hero, slots, settings, output) beside the lanes,
   as on the web on a desktop. Check that the playhead runs smoothly at 170 BPM with 64-step lanes.
3. **AUM:** the AU window at its usual size gets the compact layout; full screen gets the wide one. **Loopy Pro**
   widgets, or any view under 260 pt high: the strip (die, Play, undo, 16 slots in two rows).
4. Each lane's **mix key** (sliders icon): volume, pan and output; moving them in the host's parameter list shows up
   there. M ALL / S ALL, Steps, Shift, Gate, reroll; slots blink while they wait for the bar line.
5. **Copy as Coypu** gives the same script as the web app for the same pattern (the golden tests check it).
6. **Accessibility:** VoiceOver reads each step as on the web ("Saw step 5: C3, 2 steps") with Longer / Shorter
   actions; Reduce Motion stops the die's tumble and the slot blink; Dynamic Type grows the text up to 1.4×.
   A hardware keyboard: Space, D, R, ⌘Z, ⇧⌘Z.

## Phase 7 test on the device

The app only (in a host none of this shows: the host routes MIDI and runs the clock).

1. **Ports:** Setup > Output has **Notes to** (the virtual source "DiceTherapy", or one destination: a device, a
   network session, another app's MIDI input) and **Clock out** (Off, the virtual source, or a destination). Plug a
   USB/Bluetooth MIDI device in or out while the menus are open: the list follows. A chosen port that is unplugged
   shows "(not connected)", sends nothing, and plays again when it is back. The choices survive a relaunch.
2. **Clock:** send the clock to a drum machine app or AUM (as clock source, its "DiceTherapy" input). Play: it starts
   with DiceTherapy's first step and follows tempo changes from the next step. Stop: it stops. Switch the clock on
   while playing: the other side starts on the next bar line. Clock and notes can go to different ports.
3. **Interruption:** play, then take a phone call or start Siri: the transport stops. At the end it plays on if iOS
   says so (as music apps do); else press Play.
4. **Route change:** play through headphones and unplug them: the transport stops (it does not carry on out of the
   speaker). Bluetooth headphones: MIDI stays in time with the audio after the switch (the latency is read again).
5. **Background:** playing, go to the home screen: it plays on (and keeps sending MIDI). Stopped, go to the home
   screen: the app lets the audio go (no audio indicator, no battery use) and starts again when you come back.

## Phase 8: release

The host matrix, profiling, TestFlight and App Store steps are in [`docs/ios-release.md`](../docs/ios-release.md).
Before a build goes out, run every test above (`swift test` and the three kernel tests).
