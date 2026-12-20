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
| `export/coypu.js` | optional later: share sheet "export as Coypu script" |
| `ui/` | SwiftUI views |

Facts to keep from the web app:
- 16 lanes: 8 melody (`roles.js`) + 8 drums (`drums.js`), each **monophonic**.
- Lane k goes out on **MIDI channel k** (`MIDI_CH`). Drums all use note 48 (`DRUM_NOTE`, C3 with C4 = 60).
- Tunings are microtonal: the web app sends **per-channel pitch bend** (with an RPN bend-range setup).
  Internal voices take a **float note** directly; MIDI out keeps the pitch-bend approach.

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
- Only writing a `Snapshot` is ported (the tests need it). Restoring it, the pattern bank and undo are Phase 5.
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
- [ ] Parameter tree: master volume, per-lane volume/pan/mute/output mode, tempo division, density
      controls worth automating. (Scale/root as indexed parameters.)
- [ ] `fullState`: the Codable `Snapshot` (same fields as web snapshot v2) + mixer settings.
- [ ] Pattern bank (slots) and undo/redo history, ported from `persistence/`.
- [ ] Factory presets (`factoryPresets`) and user presets.
- [ ] Optional: import/export of web snapshots (JSON), so patterns move between web and iOS.

**Done when:** closing and reopening a host project restores the exact pattern, sound and mix.

### Phase 6: UI (SwiftUI)
**Goal:** the web UI's functions in a touch-first layout.
- [ ] Views: hero/dice, lanes (16 rows, step grid, playhead), controls, transport, slots, MIDI panel.
- [ ] Works at AU view sizes (AUM's small windows, Loopy Pro's widgets) and full screen in the app.
- [ ] Playhead and meters read through atomics/timer, never by blocking the audio thread.
- [ ] Haptics on the dice roll; Dark Mode; Dynamic Type where it fits.

**Done when:** everything the web app does is reachable by touch in AUM and in the standalone app.

### Phase 7: Standalone app polish
**Goal:** the container app is a complete instrument on its own.
- [ ] Internal transport, tempo, start/stop; background audio.
- [x] CoreMIDI virtual output for MIDI out without a host (done in Phase 1).
- [ ] Port choice (send to a specific destination); MIDI clock out
      (24 ppqn, like the web app) optional.
- [ ] Optional: Ableton Link for tempo sync between apps.
- [ ] Optional: export as Coypu script (`export/coypu.js`) via the share sheet.

**Done when:** the app alone rolls, plays, and sends MIDI to other apps or hardware.

### Phase 8: Testing and release
**Goal:** stable in real hosts, ready for the App Store.
- [ ] Host matrix: AUM, Loopy Pro, Drambo, Cubasis, GarageBand, Logic Pro for iPad; sample rates
      44.1/48 kHz; buffer sizes 64–1024; multiple instances.
- [ ] Memory and CPU profiling; check behaviour under memory pressure (AU extensions have tight limits).
- [ ] Edge cases: tempo changes mid-bar, loop jumps, transport stop with notes held, sample-rate change.
- [ ] App Store assets, privacy manifest, TestFlight beta.

**Done when:** a TestFlight build passes the host matrix without crashes, clicks or stuck notes.

---

## 5. Open questions
- New pattern on a dice roll: switch on the next step, the next bar, or the end of the loop?
- Which parameters should be automatable (and which only saved in state)?
- Should the AU also accept MIDI input (e.g. transpose by the played key, or trigger a re-roll)?
- A separate AUv3 **MIDI processor** (`aumi`) later, sharing the same core?
- Keep the web app and iOS app in sync: shared snapshot format, golden tests run on both.

## 6. References
- Apple: *Creating custom audio effects / AUv3* docs and the Xcode Audio Unit Extension App template.
- DaisySP: https://github.com/electro-smith/DaisySP (MIT). Avoid DaisySP-LGPL modules.
- Soundpipe (MIT), DunneAudioKit `Sampler` C++ core (MIT): sources to borrow from if a sound is missing.
- This repo: `js/audio/voices.js`, `js/audio/drum-voices.js` (sound reference),
  `js/midi/midi-output.js` (MIDI behaviour), `js/persistence/snapshot.js` (state format).
