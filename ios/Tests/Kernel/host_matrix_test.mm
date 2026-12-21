// Host-matrix tests: the whole DTKernel (pattern player, voices, mixer) driven the way hosts drive it,
// run on the Mac. Objective-C++ because DTKernel takes the AU render events (AudioToolbox):
//
//   cd ios && clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -IShared/Kernel -IShared/DSP/daisysp \
//     -IShared/DSP/daisysp/Utility -IPackages/DiceSequencer/Sources/DTPattern/include \
//     Tests/Kernel/host_matrix_test.mm Shared/DSP/daisysp/Synthesis/oscillator.cpp \
//     Shared/DSP/daisysp/Control/adsr.cpp -framework AudioToolbox -framework Foundation -o build/host_matrix_test && build/host_matrix_test
//
// What a host can do to the kernel, and what must hold whatever it does:
//   - sample rates 44.1 / 48 / 96 kHz, buffer sizes 1..4096, fixed or varying from buffer to buffer;
//   - tempo changes mid-bar, loop jumps (with or without the "transport changed" flag), locates,
//     stop with notes held, reset, a sample-rate change while playing (deallocate / allocate);
//   - parameter and MIDI events inside a buffer, null output buffers, several instances at once.
// Always: no stuck MIDI notes, no note-on twice without a note-off, MIDI in time order, audio finite,
// no denormals, never past full scale. Plus the same MIDI whatever the buffer size.
// It also prints the kernel's memory footprint and its render speed at 96 kHz / 64 frames.
#import <Foundation/Foundation.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <memory>
#include <random>
#include <string>
#include <vector>

#include "DTKernel.hpp"

using namespace dt;

namespace {

int failures = 0;

#define CHECK(cond, ...)                                                         \
    do {                                                                         \
        if (!(cond)) {                                                           \
            ++failures;                                                          \
            std::printf("  FAIL %s:%d: %s — ", __FILE__, __LINE__, #cond);      \
            std::printf(__VA_ARGS__);                                            \
            std::printf("\n");                                                   \
        }                                                                        \
    } while (0)

// --- MIDI out, as the AU's output block gets it ------------------------------------------------------

struct Midi {
    int64_t t;
    uint8_t cable;
    uint8_t b[3];
    int len;
    int status() const { return b[0] & 0xF0; }
    int channel() const { return b[0] & 0x0F; }
    bool noteOn() const { return status() == 0x90 && b[2] > 0; }
    bool noteOff() const { return status() == 0x80 || (status() == 0x90 && b[2] == 0); }
    bool operator==(const Midi& o) const {
        return t == o.t && cable == o.cable && len == o.len && std::memcmp(b, o.b, 3) == 0;
    }
};

struct MidiLog {
    std::vector<Midi> msgs;
    static void send(void* context, AUEventSampleTime t, uint8_t cable, const uint8_t* bytes, int length) {
        Midi m{t, cable, {0, 0, 0}, length};
        for (int i = 0; i < std::min(length, 3); ++i) m.b[i] = bytes[i];
        static_cast<MidiLog*>(context)->msgs.push_back(m);
    }
    std::vector<Midi> notesOn(int channel = -1) const {
        std::vector<Midi> r;
        for (auto& m : msgs)
            if (m.cable == 0 && m.noteOn() && (channel < 0 || m.channel() == channel)) r.push_back(m);
        return r;
    }
};

struct MidiReport {
    int ons = 0, offs = 0, doubleOns = 0, strayOffs = 0, backwards = 0, clockBackwards = 0, stuck = 0;
    std::string stuckList;
};

/// Plays the MIDI stream back: which notes sound, in what order things came.
MidiReport analyse(const std::vector<Midi>& msgs, size_t from = 0) {
    MidiReport r;
    bool on[16][128] = {};
    int64_t last = std::numeric_limits<int64_t>::min(), lastClock = last;
    for (size_t i = from; i < msgs.size(); ++i) {
        const Midi& m = msgs[i];
        if (m.cable != 0) {
            if (m.t < lastClock) ++r.clockBackwards;
            lastClock = m.t;
            continue;
        }
        if (m.t < last) ++r.backwards;
        last = m.t;
        const int ch = m.channel(), n = m.b[1] & 127;
        if (m.noteOn()) {
            if (on[ch][n]) ++r.doubleOns;
            on[ch][n] = true;
            ++r.ons;
        } else if (m.noteOff()) {
            if (!on[ch][n]) ++r.strayOffs;
            on[ch][n] = false;
            ++r.offs;
        } else if (m.status() == 0xB0 && (m.b[1] == 123 || m.b[1] == 120)) {
            for (auto& x : on[ch]) x = false;
        }
    }
    for (int c = 0; c < 16; ++c)
        for (int n = 0; n < 128; ++n)
            if (on[c][n]) {
                ++r.stuck;
                r.stuckList += " ch" + std::to_string(c) + ":" + std::to_string(n);
            }
    return r;
}

/// The invariants every run must keep. `ended`: the transport was stopped at the end.
void checkMidi(const char* what, const MidiLog& log, bool ended) {
    const MidiReport r = analyse(log.msgs);
    CHECK(r.doubleOns == 0, "%s: %d note-ons while the same note sounds", what, r.doubleOns);
    CHECK(r.strayOffs == 0, "%s: %d note-offs for notes not sounding", what, r.strayOffs);
    CHECK(r.backwards == 0, "%s: %d MIDI messages earlier than the one before", what, r.backwards);
    CHECK(r.clockBackwards == 0, "%s: %d clock messages out of order", what, r.clockBackwards);
    if (ended) CHECK(r.stuck == 0, "%s: %d stuck notes:%s", what, r.stuck, r.stuckList.c_str());
}

// --- Audio ---------------------------------------------------------------------------------------------

struct AudioReport {
    float peak = 0;
    int bad = 0;  // NaN, infinity or denormal
};

AudioReport analyse(const std::vector<float>& x, size_t from = 0, size_t to = SIZE_MAX) {
    AudioReport r;
    to = std::min(to, x.size());
    for (size_t i = from; i < to; ++i) {
        if (!std::isfinite(x[i]) || std::fpclassify(x[i]) == FP_SUBNORMAL) ++r.bad;
        else r.peak = std::max(r.peak, std::fabs(x[i]));
    }
    return r;
}

float maxDiff(const std::vector<float>& a, const std::vector<float>& b) {
    if (a.size() != b.size()) return INFINITY;
    float d = 0;
    for (size_t i = 0; i < a.size(); ++i) d = std::max(d, std::fabs(a[i] - b[i]));
    return d;
}

// --- Patterns ------------------------------------------------------------------------------------------

std::unique_ptr<DTPattern> emptyPattern(uint32_t steps = 64, float bpm = 120) {
    auto p = std::make_unique<DTPattern>();
    std::memset(p.get(), 0, sizeof(DTPattern));
    p->steps = steps;
    p->bpm = bpm;
    for (int k = 0; k < DT_LANE_COUNT; ++k) {
        p->lanes[k].gate = 1.0f;
        p->lanes[k].audible = 1;
        p->lanes[k].isDrum = k >= DT_FIRST_DRUM_LANE;
    }
    return p;
}

/// Every lane busy, notes of mixed lengths (some longer than the gap to the next one: the player cuts
/// them), microtonal melody notes, mixed gates. Lane 15 (Rides) plays every step: a step counter.
std::unique_ptr<DTPattern> busyPattern(uint32_t steps = 64, float bpm = 120, uint32_t variant = 0) {
    auto p = emptyPattern(steps, bpm);
    for (int k = 0; k < DT_LANE_COUNT; ++k) {
        p->lanes[k].gate = 0.5f + 0.25f * float((k + variant) % 3);
        for (uint32_t s = 0; s < steps; ++s) {
            const bool on = k == 15 || (s * 7 + uint32_t(k) * 3 + variant) % 5 < 2;
            if (!on) continue;
            const float note = k < DT_FIRST_DRUM_LANE
                                   ? 40.0f + float((s * 5 + uint32_t(k) * 7 + variant) % 30) + 0.25f * float(k % 3)
                                   : 48.0f;
            const float vel = 0.4f + 0.12f * float((s + uint32_t(k)) % 5);
            p->grid[k][s] = DTStep{note, vel, uint16_t(1 + (s + uint32_t(k)) % 4), 1, 0};
        }
    }
    return p;
}

/// One long note (16 steps) on every lane at step 0, nothing else: notes held when the transport stops.
std::unique_ptr<DTPattern> heldPattern() {
    auto p = emptyPattern(64, 120);
    for (int k = 0; k < DT_LANE_COUNT; ++k)
        p->grid[k][0] = DTStep{k < DT_FIRST_DRUM_LANE ? 50.0f + float(k) : 48.0f, 0.8f, 16, 1, 0};
    return p;
}

// --- A host --------------------------------------------------------------------------------------------

/// Render events inside one buffer, linked as the AU's render block gets them.
struct Events {
    std::vector<AURenderEvent> list;
    void parameter(AUEventSampleTime t, AUParameterAddress address, AUValue value) {
        AURenderEvent e;
        std::memset(&e, 0, sizeof e);
        e.parameter.eventSampleTime = t;
        e.parameter.eventType = AURenderEventParameter;
        e.parameter.parameterAddress = address;
        e.parameter.value = value;
        list.push_back(e);
    }
    void midi(AUEventSampleTime t, uint8_t b0, uint8_t b1, uint8_t b2) {
        AURenderEvent e;
        std::memset(&e, 0, sizeof e);
        e.MIDI.eventSampleTime = t;
        e.MIDI.eventType = AURenderEventMIDI;
        e.MIDI.length = 3;
        e.MIDI.data[0] = b0;
        e.MIDI.data[1] = b1;
        e.MIDI.data[2] = b2;
        list.push_back(e);
    }
    const AURenderEvent* head() {
        for (size_t i = 0; i < list.size(); ++i) list[i].head.next = i + 1 < list.size() ? &list[i + 1] : nullptr;
        return list.empty() ? nullptr : &list[0];
    }
};

/// A host around one kernel. With `transport` (AUM, Logic, Cubasis...) it reports tempo, beat position and
/// play state each buffer; without (the standalone app) the kernel's internal transport runs.
/// The beat is computed from the sample count, not summed buffer by buffer, so runs with different
/// buffer sizes see exactly the same timeline.
struct Host {
    double sr;
    uint32_t maxFrames;
    bool transport;
    std::unique_ptr<DTKernel> kernel = std::make_unique<DTKernel>();
    MidiLog midi;
    std::vector<float> left, right;
    int64_t sample = 0;
    bool nullBuffers = false;   // pass null mData, as some hosts do

    // host clock
    bool playing = false;
    bool changedNext = false;   // the "transport state changed" flag on the next buffer
    double tempo = 120;
    double originBeat = 0;
    int64_t originSample = 0;

    Host(double sampleRate, uint32_t maxFramesToRender = 4096, bool hostTransport = true, uint8_t output = kLaneOutputBoth)
        : sr(sampleRate), maxFrames(maxFramesToRender), transport(hostTransport) {
        kernel->allocate(sr, 2, maxFrames);
        kernel->setMIDIOutput(&MidiLog::send, &midi);
        for (int k = 0; k < DT_LANE_COUNT; ++k)
            kernel->setParameter(DTKernel::laneParamAddress(k, kLaneParamOutput), AUValue(output - 1));
    }

    void publish(const DTPattern& p) {
        std::memcpy(kernel->player().patterns().writeSlot(), &p, sizeof(DTPattern));
        kernel->player().patterns().publish();
    }

    double beat() const { return playing ? originBeat + double(sample - originSample) * tempo / 60.0 / sr : originBeat; }
    void rebase() { originBeat = beat(); originSample = sample; }
    void setTempo(double bpm) { rebase(); tempo = bpm; }
    void play(bool on) {
        if (transport) { rebase(); playing = on; changedNext = true; }
        else kernel->player().setInternalPlaying(on);
    }
    void locate(double toBeat, bool flag = true) {
        originBeat = toBeat;
        originSample = sample;
        if (flag) changedNext = true;
    }

    ClockInfo clock() {
        ClockInfo c;
        if (!transport) return c;
        c.hasTempo = true;
        c.tempo = tempo;
        c.hasBeat = true;
        c.beat = beat();
        c.hasTransport = true;
        c.playing = playing;
        c.changed = changedNext;
        changedNext = false;
        return c;
    }

    void render(uint32_t frames, const AURenderEvent* events = nullptr) {
        std::vector<float> l(frames), r(frames);
        alignas(AudioBufferList) unsigned char storage[sizeof(AudioBufferList) + sizeof(AudioBuffer)];
        auto* abl = reinterpret_cast<AudioBufferList*>(storage);
        abl->mNumberBuffers = 2;
        float* data[2] = {l.data(), r.data()};
        for (int c = 0; c < 2; ++c) {
            abl->mBuffers[c].mNumberChannels = 1;
            abl->mBuffers[c].mDataByteSize = UInt32(frames * sizeof(float));
            abl->mBuffers[c].mData = nullBuffers ? nullptr : data[c];
        }
        AudioTimeStamp ts;
        std::memset(&ts, 0, sizeof ts);
        ts.mSampleTime = double(sample);
        ts.mFlags = kAudioTimeStampSampleTimeValid;
        kernel->process(&ts, clock(), frames, events, abl);
        const float* outL = static_cast<const float*>(abl->mBuffers[0].mData);
        const float* outR = static_cast<const float*>(abl->mBuffers[1].mData);
        left.insert(left.end(), outL, outL + frames);
        right.insert(right.end(), outR, outR + frames);
        sample += frames;
    }

    void run(double seconds, uint32_t frames) {
        const int64_t end = sample + int64_t(std::llround(seconds * sr));
        while (sample < end) render(uint32_t(std::min<int64_t>(frames, end - sample)));
    }

    /// Buffer sizes taken in turn (a host whose size varies, e.g. 470 / 471 at 44.1 kHz on 48 kHz hardware).
    void run(double seconds, const std::vector<uint32_t>& sizes) {
        const int64_t end = sample + int64_t(std::llround(seconds * sr));
        for (size_t i = 0; sample < end; ++i) render(uint32_t(std::min<int64_t>(sizes[i % sizes.size()], end - sample)));
    }

    void checkAudio(const char* what) const {
        const AudioReport a = analyse(left), b = analyse(right);
        CHECK(a.bad + b.bad == 0, "%s: %d bad samples (NaN, inf, denormal)", what, a.bad + b.bad);
        CHECK(std::max(a.peak, b.peak) <= 1.0f, "%s: peak %.4f", what, std::max(a.peak, b.peak));
    }

    /// Peak of both channels over [from, to) seconds.
    float peak(double from, double to) const {
        const size_t a = size_t(from * sr), b = size_t(to * sr);
        return std::max(analyse(left, a, b).peak, analyse(right, a, b).peak);
    }
};

/// A standard session: play 4 bars from beat 0, stop, one more second for the tails.
void standardRun(Host& h, const std::vector<uint32_t>& sizes, const DTPattern& p) {
    h.publish(p);
    h.play(true);
    h.run(8.0, sizes);
    h.play(false);
    h.run(1.0, sizes);
}

// --- Tests ---------------------------------------------------------------------------------------------

void testBufferSizesAndRates() {
    std::printf("sample rates x buffer sizes: same MIDI whatever the buffer, invariants\n");
    auto p = busyPattern();
    const std::vector<std::vector<uint32_t>> sizes = {
        {64}, {128}, {256}, {512}, {1024}, {4096}, {333}, {471, 470, 470, 471, 470}, {1, 7, 64, 1000, 2, 555, 4096, 13}};
    std::vector<std::vector<Midi>> onsByRate;
    for (double sr : {44100.0, 48000.0, 96000.0}) {
        Host ref(sr);
        standardRun(ref, sizes[0], *p);
        char what[64];
        std::snprintf(what, sizeof what, "%.0f Hz / 64", sr);
        checkMidi(what, ref.midi, true);
        ref.checkAudio(what);
        CHECK(ref.peak(0, 8) > 0.05f, "%s: plays (peak %.3f)", what, ref.peak(0, 8));
        onsByRate.push_back(ref.midi.notesOn());

        float worst = 0;
        for (size_t i = 1; i < sizes.size(); ++i) {
            Host h(sr);
            standardRun(h, sizes[i], *p);
            std::snprintf(what, sizeof what, "%.0f Hz / %u%s", sr, sizes[i][0], sizes[i].size() > 1 ? " varying" : "");
            checkMidi(what, h.midi, true);
            h.checkAudio(what);
            CHECK(h.midi.msgs == ref.midi.msgs, "%s: MIDI differs from 64-frame buffers (%zu vs %zu messages)", what,
                  h.midi.msgs.size(), ref.midi.msgs.size());
            worst = std::max({worst, maxDiff(h.left, ref.left), maxDiff(h.right, ref.right)});
        }
        CHECK(worst < 1e-4f, "%.0f Hz: audio differs between buffer sizes by %g", sr, worst);
        std::printf("  %.0f Hz: %zu note-ons, audio across buffer sizes within %g\n", sr, onsByRate.back().size(), worst);
    }
    // The same notes at every rate, at the same time to within a sample.
    for (size_t r = 1; r < onsByRate.size(); ++r) {
        const double rates[] = {44100.0, 48000.0, 96000.0};
        CHECK(onsByRate[r].size() == onsByRate[0].size(), "%.0f Hz: %zu note-ons, 44.1 kHz %zu", rates[r],
              onsByRate[r].size(), onsByRate[0].size());
        double worst = 0;
        for (size_t i = 0; i < std::min(onsByRate[r].size(), onsByRate[0].size()); ++i)
            worst = std::max(worst, std::fabs(double(onsByRate[r][i].t) / rates[r] - double(onsByRate[0][i].t) / rates[0]));
        CHECK(worst <= 1.0 / 44100.0, "%.0f Hz: note times off by %.1f us", rates[r], worst * 1e6);
    }
}

void testInternalTransport() {
    std::printf("internal transport (standalone app): buffer sizes, start / stop\n");
    auto p = busyPattern(64, 133);
    Host ref(48000, 4096, false);
    standardRun(ref, {256}, *p);
    checkMidi("internal / 256", ref.midi, true);
    ref.checkAudio("internal / 256");
    for (auto sizes : std::vector<std::vector<uint32_t>>{{64}, {1024}, {471, 470}, {4096}}) {
        Host h(48000, 4096, false);
        standardRun(h, sizes, *p);
        checkMidi("internal", h.midi, true);
        h.checkAudio("internal");
        // The internal beat is summed per buffer: allow a sample of rounding.
        const auto a = ref.midi.notesOn(), b = h.midi.notesOn();
        CHECK(a.size() == b.size(), "internal / %u: %zu note-ons, 256-frame run %zu", sizes[0], b.size(), a.size());
        int64_t worst = 0;
        for (size_t i = 0; i < std::min(a.size(), b.size()); ++i) worst = std::max<int64_t>(worst, std::llabs(a[i].t - b[i].t));
        CHECK(worst <= 1, "internal / %u: note times differ by %lld samples", sizes[0], (long long)worst);
    }
}

void testTempoChangesMidBar() {
    std::printf("tempo changes mid-bar, and a tempo ramp\n");
    const double sr = 48000;
    Host h(sr, 512);
    auto p = busyPattern();
    h.publish(*p);
    h.play(true);
    h.run(1.25, 256);   // to beat 2.5, mid-bar
    h.setTempo(87.5);
    h.run(3.0, 256);
    h.setTempo(170);
    h.run(2.0, 256);
    for (int i = 0; i < 400; ++i) {  // a ritardando to 70: a new tempo every buffer
        h.setTempo(170 - i * 0.25);
        h.render(256);
    }
    const double endBeat = h.beat();
    h.play(false);
    h.run(1.0, 256);
    checkMidi("tempo changes", h.midi, true);
    h.checkAudio("tempo changes");

    // Every 16th exactly once, at the tempo of its moment.
    const auto rides = h.midi.notesOn(15);
    const int64_t expected = int64_t(std::ceil(endBeat * 4.0 - 1e-7));
    CHECK(std::llabs(int64_t(rides.size()) - expected) <= 1, "%zu ride steps, expected %lld", rides.size(), (long long)expected);
    int bad = 0;
    for (size_t i = 1; i < rides.size(); ++i) {
        const double gap = double(rides[i].t - rides[i - 1].t);
        if (gap < 15.0 / 170.0 * sr - 1 || gap > 15.0 / 70.0 * sr + 1) ++bad;
    }
    CHECK(bad == 0, "%d step gaps outside the tempos used", bad);
}

void testLoopJumps() {
    std::printf("loop jumps: with and without the transport-changed flag, wrapping inside a buffer\n");
    for (bool flag : {true, false}) {
        const double sr = 44100;
        Host h(sr, 1024);
        auto p = busyPattern();
        h.publish(*p);
        h.play(true);
        int wraps = 0, missedTop = 0;
        size_t mark = 0;
        for (int i = 0; i < 2000; ++i) {
            const bool wrapped = h.beat() >= 8.0;
            if (wrapped) {  // a 2-bar loop; the host reports the overshoot past the loop end
                h.locate(h.beat() - 8.0, flag);
                ++wraps;
                mark = h.midi.msgs.size();
            }
            const int64_t at = h.sample;
            h.render(441);
            if (wrapped) {
                // What sounded is cut at the jump, and the loop's first step plays again.
                bool top = false;
                for (size_t m = mark; m < h.midi.msgs.size(); ++m) {
                    const Midi& msg = h.midi.msgs[m];
                    if (msg.noteOn() && msg.channel() == 15 && msg.t >= at) top = true;
                }
                if (!top) ++missedTop;
            }
        }
        h.play(false);
        h.run(1.0, 441);
        const char* what = flag ? "loop (flag)" : "loop (no flag)";
        checkMidi(what, h.midi, true);
        h.checkAudio(what);
        CHECK(wraps >= 4, "%s: %d wraps", what, wraps);  // 20 s at 120 BPM: 40 beats
        CHECK(missedTop == 0, "%s: %d wraps with no step played after them", what, missedTop);
    }
}

void testLocate() {
    std::printf("locate while playing: notes cut, the new position's step on time\n");
    const double sr = 48000;
    Host h(sr, 1024);
    auto p = heldPattern();
    for (int s = 0; s < 64; ++s) p->grid[15][s] = DTStep{48, 0.7f, 1, 1, 0};  // rides every step
    h.publish(*p);
    h.play(true);
    h.run(1.0, 512);              // lanes 0..14 hold their long notes
    const size_t mark = h.midi.msgs.size();
    const int64_t at = h.sample;
    h.locate(17.6);               // 16th 70.4: the next step is 71, 0.6 step later
    for (int i = 0; i < 10; ++i) h.render(512);
    int offsAtJump = 0;
    int64_t firstRide = -1;
    for (size_t m = mark; m < h.midi.msgs.size(); ++m) {
        const Midi& msg = h.midi.msgs[m];
        if (msg.noteOff() && msg.t == at && msg.channel() < 15) ++offsAtJump;
        if (msg.noteOn() && msg.channel() == 15 && firstRide < 0) firstRide = msg.t - at;
    }
    CHECK(offsAtJump == 15, "%d held notes cut at the locate, expected 15", offsAtJump);
    const int64_t expected = std::llround(0.6 * 15.0 / 120.0 * sr);
    CHECK(std::llabs(firstRide - expected) <= 1, "first step after the locate at %lld, expected %lld",
          (long long)firstRide, (long long)expected);
    CHECK(h.kernel->player().playhead() == 71 % 64, "playhead %d", h.kernel->player().playhead());
    h.play(false);
    h.run(0.5, 512);
    checkMidi("locate", h.midi, true);
    h.checkAudio("locate");
}

void testStopWithNotesHeld() {
    std::printf("stop with notes held: MIDI note-offs and All Notes Off at the stop, voices fade out\n");
    for (bool transport : {true, false}) {
        const double sr = 48000;
        Host h(sr, 512, transport);
        h.publish(*heldPattern());
        h.play(true);
        h.run(0.75, 512);  // 1.5 beats into 4-beat notes
        CHECK(analyse(h.midi.msgs).stuck == 16, "16 notes held before the stop, %d", analyse(h.midi.msgs).stuck);
        const size_t mark = h.midi.msgs.size();
        h.play(false);
        const int64_t at = h.sample;
        h.render(512);
        int offs = 0, allOff = 0, late = 0;
        for (size_t m = mark; m < h.midi.msgs.size(); ++m) {
            const Midi& msg = h.midi.msgs[m];
            if (msg.t != at) ++late;
            if (msg.noteOff()) ++offs;
            if (msg.status() == 0xB0 && msg.b[1] == 123) ++allOff;
        }
        const char* what = transport ? "host stop" : "internal stop";
        CHECK(offs == 16 && allOff == 16, "%s: %d note-offs, %d All Notes Off", what, offs, allOff);
        CHECK(late == 0, "%s: %d messages not at the stop", what, late);
        const double stopSec = double(at) / sr;
        h.run(4.0, 512);
        checkMidi(what, h.midi, true);
        h.checkAudio(what);
        const float tail = h.peak(stopSec + 3.5, stopSec + 4.0);
        CHECK(tail < 1e-3f, "%s: still %.5f 3.5 s after the stop", what, tail);
    }
}

void testReset() {
    std::printf("reset while playing (hosts call it on stop and seek): notes off, play goes on\n");
    const double sr = 48000;
    Host h(sr, 512);
    auto p = heldPattern();
    for (int s = 0; s < 64; ++s) p->grid[15][s] = DTStep{48, 0.7f, 1, 1, 0};
    h.publish(*p);
    h.play(true);
    h.run(0.75, 512);
    h.kernel->reset();
    const size_t mark = h.midi.msgs.size();
    const int64_t at = h.sample;
    h.render(512);
    int offs = 0;
    for (size_t m = mark; m < h.midi.msgs.size(); ++m)
        if (h.midi.msgs[m].noteOff() && h.midi.msgs[m].t == at) ++offs;
    CHECK(offs >= 15, "%d note-offs at the first buffer after reset, expected 15 or 16", offs);
    CHECK(analyse(h.midi.msgs).stuck <= 1, "%d notes left sounding after reset", analyse(h.midi.msgs).stuck);
    const size_t ridesBefore = h.midi.notesOn(15).size();
    h.run(1.0, 512);
    CHECK(h.midi.notesOn(15).size() >= ridesBefore + 7, "steps go on after reset (%zu -> %zu)", ridesBefore,
          h.midi.notesOn(15).size());
    h.play(false);
    h.run(0.5, 512);
    checkMidi("reset", h.midi, true);
    h.checkAudio("reset");
}

void testSampleRateChange() {
    std::printf("sample-rate change while playing (deallocate, new format, allocate)\n");
    Host h(44100, 512);
    auto p = heldPattern();
    for (int s = 0; s < 64; ++s) p->grid[15][s] = DTStep{48, 0.7f, 1, 1, 0};
    h.publish(*p);
    h.play(true);
    h.run(0.75, 512);
    CHECK(analyse(h.midi.msgs).stuck == 16, "16 notes held before the change");

    // What a host does: deallocateRenderResources, set the bus format, allocateRenderResources.
    h.kernel->deallocate();
    h.rebase();
    h.sr = 48000;
    h.maxFrames = 1024;
    h.kernel->allocate(h.sr, 2, h.maxFrames);
    h.sample = 0;          // hosts often restart their sample clock
    h.originSample = 0;
    h.left.clear();
    h.right.clear();
    const size_t mark = h.midi.msgs.size();
    h.run(2.0, 1024);
    int offsAtStart = 0;
    for (size_t m = mark; m < h.midi.msgs.size(); ++m)
        if (h.midi.msgs[m].noteOff() && h.midi.msgs[m].t == 0) ++offsAtStart;
    CHECK(offsAtStart >= 15, "%d held notes ended at the first buffer at the new rate, expected 15 or 16", offsAtStart);
    const auto rides = h.midi.notesOn(15);
    CHECK(rides.size() >= 2 && rides.back().t - rides[rides.size() - 2].t == 6000,
          "steps at 48 kHz spacing after the change (%lld)",
          rides.size() >= 2 ? (long long)(rides.back().t - rides[rides.size() - 2].t) : -1LL);
    h.play(false);
    h.run(0.5, 1024);
    // The MIDI times restart at 0: the whole stream for notes, the part after the change for its order.
    const MidiReport all = analyse(h.midi.msgs), after = analyse(h.midi.msgs, mark);
    CHECK(all.stuck == 0 && all.doubleOns == 0 && all.strayOffs == 0, "across the change: %d stuck,%s %d double, %d stray",
          all.stuck, all.stuckList.c_str(), all.doubleOns, all.strayOffs);
    CHECK(after.backwards == 0, "after the change: %d messages out of order", after.backwards);
    h.checkAudio("sample-rate change");
    CHECK(h.peak(0, 1.5) > 0.05f, "plays at the new rate");
}

void testRenderEvents() {
    std::printf("render events inside a buffer: mute parameter, live MIDI through, null buffers\n");
    const double sr = 48000;
    Host h(sr, 1024);
    auto p = emptyPattern();
    for (int s = 0; s < 64; ++s) p->grid[15][s] = DTStep{48, 0.7f, 1, 1, 0};
    h.publish(*p);
    h.play(true);
    h.run(0.5, 1024);
    // Steps fall every 6000 samples: mute the rides just before one, inside this buffer.
    const int64_t nextStep = (h.sample / 6000 + 1) * 6000;
    while (h.sample + 1024 <= nextStep) h.render(1024);
    Events ev;
    ev.midi(h.sample + 3, 0x90, 64, 100);
    ev.parameter(nextStep - 1, DTKernel::laneParamAddress(15, kLaneParamMute), 1);
    ev.midi(AUEventSampleTimeImmediate, 0x80, 64, 0);
    const int64_t at = h.sample;
    const size_t ridesBefore = h.midi.notesOn(15).size();
    h.render(1024, ev.head());
    h.run(0.5, 1024);
    CHECK(h.midi.notesOn(15).size() == ridesBefore, "muted rides still play (%zu -> %zu)", ridesBefore,
          h.midi.notesOn(15).size());
    bool through = false;
    for (auto& m : h.midi.msgs)
        if (m.noteOn() && m.b[1] == 64 && m.t == at + 3) through = true;
    CHECK(through, "live note-on passed through at its sample time");

    // Null output buffers: the kernel renders into its own.
    Host a(sr, 512), b(sr, 512);
    b.nullBuffers = true;
    auto busy = busyPattern();
    standardRun(a, {512}, *busy);
    standardRun(b, {512}, *busy);
    CHECK(maxDiff(a.left, b.left) == 0 && maxDiff(a.right, b.right) == 0, "null buffers: audio differs");
}

void testInstances() {
    std::printf("several instances: no shared state\n");
    const double sr = 48000;
    auto p = busyPattern(), q = busyPattern(32, 90, 3);
    Host alone(sr, 512);
    standardRun(alone, {512}, *p);

    Host a(sr, 512), b(sr, 512), c(sr, 512, false);
    a.publish(*p);
    b.publish(*q);
    c.publish(*q);
    a.play(true);
    b.play(true);
    c.play(true);
    b.tempo = 90;
    for (int i = 0; i < int(9.0 * sr / 512) + 1; ++i) {
        if (a.sample == int64_t(8.0 * sr / 512) * 512) a.play(false);
        if (a.sample < int64_t(9.0 * sr)) a.render(uint32_t(std::min<int64_t>(512, int64_t(9.0 * sr) - a.sample)));
        b.render(512);
        c.render(256);
        c.render(256);
    }
    // The alone run stopped at exactly 8 s too.
    CHECK(a.midi.msgs == alone.midi.msgs, "instance A's MIDI changed next to others (%zu vs %zu)", a.midi.msgs.size(),
          alone.midi.msgs.size());
    CHECK(maxDiff(a.left, alone.left) == 0 && maxDiff(a.right, alone.right) == 0, "instance A's audio changed next to others");
}

void testFuzz() {
    std::printf("fuzz: random buffers, tempos, locates, stops, patterns, mutes, outputs, clock\n");
    for (uint32_t seed = 1; seed <= 6; ++seed) {
        std::mt19937 rng(seed);
        auto uni = [&](double a, double b) { return std::uniform_real_distribution<double>(a, b)(rng); };
        auto chance = [&](double p) { return uni(0, 1) < p; };
        const bool transport = seed % 2 == 1;
        const double sr = seed % 3 == 0 ? 96000 : seed % 3 == 1 ? 44100 : 48000;
        const uint32_t maxFrames = seed % 2 ? 1024 : 4096;
        Host h(sr, maxFrames, transport);
        h.kernel->player().setClockOut(!transport);
        h.publish(*busyPattern(64, 120, seed));
        h.play(true);
        bool playing = true;
        for (int i = 0; i < 3000; ++i) {
            if (chance(0.01)) h.setTempo(uni(40, 300));
            if (transport && chance(0.01)) h.locate(uni(0, 64), chance(0.5));
            if (chance(0.01)) { playing = !playing; h.play(playing); }
            if (chance(0.02)) {
                const uint32_t steps[] = {16, 32, 64, 128};
                auto np = busyPattern(steps[rng() % 4], float(uni(60, 200)), uint32_t(rng() % 7));
                np->section = uint32_t(rng() % 3);
                np->startOnBar = uint8_t(rng() % 2);
                h.publish(*np);
            }
            if (chance(0.005)) h.kernel->reset();
            Events ev;
            const uint32_t frames = chance(0.1) ? 1 + uint32_t(rng() % 16) : 1 + uint32_t(rng() % maxFrames);
            if (chance(0.05)) {
                const int lane = int(rng() % DT_LANE_COUNT);
                ev.parameter(h.sample + int64_t(rng() % frames), DTKernel::laneParamAddress(lane, kLaneParamMute),
                             AUValue(rng() % 2));
            }
            if (chance(0.03)) {
                const int lane = int(rng() % DT_LANE_COUNT);
                ev.parameter(h.sample + int64_t(rng() % frames), DTKernel::laneParamAddress(lane, kLaneParamOutput),
                             AUValue(rng() % 3));
            }
            if (chance(0.02)) h.kernel->setParameter(kParamMasterGain, AUValue(uni(0, 1)));
            h.render(frames, ev.head());
        }
        h.play(false);
        h.run(2.0, 512);
        char what[48];
        std::snprintf(what, sizeof what, "fuzz %u (%s, %.0f Hz)", seed, transport ? "host" : "internal", sr);
        checkMidi(what, h.midi, true);
        h.checkAudio(what);
        int starts = 0, stops = 0;
        for (auto& m : h.midi.msgs) {
            if (m.cable == kClockCable && m.b[0] == 0xFA) ++starts;
            if (m.cable == kClockCable && m.b[0] == 0xFC) ++stops;
        }
        if (!transport) CHECK(starts == stops, "%s: %d clock Starts, %d Stops", what, starts, stops);
    }
}

// --- Memory and CPU ------------------------------------------------------------------------------------

void reportFootprint() {
    std::printf("memory and CPU\n");
    for (double sr : {48000.0, 96000.0}) {
        const uint32_t maxFrames = 4096;
        // DTKernel's vectors (scratch 2 ch + left/right/live) and the Mixer's (6 work buffers + 2 s delay).
        const double heap = (2.0 * maxFrames + 3.0 * maxFrames + 6.0 * maxFrames + (sr * Mixer::kMaxDelay + 4)) * sizeof(float);
        std::printf("  %.0f Hz, %u frames: kernel object %.0f KB (4 patterns of %.0f KB), buffers %.0f KB\n", sr,
                    maxFrames, sizeof(DTKernel) / 1024.0, sizeof(DTPattern) / 1024.0, heap / 1024.0);
    }
    // Worst case for CPU: 96 kHz, 64-frame buffers (the most per-buffer overhead), every lane busy.
    const double sr = 96000;
    Host h(sr, 64);
    h.publish(*busyPattern());
    h.play(true);
    h.run(0.5, 64);
    const auto t0 = std::chrono::steady_clock::now();
    h.run(10.0, 64);
    const double secs = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    std::printf("  96 kHz / 64 frames, all lanes busy: %.2f%% of one core\n", secs / 10.0 * 100.0);
    CHECK(secs / 10.0 < 0.10, "render takes %.1f%% of real time", secs / 10.0 * 100.0);
}

}  // namespace

int main() {
    testBufferSizesAndRates();
    testInternalTransport();
    testTempoChangesMidBar();
    testLoopJumps();
    testLocate();
    testStopWithNotesHeld();
    testReset();
    testSampleRateChange();
    testRenderEvents();
    testInstances();
    testFuzz();
    reportFootprint();
    if (failures) {
        std::printf("%d FAILED\n", failures);
        return 1;
    }
    std::printf("all passed\n");
    return 0;
}
