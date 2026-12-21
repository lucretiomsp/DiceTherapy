# ScaleDice for iOS: AUv3 plan

A phased plan for bringing ScaleDice (this web app) to iOS as an **AUv3 instrument with MIDI output**,
plus a standalone container app. Written for future consultation: decisions first, then phases, each
with a goal, tasks, and a "done when" check.

---

## 1. Decisions (and why)

| Topic | Decision | Why |
|---|---|---|
| Plugin framework | **Native Xcode AUv3 template** (no JUCE, no Tracktion) | Smallest binary, no licence questions, best fit with Apple APIs. Our needs are modest. |
| Engine | **Own small C++ kernel** (pattern player + voices + mixer) | An AUv3 lives inside a host that owns the transport; a DAW engine like Tracktion Engine is overkill. |
| Instruments | **DaisySP** (MIT, plain C++) | Free, real-time safe, no dependencies, has oscillators, SVF filters, envelopes, drum voices. |
| Not AudioKit | AudioKit is an AVAudioEngine node graph: great for apps, awkward inside an AU render block. Its DSP (Soundpipe) is what DaisySP grew out of, so the sound would be the same. | |
| AU type | **`aumu` instrument with MIDI output** | Built-in sound, so there is something to hear when nothing is connected; MIDI out drives other synths in AUM, Loopy Pro, Drambo... |
| Per-lane output | **Internal / MIDI / Both** (default Internal) | Lets users replace any built-in voice with an external synth. |
| UI | **SwiftUI**, shared by the app and the extension | Native, works in the AU view's size limits. |
| Orientation | **Landscape-first** (see "Layout and orientation" below) | 16 lanes of steps fit a wide screen; the web's desktop layout is the main design. |
| Sequencer logic | **Port to Swift** (not real-time; runs off the audio thread) | Pattern generation happens on a dice roll or an edit, never per sample. |
| Standalone | Container app hosts its own AU in-process with **AVAudioEngine** and an internal clock | The app plays on its own, like the web version. |

### Licence warning
Use only files from the **main DaisySP repo (MIT)**. A few modules (e.g. `ReverbSc`) moved to a
separate **DaisySP-LGPL** repo; LGPL is awkward for App Store apps. If reverb is wanted later, write a
small Freeverb-style one (~100 lines) or take an MIT/public-domain one.

---

## 2. Architecture

```
ScaleDice.xcodeproj
App/                 SwiftUI container app: hosts the AU (AVAudioEngine), internal clock, settings
AUExtension/         AUAudioUnit subclass, parameter tree, fullState, MIDI output, view controller
Shared/
  Kernel/            C++ (real-time): PatternPlayer, VoiceBank, Mixer, event queue
  DSP/daisysp/       only the DaisySP files we use
Packages/DiceSequencer/  Swift package (as built in Phase 2):
  DTPattern          plain C pattern struct shared with the kernel
  DiceSequencer      Swift port of js/sequencer, js/theory, js/data, js/core; Session, Snapshot (Codable)
UI/                  SwiftUI views (lanes, dice, controls, transport), shared by app and extension
Tests/               unit tests, golden tests against the JS
```

### Threads and data flow

```
 UI thread (SwiftUI)                         Audio thread (render block, C++)
 ─────────────────────                       ──────────────────────────────────
 dice roll / edit
   → Session (Swift) regenerates
   → flatten to Pattern (POD struct:         PatternPlayer
     per lane: steps of {note (float),   ──►   reads host beat position / tempo
     velocity, gate, ...})                     → for each step crossing in this buffer:
   → push via lock-free FIFO                       sample offset → VoiceBank.trigger(...)
     (or atomic pointer swap of                                  → MIDI out event
     a preallocated double buffer)             VoiceBank renders 8 synth + 8 drum voices
                                               Mixer: gain / pan / mute, kick duck, soft clip
 ◄── playhead position, meters via atomics
```

### Real-time rules (audio thread)
- No allocation, no locks, no Objective-C/Swift objects, no logging, no file I/O.
- Create and `Init(sampleRate)` every voice in `allocateRenderResources`.
- Split each render buffer at event sample offsets (sample-accurate triggers).
- Patterns arrive as preallocated plain data; the swap is a single atomic.

### Mapping from the web app
| Web (js/) | iOS |
|---|---|
| `sequencer/`, `theory/`, `data/`, `core/util.js` | `Shared/Sequencer` (Swift port) |
| `sequencer/session.js` | `Shared/Model/Session.swift` |
| `persistence/snapshot.js` (v2), `pattern-bank.js`, `history.js` | `Snapshot` (Codable) → AU `fullState`; pattern bank; undo |
| `audio/ticker.js`, `audio/transport.js` | **removed**: host clock (`AUHostMusicalContextBlock`, transport state block); internal clock only in the standalone app |
| `audio/voices.js`, `audio/drum-voices.js` | `Shared/Kernel/VoiceBank` (DaisySP) |
| `audio/engine.js` | `Mixer` + AU render block |
| `midi/midi-output.js` | AU MIDI output (`MIDIOutputEventBlock` or MIDI 2.0 event list block) |
| `export/coypu.js` | `DiceSequencer/Export/Coypu.swift` (Copy as Coypu, Phase 6) |
| `ui/` | SwiftUI views (`ios/UI`, Phase 6) |

Facts to keep from the web app:
- 16 lanes: 8 melody (`roles.js`) + 8 drums (`drums.js`), each **monophonic**.
- Lane k goes out on **MIDI channel k** (`MIDI_CH`). Drums all use note 48 (`DRUM_NOTE`, C3 with C4 = 60).
- Tunings are microtonal: the web app sends **per-channel pitch bend** (with an RPN bend-range setup).
  Internal voices take a **float note** directly; MIDI out keeps the pitch-bend approach.

### Layout and orientation (landscape-first)
The **wide layout** (sidebar beside the lanes, the web's desktop layout) is the main design. What can be
locked is locked; what cannot is handled by layouting **by the size the view gets, never by orientation**.

| Where | Orientation | Why |
|---|---|---|
| iPhone app | **Landscape only** (`App/Info.plist`) | The phone can be locked, and the grid needs the width. |
| iPad app | All orientations | iPadOS is moving away from locked, full-screen-only apps; windows are resizable. |
| AU extension | Whatever the host gives | Rotation never reaches a plugin: AUM, Loopy Pro, GarageBand decide the view's size. Preferred size **960 × 540**; every offered view configuration is accepted. |

Layouts (`UI/MainView.swift`):
- **wide** (≥ 640 pt): the main design. 640 so every iPhone in landscape gets it, even the SE (667 pt);
  notched phones lose ~50–60 pt a side to the safe area. The sidebar is 260 pt below 820 pt of width
  (HeroView in its compact form), so the lanes keep at least 2 beats per row; 300–360 pt above.
- **compact** (narrower): iPad portrait split view, narrow AU windows.
- **strip** (< 260 pt high): Loopy Pro widgets, docked AU views.

---

## 3. Voice design (DaisySP)

All voices are monophonic, one per lane: 16 voices in total, created at startup, no voice allocation.
Start from the envelope and cutoff numbers in `js/audio/voices.js` and `js/audio/drum-voices.js` so
the iOS app sounds like the web app from day one.

### Melody lanes
| Lane | Character | DaisySP |
|---|---|---|
| Saw (bass) | saw, resonant lowpass with cutoff sweep | `Oscillator` (POLYBLEP_SAW) → `Svf` LP (high res), `AdEnv` on cutoff, `Adsr` on amp |
| Square (mid) | square, lowpass | `Oscillator` (POLYBLEP_SQUARE) → `Svf` LP |
| Tri (lead) | triangle, delayed vibrato on long notes | `Oscillator` (POLYBLEP_TRI) + LFO `Oscillator` with depth ramped in |
| Bell (sparkle) | bell, its own decay | `Fm2` + decay envelope |
| Acid (low line) | squelchy, short | saw → `Svf` very high res + fast filter envelope, accent from velocity |
| Pluck (figures) | staccato | `StringVoice` (or `Pluck`) |
| Pad (sustain) | long, soft | 2 detuned saws (or `VariableSawOscillator`) → `Svf` LP → slow `Adsr` |
| Organ (counter) | sustained, steady | 2–3 sine/tri `Oscillator`s at octave/fifth drawbar ratios → `Adsr` |

### Drum lanes
| Lane | DaisySP |
|---|---|
| Kick | `AnalogBassDrum` (or `SyntheticBassDrum`) + duck envelope on the synth bus |
| Snare | `SyntheticSnareDrum` / `AnalogSnareDrum` |
| Tom | `AnalogBassDrum` tuned higher, shorter decay |
| Rim | `WhiteNoise` → `Svf` BP → short `AdEnv` (+ tiny click) |
| Clap | `WhiteNoise` → `Svf` BP, custom 3-burst envelope (~15 lines) |
| Closed Hats | `HiHat` short decay; **chokes** the open hat |
| Open Hats | `HiHat` long decay, stopped at gate end (like `until` in the web code) |
| Rides | `HiHat` longer decay, higher tone |

### Mixer
Per lane: gain, pan, mute, output mode (Internal / MIDI / Both). Synth bus ducked by the kick.
Master: gain + `tanh` soft clip. (Reverb: later, see licence warning.)

---

## 4. Phases

### Phase 0: Preparation
**Goal:** be ready to build without surprises.
- [ ] Apple Developer account; decide bundle IDs, app name (ScaleDice / DiceTherapy), min iOS version
      (suggest iOS 16+ for MIDI 2.0 event lists and current SwiftUI).
- [ ] Test hosts on the device: **AUM**, **Loopy Pro**, Drambo, Cubasis, GarageBand.
- [ ] Clone DaisySP (main MIT repo); note the exact commit used.
- [ ] Check whether `core/util.js` random is seedable; if not, add a seedable PRNG to the web app
      first so the Swift port can be checked against it (golden tests, Phase 2).

**Done when:** accounts, hosts and the DaisySP checkout are ready, and the PRNG question is answered.

### Phase 1: Skeleton that makes sound
**Goal:** an AUv3 instrument that loads in AUM and plays a test tone; the app plays it too.
- [x] New Xcode project, type `aumu` (instrument). Made with **XcodeGen** (`ios/project.yml`) rather than
      the template: same targets (app + AU extension), but reproducible and diff-friendly.
- [x] C++ kernel wired to the render block; one DaisySP `Oscillator` playing on incoming MIDI notes.
      (`ios/Shared/Kernel`: sample-accurate event splitting, mono last-note priority, ADSR.)
- [x] Container app hosts the AU in-process with AVAudioEngine; audio session set up (playback,
      background audio on).
- [x] Declare MIDI output (`midiOutputNames`) and pass incoming notes through, to prove routing.
- [x] **Standalone MIDI out** (moved here from Phase 7): the app, as host, takes the AU's MIDI output and
      publishes it as a CoreMIDI virtual source "DiceTherapy" (`ios/App/VirtualMIDIOut.swift`). Events are
      sent "now" (jitter ≤ one buffer); timestamping them comes in Phase 3.
- [ ] On-device check in AUM (needs the iOS platform installed in Xcode, and a device).

**Done when:** in AUM, a keyboard plays the test tone and AUM can route the AU's MIDI out to another synth.

Notes from doing it: the AU class is Objective-C++ (`DTAudioUnit.mm`), so the render block calls
the C++ kernel directly. The host's `MIDIOutputEventBlock` is captured in `allocateRenderResources`
and called from the kernel through a C function pointer. Shared code is compiled into both targets
(no framework yet). Details in `ios/README.md`.

### Phase 2: Sequencer port (Swift)
**Goal:** the same patterns as the web app, generated in Swift.
- [x] Port `js/data` (scales, tunings, rhythms), `js/theory` (consonance, spelling, scale context,
      chords), `js/core/util.js`.
- [x] Port `js/sequencer` (timeline, rhythm, roles, drums, lanes, melody) and `Session`.
- [x] `Pattern` flat struct for the kernel: per lane, per step: on/off, float note, velocity, gate,
      length; plus steps count and swing/feel if any. (`DTPattern.h`, plain C; no swing in the web app.)
- [x] Golden tests: a Node script runs the JS with fixed seeds and dumps JSON; Swift tests compare.

**Done when:** for a set of seeds, Swift output equals the JS output.

Notes from doing it:
- The port is a Swift package, `ios/Packages/DiceSequencer` (not `Shared/Sequencer`), so `swift test` runs
  on the Mac with no simulator. Both targets link it. The pattern struct is a C target in the same package
  (`DTPattern`), so Phase 3's C++ kernel can include the same header.
- The PRNG question from Phase 0: the web app needed no change. `tools/golden/generate.mjs` replaces
  `Math.random` with a seeded mulberry32, which `Dice(seed:)` reproduces bit for bit. In the app, `Dice()`
  uses system randomness.
- Result: all 168 cases match (24 rolls, 24 settings variants, 12 runs through every edit method, every
  scale). A 128-step roll takes ~16 ms in a debug build.
- `DTPattern` is already resolved for playback, as `transport.js` `#playStep` does: each lane's own loop
  (`g % len`) and each note cut at the lane's next note. The kernel only reads `grid[lane][step]`.
- Only writing a `Snapshot` is ported (the tests need it). Restoring it, the pattern bank and undo are Phase 5 (done).
- For Phase 3: Swift sees `DTPattern` through the package module. If the ObjC++ AU also includes `DTPattern.h`
  through the bridging header, Swift may see the struct twice. Keep it out of the bridging header, or
  include it only from `.mm`/`.cpp` files.

### Phase 3: Kernel, pattern player and clock
**Goal:** patterns play in time with the host.
- [x] `PatternPlayer`: reads host tempo and beat position each render; computes step crossings
      inside the buffer; sample-accurate triggers; note-offs from gate.
- [x] Follows host transport (start/stop/locate); resets cleanly on loop jumps.
- [x] Lock-free handover of new patterns (atomic pointer swap of preallocated buffers); a new pattern
      starts on the next step (or the next bar, as a later option).
- [x] MIDI out per lane on channel k, pitch bend for microtonal notes, bend-range RPN on start
      (as `midi-output.js` does). All-notes-off on stop.
- [x] Standalone MIDI out: timestamp virtual-source events from the render's host time (sample-accurate).
- [x] Internal clock for the standalone app (tempo from the session).
- [x] Temporary: every lane plays the Phase 1 test tone.
- [ ] On-device check in AUM (as in Phase 1: needs the iOS platform and a device).

**Done when:** in AUM with Link or the host's tempo, a rolled pattern plays in time, follows tempo
changes and transport, and MIDI out drives an external synth correctly (including microtonal tunings).

Notes from doing it:
- `Shared/Kernel/PatternPlayer.hpp` and `PatternExchange.hpp` are plain C++ (no AudioToolbox), so
  `ios/Tests/Kernel/pattern_player_test.cpp` runs them on the Mac: timing at many buffer sizes and tempos,
  gate, RPN, bends, host start / loop jump / stop, pattern swap, muted lanes.
- Steps sit on the host's timeline: absolute 16th `s = beat × 4` plays pattern step `s mod steps`. So the
  pattern lines up with the host's bars, and a locate needs no special case beyond cutting the sounding notes.
  A jump is a beat position more than 1/64 beat off the expected one, or the host's "transport changed" flag.
- The handover is a triple buffer (`PatternExchange`) rather than a pointer swap: three preallocated
  `DTPattern`s, one atomic exchange per side, no slot ever shared. Patterns cross the ObjC API as raw bytes
  (`-[DTAudioUnit setPattern:size:]`), so `DTPattern.h` stays out of the bridging header. The kernel includes
  it through a header search path to the package.
- Clock choice: the host's transport block decides play/stop when the host has one; otherwise the internal
  transport (`internalTransportPlaying`) runs at the pattern's `bpm`. A tempo change applies from the next buffer
  on a continuous timeline (as in a host), not from the next step as in the web app.
- Standalone MIDI out: the app sets `hostTimeMIDIOutputBlock` on the AU (instead of `MIDIOutputEventBlock`).
  The AU converts sample time to host time from the render timestamp, plus the session's output latency.
- The Session lives in a shared `SequencerModel` (`UI/SequencerView.swift`: Roll, Play/Stop, tempo, playhead),
  used by the app and by the extension's view. No state saving yet (Phase 5): a host project reopens with a new roll.

### Phase 4: VoiceBank (DaisySP instruments)
**Goal:** the 16 built-in voices, sounding close to the web app.
- [x] Implement the voices, one class per voice, common interface
      `trigger(note, velocity, durSeconds)`, `release()`, `render(out, n)` (block-wise rather than per sample).
- [x] Port envelope/cutoff numbers from `voices.js` / `drum-voices.js`. (Done literally, see notes.)
- [ ] Compare by ear side by side with the browser (`build/voices_demo.wav` from the voice test helps).
- [x] Mixer: per-lane gain/pan/mute, output mode, kick duck, master soft clip.
- [ ] CPU check on the oldest supported device (Instruments: Time Profiler); target well under 10%.
      (On the Mac: all 16 lanes busy ≈ 1.1% of one core, idle ≈ 0.06%.)

**Done when:** a pattern played in the AU sounds recognisably like the same pattern in the browser,
with no clicks, dropouts or denormal CPU spikes.

Notes from doing it:
- **Literal ports, not the DaisySP models of section 3.** The web voices are oscillators, Web Audio biquads
  and AudioParam envelopes (`setTargetAtTime`, ramps). So the kernel has those pieces instead:
  `Automation.hpp` (a small AudioParam: set, linear/exponential ramp, target, cancel, in samples) and
  `DspBits.hpp` (`Biquad` with Web Audio's formulas, including Q in dB for lowpass/highpass; noise; `Osc`).
  Each voice in `MelodyVoices.hpp` / `DrumVoices.hpp` is then the JS function line by line, with the same
  numbers. DaisySP is used for the band-limited oscillators only (its square is scaled back up from 0.707).
  `AnalogBassDrum`, `HiHat` etc. stay an option for a later "alternative kit".
- The whole note is scheduled at trigger, as in the web app: the player now passes the duration (length ×
  gate) with the note. `release()` only matters for an early cut (stop, locate): it ends the note now, but
  not before the web app's minimum length. Drums ignore it; the open hat is choked at its note's end.
- Each lane is one note at a time, but has **4 instances** of its voice, so release tails ring under the next
  note as they do in the browser (where every note has its own nodes). All busy: the oldest is taken.
- The Mixer is `engine.js`: the MIX pans and sends, equal-power pan, the dotted-8th delay (feedback through a
  2.6 kHz lowpass, time from the tempo), kick duck on the synth bus, drums × .95, master, a compressor with the
  web app's settings (plus Chrome/Safari-style makeup gain), then a soft clip (linear to 0.8, never past 1).
  The delay is kept: it is not a reverb, and part of the sound.
- Mute/solo comes from the pattern's `audible` flag: a lane muted mid-note fades out in ~12 ms, as in the web.
- **Output mode default is Both**, not Internal: there is no UI to switch it yet (Phase 5/6), and Phase 3's
  MIDI out should keep working. Switch the default to Internal when the setting is saved and shown.
  A note's MIDI note-off is still sent if the lane is switched away from MIDI while it sounds.
- Live MIDI input (keyboards) still plays the Phase 1 test tone. Playing lane voices from MIDI channels is a
  possible later feature (the voices already support it through `release()`).
- Tests: `ios/Tests/Kernel/voice_bank_test.cpp` (automation, biquad responses, every voice sounds and stops,
  no NaN/denormals, quarter-tone pitch, release cuts, fast retriggers, pan law, click-free mute, CPU), and it
  writes `build/voices_demo.wav`: each lane alone for two bars, then all together.

### Phase 5: Parameters, state and presets
**Goal:** hosts save and restore everything; automation works where it makes sense.
- [x] Parameter tree: master volume, per-lane volume/pan/mute/output mode. (Tempo division and density: none exist
      in the web app; scale/root not parameters, see notes.)
- [x] `fullState`: the Codable `Snapshot` (same fields as web snapshot v2) + pattern bank + checkpoint + mixer settings.
- [x] Pattern bank (slots) and undo/redo history, ported from `persistence/`.
- [x] Factory presets (`factoryPresets`) and user presets.
- [x] Import/export of web snapshots (JSON) through the clipboard. (The web app has no paste/copy UI for them yet.)
- [ ] On-device check: an AUM / Logic / Cubasis project saved and reopened; host preset menus; automation.

**Done when:** closing and reopening a host project restores the exact pattern, sound and mix.

Notes from doing it:
- **Automatable: the mix only** (decided with the user). Master volume (address 0), then per lane k at
  `100 + 4k + field`: Volume (linear 0..2), Pan, Mute, Output (indexed Internal / MIDI / Both, marked expert: saved,
  not meant for automation). Grouped per lane, identifiers `lane3Gain` etc. Never renumber. Scale and root stay out:
  changing them re-rolls notes, an edit rather than a knob.
- **Mute is one thing in two places**: the session's `muted` (saved in the snapshot, undoable, part of slots) and the
  lane's Mute parameter. The kernel applies the parameter at once (no notes, the same 12 ms fade as `audible`), so host
  automation is sample-accurate. `UI/SequencerModel.swift` sets the parameter after every session change and polls the
  parameters at 30 Hz (render-thread automation reaches no observer), muting the session lane without an undo step.
- **Output mode default is now Internal**, as planned in Phase 4. The test UI's Presets menu sets all lanes at once.
- **fullState** = AUAudioUnit's dictionary + `diceTherapy.parameters` (every parameter by address, so the mix comes back
  whatever super stores) + `diceTherapy.document` + `diceTherapy.stateVersion` (1). The document is
  `SequencerDocument` JSON `{ v: 1, current: <web snapshot v2>, bank: <web bank format: active, globals, slots>,
  checkpoint }`. Undo history is not saved, as on the web. The Swift side writes the document into the AU after every
  change (coalesced), so `fullState` never calls into Swift and works from any thread. A state that arrives before
  the Swift side is ready waits in `documentData`; later ones come through `documentHandler` on the main thread.
- **Restore is a line-by-line port** (`Model/Restore.swift`), with the web's leniency: v1 documents, fewer lanes,
  missing fields, notes moved to the nearest pitch when a slot loads under another scale. 21 new golden cases.
- **Workspace** (`Model/Workspace.swift`) is `app.js`'s slot/undo/checkpoint logic without UI, so `swift test` covers
  it. Redo is new (the web has undo only). One deliberate difference: picking a slot while playing switches the
  session at once, and the **kernel holds the new pattern until the next bar line** (`DTPattern.section` +
  `startOnBar`: a new section waits for absolute 16th % 16 == 0; later patterns of the same section wait with it, so
  edits made meanwhile cannot start it early; undo, presets and restores are not held). `PatternExchange` grew a 4th
  slot so the reader can hold a waiting pattern without copying.
- **Presets**: `DiceTherapyAudioUnit`, a Swift subclass of `DTAudioUnit`, so presets can use the sequencer. 8 factory
  presets are rolls with fixed seeds and settings (`FactoryPreset.all`): no data files, the same on every device; one
  replaces the active slot's pattern, undoably, and keeps the mix. User presets are whole states in AUAudioUnit's store.
- The standalone app saves the AU's fullState to `Application Support/DiceTherapy/state.plist` (a second after a change,
  and when going to the background) and restores it at launch.

### Phase 6: UI (SwiftUI)
**Goal:** the web UI's functions in a touch-first layout.
- [x] Views: hero/dice, lanes (16 rows, step grid, playhead), controls, transport, slots, MIDI panel (as Output).
- [x] Works at AU view sizes (AUM's small windows, Loopy Pro's widgets) and full screen in the app. (Compile-checked;
      see the on-device item.)
- [x] Playhead read through the atomic `playheadStep` on a 30 Hz timer, never by blocking the audio thread. (No level
      meters: the web app has none.)
- [x] Haptics on the dice roll; dark (always, as the web); Dynamic Type where it fits.
- [x] Copy as Coypu (`export/coypu.js`), moved here from Phase 7: it is one of the web app's functions.
- [x] Landscape-first (see "Layout and orientation" in section 2): iPhone app landscape only, wide threshold
      700 → 640 pt, narrower sidebar on phones, AU preferred size 480 × 640 → 960 × 540.
- [ ] On-device check: the three layouts in the app, AUM and Loopy Pro; touch editing; VoiceOver;
      the wide layout on the smallest phone in landscape (iPhone SE) and with the notch on either side.

**Done when:** everything the web app does is reachable by touch in AUM and in the standalone app.

Notes from doing it:
- **One UI, three layouts** (`UI/MainView.swift`, by the size the view gets, not the device): **wide** (≥ 640 pt; was
  700 before going landscape-first) is the main design, the web's desktop layout, a sidebar (transport, hero, slots, settings, output) beside the scrolling lanes; **compact**
  (narrower) has a top strip (die, scale, Play, Regenerate, undo keys) and switches between Lanes and Setup;
  **strip** (< 260 pt high, e.g. Loopy Pro widgets) shows the die, transport and the 16 slots only. The AU accepts every
  view configuration the host offers (`supportedViewConfigurations`); its preferred size is 960 × 540 (landscape-first).
- **Lanes are Canvases**, one per lane, not ~1000 buttons. `GridLayout` puts the steps in beats of 4, as many beats per
  row as fit (1, 2, 4 or 8; melody cells at least 26 pt so the note names fit, drums 16 pt), with a wider gap at bar
  lines: on a phone that is 8 steps per row, as the web's 2-beat rows. The same layout finds the step under a finger.
- **Touch editing**: a tap switches a step; **touch and hold** (0.25 s) on a note or a held step, then drag, sets the
  length (`dragDur`, one undo step per note). The web starts a drag on any movement, but inside a ScrollView that would
  block scrolling; a hold is the iOS way. A quick swipe scrolls. VoiceOver gets one button per step with the web's
  labels, plus Longer / Shorter actions.
- **Redraws**: `SequencerModel` publishes each lane as plain values (`LaneInfo`); a `LaneRow` is `Equatable`, so an edit
  redraws its own lane only. The playhead lives in its own `PlayheadClock`, observed by a thin overlay per lane, so the
  30 Hz poll never redraws a grid. The mix (volume, pan, output per lane, master) is polled from the AU's parameters at
  the same rate and published only when it moves, so host automation shows up.
- **The web's MIDI panel becomes Output**: on iOS the port is chosen by the host (or the app's virtual source), so the
  panel sets where lanes go (all lanes Voices / MIDI / Both; each lane in its mix popover), explains channels and pitch
  bend, and holds Presets and the web JSON copy/paste. Port choice and clock out stay in Phase 7.
- **Look**: `css/tokens.css` colours, square keys, system fonts in condensed heavy (for Archivo) and monospaced (for
  IBM Plex Mono). Dynamic Type grows text up to 1.4× (and the whole UI caps at xxxLarge) so AU windows stay usable.
- Removed: the Phase 1 test keyboard and volume view, the Phase 3/5 test controls. Live MIDI input still plays the test
  tone. Keyboard shortcuts: Space, D, R, ⌘Z, ⇧⌘Z (Redo is new, as in Phase 5).

### Phase 7: Standalone app polish
**Goal:** the container app is a complete instrument on its own.
- [x] Internal transport, tempo, start/stop; background audio (interruptions, route changes, media reset,
      idle in the background).
- [x] CoreMIDI virtual output for MIDI out without a host (done in Phase 1).
- [x] Port choice (send to a specific destination); MIDI clock out
      (24 ppqn, like the web app) optional.
- [ ] Optional: Ableton Link for tempo sync between apps. Not done: LinkKit is a separate download from Ableton
      (its own licence, sign-up), not a package Xcode can fetch; see the notes.
- [x] Export as Coypu script (`export/coypu.js`): done in Phase 6 (copied to the clipboard; a share sheet is optional).
- [ ] On-device check: see "Phase 7 test on the device" in `ios/README.md`.

**Done when:** the app alone rolls, plays, and sends MIDI to other apps or hardware.

Notes from doing it:
- **Transport and tempo** were already there (Phase 3's internal clock; Play/Stop through
  `internalTransportPlaying`). A tempo change reaches the kernel with the pattern and is taken at the next 16th, as
  the web app's scheduler does, so it was left so.
- **Audio session** (`App/AudioHost.swift`): an interruption stops the transport and, when it ends, restarts the
  engine, and the transport too if it was playing and iOS says `shouldResume`. A route change sets the MIDI latency
  again (`hostTimeMIDIOutputLatency` can now change while rendering: an atomic in the AU); losing the output device
  (headphones out) stops the transport. A media services reset builds engine and AU again from the saved state (undo
  history is lost, as on a relaunch). In the background with the transport stopped, the engine stops and the session
  is released, so the app does not hold the audio hardware for nothing; it starts again on the way back.
- **Clock out** is in the kernel (`PatternPlayer::setClockOut`), a port of `clockTicks`/`clockStop` in
  `midi-output.js`: 6 clocks per 16th laid on the step grid when a step plays (sample-accurate, possibly past the
  buffer end: MIDI is timestamped), Start just before the first clock and only on a bar line, Stop after the last
  clock sent; no Song Position Pointer. Only on the internal transport, never in a host. It goes out on cable 1
  (`dt::kClockCable`), notes on cable 0, so the app can route them apart; a host only ever gets cable 0.
  3 new kernel tests.
- **Ports** (`App/VirtualMIDIOut.swift`, `App/MIDIRouting.swift`, `UI/MIDIPortSettings.swift`): notes go to the
  virtual source or one destination; the clock is off, on the virtual source or on a destination (as the web's
  separate clock port). The audio thread reads the routes with a try-lock (`OSAllocatedUnfairLock.withLockIfAvailable`),
  never waiting: when the main thread holds it, the last routes are used. Choices are kept by CoreMIDI unique ID; an
  unplugged port keeps its choice and plays again when it is back (the web waits for its last port the same way). The
  menus show in the app only (`MainView(ports:)`).
- **Link** would need LinkKit (Ableton's iOS SDK, downloaded by hand after accepting its licence) added to the app target,
  and the internal clock driven by Link's beat time instead of `internalBeat_`. The kernel already takes a beat
  position (`ClockInfo.hasBeat`), so the app would pass Link's beat and tempo as a host would.

### Phase 8: Testing and release
**Goal:** stable in real hosts, ready for the App Store.
- [x] Host matrix, simulated on the Mac: `ios/Tests/Kernel/host_matrix_test.mm` drives the whole kernel at
      44.1/48/96 kHz, buffers of 1–4096 frames, several instances.
- [ ] Host matrix on the device: AUM, Loopy Pro, Drambo, Cubasis, GarageBand, Logic Pro for iPad (checklist in
      [`ios-release.md`](ios-release.md), section 2).
- [x] Memory and CPU measured on the Mac (figures in the notes). [ ] On the device: Instruments, memory pressure
      (`ios-release.md`, section 3).
- [x] Edge cases: tempo changes mid-bar, loop jumps, transport stop with notes held, sample-rate change (tested, and
      fixed where they failed).
- [x] Privacy manifests, export-compliance key, placeholder app icon, App Store metadata draft.
      [ ] TestFlight beta (`ios-release.md`, section 4).

**Done when:** a TestFlight build passes the host matrix without crashes, clicks or stuck notes.

Notes from doing it:
- **The host-matrix test** builds `DTKernel` as Objective-C++ against the Mac's AudioToolbox and gives it fake
  timestamps, clocks and `AURenderEvent`s. Every run checks: no stuck MIDI notes, no note-on twice without a note-off,
  MIDI in time order, audio finite, no denormals, never past full scale. Then: the same MIDI and audio (to the sample)
  whatever the buffer size, fixed or varying; the same notes at every sample rate; every 16th exactly once through
  tempo changes and a ritardando; notes cut at loop jumps and locates, with the right step after them; stop and reset
  with notes held; a sample-rate change while playing; mute and live MIDI events inside a buffer; null output buffers;
  one instance unchanged by others rendering next to it; and a fuzz of all of it (6 seeds).
- **Fixed: step timing depended on the buffer size at 44.1 kHz.** At 120 BPM a 16th is 5512.5 samples. Each buffer
  computes the next step's offset from its own start, so a plain round put a tie a sample early or late depending on
  where the buffer began. A step a sample apart also changed which overlapping note got cut. Ties now always round
  down (`kTieBias`, 1e-6 samples), and output is identical for every buffer size.
- **Fixed: MIDI notes left hanging after a re-allocate.** `PatternPlayer::init` (every `allocateRenderResources`, e.g.
  after a sample-rate change) used to forget the sounding notes without note-offs. Now the first buffer after it ends
  them (note-offs, All Notes Off, at the new timeline's start) and play starts again from there.
- **New: `-[DTAudioUnit reset]`** (hosts call it on stop and seek) ends every note at the next buffer, sequencer and
  live input, and the transport goes on.
- **`maximumFramesToRender` defaults to 4096** (was 512). Hosts set their own; one that did not would get silence
  at iOS's 4096-frame buffers with the screen locked.
- **Not fixed (host side):** an AU removed while playing cannot send its note-offs any more; a downstream synth may
  hold a note. The device checklist notes which hosts do this.
- **Memory:** kernel 99 KB + 0.55 MB of buffers at 48 kHz (0.93 MB at 96 kHz); an undo step ~15 KB of JSON, so the
  full history stays under ~5 MB. Small enough that nothing is shed on a memory warning; Instruments on the device
  decides. **CPU** on the Mac: 4.4% of a core at 96 kHz / 64 frames with every lane busy (the worst case).
- **Release files:** `ios/App/PrivacyInfo.xcprivacy` (UserDefaults CA92.1 for the MIDI port choices; system boot time
  35F9.1 for `systemUptime` in the undo history) and `ios/AUExtension/PrivacyInfo.xcprivacy` (boot time only);
  `ITSAppUsesNonExemptEncryption = NO` in both Info.plists; `LSApplicationCategoryType` music;
  `ios/App/Assets.xcassets` with a placeholder icon drawn by `tools/icon/make-icon.swift`. Name: **DiceTherapy**.

---

## 5. Open questions
- New pattern on a dice roll: switch on the next step, the next bar, or the end of the loop? (Phase 5: rolls and edits
  on the next step, a pattern slot switch on the next bar.)
- ~~Which parameters should be automatable?~~ Phase 5: the mix (volume, pan, mute; output saved but expert). Everything
  else is saved in state only.
- Should the AU also accept MIDI input (e.g. transpose by the played key, or trigger a re-roll)?
- A separate AUv3 **MIDI processor** (`aumi`) later, sharing the same core?
- Keep the web app and iOS app in sync: shared snapshot format, golden tests run on both.

## 6. References
- Apple: *Creating custom audio effects / AUv3* docs and the Xcode Audio Unit Extension App template.
- DaisySP: https://github.com/electro-smith/DaisySP (MIT). Avoid DaisySP-LGPL modules.
- Soundpipe (MIT), DunneAudioKit `Sampler` C++ core (MIT): sources to borrow from if a sound is missing.
- This repo: `js/audio/voices.js`, `js/audio/drum-voices.js` (sound reference),
  `js/midi/midi-output.js` (MIDI behaviour), `js/persistence/snapshot.js` (state format).
