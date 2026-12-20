// TestToneVoice: Phase 1 monophonic test voice (DaisySP saw + ADSR). Until Phase 4 it also plays every
// sequencer lane (play/release).
// Keyboard: last-note priority, so releasing the newest key falls back to the previous held key.
// Real-time safe: fixed-size note stack, no allocation.
#pragma once

#include <cstdint>

#include "Control/adsr.h"
#include "Synthesis/oscillator.h"
#include "Utility/dsp.h"

namespace dt {

class TestToneVoice {
public:
    void init(float sampleRate) {
        osc_.Init(sampleRate);
        osc_.SetWaveform(daisysp::Oscillator::WAVE_POLYBLEP_SAW);
        osc_.SetAmp(1.0f);
        env_.Init(sampleRate);
        env_.SetAttackTime(0.005f);
        env_.SetDecayTime(0.2f);
        env_.SetSustainLevel(0.6f);
        env_.SetReleaseTime(0.25f);
        heldCount_ = 0;
        gate_ = false;
        velocity_ = 0.0f;
    }

    void noteOn(uint8_t note, uint8_t velocity) {
        if (velocity == 0) { noteOff(note); return; }
        removeHeld(note);
        if (heldCount_ < kMaxHeld) held_[heldCount_++] = note;
        velocity_ = velocity / 127.0f;
        osc_.SetFreq(daisysp::mtof(note));
        env_.Retrigger(false);
        gate_ = true;
    }

    void noteOff(uint8_t note) {
        bool wasCurrent = heldCount_ > 0 && held_[heldCount_ - 1] == note;
        removeHeld(note);
        if (heldCount_ == 0) {
            gate_ = false;
        } else if (wasCurrent) {
            osc_.SetFreq(daisysp::mtof(held_[heldCount_ - 1]));  // legato back to previous key
        }
    }

    void allNotesOff() {
        heldCount_ = 0;
        gate_ = false;
    }

    /// Sequencer lanes (Phase 3): one note at a time, float (microtonal) pitch, no note stack.
    void play(float note, float velocity) {
        heldCount_ = 0;
        velocity_ = velocity;
        osc_.SetFreq(daisysp::mtof(note));
        env_.Retrigger(false);
        gate_ = true;
    }

    void release() { gate_ = false; }

    inline float process() {
        float e = env_.Process(gate_);
        if (!env_.IsRunning()) return 0.0f;
        return osc_.Process() * e * velocity_;
    }

private:
    static constexpr int kMaxHeld = 16;

    void removeHeld(uint8_t note) {
        int w = 0;
        for (int r = 0; r < heldCount_; ++r)
            if (held_[r] != note) held_[w++] = held_[r];
        heldCount_ = w;
    }

    daisysp::Oscillator osc_;
    daisysp::Adsr env_;
    uint8_t held_[kMaxHeld] = {};
    int heldCount_ = 0;
    bool gate_ = false;
    float velocity_ = 0.0f;
};

}  // namespace dt
