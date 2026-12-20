// VoiceBank: the 16 built-in instruments, one per lane, in the order of the lanes (js/audio/voices.js
// VOICES, then drum-voices.js DRUM_VOICES):
//   0 Saw  1 Square  2 Tri  3 Bell  4 Acid  5 Pluck  6 Pad  7 Organ
//   8 Kick 9 Snare  10 Tom 11 Rim 12 Clap 13 Closed Hats 14 Open Hats 15 Rides
//
// Each lane plays one note at a time (the sequencer cuts a note at the next one), but a note's release
// tail keeps ringing under the next note, as in the web app, where every note has its own nodes. So each
// lane has kInstances copies of its voice, used in turn; when all are busy the oldest is taken.
//
// The lanes are created in the constructor and set up in init() (not real-time). trigger/release/render
// are real-time safe.
#pragma once

#include <cstdint>
#include <cstring>
#include <memory>

#include "DTPattern.h"
#include "DrumVoices.hpp"
#include "MelodyVoices.hpp"

namespace dt {

enum LaneIndex : int { kLaneKick = DT_FIRST_DRUM_LANE };

class LaneVoices {
public:
    virtual ~LaneVoices() = default;
    virtual void init(float sampleRate, uint32_t seed) = 0;
    virtual void trigger(float note, float velocity, float durSeconds) = 0;
    virtual void release() = 0;
    /// Adds n samples into out; false when every instance is silent (nothing was added).
    virtual bool render(float* out, int n) = 0;
    virtual bool active() const = 0;
};

template <class Voice, int kInstances = 4>
class LaneOf final : public LaneVoices {
public:
    void init(float sampleRate, uint32_t seed) override {
        for (int i = 0; i < kInstances; ++i) {
            voices_[i].init(sampleRate, seed * 16 + uint32_t(i));
            age_[i] = 0;
        }
        last_ = -1;
        clock_ = 0;
    }

    void trigger(float note, float velocity, float durSeconds) override {
        int pick = -1;
        for (int i = 0; i < kInstances && pick < 0; ++i)
            if (!voices_[i].active()) pick = i;
        if (pick < 0) {  // all busy: the oldest
            pick = 0;
            for (int i = 1; i < kInstances; ++i)
                if (age_[i] < age_[pick]) pick = i;
        }
        voices_[pick].trigger(note, velocity, durSeconds);
        age_[pick] = ++clock_;
        last_ = pick;
    }

    void release() override {
        if (last_ >= 0) voices_[last_].release();
    }

    bool render(float* out, int n) override {
        bool any = false;
        for (auto& v : voices_)
            if (v.active()) { v.render(out, n); any = true; }
        return any;
    }

    bool active() const override {
        for (auto& v : voices_)
            if (v.active()) return true;
        return false;
    }

private:
    Voice voices_[kInstances];
    uint32_t age_[kInstances] = {};
    uint32_t clock_ = 0;
    int last_ = -1;
};

class VoiceBank {
public:
    VoiceBank() {
        lanes_[0] = std::make_unique<LaneOf<SawVoice>>();
        lanes_[1] = std::make_unique<LaneOf<SquareVoice>>();
        lanes_[2] = std::make_unique<LaneOf<TriVoice>>();
        lanes_[3] = std::make_unique<LaneOf<BellVoice>>();
        lanes_[4] = std::make_unique<LaneOf<AcidVoice>>();
        lanes_[5] = std::make_unique<LaneOf<PluckVoice>>();
        lanes_[6] = std::make_unique<LaneOf<PadVoice>>();
        lanes_[7] = std::make_unique<LaneOf<OrganVoice>>();
        lanes_[8] = std::make_unique<LaneOf<KickVoice>>();
        lanes_[9] = std::make_unique<LaneOf<SnareVoice>>();
        lanes_[10] = std::make_unique<LaneOf<TomVoice>>();
        lanes_[11] = std::make_unique<LaneOf<RimVoice>>();
        lanes_[12] = std::make_unique<LaneOf<ClapVoice>>();
        lanes_[13] = std::make_unique<LaneOf<ClosedHatVoice>>();
        lanes_[14] = std::make_unique<LaneOf<OpenHatVoice>>();
        lanes_[15] = std::make_unique<LaneOf<RideVoice>>();
    }

    void init(float sampleRate) {
        for (int k = 0; k < DT_LANE_COUNT; ++k) lanes_[k]->init(sampleRate, uint32_t(k + 1));
    }

    void trigger(int lane, float note, float velocity, float durSeconds) {
        if (lane >= 0 && lane < DT_LANE_COUNT) lanes_[lane]->trigger(note, velocity, durSeconds);
    }
    void release(int lane) {
        if (lane >= 0 && lane < DT_LANE_COUNT) lanes_[lane]->release();
    }

    /// Writes lane k's next n samples into out (overwriting it). False, and out untouched, when silent.
    bool render(int lane, float* out, int n) {
        if (!lanes_[lane]->active()) return false;
        std::memset(out, 0, sizeof(float) * size_t(n));
        lanes_[lane]->render(out, n);
        return true;
    }

private:
    std::unique_ptr<LaneVoices> lanes_[DT_LANE_COUNT];
};

}  // namespace dt
