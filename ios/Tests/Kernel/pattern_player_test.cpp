// Tests for the real-time PatternPlayer and PatternExchange, run on the Mac (no iOS SDK needed):
//
//   cd ios && clang++ -std=c++17 -O1 -Wall -Wextra -IShared/Kernel \
//     -IPackages/DiceSequencer/Sources/DTPattern/include Tests/Kernel/pattern_player_test.cpp \
//     -o build/pattern_player_test && build/pattern_player_test
//
// The render loop below is DTKernel::process without the audio: begin, then fire / nextOffset.
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

#include "PatternPlayer.hpp"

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

struct Msg {
    int64_t t;
    uint8_t b0, b1, b2;
    int status() const { return b0 & 0xF0; }
    int channel() const { return b0 & 0x0F; }
};

struct Recorder : PlayerOutput {
    std::vector<Msg> midi;
    int ons[DT_LANE_COUNT] = {};
    int offs[DT_LANE_COUNT] = {};
    float lastDur[DT_LANE_COUNT] = {};
    void laneNoteOn(int lane, float, float, float dur) override { ++ons[lane]; lastDur[lane] = dur; }
    void laneNoteOff(int lane) override { ++offs[lane]; }
    void laneMIDI(int64_t t, const uint8_t* b, int len) override {
        midi.push_back({t, b[0], uint8_t(len > 1 ? b[1] : 0), uint8_t(len > 2 ? b[2] : 0)});
    }
    std::vector<Msg> clock;  // MIDI clock, kept apart as the kernel does (its own cable)
    void clockMIDI(int64_t t, uint8_t status) override { clock.push_back({t, status, 0, 0}); }
    std::vector<Msg> clockOf(uint8_t status) const {
        std::vector<Msg> r;
        for (auto& m : clock)
            if (m.b0 == status) r.push_back(m);
        return r;
    }
    std::vector<Msg> of(int status, int channel = -1) const {
        std::vector<Msg> r;
        for (auto& m : midi)
            if (m.status() == status && (channel < 0 || m.channel() == channel)) r.push_back(m);
        return r;
    }
    void clear() { midi.clear(); clock.clear(); }
};

constexpr double kRate = 48000.0;

struct Rig {
    std::unique_ptr<PatternPlayer> player = std::make_unique<PatternPlayer>();
    Recorder out;
    int64_t sample = 0;

    /// Every lane to Both (the default is Internal): these tests listen to the MIDI out.
    Rig() {
        player->init(kRate, &out);
        for (int k = 0; k < DT_LANE_COUNT; ++k) player->setLaneOutput(k, kLaneOutputBoth);
    }

    void publish(const DTPattern& p) {
        std::memcpy(player->patterns().writeSlot(), &p, sizeof(DTPattern));
        player->patterns().publish();
    }

    /// One buffer, the way DTKernel::process splits it.
    void render(uint32_t frames, const ClockInfo& clock = {}) {
        player->begin(clock, sample, frames);
        uint32_t done = 0;
        int guard = 0;
        while (done < frames) {
            player->fire(done);
            uint32_t next = std::max(player->nextOffset(done), done + 1);
            done = next;
            if (++guard > 100000) { CHECK(false, "render loop does not advance"); break; }
        }
        sample += frames;
    }
    void run(int64_t samples, uint32_t frames, const ClockInfo& clock = {}) {
        for (int64_t s = 0; s < samples; s += frames) render(frames, clock);
    }
};

std::unique_ptr<DTPattern> emptyPattern(uint32_t steps, float bpm) {
    auto p = std::make_unique<DTPattern>();
    std::memset(p.get(), 0, sizeof(DTPattern));
    p->steps = steps;
    p->bpm = bpm;
    for (auto& l : p->lanes) { l.gate = 1.0f; l.audible = 1; }
    return p;
}

void setNote(DTPattern& p, int lane, int step, float note, uint16_t length, float vel = 0.8f) {
    p.grid[lane][step] = DTStep{note, vel, length, 1, 0};
}

// 120 BPM at 48 kHz: a 16th is 6000 samples.
constexpr int64_t kStep = 6000;

void testInternalClockTiming() {
    std::printf("internal clock: timing, gate, RPN on start\n");
    Rig r;
    auto p = emptyPattern(16, 120);
    setNote(*p, 0, 0, 60, 2);
    setNote(*p, 0, 4, 64, 1);
    p->lanes[0].gate = 0.5f;
    r.publish(*p);

    r.run(kStep * 16, 500);  // stopped: nothing
    CHECK(r.out.midi.empty(), "%zu messages while stopped", r.out.midi.size());
    CHECK(r.player->playhead() == -1, "playhead %d", r.player->playhead());

    r.out.clear();
    r.player->setInternalPlaying(true);
    const int64_t t0 = r.sample;
    r.run(kStep * 16, 500);  // exactly one pattern

    auto cc = r.out.of(0xB0);
    CHECK(cc.size() == 16 * 6, "RPN messages: %zu", cc.size());
    CHECK(!cc.empty() && cc[2].b1 == 6 && cc[2].b2 == 2, "bend range data entry");

    auto on = r.out.of(0x90, 0);
    CHECK(on.size() == 2, "lane 0 note-ons: %zu", on.size());
    if (on.size() == 2) {
        CHECK(on[0].t == t0 && on[0].b1 == 60, "first note at %lld (%d)", (long long)(on[0].t - t0), on[0].b1);
        CHECK(on[1].t == t0 + 4 * kStep && on[1].b1 == 64, "second note at %lld", (long long)(on[1].t - t0));
        CHECK(on[0].b2 == 102, "velocity %d", on[0].b2);  // round(0.8 * 127)
    }
    auto off = r.out.of(0x80, 0);
    CHECK(off.size() == 2, "lane 0 note-offs: %zu", off.size());
    if (off.size() == 2) {
        CHECK(off[0].t == t0 + kStep, "first note-off at %lld (2 steps x gate 0.5)", (long long)(off[0].t - t0));
        CHECK(off[1].t == t0 + 4 * kStep + kStep / 2, "second note-off at %lld", (long long)(off[1].t - t0));
    }
    CHECK(r.out.of(0x90, 1).empty(), "other lanes silent");
}

void testNoDoubleOrMissedSteps() {
    std::printf("buffer sizes: every step exactly once\n");
    for (uint32_t frames : {64u, 128u, 500u, 512u, 1000u, 1024u, 4096u}) {
        for (float bpm : {60.f, 97.3f, 136.f, 200.f, 300.f}) {
            Rig r;
            auto p = emptyPattern(16, bpm);
            for (int g = 0; g < 16; ++g) setNote(*p, 8, g, 48, 1);  // a drum on every step
            r.publish(*p);
            r.player->setInternalPlaying(true);
            const double stepSamples = kRate * 60.0 / bpm / 4.0;
            r.run(int64_t(stepSamples * 100), frames);   // whole buffers: may run a little past step 100
            int steps = 0;
            while (std::llround(steps * stepSamples) < r.sample) ++steps;
            auto on = r.out.of(0x90, 8);
            CHECK(on.size() == size_t(steps), "frames %u bpm %.1f: %zu note-ons, want %d", frames, bpm, on.size(), steps);
            bool spaced = true;
            for (size_t i = 0; i < on.size(); ++i)
                if (std::llabs(on[i].t - std::llround(i * stepSamples)) > 1) spaced = false;
            CHECK(spaced, "frames %u bpm %.1f: steps not on the grid", frames, bpm);
        }
    }
}

void testMicrotonalBend() {
    std::printf("microtonal: pitch bend like midi-output.js\n");
    Rig r;
    auto p = emptyPattern(16, 120);
    setNote(*p, 2, 0, 60.5f, 1);   // quarter tone: rounds up to 61, bends down
    setNote(*p, 2, 1, 61.0f, 1);   // same bend? no: plain 61, bend back to centre
    setNote(*p, 2, 2, 62.0f, 1);   // bend unchanged: not sent again
    r.publish(*p);
    r.player->setInternalPlaying(true);
    r.run(kStep * 3, 256);

    auto pb = r.out.of(0xE0, 2);
    CHECK(pb.size() == 2, "bends sent: %zu", pb.size());
    if (pb.size() == 2) {
        const int b0 = pb[0].b1 | (pb[0].b2 << 7), b1 = pb[1].b1 | (pb[1].b2 << 7);
        CHECK(b0 == 6144, "bend for 60.5: %d", b0);  // 8192 + (60.5 - 61) / 2 * 8192
        CHECK(b1 == 8192, "bend for 61: %d", b1);
    }
    auto on = r.out.of(0x90, 2);
    CHECK(on.size() == 3 && on[0].b1 == 61, "60.5 plays key 61");
    // the bend goes out before its note
    CHECK(!pb.empty() && !on.empty() && pb[0].t == on[0].t, "bend and note at the same time");
    size_t ib = 0, in = 0;
    for (size_t i = 0; i < r.out.midi.size(); ++i) {
        if (r.out.midi[i].status() == 0xE0 && ib == 0) ib = i + 1;
        if (r.out.midi[i].status() == 0x90 && in == 0) in = i + 1;
    }
    CHECK(ib && in && ib < in, "bend before note-on");
}

void testHostTransport() {
    std::printf("host transport: start mid-song, loop jump, stop\n");
    Rig r;
    auto p = emptyPattern(16, 136);            // host tempo wins over the pattern's
    setNote(*p, 1, 4, 67, 4);                   // beat 1 of the bar (step 4)
    setNote(*p, 1, 0, 60, 4);
    r.publish(*p);

    ClockInfo c;
    c.hasTransport = true;
    c.hasTempo = true;
    c.tempo = 120;
    c.hasBeat = true;

    // host stopped
    c.playing = false;
    r.render(512, c);
    CHECK(r.out.midi.empty(), "silent while the host is stopped");
    CHECK(r.player->followsHost(), "follows the host");

    // host starts at beat 5.0 (step 20 → pattern step 4)
    c.playing = true;
    c.changed = true;
    c.beat = 5.0;
    const uint32_t F = 512;
    const double beatsPerBuffer = F * (120.0 / 60.0) / kRate;
    r.render(F, c);
    c.changed = false;
    auto on = r.out.of(0x90, 1);
    CHECK(on.size() == 1 && on[0].b1 == 67 && on[0].t == 512, "first step at the start position");
    CHECK(r.player->playhead() == 4, "playhead %d", r.player->playhead());

    // play on to just before beat 6 (step 24): nothing new (lane 1 has notes at 0 and 4 only)
    for (int i = 0; i < 40; ++i) { c.beat += beatsPerBuffer; r.render(F, c); }
    CHECK(r.out.of(0x90, 1).size() == 1, "no extra notes");

    // loop jump back to beat 4.0 (step 16 → pattern step 0): the sounding note is cut, step 0 plays
    r.out.clear();
    c.beat = 4.0;
    const int64_t jumpAt = r.sample;
    r.render(F, c);
    auto off = r.out.of(0x80, 1);
    on = r.out.of(0x90, 1);
    CHECK(off.size() == 1 && off[0].t == jumpAt, "note cut at the jump");
    CHECK(on.size() == 1 && on[0].b1 == 60 && on[0].t == jumpAt, "pattern step 0 plays after the jump");

    // the host stops: note-offs, then All Notes Off on all 16 channels, playhead -1
    r.out.clear();
    c.beat += beatsPerBuffer;
    c.playing = false;
    c.changed = true;
    r.render(F, c);
    CHECK(r.out.of(0x80, 1).size() == 1, "sounding note ended on stop");
    int allOff = 0;
    for (auto& m : r.out.of(0xB0)) allOff += m.b1 == 123;
    CHECK(allOff == 16, "All Notes Off sent on %d channels", allOff);
    CHECK(r.player->playhead() == -1, "playhead %d after stop", r.player->playhead());
    CHECK(r.out.offs[1] >= r.out.ons[1], "voice released (%d on, %d off)", r.out.ons[1], r.out.offs[1]);
}

void testTempoChangeAndSwap() {
    std::printf("pattern swap on the next step; the internal clock follows the pattern's tempo\n");
    Rig r;
    auto a = emptyPattern(16, 120);
    for (int g = 0; g < 16; ++g) setNote(*a, 3, g, 72, 1);
    r.publish(*a);
    r.player->setInternalPlaying(true);
    r.run(kStep * 2, 1000);   // steps 0 and 1
    CHECK(r.out.of(0x90, 3).size() == 2, "two steps of pattern A");

    // pattern B: lane 4 instead of lane 3, at 240 BPM (a 16th is 3000 samples)
    auto b = emptyPattern(16, 240);
    for (int g = 0; g < 16; ++g) setNote(*b, 4, g, 74, 1);
    r.publish(*b);
    r.out.clear();
    r.run(kStep * 2, 1000);
    auto onB = r.out.of(0x90, 4);
    CHECK(r.out.of(0x90, 3).empty(), "pattern A gone after the swap");
    CHECK(!onB.empty() && onB[0].t == 2 * kStep, "pattern B plays from the next step");
    // the new tempo applies from the next buffer (the clock is continuous, as in a host)
    CHECK(onB.size() >= 3 && onB[2].t - onB[1].t == 3000, "new tempo: %lld",
          onB.size() >= 3 ? (long long)(onB[2].t - onB[1].t) : -1LL);
}

void testMutedLanesAndSilentPattern() {
    std::printf("muted lanes, empty pattern\n");
    Rig r;
    auto p = emptyPattern(16, 120);
    setNote(*p, 5, 0, 50, 1);
    p->lanes[5].audible = 0;
    r.publish(*p);
    r.player->setInternalPlaying(true);
    r.run(kStep * 2, 512);
    CHECK(r.out.of(0x90).empty(), "muted lane sends nothing");
    CHECK(r.out.ons[5] == 0, "muted lane does not play");

    // The mute parameter: on top of `audible`, no voice and no MIDI; unmuted, the lane plays again.
    Rig m;
    auto q = emptyPattern(16, 120);
    for (int g = 0; g < 16; ++g) setNote(*q, 6, g, 55, 1);
    m.publish(*q);
    m.player->setLaneMute(6, true);
    m.player->setInternalPlaying(true);
    m.run(kStep * 4, 512);
    CHECK(m.out.of(0x90, 6).empty() && m.out.ons[6] == 0, "mute parameter: nothing plays");
    m.player->setLaneMute(6, false);
    m.run(kStep * 4, 512);
    CHECK(m.out.of(0x90, 6).size() == 4 && m.out.ons[6] == 4, "unmuted: %zu notes", m.out.of(0x90, 6).size());

    Rig e;  // never given a pattern: steps == 0
    e.player->setInternalPlaying(true);
    e.run(kStep * 4, 512);
    CHECK(e.out.of(0x90).empty(), "empty pattern is silent");
    CHECK(e.player->playhead() == -1, "no playhead without a pattern");
}

void testLaneOutputModes() {
    std::printf("lane output modes: internal / MIDI / both, duration to the voice\n");
    {
        PatternPlayer fresh;
        bool internal = true;
        for (int k = 0; k < DT_LANE_COUNT; ++k) internal = internal && fresh.laneOutput(k) == kLaneOutputInternal;
        CHECK(internal, "default output: Internal");
    }
    Rig r;
    auto p = emptyPattern(16, 120);
    for (int k = 0; k < 3; ++k) setNote(*p, k, 0, 60.5f, 2);
    p->lanes[0].gate = 0.5f;
    r.publish(*p);
    r.player->setLaneOutput(0, kLaneOutputBoth);
    r.player->setLaneOutput(1, kLaneOutputInternal);
    r.player->setLaneOutput(2, kLaneOutputMIDI);
    r.player->setInternalPlaying(true);
    r.run(kStep * 3, 480);
    CHECK(r.out.ons[0] == 1 && r.out.of(0x90, 0).size() == 1, "both: voice and MIDI");
    CHECK(std::fabs(r.out.lastDur[0] - float(kStep) / float(kRate)) < 1e-4f, "dur: 2 steps x gate .5 = %f s", r.out.lastDur[0]);
    CHECK(r.out.ons[1] == 1, "internal: voice");
    CHECK(r.out.of(0x90, 1).empty() && r.out.of(0xE0, 1).empty() && r.out.of(0x80, 1).empty(), "internal: no note, bend or note-off");
    CHECK(r.out.ons[2] == 0, "MIDI: no voice");
    CHECK(r.out.of(0x90, 2).size() == 1 && r.out.of(0x80, 2).size() == 1 && r.out.of(0xE0, 2).size() == 1, "MIDI: note, bend, off");
    CHECK(r.player->stepSeconds() == 0.125, "step at 120 BPM: %f", r.player->stepSeconds());

    // Switching a lane to Internal while its MIDI note sounds still ends that note.
    Rig s;
    auto q = emptyPattern(16, 120);
    setNote(*q, 3, 0, 62, 4);
    s.publish(*q);
    s.player->setInternalPlaying(true);
    s.run(kStep, 500);
    s.player->setLaneOutput(3, kLaneOutputInternal);
    s.run(kStep * 4, 500);
    CHECK(s.out.of(0x90, 3).size() == 1 && s.out.of(0x80, 3).size() == 1, "note-off after the switch");
}

/// One lane playing on every step, in a section.
std::unique_ptr<DTPattern> lanePattern(int lane, uint32_t section, bool onBar, float bpm = 120) {
    auto p = emptyPattern(16, bpm);
    for (int g = 0; g < 16; ++g) setNote(*p, lane, g, 60, 1);
    p->section = section;
    p->startOnBar = onBar ? 1 : 0;
    return p;
}

void testStartOnBar() {
    std::printf("start on bar: a new section waits for the bar line, edits wait with it\n");
    for (uint32_t frames : {64u, 500u, 1024u, 4096u}) {
        for (float bpm : {97.3f, 120.f, 174.f}) {
            const double step = kRate * 60.0 / bpm / 4.0;
            Rig r;
            r.publish(*lanePattern(3, 1, false, bpm));
            r.player->setInternalPlaying(true);
            r.run(int64_t(step * 5), frames);
            r.publish(*lanePattern(4, 2, true, bpm));                 // slot switch at step ~5
            r.run(int64_t(step * 3), frames);
            r.publish(*lanePattern(5, 2, true, bpm));                 // an edit while it waits
            r.run(int64_t(step * 20), frames);
            const auto a = r.out.of(0x90, 3), b = r.out.of(0x90, 4), c = r.out.of(0x90, 5);
            CHECK(b.empty(), "frames %u bpm %.1f: the superseded pattern never plays", frames, bpm);
            CHECK(!a.empty() && std::llabs(a.back().t - std::llround(15 * step)) <= 1,
                  "frames %u bpm %.1f: old section plays to step 15 (last at %lld)", frames, bpm, a.empty() ? -1LL : (long long)a.back().t);
            CHECK(!c.empty() && std::llabs(c.front().t - std::llround(16 * step)) <= 1,
                  "frames %u bpm %.1f: new section from the bar line (first at %lld, want %lld)", frames, bpm,
                  c.empty() ? -1LL : (long long)c.front().t, (long long)std::llround(16 * step));
        }
    }

    // After the switch, the same section takes over on the next step; an unflagged pattern at once.
    Rig r;
    r.publish(*lanePattern(3, 1, false));
    r.player->setInternalPlaying(true);
    r.run(kStep * 17, 500);                                            // into the second bar
    r.publish(*lanePattern(4, 1, true));                               // same section: an edit
    r.run(kStep * 2, 500);
    auto on = r.out.of(0x90, 4);
    CHECK(!on.empty() && on.front().t == 17 * kStep, "same section: next step (%lld)", on.empty() ? -1LL : (long long)(on.front().t / kStep));
    r.publish(*lanePattern(5, 2, true));                               // waits for step 32 ...
    r.run(kStep * 2, 500);
    r.publish(*lanePattern(6, 3, false));                              // ... until an undo replaces it
    r.run(kStep * 2, 500);
    CHECK(r.out.of(0x90, 5).empty(), "the waiting pattern was replaced");
    on = r.out.of(0x90, 6);
    CHECK(!on.empty() && on.front().t == 21 * kStep, "unflagged: next step (%lld)", on.empty() ? -1LL : (long long)(on.front().t / kStep));

    // Stopped: no bar to wait for.
    Rig s;
    s.publish(*lanePattern(3, 1, false));
    s.player->setInternalPlaying(true);
    s.run(kStep * 5, 500);
    s.player->setInternalPlaying(false);
    s.run(kStep, 500);
    s.publish(*lanePattern(4, 2, true));
    s.run(kStep, 500);
    s.player->setInternalPlaying(true);
    const int64_t t0 = s.sample;
    s.run(kStep * 2, 500);
    on = s.out.of(0x90, 4);
    CHECK(!on.empty() && on.front().t == t0, "stopped: the new section starts with the transport");

    // On the host's timeline: started mid-bar at beat 5.5 (step 22), the switch lands on step 32 (beat 8).
    Rig h;
    h.publish(*lanePattern(3, 1, false));
    ClockInfo c;
    c.hasTransport = c.hasTempo = c.hasBeat = true;
    c.tempo = 120;
    c.playing = c.changed = true;
    c.beat = 5.5;
    const uint32_t F = 256;
    const double beatsPerBuffer = F * 2.0 / kRate;
    const int64_t start = h.sample;
    h.render(F, c);
    c.changed = false;
    h.publish(*lanePattern(4, 2, true));
    for (int i = 0; i < 400; ++i) { c.beat += beatsPerBuffer; h.render(F, c); }
    on = h.out.of(0x90, 4);
    CHECK(!on.empty() && on.front().t == start + 10 * kStep, "host: new section on the bar (step %lld from start)",
          on.empty() ? -1LL : (long long)((on.front().t - start) / kStep));
}

void testClockOut() {
    std::printf("clock out: 24 ppqn on the step grid, Start before the first clock, Stop after the last\n");
    {
        Rig off;  // off by default
        off.publish(*emptyPattern(16, 120));
        off.player->setInternalPlaying(true);
        off.run(kStep * 4, 500);
        CHECK(off.out.clock.empty(), "no clock unless switched on (%zu)", off.out.clock.size());
    }
    for (uint32_t frames : {64u, 500u, 1024u, 4096u}) {
        Rig r;
        r.publish(*emptyPattern(16, 120));
        r.player->setClockOut(true);
        r.run(kStep * 2, frames);
        CHECK(r.out.clock.empty(), "frames %u: no clock while stopped", frames);

        r.player->setInternalPlaying(true);
        const int64_t t0 = r.sample;
        r.run(kStep * 32, frames);  // two bars (whole buffers: may run a little into step 32)
        const auto& ck = r.out.clock;
        const auto ticks = r.out.clockOf(0xF8);
        const int64_t steps = (r.sample - t0 + kStep - 1) / kStep;  // steps begun
        CHECK(!ck.empty() && ck[0].b0 == 0xFA && ck[0].t == t0, "frames %u: Start first, at the first step", frames);
        CHECK(r.out.clockOf(0xFA).size() == 1, "frames %u: one Start", frames);
        CHECK(int64_t(ticks.size()) == steps * 6, "frames %u: %zu clocks for %lld steps", frames, ticks.size(), (long long)steps);
        bool spaced = !ticks.empty() && ticks[0].t == t0;
        for (size_t i = 1; i < ticks.size(); ++i) spaced = spaced && ticks[i].t - ticks[i - 1].t == kStep / 6;
        CHECK(spaced, "frames %u: clocks 1000 samples apart from the first step", frames);
        CHECK(r.out.midi.size() == 16 * 6, "frames %u: only the RPNs on the note cable (%zu)", frames, r.out.midi.size());

        r.player->setInternalPlaying(false);
        r.render(frames);
        const auto stops = r.out.clockOf(0xFC);
        CHECK(stops.size() == 1 && r.out.clock.back().b0 == 0xFC, "frames %u: one Stop, last", frames);
        CHECK(!stops.empty() && stops[0].t > ticks.back().t, "frames %u: Stop after the last clock", frames);

        r.out.clear();
        r.render(frames);
        CHECK(r.out.clock.empty(), "frames %u: nothing after Stop", frames);
        r.player->setInternalPlaying(true);
        r.run(kStep, frames);
        CHECK(!r.out.clock.empty() && r.out.clock[0].b0 == 0xFA && !stops.empty() && r.out.clock[0].t > stops[0].t,
              "frames %u: Start again on restart, after the Stop", frames);
    }
}

void testClockJoinsOnBar() {
    std::printf("clock out: switched on while playing joins on the bar line; off sends Stop\n");
    Rig r;
    r.publish(*emptyPattern(16, 120));
    r.player->setInternalPlaying(true);
    const int64_t t0 = r.sample;
    r.run(kStep * 5, 500);
    r.player->setClockOut(true);
    r.run(kStep * 15, 500);  // to step 20
    auto starts = r.out.clockOf(0xFA);
    auto ticks = r.out.clockOf(0xF8);
    CHECK(starts.size() == 1 && starts[0].t == t0 + 16 * kStep, "Start on step 16 (at %lld)",
          starts.empty() ? -1LL : (long long)((starts[0].t - t0) / kStep));
    CHECK(!ticks.empty() && ticks.front().t == t0 + 16 * kStep, "first clock on step 16");

    r.player->setClockOut(false);
    r.run(kStep * 4, 500);
    const auto stops = r.out.clockOf(0xFC);
    const size_t n = ticks.size();
    ticks = r.out.clockOf(0xF8);
    CHECK(ticks.size() == n, "no clocks after switching off (%zu, was %zu)", ticks.size(), n);
    CHECK(stops.size() == 1 && stops[0].t > ticks.back().t, "Stop after the last clock");
    CHECK(r.out.clock.back().b0 == 0xFC, "Stop is the last clock message");
}

void testClockNotWithHost() {
    std::printf("clock out: silent when a host transport runs\n");
    Rig r;
    r.publish(*emptyPattern(16, 120));
    r.player->setClockOut(true);
    ClockInfo c;
    c.hasTransport = c.hasTempo = c.hasBeat = true;
    c.tempo = 120;
    c.playing = c.changed = true;
    for (int i = 0; i < 200; ++i) {
        r.render(512, c);
        c.changed = false;
        c.beat += 512 * 2.0 / kRate;
    }
    CHECK(!r.out.of(0xB0).empty(), "the host transport plays");
    CHECK(r.out.clock.empty(), "no clock with a host (%zu)", r.out.clock.size());
}

void testExchange() {
    std::printf("pattern exchange: newest wins, nothing torn\n");
    auto x = std::make_unique<PatternExchange>();
    CHECK(!x->update(), "nothing published yet");
    for (uint32_t i = 1; i <= 5; ++i) { x->writeSlot()->steps = i; x->publish(); }
    CHECK(x->update(), "published");
    CHECK(x->current().steps == 5, "newest: %u", x->current().steps);
    CHECK(!x->update(), "no news");
    x->writeSlot()->steps = 6;
    x->publish();
    CHECK(x->current().steps == 5, "reader keeps its slot until update");
    CHECK(x->update() && x->current().steps == 6, "then takes the next");

    // fetch / waiting / promote: current stays until promoted, a newer one replaces the waiting one
    for (uint32_t i = 7; i <= 9; ++i) {
        x->writeSlot()->steps = i;
        x->publish();
        CHECK(x->fetch(), "fetched %u", i);
        CHECK(x->waiting() && x->waiting()->steps == i, "waiting %u", i);
        CHECK(x->current().steps == 6, "current kept: %u", x->current().steps);
    }
    x->promote();
    CHECK(x->current().steps == 9 && !x->waiting(), "promoted the newest");
    // slots stay distinct under churn: the writer never writes into current or waiting
    for (uint32_t i = 10; i < 200; ++i) {
        x->writeSlot()->steps = i;
        x->publish();
        if (i % 3 == 0) x->fetch();
        if (i % 7 == 0) x->promote();
        const DTPattern* w = x->waiting();
        CHECK(x->writeSlot() != &x->current() && x->writeSlot() != w, "writer slot shared at %u", i);
    }
}

}  // namespace

int main() {
    testExchange();
    testInternalClockTiming();
    testNoDoubleOrMissedSteps();
    testMicrotonalBend();
    testHostTransport();
    testTempoChangeAndSwap();
    testMutedLanesAndSilentPattern();
    testLaneOutputModes();
    testStartOnBar();
    testClockOut();
    testClockJoinsOnBar();
    testClockNotWithHost();
    if (failures) {
        std::printf("%d failure(s)\n", failures);
        return 1;
    }
    std::printf("all passed\n");
    return 0;
}
