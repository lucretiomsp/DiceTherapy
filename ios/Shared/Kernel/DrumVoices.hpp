// The 8 drum voices, ported line by line from js/audio/drum-voices.js. Each is built from the web
// app's two helpers, as components that run for a while after the hit and then stop:
//   NoiseHit  noiseHit(): filtered white noise with a percussive envelope (optionally choked at `until`)
//   Body      body():     a pitched oscillator dropping from f0 to f1
// The kick also has its click (20 ms of decaying noise, high-passed). Its duck on the synth bus is done
// by the Mixer, which the kernel tells when the kick plays.
//
// Interface as in MelodyVoices.hpp: trigger(note, vel, dur) (the note is ignored: drums are unpitched),
// release() (drums ring out; only the open hat is choked, at its note's end, as in the web app),
// render(out, n) adds into out, active().
//
// Real-time safe: no allocation.
#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>

#include "Automation.hpp"
#include "DspBits.hpp"

namespace dt {

/// Shared time helpers for the drum components.
struct DrumClock {
    float sr = 44100.0f;
    int64_t at(double seconds) const { return int64_t(std::llround(seconds * sr)); }
    double tau(double seconds) const { return seconds * sr; }
};

class NoiseHit {
public:
    struct Shape {
        Biquad::Type type;
        float freq;
        float q = 0.7f;
        float level;
        double decay;
        double until = std::numeric_limits<double>::infinity();  // seconds after the hit: choke
        double delay = 0.0;                                         // seconds after the hit: start
    };

    void init(float sampleRate, uint32_t seed) {
        c_.sr = sampleRate;
        filter_.init(sampleRate);
        noise_.seed(seed);
        active_ = false;
    }

    void start(const Shape& s) {
        const double t = s.delay;
        filter_.clear();
        filter_.set(s.type, s.freq, s.q);
        gain_.reset(0.0f);
        gain_.setValueAt(0.0f, c_.at(t));
        gain_.linearRampTo(s.level, c_.at(t + 0.001));
        gain_.setTargetAt(0.0f, c_.at(t + 0.001), c_.tau(s.decay));
        if (std::isfinite(s.until)) gain_.setTargetAt(0.0f, c_.at(s.until), c_.tau(0.01));
        stop_ = c_.at(t + std::min(s.decay * 7.0, s.until - t + 0.08));
        active_ = true;
    }

    bool active() const { return active_; }

    void render(float* out, int n) {
        if (!active_) return;
        const int m = int(std::min<int64_t>(n, std::max<int64_t>(0, stop_ - gain_.now())));
        for (int i = 0; i < m; ++i) out[i] += filter_.process(noise_.process()) * gain_.next();
        if (gain_.now() >= stop_) active_ = false;
    }

private:
    DrumClock c_;
    Biquad filter_;
    Noise noise_;
    Automation gain_;
    int64_t stop_ = 0;
    bool active_ = false;
};

class Body {
public:
    struct Shape {
        float f0, f1;
        double drop;
        float level;
        double decay;
    };

    void init(float sampleRate, Osc::Wave wave) {
        c_.sr = sampleRate;
        osc_.init(sampleRate, wave);
        active_ = false;
    }

    void start(const Shape& s) {
        osc_.start(s.f0);
        freq_.reset(s.f0);
        freq_.setValueAt(s.f0, 0);
        freq_.exponentialRampTo(s.f1, c_.at(s.drop));
        gain_.reset(0.0f);
        gain_.setValueAt(0.0f, 0);
        gain_.linearRampTo(s.level, c_.at(0.002));
        gain_.setTargetAt(0.0f, c_.at(0.01), c_.tau(s.decay));
        stop_ = c_.at(s.decay * 8.0);
        control_ = 0;
        active_ = true;
    }

    bool active() const { return active_; }

    void render(float* out, int n) {
        if (!active_) return;
        const int m = int(std::min<int64_t>(n, std::max<int64_t>(0, stop_ - gain_.now())));
        for (int i = 0; i < m; ++i) {
            const float f = freq_.next();
            if (control_-- == 0) { osc_.setFreq(f); control_ = 3; }  // pitch sweeps: every 4 samples
            out[i] += osc_.process() * gain_.next();
        }
        if (gain_.now() >= stop_) active_ = false;
    }

private:
    DrumClock c_;
    Osc osc_;
    Automation freq_, gain_;
    int64_t stop_ = 0;
    int control_ = 0;
    bool active_ = false;
};

/// Up to three noise hits and one body: every drum in the web app fits in this.
class DrumVoice {
public:
    void release() {}  // drums ring out (the open hat's choke is scheduled from its length)
    bool active() const { return body_.active() || hits_[0].active() || hits_[1].active() || hits_[2].active(); }

    bool render(float* out, int n) {
        body_.render(out, n);
        for (auto& h : hits_) h.render(out, n);
        return active();
    }

protected:
    void initDrum(float sampleRate, Osc::Wave bodyWave, uint32_t seed) {
        c_.sr = sampleRate;
        body_.init(sampleRate, bodyWave);
        for (int i = 0; i < 3; ++i) hits_[i].init(sampleRate, seed * 3 + uint32_t(i) + 1);
    }

    DrumClock c_;
    Body body_;
    NoiseHit hits_[3];
};

/// The kick of the original app: a sine sweep and a click (and the duck, in the Mixer).
class KickVoice {
public:
    void init(float sampleRate, uint32_t seed) {
        c_.sr = sampleRate;
        osc_.init(sampleRate, Osc::Sine);
        noise_.seed(seed * 7 + 5);
        freq_.reset(165.0f);
        gain_.reset(0.0f);
        clickFilter_.init(sampleRate);
        clickFilter_.set(Biquad::Type::Highpass, 3000.0f, 1.0f);
        sweepActive_ = false;
    }
    void trigger(float, float vel, float) {
        accent_ = 0.75f + 0.25f * vel;
        osc_.start(165.0f);
        freq_.reset(165.0f);
        freq_.setValueAt(165.0f, 0);
        freq_.exponentialRampTo(52.0f, c_.at(0.07));
        freq_.exponentialRampTo(42.0f, c_.at(0.35));
        gain_.reset(0.0f);
        gain_.setValueAt(0.0f, 0);
        gain_.linearRampTo(accent_, c_.at(0.002));
        gain_.setTargetAt(0.0f, c_.at(0.05), c_.tau(0.1));
        stop_ = c_.at(0.9);
        control_ = 0;
        sweepActive_ = true;
        clickLeft_ = clickLen_ = int(c_.at(0.02));
        clickFilter_.clear();
    }
    void release() {}
    bool active() const { return sweepActive_ || clickLeft_ > 0; }
    bool render(float* out, int n) {
        if (sweepActive_) {
            const int m = int(std::min<int64_t>(n, std::max<int64_t>(0, stop_ - gain_.now())));
            for (int i = 0; i < m; ++i) {
                const float f = freq_.next();
                if (control_-- == 0) { osc_.setFreq(f); control_ = 3; }
                out[i] += osc_.process() * gain_.next();
            }
            if (gain_.now() >= stop_) sweepActive_ = false;
        }
        // click: 20 ms of noise fading linearly to 0, through a 3 kHz high-pass, at .18 * accent
        const int m = std::min(n, clickLeft_);
        const float level = 0.18f * accent_;
        for (int i = 0; i < m; ++i) {
            const float shape = float(clickLeft_ - i) / float(clickLen_);
            out[i] += clickFilter_.process(noise_.process() * shape) * level;
        }
        clickLeft_ -= m;
        return active();
    }

private:
    DrumClock c_;
    Osc osc_;
    Noise noise_;
    Biquad clickFilter_;
    Automation freq_, gain_;
    int64_t stop_ = 0;
    int control_ = 0;
    bool sweepActive_ = false;
    float accent_ = 1.0f;
    int clickLeft_ = 0, clickLen_ = 1;
};

class SnareVoice : public DrumVoice {
public:
    void init(float sampleRate, uint32_t seed) { initDrum(sampleRate, Osc::Triangle, seed); }
    void trigger(float, float vel, float) {
        body_.start({240, 170, 0.05, 0.35f * vel, 0.05});
        hits_[0].start({Biquad::Type::Highpass, 1600, 0.7f, 0.45f * vel, 0.07});
    }
};

class TomVoice : public DrumVoice {
public:
    void init(float sampleRate, uint32_t seed) { initDrum(sampleRate, Osc::Sine, seed); }
    void trigger(float, float vel, float) {
        body_.start({180, 95, 0.18, 0.6f * vel, 0.16});
        hits_[0].start({Biquad::Type::Bandpass, 900, 1.2f, 0.06f * vel, 0.02});
    }
};

class RimVoice : public DrumVoice {
public:
    void init(float sampleRate, uint32_t seed) { initDrum(sampleRate, Osc::Square, seed); }
    void trigger(float, float vel, float) {
        body_.start({1700, 1500, 0.01, 0.3f * vel, 0.012});
        hits_[0].start({Biquad::Type::Bandpass, 3200, 3.0f, 0.2f * vel, 0.01});
    }
};

/// Three quick slaps and a short tail, like hands that don't land together.
class ClapVoice : public DrumVoice {
public:
    void init(float sampleRate, uint32_t seed) { initDrum(sampleRate, Osc::Sine, seed); }
    void trigger(float, float vel, float) {
        static constexpr double delays[3] = {0.0, 0.011, 0.022};
        for (int i = 0; i < 3; ++i) {
            NoiseHit::Shape s{Biquad::Type::Bandpass, 1200, 1.5f, 0.5f * vel, i < 2 ? 0.008 : 0.11};
            s.delay = delays[i];
            hits_[i].start(s);
        }
    }
};

class ClosedHatVoice : public DrumVoice {
public:
    void init(float sampleRate, uint32_t seed) { initDrum(sampleRate, Osc::Sine, seed); }
    void trigger(float, float vel, float) {
        hits_[0].start({Biquad::Type::Highpass, 7500, 0.7f, 0.3f * vel, 0.025});
    }
};

/// Rings until the note ends (its length and gate), then chokes.
class OpenHatVoice : public DrumVoice {
public:
    void init(float sampleRate, uint32_t seed) { initDrum(sampleRate, Osc::Sine, seed); }
    void trigger(float, float vel, float dur) {
        NoiseHit::Shape s{Biquad::Type::Highpass, 7000, 0.7f, 0.26f * vel, 0.25};
        s.until = std::max(0.06, double(dur));
        hits_[0].start(s);
    }
};

/// A wash of high noise with a faint bell on top.
class RideVoice : public DrumVoice {
public:
    void init(float sampleRate, uint32_t seed) { initDrum(sampleRate, Osc::Sine, seed); }
    void trigger(float, float vel, float) {
        hits_[0].start({Biquad::Type::Bandpass, 8500, 0.8f, 0.16f * vel, 0.45});
        body_.start({3520, 3500, 0.5, 0.03f * vel, 0.35});
    }
};

}  // namespace dt
