# DiceTherapy for iOS: testing and release

Phase 8 of [`ios-auv3-plan.md`](ios-auv3-plan.md). What is checked on the Mac is automatic (section 1); everything
else needs a device and real hosts (sections 2–3) or App Store Connect (sections 4–6). A TestFlight build is
ready when section 1 passes, the host matrix has no crash, click or stuck note, and section 5 is filled in.

---

## 1. Before every build (Mac)

From `ios/`, all must pass (commands in `ios/README.md`):

| Test | What it covers |
|---|---|
| `swift test` in `Packages/DiceSequencer` | the sequencer against the web app (golden), restore, slots, undo |
| `pattern_player_test` | step timing, gate, RPN / pitch bend, host transport, pattern handover, MIDI clock |
| `voice_bank_test` | every voice, the mixer, no NaN / denormals, CPU (also writes `build/voices_demo.wav`) |
| `host_matrix_test` | the whole kernel as hosts drive it: 44.1/48/96 kHz, buffers of 1–4096 frames, tempo changes mid-bar, loop jumps, locates, stop with notes held, reset, sample-rate change, several instances, fuzz |

Then the iOS check build (memory: `xcodebuild … -target DiceTherapy -sdk iphoneos …`), and raise
`CURRENT_PROJECT_VERSION` in `ios/project.yml` (every upload needs a new build number; `MARKETING_VERSION` is the
version users see) and regenerate with XcodeGen.

Figures from the Mac (Apple silicon), for comparison with the device:
- Kernel: object 99 KB (4 pattern buffers of 24 KB), plus 551 KB of buffers at 48 kHz / 926 KB at 96 kHz (4096 frames).
- An undo step is ~15 KB of JSON (16 lanes × 128 steps); 50 undo + 50 redo steps stay under ~5 MB.
- CPU, all 16 lanes busy: 1.1% of one core at 48 kHz / 256 frames; 4.4% at 96 kHz / 64 frames (the worst case).

## 2. Host matrix (device)

For each host: load DiceTherapy, roll, play through the steps below. Mark ✓, or note what went wrong and how to
repeat it. Test on the **oldest supported device** (iOS 16) and a current one.

| Host | Load / UI | Tempo + transport | Loop / locate | State saved | Presets | Automation | MIDI out | 2+ instances |
|---|---|---|---|---|---|---|---|---|
| AUM | | | n/a | | | | | |
| Loopy Pro | | | | | | | | |
| Drambo | | | | | | | | |
| Cubasis | | | | | | | | |
| GarageBand | | | | | | | n/a | |
| Logic Pro for iPad | | | | | | | | |
| DiceTherapy app (standalone) | | | n/a | | | n/a | | n/a |

At **44.1 and 48 kHz** (where the host lets you choose; else change the device's output, e.g. USB interface), and
**buffer sizes 64, 128, 256, 512, 1024**.

What each column means:
- **Load / UI:** shows up as "Domenico Cipriani: DiceTherapy"; the window at its usual size, full screen, and as small
  as the host allows (compact and strip layouts); rotate the device; close and reopen the window while playing.
- **Tempo + transport:** plays in time with the host's bars; tempo changes (also mid-bar, also with Link where the
  host has it) are followed; stop with notes sounding, then **no hanging notes**, internal or on MIDI out.
- **Loop / locate:** a 2-bar loop for a few minutes; jump the playhead while playing. Notes are cut at the jump and
  the right step plays after it.
- **State saved:** save the project, quit the host (swipe it away), reopen: same pattern, slots, mutes, mix.
- **Presets:** the host's preset menu shows the 8 factory presets; save a user preset, load it in another instance.
- **Automation:** record a lane Mute and a Volume move; on playback the lane follows, and the UI shows it.
- **MIDI out:** "DiceTherapy Out" to a multitimbral synth on channels 1–16, with a microtonal scale (pitch bend ±2).
- **2+ instances:** two or three DiceTherapy at once, different patterns and tempos where the host allows; each keeps
  its own state after a reload.

Also, once per host:
- **Change the sample rate while playing** (plug in or unplug a USB interface or headphones at another rate): play
  goes on, no hanging notes on MIDI out (the kernel ends them at the first buffer after the change).
- **Remove the AU while it plays:** the next synth on its MIDI out may keep a note sounding, because a removed AU can
  no longer send. Note which hosts do this; that is the host's part.
- **Screen locked** for a few minutes while playing (iOS raises the buffer to 4096 frames): no dropouts. The AU now
  allows 4096 frames by default.
- **Clicks:** listen on headphones at 64 frames with all lanes busy, and when stopping mid-note.

## 3. Profiling (device, Xcode Instruments)

1. **CPU:** *Time Profiler* on the extension's process (in AUM, attach to `DiceTherapyAU`), all lanes busy, 64-frame
   buffers. Target: well under 10% of a core on the oldest device. Also *Audio System Trace* (or AUM's CPU meter)
   for overloads.
2. **Memory:** *Allocations* + *VM Tracker* on the extension. Expect a few MB above an empty SwiftUI extension; look
   for growth after 50 rolls and 50 undos (should level off: the undo history keeps 50 steps).
3. **Memory pressure:** with the extension loaded and playing in AUM, open heavy apps, or use Xcode's *Debug >
   Simulate Memory Warning* while attached. The extension must not be killed while it plays; if it is, look at what
   the UI holds (the kernel is ~1 MB).
4. **Leaks:** open and close the AU window 20 times; *Leaks* shows nothing from our code.
5. **Real-time safety:** in the profiler, nothing under the render block should call `malloc`, `objc_msgSend`, locks or
   Swift runtime functions.

## 4. TestFlight

1. App Store Connect: create the app (bundle ID `com.domenicocipriani.dicetherapy`, name **DiceTherapy**, primary
   language, SKU). The extension (`…dicetherapy.auv3`) ships inside it; it needs no record of its own.
2. Xcode: open `ios/DiceTherapy.xcodeproj`, scheme **DiceTherapy**, destination *Any iOS Device*, **Product >
   Archive**. Signing is Automatic with team `942QZZDHJ8` (set in `project.yml`).
3. Organizer: **Distribute App > App Store Connect > Upload**. Encryption export compliance is answered by
   `ITSAppUsesNonExemptEncryption = NO` in both Info.plists (the app uses no encryption of its own).
4. When processing ends: TestFlight > internal testing for yourself, then an external group (needs Beta App Review:
   fill in *What to Test*, e.g. "Load DiceTherapy in AUM or Loopy Pro, roll, play with the host's transport, route
   its MIDI out to another synth").
5. Testers report crashes through TestFlight; crash logs show in Xcode's Organizer > Crashes.

## 5. App Store metadata (draft)

- **Name:** DiceTherapy. **Subtitle** (≤ 30): *Dice-rolled patterns, AUv3* (28).
- **Category:** Music (`LSApplicationCategoryType` is set). Secondary: Entertainment (optional).
- **Age rating:** 4+ (no objectionable content).
- **Price:** to decide. **Availability:** all regions.
- **Privacy:** *Data Not Collected*. No tracking, no network. The privacy manifests (`ios/App/PrivacyInfo.xcprivacy`,
  `ios/AUExtension/PrivacyInfo.xcprivacy`) declare UserDefaults (CA92.1, the app's MIDI port choices) and system boot
  time (35F9.1, `systemUptime` timing undo steps). A privacy policy URL is still required: a short page saying the app
  collects nothing.
- **Keywords** (≤ 100 characters, comma-separated): `sequencer,generative,dice,midi,auv3,microtonal,scales,drum machine,synth,random,melody`
- **Description:**

  > Roll the dice and get a whole band: eight melody lanes and eight drum lanes, written in a scale the dice pick, from
  > major and minor to world scales and microtonal tunings. Like the patterns? Keep them, edit them step by step, store
  > them in 16 slots and switch between them on the bar line. Don't like them? Roll again.
  >
  > DiceTherapy plays on its own with 16 built-in instruments (saw bass, acid, bell, pad, organ, a synthesised drum
  > kit...) and sends every lane as MIDI on its own channel, microtonal notes included, to your other synths and apps.
  >
  > As an AUv3 instrument it runs inside AUM, Loopy Pro, Drambo, Cubasis, GarageBand and Logic Pro: it follows the
  > host's tempo and transport, saves with your project, and its mix (volume, pan, mute per lane) can be automated.
  >
  > - 16 lanes, each with its own length, gate and voice
  > - scales and tunings, microtonal ones sent as MIDI with pitch bend
  > - 16 pattern slots, undo and redo, factory presets
  > - MIDI out per lane, MIDI clock out in the app
  > - copy a pattern as a Coypu live-coding script

- **What's New** (first version): First release.
- **Support URL**, **Marketing URL** (optional): to fill in.
- **Screenshots** (check App Store Connect for the current required sizes; as of 2025 they are one iPhone size and
  one iPad size, scaled down for the others):
  - iPhone 6.9" (e.g. iPhone 16 Pro Max): 2868 × 1320 landscape. The app is landscape on iPhone.
  - iPad 13" (e.g. iPad Pro M4): 2752 × 2064 landscape (or 2064 × 2752 portrait).
  - Suggested shots: the wide layout playing; a lane's mix popover; the slots; DiceTherapy inside AUM next to other
    plugins; Setup > Output.
- **App icon:** `ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png`, a placeholder drawn by
  `tools/icon/make-icon.swift` (the app's die on Theme.deep). Replace the PNG (1024 × 1024, no transparency) to change it.

## 6. App Review notes

Things a reviewer may not know, to put in *App Review Information > Notes*:
- The app is also an AUv3 instrument: hosts such as GarageBand (free) or AUM load it under "Domenico Cipriani".
- Background audio is used to keep playing and sending MIDI while another app is in front, as music apps do; with
  the transport stopped the app releases the audio session.
- No login, no in-app purchase, no network.
