// Mixer: the web app's graph (js/audio/engine.js) in a render loop.
//
//   lane k -> lane gain (user gain x audible, smoothed) -> equal-power pan -> synth bus or drum bus
//          \-> send (mono, before the pan) -> dotted-8th delay (feedback through a 2.6 kHz lowpass) -> synth bus
//   synth bus x duck (the kick pulls it to .5) + drum bus x .95 -> master gain -> compressor -> soft clip
//
// Pans and sends are the web app's MIX table. The compressor follows the web app's DynamicsCompressor
// settings (threshold -12 dB, knee 10, ratio 4, attack 4 ms, release 200 ms) and, like Chrome's and
// Safari's, adds makeup gain: 0.6 x the gain it takes off a full-scale signal. The soft clip is linear
// up to 0.8 and never goes past 1. (No reverb: see the licence note in docs/ios-auv3-plan.md.)
//
// Lane gain, pan and mute can be set from any thread (atomics). Everything else is the audio thread's.
// Buffers are allocated in init() (not real-time).
#pragma once

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <vector>

#include "Automation.hpp"
#include "DTPattern.h"
#include "DspBits.hpp"
#include "VoiceBank.hpp"

namespace dt {

class Mixer {
public:
    struct LaneMix { float pan, send; };
    static constexpr LaneMix kMix[DT_LANE_COUNT] = {
        {0, 0},       {-.22f, .2f}, {.22f, .28f}, {.35f, .4f},   // Saw, Square, Tri, Bell
        {-.08f, .1f}, {-.4f, .35f}, {-.15f, .3f}, {.3f, .15f},   // Acid, Pluck, Pad, Organ
        {0, 0},       {0, .12f},    {-.25f, .1f}, {.3f, .15f},   // Kick, Snare, Tom, Rim
        {.1f, .15f},  {.35f, 0},    {.4f, .05f},  {-.35f, .05f}, // Clap, Closed Hats, Open Hats, Rides
    };

    static constexpr double kMaxDelay = 2.0;  // seconds (createDelay(2))

    Mixer() {
        for (int k = 0; k < DT_LANE_COUNT; ++k) {
            gain_[k].store(1.0f, std::memory_order_relaxed);
            pan_[k].store(kMix[k].pan, std::memory_order_relaxed);
        }
    }

    // --- Not real-time ---------------------------------------------------------------------------

    void init(double sampleRate, uint32_t maxFrames) {
        sr_ = float(sampleRate);
        const size_t n = maxFrames;
        lane_.assign(n, 0.0f);
        synthL_.assign(n, 0.0f); synthR_.assign(n, 0.0f);
        drumL_.assign(n, 0.0f); drumR_.assign(n, 0.0f);
        send_.assign(n, 0.0f);
        delay_.assign(size_t(sampleRate * kMaxDelay) + 4, 0.0f);
        write_ = 0;
        delayTime_ = delayTarget_ = 0.375f;
        delayCoef_ = std::exp(-1.0f / (0.05f * sr_));
        delayLp_.init(sr_);
        delayLp_.set(Biquad::Type::Lowpass, 2600.0f, 1.0f);
        duck_.reset(1.0f);
        laneCoef_ = std::exp(-1.0f / (0.012f * sr_));
        masterCoef_ = std::exp(-1.0f / (0.01f * sr_));
        for (auto& g : laneGain_) g = 0.0f;
        master_ = -1.0f;
        attackCoef_ = std::exp(-1.0f / (0.004f * sr_));
        releaseCoef_ = std::exp(-1.0f / (0.2f * sr_));
        reductionDb_ = 0.0f;
        makeupDb_ = -0.6f * curveDb(0.0f);
    }

    // --- Any thread ------------------------------------------------------------------------------

    void setLaneGain(int k, float g) { if (k >= 0 && k < DT_LANE_COUNT) gain_[k].store(std::max(0.0f, g), std::memory_order_relaxed); }
    /// The mute parameter: on top of the pattern's `audible`, faded like it.
    void setLaneMute(int k, bool m) { if (k >= 0 && k < DT_LANE_COUNT) mute_[k].store(m, std::memory_order_relaxed); }
    bool laneMute(int k) const { return mute_[k].load(std::memory_order_relaxed); }
    void setLanePan(int k, float p) { if (k >= 0 && k < DT_LANE_COUNT) pan_[k].store(std::clamp(p, -1.0f, 1.0f), std::memory_order_relaxed); }
    float laneGain(int k) const { return gain_[k].load(std::memory_order_relaxed); }
    float lanePan(int k) const { return pan_[k].load(std::memory_order_relaxed); }

    // --- Real-time (audio thread) ----------------------------------------------------------------

    /// The delay follows the tempo: a dotted 8th (3 steps), at most 1.9 s (setDelayTime in engine.js).
    void setStepSeconds(double stepSeconds) {
        delayTarget_ = float(std::min(1.9, std::max(0.0, stepSeconds * 3.0)));
    }

    /// The kick's sidechain-style duck on the synth bus, from now.
    void duck() {
        const int64_t t = duck_.now();
        duck_.cancelFrom(t);
        duck_.setTargetAt(0.5f, t, 0.004 * sr_);
        duck_.setTargetAt(1.0f, t + int64_t(std::llround(0.04 * sr_)), 0.09 * sr_);
    }

    /// Mixes the bank's lanes into left/right (overwritten), n <= maxFrames samples. `audible[k]` is the
    /// pattern's mute/solo; `live` (or null) is a mono signal added to the synth bus in the centre.
    void render(VoiceBank& bank, const DTLane* lanes, float masterGain, const float* live,
                float* left, float* right, int n) {
        std::fill_n(synthL_.data(), n, 0.0f); std::fill_n(synthR_.data(), n, 0.0f);
        std::fill_n(drumL_.data(), n, 0.0f); std::fill_n(drumR_.data(), n, 0.0f);
        std::fill_n(send_.data(), n, 0.0f);

        for (int k = 0; k < DT_LANE_COUNT; ++k) {
            const bool heard = lanes[k].audible && !mute_[k].load(std::memory_order_relaxed);
            const float target = heard ? gain_[k].load(std::memory_order_relaxed) : 0.0f;
            if (!bank.render(k, lane_.data(), n)) { laneGain_[k] = target; continue; }
            // StereoPannerNode, mono in: equal power
            const float x = (pan_[k].load(std::memory_order_relaxed) + 1.0f) * 0.25f * float(M_PI);
            const float pl = std::cos(x), pr = std::sin(x);
            const float send = kMix[k].send;
            float* bl = k < DT_FIRST_DRUM_LANE ? synthL_.data() : drumL_.data();
            float* br = k < DT_FIRST_DRUM_LANE ? synthR_.data() : drumR_.data();
            float g = laneGain_[k];
            for (int i = 0; i < n; ++i) {
                g = target + (g - target) * laneCoef_;
                const float s = lane_[i] * g;
                bl[i] += s * pl;
                br[i] += s * pr;
                send_[i] += s * send;
            }
            laneGain_[k] = std::fabs(g - target) < 1e-6f ? target : g;
        }

        if (master_ < 0.0f) master_ = masterGain;
        const int64_t size = int64_t(delay_.size());
        for (int i = 0; i < n; ++i) {
            // delay: read (fractional, the time glides to its target), filter, feed back, send on
            delayTime_ = delayTarget_ + (delayTime_ - delayTarget_) * delayCoef_;
            double rp = double(write_) - double(delayTime_) * sr_;
            if (rp < 0) rp += double(size);
            const int64_t i0 = int64_t(rp);
            const int64_t i1 = (i0 + 1) % size;
            const float fr = float(rp - double(i0));
            const float tap = delay_[size_t(i0)] + (delay_[size_t(i1)] - delay_[size_t(i0)]) * fr;
            const float y = delayLp_.process(tap);
            float w = send_[i] + y * 0.32f;
            if (std::fabs(w) < kDenormal) w = 0.0f;
            delay_[size_t(write_)] = w;
            write_ = (write_ + 1) % size;
            const float wet = y * 0.5f;

            const float d = duck_.next();
            master_ = masterGain + (master_ - masterGain) * masterCoef_;
            float l = ((synthL_[i] + wet) * d + drumL_[i] * 0.95f) * master_;
            float r = ((synthR_[i] + wet) * d + drumR_[i] * 0.95f) * master_;
            if (live) { l += live[i] * master_; r += live[i] * master_; }

            const float g = compressorGain(std::max(std::fabs(l), std::fabs(r)));
            left[i] = softClip(l * g);
            right[i] = softClip(r * g);
        }
    }

private:
    static constexpr float kThreshold = -12.0f, kKnee = 10.0f, kRatio = 4.0f;

    /// The compressor's static curve: output level (dB) for an input level (dB), soft knee.
    static float curveDb(float x) {
        const float over = x - kThreshold;
        if (2.0f * over < -kKnee) return x;
        if (2.0f * std::fabs(over) <= kKnee) {
            const float k = over + kKnee * 0.5f;
            return x + (1.0f / kRatio - 1.0f) * k * k / (2.0f * kKnee);
        }
        return kThreshold + over / kRatio;
    }

    inline float compressorGain(float peak) {
        float target = 0.0f;
        if (peak > 1e-6f) {
            const float x = 20.0f * std::log10(peak);
            target = curveDb(x) - x;  // <= 0
        }
        const float coef = target < reductionDb_ ? attackCoef_ : releaseCoef_;
        reductionDb_ = target + (reductionDb_ - target) * coef;
        return std::pow(10.0f, (reductionDb_ + makeupDb_) * 0.05f);
    }

    static inline float softClip(float x) {
        constexpr float kLinear = 0.8f, kRoom = 1.0f - kLinear;
        const float a = std::fabs(x);
        if (a <= kLinear) return x;
        const float y = kLinear + kRoom * std::tanh((a - kLinear) / kRoom);
        return x < 0 ? -y : y;
    }

    float sr_ = 44100.0f;
    std::atomic<float> gain_[DT_LANE_COUNT];
    std::atomic<float> pan_[DT_LANE_COUNT];
    std::atomic<bool> mute_[DT_LANE_COUNT] = {};
    float laneGain_[DT_LANE_COUNT] = {};
    float laneCoef_ = 0.0f;
    float master_ = -1.0f, masterCoef_ = 0.0f;

    std::vector<float> lane_, synthL_, synthR_, drumL_, drumR_, send_;

    std::vector<float> delay_;
    int64_t write_ = 0;
    float delayTime_ = 0.375f, delayTarget_ = 0.375f, delayCoef_ = 0.0f;
    Biquad delayLp_;

    Automation duck_;

    float attackCoef_ = 0, releaseCoef_ = 0, reductionDb_ = 0, makeupDb_ = 0;
};

}  // namespace dt
