// Tests for the VoiceBank, its DSP pieces and the Mixer, run on the Mac (no iOS SDK needed):
//
//   cd ios && clang++ -std=c++17 -O2 -Wall -Wextra -IShared/Kernel -IShared/DSP/daisysp \
//     -IShared/DSP/daisysp/Utility -IPackages/DiceSequencer/Sources/DTPattern/include \
//     Tests/Kernel/voice_bank_test.cpp Shared/DSP/daisysp/Synthesis/oscillator.cpp \
//     -o build/voice_bank_test && build/voice_bank_test
//
// Besides the checks it writes build/voices_demo.wav (each lane alone for two bars, then all together),
// to compare by ear with the same lanes in the browser, and prints the render speed (CPU check).
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <vector>

#include "Automation.hpp"
#include "DspBits.hpp"
#include "Mixer.hpp"
#include "PatternPlayer.hpp"
#include "VoiceBank.hpp"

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

constexpr double kRate = 48000.0;
constexpr int kBlock = 256;

const char* kLaneNames[DT_LANE_COUNT] = {"Saw", "Square", "Tri", "Bell", "Acid", "Pluck", "Pad", "Organ",
                                         "Kick", "Snare", "Tom", "Rim", "Clap", "Closed Hats", "Open Hats", "Rides"};

bool bad(float x) { return !std::isfinite(x) || std::fpclassify(x) == FP_SUBNORMAL; }

// --- Automation --------------------------------------------------------------------------------------

void testAutomation() {
    std::printf("automation: set, linear and exponential ramps, target, cancel\n");
    Automation a;
    a.reset(0.0f);
    a.setValueAt(0.0f, 0);
    a.linearRampTo(1.0f, 100);
    a.exponentialRampTo(0.25f, 300);
    std::vector<float> v(400);
    for (auto& x : v) x = a.next();
    CHECK(std::fabs(v[50] - 0.5f) < 1e-4f, "linear midpoint %f", v[50]);
    CHECK(v[100] == 1.0f, "linear end %f", v[100]);
    CHECK(std::fabs(v[200] - 0.5f) < 1e-3f, "exponential midpoint (geometric) %f", v[200]);
    CHECK(v[300] == 0.25f && v[399] == 0.25f, "exponential end and hold %f %f", v[300], v[399]);

    Automation t;
    t.reset(1.0f);
    t.setTargetAt(0.0f, 10, 100.0);
    std::vector<float> w(2000);
    for (auto& x : w) x = t.next();
    CHECK(w[10] == 1.0f, "target starts at its time %f", w[10]);
    CHECK(std::fabs(w[110] - std::exp(-1.0f)) < 1e-3f, "one time constant: %f", w[110]);
    CHECK(w[1999] == 0.0f && t.settled(), "decays to an exact zero: %g", w[1999]);

    Automation c;
    c.reset(0.0f);
    c.setValueAt(1.0f, 0);
    c.setTargetAt(0.0f, 1000, 10.0);
    c.skip(500);
    c.cancelFrom(c.now());
    c.setTargetAt(0.5f, c.now(), 1.0);
    c.skip(200);
    CHECK(std::fabs(c.value() - 0.5f) < 1e-4f, "cancel then retarget %f", c.value());
    c.skip(2000);
    CHECK(std::fabs(c.value() - 0.5f) < 1e-4f, "the cancelled event never runs %f", c.value());

    Automation full;  // more events over time than the array holds: begun ones are dropped to make room
    full.reset(1.0f);
    for (int i = 0; i < 40; ++i) {
        full.cancelFrom(full.now());
        full.setTargetAt(0.5f, full.now(), 10.0);
        full.setTargetAt(1.0f, full.now() + 50, 10.0);
        full.skip(20);
    }
    full.skip(400);
    CHECK(std::fabs(full.value() - 1.0f) < 1e-3f, "duck pattern keeps working: %f", full.value());
}

// --- Biquad ------------------------------------------------------------------------------------------

float sineGain(Biquad::Type type, float cutoff, float q, float freq) {
    Biquad b;
    b.init(float(kRate));
    b.set(type, cutoff, q);
    float peak = 0;
    for (int i = 0; i < int(kRate); ++i) {
        const float y = b.process(std::sin(float(2 * M_PI * freq * i / kRate)));
        if (i > kRate / 2) peak = std::max(peak, std::fabs(y));
    }
    return peak;
}

void testBiquad() {
    std::printf("biquad: Web Audio responses\n");
    CHECK(std::fabs(sineGain(Biquad::Type::Lowpass, 2000, 1, 50) - 1.0f) < 0.01f, "lowpass passes lows");
    CHECK(sineGain(Biquad::Type::Lowpass, 500, 1, 8000) < 0.01f, "lowpass stops highs");
    CHECK(sineGain(Biquad::Type::Highpass, 3000, 1, 50) < 0.01f, "highpass stops lows");
    CHECK(std::fabs(sineGain(Biquad::Type::Bandpass, 1200, 1.5f, 1200) - 1.0f) < 0.02f, "bandpass: 0 dB at the centre");
    // Lowpass Q is in dB: the response at the cutoff is 10^(Q/20).
    const float atCutoff = sineGain(Biquad::Type::Lowpass, 1000, 14, 1000);
    CHECK(std::fabs(atCutoff - std::pow(10.0f, 14.0f / 20.0f)) < 0.1f, "lowpass Q 14 dB: gain %f", atCutoff);
}

// --- Voices ------------------------------------------------------------------------------------------

struct VoiceRun {
    float peak = 0;
    bool anyBad = false;
    double silentAfter = -1;  // seconds until the lane stopped
};

VoiceRun runLane(VoiceBank& bank, int lane, float note, float vel, float dur, double releaseAt = -1, double seconds = 4) {
    VoiceRun r;
    bank.trigger(lane, note, vel, dur);
    std::vector<float> buf(kBlock);
    const int64_t total = int64_t(seconds * kRate);
    bool released = false;
    for (int64_t s = 0; s < total; s += kBlock) {
        if (releaseAt >= 0 && !released && s >= int64_t(releaseAt * kRate)) { bank.release(lane); released = true; }
        if (!bank.render(lane, buf.data(), kBlock)) {
            if (r.silentAfter < 0) r.silentAfter = double(s) / kRate;
            continue;
        }
        for (float x : buf) {
            r.peak = std::max(r.peak, std::fabs(x));
            r.anyBad = r.anyBad || bad(x);
        }
    }
    return r;
}

void testEachVoice() {
    std::printf("voices: every lane sounds, stays finite, and stops\n");
    auto bank = std::make_unique<VoiceBank>();
    bank->init(float(kRate));
    // The longest a lane may ring after its note: the web app's o.stop() times, rounded up.
    const double maxRing[DT_LANE_COUNT] = {0.3, 0.3, 0.5, 0.6, 0.3, 0.3, 1.0, 0.3,
                                           0.95, 0.6, 1.4, 0.15, 0.85, 0.2, 0.6, 3.2};
    for (int k = 0; k < DT_LANE_COUNT; ++k) {
        const float note = k < DT_FIRST_DRUM_LANE ? 57.0f + float(k % 3) * 5.0f : 48.0f;
        const float dur = 0.2f;
        const VoiceRun r = runLane(*bank, k, note, 0.85f, dur);
        CHECK(r.peak > 0.005f, "%s is silent (peak %f)", kLaneNames[k], r.peak);
        CHECK(r.peak < 1.5f, "%s too loud (peak %f)", kLaneNames[k], r.peak);
        CHECK(!r.anyBad, "%s: NaN, inf or denormal", kLaneNames[k]);
        CHECK(r.silentAfter > 0 && r.silentAfter <= dur + maxRing[k], "%s still sounding after %f s", kLaneNames[k], r.silentAfter);
        std::printf("  %-12s peak %.3f, silent after %.2f s\n", kLaneNames[k], r.peak, r.silentAfter);
    }

    // A microtonal note is in tune: count the upward zero crossings of the (low-passed) square.
    {
        auto b = std::make_unique<VoiceBank>();
        b->init(float(kRate));
        b->trigger(1, 69.5f, 1.0f, 2.0f);  // square, a quarter tone above A4
        std::vector<float> buf(kBlock), all;
        for (int i = 0; i < 300; ++i) { b->render(1, buf.data(), kBlock); all.insert(all.end(), buf.begin(), buf.end()); }
        int ups = 0;
        int first = -1, last = -1;
        for (size_t i = 4800; i + 1 < all.size(); ++i)
            if (all[i] <= 0 && all[i + 1] > 0) { ++ups; if (first < 0) first = int(i); last = int(i); }
        const double f = (ups - 1) * kRate / double(last - first);
        CHECK(std::fabs(f - 440.0 * std::pow(2.0, 0.5 / 12.0)) < 1.0, "quarter-tone pitch %f Hz", f);
    }

    // A long pad cut by a stop releases at once (its release tail, not the 5 s it was given).
    {
        auto b = std::make_unique<VoiceBank>();
        b->init(float(kRate));
        const VoiceRun r = runLane(*b, 6, 60.0f, 0.8f, 5.0f, 0.1);
        CHECK(r.silentAfter > 0 && r.silentAfter < 0.1 + 0.85, "pad after release at 0.1 s: silent at %f", r.silentAfter);
        const VoiceRun s = runLane(*b, 0, 40.0f, 0.8f, 5.0f, 0.005);
        CHECK(s.silentAfter > 0 && s.silentAfter < 0.03 + 0.15, "a cut keeps the minimum length: saw silent at %f", s.silentAfter);
    }

    // Fast retriggers (32nds at 180 BPM) on every lane: tails overlap, nothing breaks.
    {
        auto b = std::make_unique<VoiceBank>();
        b->init(float(kRate));
        std::vector<float> buf(kBlock);
        bool anyBad = false;
        float peak = 0;
        for (int s = 0; s < 400; ++s) {
            if (s % 2 == 0)
                for (int k = 0; k < DT_LANE_COUNT; ++k) b->trigger(k, 48.0f + float((s * 7 + k) % 24), 1.0f, 0.04f);
            for (int k = 0; k < DT_LANE_COUNT; ++k) {
                if (!b->render(k, buf.data(), kBlock)) continue;
                for (float x : buf) { anyBad = anyBad || bad(x); peak = std::max(peak, std::fabs(x)); }
            }
        }
        CHECK(!anyBad, "retriggers: NaN, inf or denormal");
        // Up to 4 overlapping hits per lane add up, as overlapping notes do in the web app.
        CHECK(peak < 4.0f, "retriggers: peak %f", peak);
    }
}

// --- The whole engine: player -> voice bank -> mixer ----------------------------------------------

/// DTKernel without AudioToolbox: the same render loop, the same wiring.
struct Engine : PlayerOutput {
    std::unique_ptr<PatternPlayer> player = std::make_unique<PatternPlayer>();
    std::unique_ptr<VoiceBank> bank = std::make_unique<VoiceBank>();
    std::unique_ptr<Mixer> mixer = std::make_unique<Mixer>();
    std::vector<float> left, right;
    int64_t sample = 0;
    float master = 0.8f;

    Engine() {
        player->init(kRate, this);
        bank->init(float(kRate));
        mixer->init(kRate, 4096);
        left.resize(4096);
        right.resize(4096);
    }
    void laneNoteOn(int lane, float note, float vel, float dur) override {
        bank->trigger(lane, note, vel, dur);
        if (lane == kLaneKick) mixer->duck();
    }
    void laneNoteOff(int lane) override { bank->release(lane); }
    void laneMIDI(int64_t, const uint8_t*, int) override {}

    void publish(const DTPattern& p) {
        std::memcpy(player->patterns().writeSlot(), &p, sizeof(DTPattern));
        player->patterns().publish();
    }

    /// One buffer into L/R (interleaved appended to `out` when given).
    void render(uint32_t frames, std::vector<float>* out = nullptr) {
        player->begin(ClockInfo{}, sample, frames);
        mixer->setStepSeconds(player->stepSeconds());
        uint32_t done = 0;
        while (done < frames) {
            player->fire(done);
            const uint32_t next = std::max(player->nextOffset(done), done + 1);
            mixer->render(*bank, player->patterns().current().lanes, master, nullptr,
                          left.data() + done, right.data() + done, int(next - done));
            done = next;
        }
        if (out)
            for (uint32_t i = 0; i < frames; ++i) { out->push_back(left[i]); out->push_back(right[i]); }
        sample += frames;
    }
};

std::unique_ptr<DTPattern> demoPattern() {
    auto p = std::make_unique<DTPattern>();
    std::memset(p.get(), 0, sizeof(DTPattern));
    p->steps = 32;
    p->bpm = 120;
    for (int k = 0; k < DT_LANE_COUNT; ++k) {
        p->lanes[k].gate = k == 4 || k == 5 ? 0.5f : 0.9f;
        p->lanes[k].audible = 1;
        p->lanes[k].isDrum = k >= DT_FIRST_DRUM_LANE;
    }
    auto note = [&](int k, int step, float m, int len, float vel = 0.85f) { p->grid[k][step] = DTStep{m, vel, uint16_t(len), 1, 0}; };
    const float minor[] = {0, 3, 5, 7, 10, 12, 15};  // C minor pentatonic
    for (int s = 0; s < 32; s += 4) note(0, s, 36 + minor[(s / 4) % 3], 3);             // saw bass
    for (int s = 2; s < 32; s += 8) note(1, s, 60 + minor[(s / 8) % 4], 2, 0.7f);       // square
    note(2, 0, 72, 12); note(2, 16, 75, 6); note(2, 24, 70, 8);                        // tri lead, long notes vibrato
    for (int s = 3; s < 32; s += 6) note(3, s, 79 + minor[s % 5], 1, 0.8f);             // bell
    for (int s = 0; s < 32; s += 2) note(4, s, 48 + minor[(s * 3) % 7], 1, s % 4 ? 0.5f : 1.0f);  // acid
    for (int s = 1; s < 32; s += 3) note(5, s, 67 + minor[(s * 2) % 7], 1);             // pluck
    note(6, 0, 60, 16, 0.7f); note(6, 16, 58, 16, 0.7f);                              // pad
    for (int s = 8; s < 32; s += 16) note(7, s, 63, 6, 0.8f);                          // organ
    for (int s = 0; s < 32; s += 4) note(8, s, 48, 1, 1.0f);                           // kick
    for (int s = 4; s < 32; s += 8) note(9, s, 48, 1, 0.9f);                           // snare
    note(10, 14, 48, 1); note(10, 30, 48, 1);                                          // tom
    for (int s = 7; s < 32; s += 16) note(11, s, 48, 1);                               // rim
    note(12, 12, 48, 1); note(12, 28, 48, 1);                                          // clap
    for (int s = 0; s < 32; s += 2) if (s % 8 != 6) note(13, s, 48, 1, s % 4 ? 0.6f : 0.9f);  // closed hats
    for (int s = 6; s < 32; s += 8) note(14, s, 48, 2);                                // open hats, choked
    for (int s = 0; s < 32; s += 8) note(15, s, 48, 2, 0.7f);                          // rides
    return p;
}

void writeWav(const char* path, const std::vector<float>& interleaved) {
    FILE* f = std::fopen(path, "wb");
    if (!f) { std::printf("  (could not write %s)\n", path); return; }
    const uint32_t rate = uint32_t(kRate), frames = uint32_t(interleaved.size() / 2);
    const uint32_t data = frames * 4, riff = 36 + data;
    const uint16_t fmt = 1, ch = 2, bits = 16, align = 4;
    const uint32_t bytesPerSec = rate * 4, fmtLen = 16;
    std::fwrite("RIFF", 1, 4, f); std::fwrite(&riff, 4, 1, f); std::fwrite("WAVEfmt ", 1, 8, f);
    std::fwrite(&fmtLen, 4, 1, f); std::fwrite(&fmt, 2, 1, f); std::fwrite(&ch, 2, 1, f);
    std::fwrite(&rate, 4, 1, f); std::fwrite(&bytesPerSec, 4, 1, f); std::fwrite(&align, 2, 1, f);
    std::fwrite(&bits, 2, 1, f); std::fwrite("data", 1, 4, f); std::fwrite(&data, 4, 1, f);
    for (float x : interleaved) {
        const int16_t v = int16_t(std::lrint(std::fmax(-1.0f, std::fmin(1.0f, x)) * 32767.0f));
        std::fwrite(&v, 2, 1, f);
    }
    std::fclose(f);
}

void testMixerAndDemo() {
    std::printf("mixer: whole engine, demo WAV, CPU\n");
    auto p = demoPattern();
    std::vector<float> wav;
    const uint32_t bar = uint32_t(kRate * 2);  // 120 BPM

    // Each lane alone for two bars (solo through `audible`), then everything for four.
    for (int solo = 0; solo <= DT_LANE_COUNT; ++solo) {
        Engine e;
        auto q = std::make_unique<DTPattern>(*p);
        for (int k = 0; k < DT_LANE_COUNT; ++k) q->lanes[k].audible = solo == DT_LANE_COUNT || k == solo;
        e.publish(*q);
        e.player->setInternalPlaying(true);
        const uint32_t len = solo == DT_LANE_COUNT ? bar * 4 : bar * 2;
        for (uint32_t s = 0; s < len; s += kBlock) e.render(kBlock, &wav);
        e.player->setInternalPlaying(false);
        for (uint32_t s = 0; s < kRate / 2; s += kBlock) e.render(kBlock, &wav);  // let it ring out
    }
    float peak = 0;
    bool anyBad = false;
    for (float x : wav) { peak = std::max(peak, std::fabs(x)); anyBad = anyBad || bad(x); }
    CHECK(!anyBad, "demo: NaN, inf or denormal");
    CHECK(peak <= 1.0f, "demo peak %f", peak);
    CHECK(peak > 0.2f, "demo too quiet: peak %f", peak);
    writeWav("build/voices_demo.wav", wav);
    std::printf("  wrote build/voices_demo.wav (%.0f s, peak %.2f)\n", wav.size() / 2 / kRate, peak);

    // The pan law: a hard-left lane is only in the left channel.
    {
        Engine e;
        auto q = demoPattern();
        for (int k = 0; k < DT_LANE_COUNT; ++k) q->lanes[k].audible = k == 0;
        e.publish(*q);
        e.mixer->setLanePan(0, -1.0f);
        e.player->setInternalPlaying(true);
        float l = 0, r = 0;
        for (int i = 0; i < 100; ++i) {
            e.render(kBlock);
            for (int j = 0; j < kBlock; ++j) { l = std::max(l, std::fabs(e.left[j])); r = std::max(r, std::fabs(e.right[j])); }
        }
        CHECK(l > 0.05f && r < 1e-5f, "hard left: L %f R %f", l, r);
    }

    // Muting a lane mid-note fades it out in a few ms (the web app's .012 s gain ramp), no click.
    // The saw lane: no delay send, so nothing is left once its gain is down.
    {
        Engine e;
        auto q = std::make_unique<DTPattern>(*p);
        std::memset(q->grid, 0, sizeof(q->grid));
        q->grid[0][0] = DTStep{48, 0.9f, 16, 1, 0};
        for (int k = 0; k < DT_LANE_COUNT; ++k) q->lanes[k].audible = k == 0;
        e.publish(*q);
        e.player->setInternalPlaying(true);
        float stepBefore = 0, prev = 0;
        for (int i = 0; i < 60; ++i) {
            e.render(kBlock);
            for (int j = 0; j < kBlock; ++j) {
                if (i >= 40) stepBefore = std::max(stepBefore, std::fabs(e.left[j] - prev));
                prev = e.left[j];
            }
        }
        q->lanes[0].audible = 0;
        e.publish(*q);
        float maxStep = 0, after = 0;
        for (int i = 0; i < 40; ++i) {
            e.render(kBlock);
            for (int j = 0; j < kBlock; ++j) {
                maxStep = std::max(maxStep, std::fabs(e.left[j] - prev));
                prev = e.left[j];
                if (i >= 30) after = std::max(after, std::fabs(e.left[j]));
            }
        }
        CHECK(after < 1e-3f, "muted saw still at %f after 160 ms", after);
        CHECK(maxStep <= stepBefore, "mute jumps %f, more than the saw's own edges (%f)", maxStep, stepBefore);
    }

    // The mute parameter fades the same way, and unmuting brings the lane back.
    {
        Engine e;
        auto q = std::make_unique<DTPattern>(*p);
        std::memset(q->grid, 0, sizeof(q->grid));
        q->grid[0][0] = DTStep{48, 0.9f, 16, 1, 0};
        for (int k = 0; k < DT_LANE_COUNT; ++k) q->lanes[k].audible = k == 0;
        e.publish(*q);
        e.player->setInternalPlaying(true);
        float stepBefore = 0, prev = 0;
        for (int i = 0; i < 60; ++i) {
            e.render(kBlock);
            for (int j = 0; j < kBlock; ++j) {
                if (i >= 40) stepBefore = std::max(stepBefore, std::fabs(e.left[j] - prev));
                prev = e.left[j];
            }
        }
        e.mixer->setLaneMute(0, true);
        float maxStep = 0, after = 0;
        for (int i = 0; i < 40; ++i) {
            e.render(kBlock);
            for (int j = 0; j < kBlock; ++j) {
                maxStep = std::max(maxStep, std::fabs(e.left[j] - prev));
                prev = e.left[j];
                if (i >= 30) after = std::max(after, std::fabs(e.left[j]));
            }
        }
        CHECK(after < 1e-3f, "mute parameter: saw still at %f after 160 ms", after);
        CHECK(maxStep <= stepBefore, "mute parameter jumps %f (saw edges %f)", maxStep, stepBefore);
        e.mixer->setLaneMute(0, false);
        float back = 0;
        for (int i = 0; i < 20; ++i) { e.render(kBlock); for (int j = 0; j < kBlock; ++j) back = std::max(back, std::fabs(e.left[j])); }
        CHECK(back > 0.05f, "unmuted saw back: %f", back);
    }

    // CPU: the full demo pattern, every lane playing, timed.
    {
        Engine e;
        e.publish(*p);
        e.player->setInternalPlaying(true);
        const double seconds = 30;
        const auto t0 = std::chrono::steady_clock::now();
        for (int64_t s = 0; s < int64_t(seconds * kRate); s += kBlock) e.render(kBlock);
        const double took = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
        std::printf("  CPU: %.0f s of all 16 lanes in %.3f s = %.2f%% of one core (this Mac)\n", seconds, took, 100 * took / seconds);
        CHECK(took / seconds < 0.25, "far too slow: %.1f%%", 100 * took / seconds);

        // Silence after stop costs next to nothing (no denormal tails).
        e.player->setInternalPlaying(false);
        for (int i = 0; i < 2000; ++i) e.render(kBlock);
        const auto t1 = std::chrono::steady_clock::now();
        for (int64_t s = 0; s < int64_t(seconds * kRate); s += kBlock) e.render(kBlock);
        const double idle = std::chrono::duration<double>(std::chrono::steady_clock::now() - t1).count();
        std::printf("  idle: %.2f%% (delay line and compressor only)\n", 100 * idle / seconds);
        bool silent = true;
        for (int j = 0; j < kBlock; ++j) silent = silent && std::fabs(e.left[j]) < 1e-6f;
        CHECK(silent, "silent after stop");
    }
}

}  // namespace

int main() {
    testAutomation();
    testBiquad();
    testEachVoice();
    testMixerAndDemo();
    if (failures) {
        std::printf("%d failure(s)\n", failures);
        return 1;
    }
    std::printf("all passed\n");
    return 0;
}
