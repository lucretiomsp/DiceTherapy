// PatternPlayer: plays the DTPattern in time with a clock (the host's, or its own internal one).
//
// Each render buffer:
//   begin()       reads the clock (tempo, beat position, transport), handles start / stop / locate,
//                 and lists the 16th-note step boundaries that fall inside the buffer.
//   fire(offset)  runs everything due at or before that sample offset: note-offs, then steps.
//   nextOffset()  the next sample offset where something is due, so the kernel can split its
//                 rendering there (sample-accurate triggers).
//
// Steps are laid on the host's timeline: absolute 16th s (beat * 4) plays pattern step s mod steps, so
// the pattern lines up with the host's bars and follows loop jumps and locates by itself.
//
// MIDI out works like js/midi/midi-output.js: lane k on channel k, the note rounded to the nearest
// semitone plus a pitch bend for the rest (bend range 2 semitones, set with RPN 0 on start), the
// previous note on a lane cut when the next one starts. On stop: note-offs, then All Notes Off.
//
// Each lane's output mode says where its notes go: the built-in voice (Internal), MIDI out, or both.
//
// MIDI clock out (setClockOut, the standalone app), like clockTicks/clockStop in midi-output.js: 24 ppqn,
// 6 clocks per 16th laid on the step grid when the step plays (so a tempo change reaches the clock from the
// next step, as the notes); Start just before the first clock, only on a bar line (so switching it on while
// playing joins at the next bar); Stop after the clocks already sent. No Song Position Pointer. Only on the
// internal transport: a host has its own clock.
//
// Real-time safe: no allocation, no locks. Plain C++ (no AudioToolbox), so it can be tested on the Mac
// (see ios/Tests/Kernel).
#pragma once

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <limits>

#include "DTPattern.h"
#include "PatternExchange.hpp"

namespace dt {

/// What the host (or nobody) says about time, read at the first sample of a render buffer.
struct ClockInfo {
    bool hasTempo = false;      // the host gave a tempo (musical context)
    double tempo = 120.0;       // BPM
    bool hasBeat = false;       // the host gave a beat position
    double beat = 0.0;          // in quarter notes
    bool hasTransport = false;  // the host has a transport; else the internal one runs
    bool playing = false;       // host transport moving
    bool changed = false;       // host transport state changed (start, stop, locate)
};

/// Where a lane's notes go (bit flags).
enum LaneOutput : uint8_t {
    kLaneOutputInternal = 1,  // the built-in voice
    kLaneOutputMIDI = 2,      // MIDI out, on channel = lane
    kLaneOutputBoth = 3,
};

/// Where the player's notes go. Called on the audio thread from inside fire() and begin().
class PlayerOutput {
public:
    virtual ~PlayerOutput() = default;
    /// A note on the built-in voice. durSeconds: how long it is held (its length times the lane's gate);
    /// laneNoteOff comes at that time, or earlier on a stop or locate.
    virtual void laneNoteOn(int lane, float note, float velocity, float durSeconds) = 0;
    virtual void laneNoteOff(int lane) = 0;
    /// One MIDI 1.0 message at an absolute sample time.
    virtual void laneMIDI(int64_t sampleTime, const uint8_t* bytes, int length) = 0;
    /// One MIDI clock message (0xF8 clock, 0xFA Start, 0xFC Stop) at an absolute sample time, which may lie
    /// past the end of the buffer (the 6 clocks of a step are sent when the step plays). Kept apart from the
    /// notes so the clock can go to a port of its own.
    virtual void clockMIDI(int64_t sampleTime, uint8_t status) { (void)sampleTime; (void)status; }
};

class PatternPlayer {
public:
    static constexpr int kBendRange = 2;           // semitones (BEND_RANGE in midi-output.js)
    static constexpr double kDefaultTempo = 120.0;

    // --- Any thread ------------------------------------------------------------------------------

    /// The pattern handover: the UI fills writeSlot() and calls publish().
    PatternExchange& patterns() { return patterns_; }

    /// Internal transport (used when the host has none, e.g. the standalone app).
    void setInternalPlaying(bool on) { internalPlaying_.store(on, std::memory_order_relaxed); }
    bool internalPlaying() const { return internalPlaying_.load(std::memory_order_relaxed); }

    /// MIDI clock out with the internal transport. Switched on while playing, it starts at the next bar line;
    /// switched off, a Stop follows the clocks already sent.
    void setClockOut(bool on) { clockOut_.store(on, std::memory_order_relaxed); }
    bool clockOut() const { return clockOut_.load(std::memory_order_relaxed); }

    /// The pattern step heard now (at the start of the last buffer), -1 when stopped.
    int playhead() const { return playhead_.load(std::memory_order_relaxed); }
    /// The host provides a transport (so the internal Play does nothing).
    bool followsHost() const { return followsHost_.load(std::memory_order_relaxed); }

    /// Where lane k's notes go (LaneOutput flags). Applies from the lane's next note; a note already
    /// sounding ends where it started.
    void setLaneOutput(int k, uint8_t mode) {
        if (k >= 0 && k < DT_LANE_COUNT) laneOutput_[k].store(mode & kLaneOutputBoth, std::memory_order_relaxed);
    }
    uint8_t laneOutput(int k) const { return laneOutput_[k].load(std::memory_order_relaxed); }

    /// The mute parameter: a muted lane starts no notes (on top of the pattern's `audible`).
    void setLaneMute(int k, bool m) { if (k >= 0 && k < DT_LANE_COUNT) laneMute_[k].store(m, std::memory_order_relaxed); }
    bool laneMute(int k) const { return laneMute_[k].load(std::memory_order_relaxed); }

    // --- Not real-time ---------------------------------------------------------------------------

    PatternPlayer() {
        for (auto& m : laneOutput_) m.store(kLaneOutputInternal, std::memory_order_relaxed);
    }

    /// Called on every allocate (again after a sample-rate change). Notes left sounding by the last run are
    /// not forgotten: the first buffer ends them (note-offs, All Notes Off), so no MIDI note hangs, and play
    /// starts again from there.
    void init(double sampleRate, PlayerOutput* out) {
        sampleRate_ = sampleRate > 0 ? sampleRate : 44100.0;
        out_ = out;
        hasLast_ = false;
        internalBeat_ = 0.0;
        flush_ = true;
        playhead_.store(-1, std::memory_order_relaxed);
    }

    /// Any thread (AUAudioUnit reset): the next buffer ends every note (MIDI note-offs, All Notes Off,
    /// voices released). Play goes on.
    void requestReset() { resetRequested_.store(true, std::memory_order_relaxed); }

    // --- Real-time (audio thread) ----------------------------------------------------------------

    /// The length of a 16th at the tempo in use (the host's, else the pattern's), as of the last begin().
    double stepSeconds() const { return stepSeconds_; }

    void begin(const ClockInfo& clock, int64_t startSample, uint32_t frames) {
        start_ = startSample;
        frames_ = frames;
        count_ = 0;
        next_ = 0;
        followsHost_.store(clock.hasTransport, std::memory_order_relaxed);
        if (flush_) {  // first buffer after init: times restart (maybe at another rate), so end at start_
            flush_ = false;
            clockLast_ = std::numeric_limits<int64_t>::min() / 2;
            if (playing_ || anyPending()) stopAll(start_);
            playing_ = false;
        }
        if (resetRequested_.exchange(false, std::memory_order_relaxed) && (playing_ || anyPending())) cutAll(start_);
        {
            const DTPattern& p = patterns_.current();
            const double t = clock.hasTempo && clock.tempo > 0 ? clock.tempo : p.bpm > 0 ? double(p.bpm) : kDefaultTempo;
            stepSeconds_ = 15.0 / t;
        }

        const bool playing = clock.hasTransport ? clock.playing : internalPlaying();
        if (!playing) {
            if (playing_) stopAll(start_);
            playing_ = false;
            patterns_.update();  // stay current while stopped
            playhead_.store(-1, std::memory_order_relaxed);
            return;
        }

        if (!playing_) patterns_.update();  // starting: the newest pattern, and its tempo, from the first sample
        const DTPattern& p = patterns_.current();
        const double tempo = clock.hasTempo && clock.tempo > 0 ? clock.tempo
                           : p.bpm > 0 ? double(p.bpm) : kDefaultTempo;
        stepSeconds_ = 15.0 / tempo;
        const bool hostBeat = clock.hasTransport && clock.hasBeat;
        if (!hostBeat && !playing_) internalBeat_ = 0.0;  // the internal clock starts at the top
        const double beat = hostBeat ? clock.beat : internalBeat_;

        clockWanted_ = !clock.hasTransport && clockOut();
        if (clockRunning_ && !clockWanted_) clockStop(start_);  // switched off while playing

        if (!playing_) {
            startPlaying(start_);
        } else if (clock.changed || std::fabs(beat - expectedBeat_) > kJumpTolerance) {
            endNotes(start_);  // locate or loop jump: cut what is sounding, start over from here
            hasLast_ = false;
        }
        playing_ = true;

        // 16th-step boundaries inside this buffer.
        const double stepsPerSample = tempo / 60.0 * 4.0 / sampleRate_;
        samplesPerStep_ = 1.0 / stepsPerSample;
        const double pos = beat * 4.0;
        int64_t s = int64_t(std::ceil(pos - 1e-7));
        if (hasLast_ && s <= last_) s = last_ + 1;
        for (; count_ < kMaxCrossings; ++s) {
            // Rounded to the nearest sample; one that rounds to the buffer end belongs to the next buffer.
            // Ties go down, whatever the rounding error: at 44.1 kHz and 120 BPM a step is 5512.5 samples,
            // and each buffer computes it from its own start, so a plain round would put it a sample earlier
            // or later depending on the host's buffer size.
            const int64_t off = std::llround((double(s) - pos) * samplesPerStep_ - kTieBias);
            if (off >= int64_t(frames)) break;
            offsets_[count_] = uint32_t(std::max<int64_t>(off, 0));
            steps_[count_] = s;
            ++count_;
        }

        expectedBeat_ = beat + double(frames) * stepsPerSample / 4.0;
        if (!hostBeat) internalBeat_ = expectedBeat_;
    }

    /// Runs note-offs and steps due at or before `offset` (in this buffer).
    void fire(uint32_t offset) {
        const int64_t now = start_ + offset;
        for (int k = 0; k < DT_LANE_COUNT; ++k)
            if (pending_[k].active && pending_[k].off <= now) noteOff(k, pending_[k].off < start_ ? start_ : pending_[k].off);
        while (next_ < count_ && offsets_[next_] <= offset) {
            playStep(steps_[next_], start_ + offsets_[next_]);
            ++next_;
        }
    }

    /// The next offset after `from` where something is due, or the buffer length.
    uint32_t nextOffset(uint32_t from) const {
        uint32_t n = frames_;
        if (next_ < count_) n = std::min(n, offsets_[next_]);
        for (int k = 0; k < DT_LANE_COUNT; ++k) {
            if (!pending_[k].active) continue;
            const int64_t off = pending_[k].off - start_;
            if (off > int64_t(from) && off < int64_t(n)) n = uint32_t(off);
        }
        return std::max(n, std::min(from + 1, frames_));
    }

private:
    static constexpr int kMaxCrossings = 64;
    static constexpr int64_t kBarSteps = 16;              // a 4/4 bar in 16ths
    static constexpr int kClocksPerStep = 6;              // MIDI clock: 24 ppqn
    static constexpr double kJumpTolerance = 1.0 / 64.0;  // beats; more than this is a locate
    static constexpr double kTieBias = 1e-6;              // samples: far above rounding error, far below a sample

    struct Pending {
        bool active = false;
        uint8_t note = 0;
        bool midi = false; // a MIDI note-on went out: send its note-off
        int64_t off = 0;   // absolute sample time of the note-off
    };

    /// A new pattern starts on the next step; a new section flagged startOnBar waits for the bar line.
    void takeNewPattern(int64_t s) {
        patterns_.fetch();
        const DTPattern* w = patterns_.waiting();
        if (!w) return;
        const DTPattern& cur = patterns_.current();
        const bool hold = w->startOnBar && w->section != cur.section && cur.steps != 0 && s % kBarSteps != 0;
        if (!hold) patterns_.promote();
    }

    /// Start (on a bar line only), then the step's 6 clocks; never out of order, never before the last Stop.
    void clockStep(int64_t s, int64_t t) {
        if (!clockWanted_) return;
        if (!clockRunning_) {
            if (s % kBarSteps != 0) return;  // start, or join while playing, on a bar line
            clockLast_ = std::max(t, clockLast_ + 1);
            out_->clockMIDI(clockLast_, 0xFA);
            clockRunning_ = true;
        }
        for (int n = 0; n < kClocksPerStep; ++n) {
            clockLast_ = std::max(t + std::llround(double(n) * samplesPerStep_ / kClocksPerStep), clockLast_);
            out_->clockMIDI(clockLast_, 0xF8);
        }
    }

    /// Stop after the clocks already sent (they may lie past `t`).
    void clockStop(int64_t t) {
        if (!clockRunning_) return;
        clockRunning_ = false;
        clockLast_ = std::max(t, clockLast_ + 1);
        out_->clockMIDI(clockLast_, 0xFC);
    }

    void playStep(int64_t s, int64_t t) {
        clockStep(s, t);
        takeNewPattern(s);
        const DTPattern& p = patterns_.current();
        if (p.steps == 0) { playhead_.store(-1, std::memory_order_relaxed); return; }
        const int64_t M = std::min<int64_t>(p.steps, DT_MAX_PATTERN_STEPS);
        const int g = int(((s % M) + M) % M);
        playhead_.store(g, std::memory_order_relaxed);
        last_ = s;
        hasLast_ = true;

        for (int k = 0; k < DT_LANE_COUNT; ++k) {
            const DTLane& lane = p.lanes[k];
            const DTStep& st = p.grid[k][g];
            if (!st.on || !lane.audible || laneMute(k)) continue;
            if (pending_[k].active) noteOff(k, t);  // a tempo change can overlap notes: cut the old one

            const float m = st.note;
            const int n = std::clamp(int(std::floor(m + 0.5f)), 0, 127);
            const int bend = std::clamp(int(std::floor(8192.0 + (m - n) / kBendRange * 8192.0 + 0.5)), 0, 16383);
            const int vel = std::clamp(int(std::floor(st.velocity * 127.0f + 0.5f)), 1, 127);
            const uint8_t ch = uint8_t(k & 0x0F);
            const uint8_t mode = laneOutput(k);
            const double gate = std::clamp(double(lane.gate), 0.0, 1.0);
            const int64_t len = std::max<int64_t>(1, std::llround(double(std::max<uint16_t>(st.length, 1)) * samplesPerStep_ * gate));

            if (mode & kLaneOutputInternal) out_->laneNoteOn(k, m, st.velocity, float(double(len) / sampleRate_));
            const bool midi = (mode & kLaneOutputMIDI) != 0;
            if (midi) {
                if (bend != bend_[k]) {
                    const uint8_t pb[3] = {uint8_t(0xE0 | ch), uint8_t(bend & 127), uint8_t(bend >> 7)};
                    out_->laneMIDI(t, pb, 3);
                    bend_[k] = bend;
                }
                const uint8_t on[3] = {uint8_t(0x90 | ch), uint8_t(n), uint8_t(vel)};
                out_->laneMIDI(t, on, 3);
            }
            pending_[k] = Pending{true, uint8_t(n), midi, t + len};
        }
    }

    void noteOff(int k, int64_t t) {
        if (pending_[k].midi) {
            const uint8_t off[3] = {uint8_t(0x80 | (k & 0x0F)), pending_[k].note, 0};
            out_->laneMIDI(t, off, 3);
        }
        out_->laneNoteOff(k);
        pending_[k].active = false;
    }

    void endNotes(int64_t t) {
        for (int k = 0; k < DT_LANE_COUNT; ++k)
            if (pending_[k].active) noteOff(k, t);
    }

    /// Transport start: bend range on every channel (RPN 0, then RPN null), bends forgotten.
    void startPlaying(int64_t t) {
        hasLast_ = false;
        for (int k = 0; k < DT_LANE_COUNT; ++k) {
            const uint8_t c = uint8_t(0xB0 | k);
            const uint8_t rpn[6][3] = {{c, 101, 0}, {c, 100, 0}, {c, 6, kBendRange}, {c, 38, 0}, {c, 101, 127}, {c, 100, 127}};
            for (auto& msg : rpn) out_->laneMIDI(t, msg, 3);
            bend_[k] = -1;
        }
    }

    bool anyPending() const {
        for (auto& p : pending_)
            if (p.active) return true;
        return false;
    }

    /// Note-offs for what is sounding, All Notes Off on every channel, voices released.
    void cutAll(int64_t t) {
        endNotes(t);
        for (int k = 0; k < DT_LANE_COUNT; ++k) {
            const uint8_t msg[3] = {uint8_t(0xB0 | k), 123, 0};
            out_->laneMIDI(t, msg, 3);
            out_->laneNoteOff(k);
        }
    }

    /// Transport stop: the clock's Stop, then every note ended.
    void stopAll(int64_t t) {
        clockStop(t);
        cutAll(t);
        hasLast_ = false;
    }

    PatternExchange patterns_;
    PlayerOutput* out_ = nullptr;
    double sampleRate_ = 44100.0;

    // clock
    bool playing_ = false;
    bool flush_ = false;        // set by init(): the next begin() ends what the last run left sounding
    double expectedBeat_ = 0.0;
    double internalBeat_ = 0.0;
    double samplesPerStep_ = 0.0;
    double stepSeconds_ = 0.125;
    int64_t last_ = 0;          // last 16th played (absolute)
    bool hasLast_ = false;

    // MIDI clock out
    bool clockWanted_ = false;  // this buffer: clock out on, and the internal transport in use
    bool clockRunning_ = false; // Start sent, Stop not yet
    int64_t clockLast_ = std::numeric_limits<int64_t>::min() / 2;  // time of the last clock message

    // this buffer
    int64_t start_ = 0;
    uint32_t frames_ = 0;
    uint32_t offsets_[kMaxCrossings] = {};
    int64_t steps_[kMaxCrossings] = {};
    int count_ = 0;
    int next_ = 0;

    // lanes
    Pending pending_[DT_LANE_COUNT];
    int bend_[DT_LANE_COUNT] = {};

    std::atomic<uint8_t> laneOutput_[DT_LANE_COUNT];
    std::atomic<bool> laneMute_[DT_LANE_COUNT] = {};
    std::atomic<bool> internalPlaying_{false};
    std::atomic<bool> clockOut_{false};
    std::atomic<bool> resetRequested_{false};
    std::atomic<int> playhead_{-1};
    std::atomic<bool> followsHost_{false};
};

}  // namespace dt
