// The 8 melody voices, ported line by line from js/audio/voices.js (same oscillators, filters, envelope
// times and levels), so a pattern sounds like it does in the browser.
//
// Each voice plays one note at a time; the VoiceBank keeps a few of each per lane so tails overlap as
// in the web app, where every note has its own nodes. Interface (no virtuals, called per block):
//   trigger(m, vel, dur)  m: float MIDI note, vel 0..1, dur: seconds the note is held (length x gate).
//                         Like the web, the whole note is scheduled here, ending at max(minimum, dur).
//   release()             cut early (transport stop, locate): end now, or at the minimum length.
//   render(out, n)        adds n samples into out. Returns false once the voice has stopped.
//   active()
//
// The timeline is in samples since trigger; `at(seconds)` converts. Filters are recomputed every
// kControlBlock samples (as a k-rate param would be), amplitudes run every sample.
//
// Real-time safe: no allocation; everything is set up in init().
#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

#include "Automation.hpp"
#include "DspBits.hpp"

namespace dt {

constexpr int kControlBlock = 16;

/// What every voice shares: the clock since trigger, the amp envelope, the stop time, release.
class VoiceCore {
public:
    bool active() const { return active_; }

protected:
    void initCore(float sampleRate) {
        sr_ = sampleRate;
        active_ = false;
        gain_.reset(0.0f);
    }

    int64_t at(double seconds) const { return int64_t(std::llround(seconds * sr_)); }
    double tau(double seconds) const { return seconds * sr_; }

    /// Starts the note: the amp envelope from 0, the note's end and stop, and how release() cuts it.
    void startCore(double minDur, double dur, double releaseTau, double tail) {
        gain_.reset(0.0f);
        gain_.setValueAt(0.0f, 0);
        minEnd_ = at(minDur);
        end_ = at(std::max(minDur, dur));
        releaseTau_ = releaseTau;
        tail_ = tail;
        stop_ = end_ + at(tail);
        control_ = 0;
        active_ = true;
    }
    /// The amp envelope's final fade, at the note's end (gain.setTargetAtTime(0, end, releaseTau)).
    void scheduleEnd() { gain_.setTargetAt(0.0f, end_, tau(releaseTau_)); }

    void releaseCore() {
        if (!active_) return;
        const int64_t cut = std::max(gain_.now(), minEnd_);
        if (cut >= end_) return;
        end_ = cut;
        gain_.cancelFrom(cut);
        scheduleEnd();
        stop_ = end_ + at(tail_);
    }

    /// Samples left before the stop time (the oscillator's o.stop), at most n.
    int remaining(int n) const { return int(std::min<int64_t>(n, std::max<int64_t>(0, stop_ - gain_.now()))); }
    void finishIfStopped() {
        if (gain_.now() >= stop_ || (gain_.now() > end_ && gain_.settled() && gain_.value() == 0.0f)) active_ = false;
    }
    /// True once every kControlBlock samples (for filter and pitch updates).
    bool controlTick() {
        if (control_ == 0) { control_ = kControlBlock - 1; return true; }
        --control_;
        return false;
    }

    float sr_ = 44100.0f;
    bool active_ = false;
    Automation gain_;
    int64_t end_ = 0, minEnd_ = 0, stop_ = 0;
    double releaseTau_ = 0.01, tail_ = 0.1;
    int control_ = 0;
};

/// Saw, square, acid, pluck: one oscillator through a lowpass with a moving cutoff.
class FilteredVoice : public VoiceCore {
public:
    void release() { releaseCore(); }
    bool render(float* out, int n) {
        if (!active_) return false;
        const int m = remaining(n);
        for (int i = 0; i < m; ++i) {
            const float f = cutoff_.next();
            if (controlTick()) lp_.set(Biquad::Type::Lowpass, f, q_);
            out[i] += lp_.process(osc_.process()) * gain_.next();
        }
        finishIfStopped();
        return active_;
    }

protected:
    void initFiltered(float sampleRate, Osc::Wave wave, float qDb) {
        initCore(sampleRate);
        osc_.init(sampleRate, wave);
        lp_.init(sampleRate);
        q_ = qDb;
        cutoff_.reset(1000.0f);
    }
    void startFiltered(float f) {
        osc_.start(f);
        lp_.clear();
        cutoff_.reset(1000.0f);
    }

    Osc osc_;
    Biquad lp_;
    float q_ = 1.0f;
    Automation cutoff_;
};

class SawVoice : public FilteredVoice {
public:
    void init(float sampleRate, uint32_t = 0) { initFiltered(sampleRate, Osc::Saw, 7.0f); }
    void trigger(float m, float vel, float dur) {
        const float f = mtof(m);
        startCore(0.03, dur, 0.012, 0.1);
        startFiltered(f);
        cutoff_.setValueAt(std::min(9000.0f, 250.0f + f * (5.0f + 9.0f * vel)), 0);
        cutoff_.exponentialRampTo(std::max(120.0f, f * 1.6f), at(0.09 + dur * 0.5));
        const float pk = 0.5f * vel;
        gain_.linearRampTo(pk, at(0.004));
        gain_.setTargetAt(pk * 0.75f, at(0.004), tau(0.12));
        scheduleEnd();
    }
};

class SquareVoice : public FilteredVoice {
public:
    void init(float sampleRate, uint32_t = 0) { initFiltered(sampleRate, Osc::Square, 1.2f); }
    void trigger(float m, float vel, float dur) {
        const float f = mtof(m);
        startCore(0.03, dur, 0.02, 0.15);
        startFiltered(f);
        cutoff_.setValueAt(std::min(9000.0f, f * 8.0f + 1200.0f * vel), 0);
        cutoff_.exponentialRampTo(std::max(400.0f, f * 3.0f), at(0.25));
        const float pk = 0.17f * vel;
        gain_.linearRampTo(pk, at(0.005));
        gain_.setTargetAt(pk * 0.6f, at(0.005), tau(0.09));
        scheduleEnd();
    }
};

/// Acid: a saw through a resonant lowpass that snaps shut, harder with velocity (303-ish squelch).
class AcidVoice : public FilteredVoice {
public:
    void init(float sampleRate, uint32_t = 0) { initFiltered(sampleRate, Osc::Saw, 14.0f); }
    void trigger(float m, float vel, float dur) {
        const float f = mtof(m);
        startCore(0.03, dur, 0.01, 0.1);
        startFiltered(f);
        cutoff_.setValueAt(std::min(8000.0f, f * (4.0f + 14.0f * vel)), 0);
        cutoff_.setTargetAt(std::max(150.0f, f * 1.2f), 0, tau(0.06 + 0.08 * vel));
        const float pk = 0.3f * vel;
        gain_.linearRampTo(pk, at(0.003));
        gain_.setTargetAt(pk * 0.7f, at(0.003), tau(0.1));
        scheduleEnd();
    }
};

/// Pluck: a square whose brightness and level both die fast, like a plucked string.
class PluckVoice : public FilteredVoice {
public:
    void init(float sampleRate, uint32_t = 0) { initFiltered(sampleRate, Osc::Square, 2.0f); }
    void trigger(float m, float vel, float dur) {
        const float f = mtof(m);
        startCore(0.03, dur, 0.015, 0.2);
        startFiltered(f);
        cutoff_.setValueAt(std::min(10000.0f, f * 12.0f), 0);
        cutoff_.setTargetAt(f * 1.5f, 0, tau(0.05));
        const float pk = 0.2f * vel;
        gain_.linearRampTo(pk, at(0.002));
        gain_.setTargetAt(0.0f, at(0.002), tau(0.16));
        scheduleEnd();
    }
};

/// Triangle with a delayed vibrato on long notes.
class TriVoice : public VoiceCore {
public:
    void init(float sampleRate, uint32_t = 0) {
        initCore(sampleRate);
        osc_.init(sampleRate, Osc::Triangle);
        lfo_.init(sampleRate, Osc::Sine);
        depth_.reset(0.0f);
    }
    void trigger(float m, float vel, float dur) {
        f_ = mtof(m);
        startCore(0.04, dur, 0.045, 0.3);
        osc_.start(f_);
        const float pk = 0.42f * vel;
        gain_.linearRampTo(pk, at(0.008));
        gain_.setTargetAt(pk * 0.7f, at(0.008), tau(0.25));
        scheduleEnd();
        vibrato_ = dur > 0.22f;
        depth_.reset(0.0f);
        if (vibrato_) {
            lfo_.start(5.4f);
            depth_.setValueAt(0.0f, 0);
            depth_.linearRampTo(9.0f, at(std::min(0.3f, dur)));  // cents
        }
    }
    void release() { releaseCore(); }
    bool render(float* out, int n) {
        if (!active_) return false;
        const int m = remaining(n);
        for (int i = 0; i < m; ++i) {
            if (vibrato_) {
                const float lfo = lfo_.process();
                const float cents = depth_.next();
                if (controlTick()) osc_.setFreq(f_ * std::exp2(lfo * cents / 1200.0f));
            }
            out[i] += osc_.process() * gain_.next();
        }
        finishIfStopped();
        return active_;
    }

private:
    Osc osc_, lfo_;
    Automation depth_;
    float f_ = 440.0f;
    bool vibrato_ = false;
};

// Two-operator FM bell (BELL in voices.js): a sine carrier whose frequency is shaken by a sine
// modulator at an inharmonic ratio. The carrier keeps the pitch exact; the ratio gives the metal.
class BellVoice : public VoiceCore {
public:
    static constexpr float kRatio = 3.5f;
    static constexpr float kIndex0 = 2.0f, kIndexVel = 3.0f, kIndexRest = 0.3f;
    static constexpr double kBrightDecay = 0.08, kDecay = 0.35;
    static constexpr float kLevel = 0.22f;

    void init(float sampleRate, uint32_t = 0) {
        initCore(sampleRate);
        index_.reset(0.0f);
    }
    void trigger(float m, float vel, float dur) {
        f_ = mtof(m);
        startCore(0.05, dur, 0.06, 0.4);
        carPhase_ = modPhase_ = 0.0;
        index_.reset(0.0f);
        index_.setValueAt(f_ * (kIndex0 + kIndexVel * vel), 0);  // deviation in Hz
        index_.setTargetAt(f_ * kIndexRest, 0, tau(kBrightDecay));
        const float pk = kLevel * vel;
        gain_.linearRampTo(pk, at(0.002));
        gain_.setTargetAt(0.0f, at(0.002), tau(kDecay));
        scheduleEnd();
    }
    void release() { releaseCore(); }
    bool render(float* out, int n) {
        if (!active_) return false;
        const int m = remaining(n);
        const double inv = 1.0 / sr_;
        for (int i = 0; i < m; ++i) {
            const float mod = std::sin(float(2.0 * M_PI * modPhase_));
            modPhase_ += double(f_ * kRatio) * inv;
            modPhase_ -= std::floor(modPhase_);
            const float car = std::sin(float(2.0 * M_PI * carPhase_));
            carPhase_ += double(f_ + mod * index_.next()) * inv;
            carPhase_ -= std::floor(carPhase_);
            out[i] += car * gain_.next();
        }
        finishIfStopped();
        return active_;
    }

private:
    Automation index_;
    float f_ = 440.0f;
    double carPhase_ = 0.0, modPhase_ = 0.0;
};

/// Pad: two saws detuned against each other, darkened, with a slow swell and release.
class PadVoice : public VoiceCore {
public:
    void init(float sampleRate, uint32_t = 0) {
        initCore(sampleRate);
        a_.init(sampleRate, Osc::Saw);
        b_.init(sampleRate, Osc::Saw);
        lp_.init(sampleRate);
    }
    void trigger(float m, float vel, float dur) {
        const float f = mtof(m);
        startCore(0.08, dur, 0.15, 0.8);
        a_.start(f * std::exp2(-8.0f / 1200.0f));
        b_.start(f * std::exp2(8.0f / 1200.0f));
        lp_.clear();
        lp_.set(Biquad::Type::Lowpass, std::min(6000.0f, 600.0f + f * 2.5f), 0.7f);
        const float pk = 0.1f * (0.6f + 0.4f * vel);
        const float rise = std::min(0.25f, dur * 0.4f);
        gain_.linearRampTo(pk, at(rise));
        scheduleEnd();
    }
    void release() { releaseCore(); }
    bool render(float* out, int n) {
        if (!active_) return false;
        const int m = remaining(n);
        for (int i = 0; i < m; ++i) out[i] += lp_.process(a_.process() + b_.process()) * gain_.next();
        finishIfStopped();
        return active_;
    }

private:
    Osc a_, b_;
    Biquad lp_;
};

/// Organ: drawbar-like harmonics in one wavetable (the web app's PeriodicWave), on/off like a key.
class OrganVoice : public VoiceCore {
public:
    static constexpr int kTableSize = 2048;

    void init(float sampleRate, uint32_t = 0) {
        initCore(sampleRate);
        table();  // built here, off the audio thread
    }
    void trigger(float m, float vel, float dur) {
        inc_ = mtof(m) / sr_;
        phase_ = 0.0f;
        startCore(0.03, dur, 0.025, 0.2);
        const float pk = 0.11f * (0.7f + 0.3f * vel);
        gain_.linearRampTo(pk, at(0.006));
        scheduleEnd();
    }
    void release() { releaseCore(); }
    bool render(float* out, int n) {
        if (!active_) return false;
        const float* t = table();
        const int m = remaining(n);
        for (int i = 0; i < m; ++i) {
            const float x = phase_ * kTableSize;
            const int j = int(x);
            const float fr = x - float(j);
            const float s = t[j] + (t[j + 1] - t[j]) * fr;
            phase_ += inc_;
            if (phase_ >= 1.0f) phase_ -= 1.0f;
            out[i] += s * gain_.next();
        }
        finishIfStopped();
        return active_;
    }

private:
    /// createPeriodicWave(real = amps, imag = 0): cosine harmonics 1..8, normalised to a peak of 1
    /// (Web Audio's default), which for cosines is their sum at phase 0.
    static const float* table() {
        static const struct Table {
            float v[kTableSize + 1];
            Table() {
                static constexpr float amps[] = {0, 1, .8f, .55f, .4f, 0, .25f, 0, .18f};
                float sum = 0;
                for (float a : amps) sum += a;
                for (int i = 0; i <= kTableSize; ++i) {
                    double s = 0;
                    for (int h = 1; h < 9; ++h) s += amps[h] * std::cos(2.0 * M_PI * h * i / kTableSize);
                    v[i] = float(s / sum);
                }
            }
        } t;
        return t.v;
    }

    float inc_ = 0.0f, phase_ = 0.0f;
};

}  // namespace dt
