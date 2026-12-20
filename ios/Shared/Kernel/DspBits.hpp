// Small DSP pieces the voices share, made to behave like their Web Audio counterparts:
//   Biquad     BiquadFilterNode (lowpass / highpass / bandpass, the same formulas and Q meaning)
//   Noise      white noise, uniform in -1..1 (the web app's noise buffers)
//   Osc        a DaisySP oscillator with Web Audio's levels (every waveform peaks at 1) and phase reset
//   mtof       js/audio/timing.js mtof (float MIDI note to Hz)
//
// Real-time safe: no allocation. Plain C++ (no Apple headers), tested on the Mac (ios/Tests/Kernel).
#pragma once

#include <cmath>
#include <cstdint>

#include "Synthesis/oscillator.h"

namespace dt {

inline float mtof(float m) { return 440.0f * std::exp2((m - 69.0f) / 12.0f); }

/// Below this, filter state is flushed to zero: no denormals when a voice fades out.
constexpr float kDenormal = 1e-15f;

class Biquad {
public:
    enum class Type : uint8_t { Lowpass, Highpass, Bandpass };

    void init(float sampleRate) {
        sampleRate_ = sampleRate;
        clear();
    }
    void clear() { z1_ = z2_ = 0.0f; }

    /// q as Web Audio reads it: in dB for lowpass and highpass (default 1), plain Q for bandpass.
    void set(Type type, float freq, float q) {
        const float nyquist = 0.5f * sampleRate_;
        freq = std::fmin(std::fmax(freq, 1.0f), nyquist * 0.999f);
        const float w0 = 2.0f * float(M_PI) * freq / sampleRate_;
        const float cw = std::cos(w0), sw = std::sin(w0);
        float b0, b1, b2, a0, a1, a2;
        if (type == Type::Bandpass) {
            const float alpha = sw / (2.0f * std::fmax(q, 1e-4f));
            b0 = alpha; b1 = 0.0f; b2 = -alpha;
            a0 = 1.0f + alpha; a1 = -2.0f * cw; a2 = 1.0f - alpha;
        } else {
            const float alpha = sw / (2.0f * std::pow(10.0f, q / 20.0f));
            if (type == Type::Lowpass) {
                b0 = (1.0f - cw) * 0.5f; b1 = 1.0f - cw; b2 = b0;
            } else {
                b0 = (1.0f + cw) * 0.5f; b1 = -(1.0f + cw); b2 = b0;
            }
            a0 = 1.0f + alpha; a1 = -2.0f * cw; a2 = 1.0f - alpha;
        }
        b0_ = b0 / a0; b1_ = b1 / a0; b2_ = b2 / a0; a1_ = a1 / a0; a2_ = a2 / a0;
    }

    inline float process(float x) {  // transposed direct form II
        const float y = b0_ * x + z1_;
        z1_ = b1_ * x - a1_ * y + z2_;
        z2_ = b2_ * x - a2_ * y;
        if (std::fabs(z1_) < kDenormal) z1_ = 0.0f;
        if (std::fabs(z2_) < kDenormal) z2_ = 0.0f;
        return y;
    }

private:
    float sampleRate_ = 44100.0f;
    float b0_ = 1, b1_ = 0, b2_ = 0, a1_ = 0, a2_ = 0;
    float z1_ = 0, z2_ = 0;
};

class Noise {
public:
    void seed(uint32_t s) { state_ = s ? s : 0x9E3779B9u; }
    inline float process() {  // xorshift32
        state_ ^= state_ << 13;
        state_ ^= state_ >> 17;
        state_ ^= state_ << 5;
        return float(int32_t(state_)) * (1.0f / 2147483648.0f);
    }

private:
    uint32_t state_ = 0x9E3779B9u;
};

class Osc {
public:
    enum Wave : uint8_t { Sine, Saw, Square, Triangle };

    void init(float sampleRate, Wave wave) {
        osc_.Init(sampleRate);
        wave_ = wave;
        static constexpr uint8_t kDaisy[] = {
            daisysp::Oscillator::WAVE_SIN, daisysp::Oscillator::WAVE_POLYBLEP_SAW,
            daisysp::Oscillator::WAVE_POLYBLEP_SQUARE, daisysp::Oscillator::WAVE_POLYBLEP_TRI};
        osc_.SetWaveform(kDaisy[wave]);
        osc_.SetAmp(wave == Square ? 1.0f / 0.707f : 1.0f);  // DaisySP's band-limited square peaks at 0.707
    }
    /// A Web Audio oscillator starts at phase 0 when it starts.
    void start(float freq) { osc_.Reset(); osc_.SetFreq(freq); }
    void setFreq(float freq) { osc_.SetFreq(freq); }
    inline float process() { return osc_.Process(); }

private:
    daisysp::Oscillator osc_;
    Wave wave_ = Sine;
};

}  // namespace dt
