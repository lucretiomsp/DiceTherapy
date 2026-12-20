// Automation: a small Web Audio AudioParam, so the voices can be ported line by line from js/audio.
//
// Events sit on the param's own timeline, in samples (0 = the last reset()). Like AudioParam:
//   setValueAt(v, t)            jump to v at t
//   linearRampTo(v, t)          straight line from the previous event to v at t
//   exponentialRampTo(v, t)     exponential curve from the previous event to v at t
//   setTargetAt(v, t, tau)      from t on, approach v with time constant tau (samples)
//   cancelFrom(t)               drop the events that have not begun and are at or after t
// One simplification: a ramp starts when the event before it starts (the voices only put ramps after a
// set or another ramp, where that is the same thing).
//
// next() returns the value at the current sample and moves on one sample. Every segment is stepped with
// one add or multiply per sample (no pow/exp on the audio thread). A target closer than 1e-7 to its goal
// snaps onto it, so decays end in exact zeros instead of denormals.
//
// Real-time safe: a fixed array of events, no allocation.
#pragma once

#include <cmath>
#include <cstdint>

namespace dt {

class Automation {
public:
    static constexpr int kMaxEvents = 8;

    void reset(float value) {
        count_ = next_ = 0;
        now_ = 0;
        v_ = value;
        seg_ = Seg::Hold;
    }

    int64_t now() const { return now_; }
    float value() const { return v_; }
    /// Nothing left to do: no events ahead and the value holds still.
    bool settled() const { return next_ >= count_ && seg_ == Seg::Hold; }

    void setValueAt(float v, int64_t t) { add({Type::Set, t, v, 0}); }
    void linearRampTo(float v, int64_t t) { add({Type::Linear, t, v, 0}); }
    void exponentialRampTo(float v, int64_t t) { add({Type::Exp, t, v, 0}); }
    void setTargetAt(float v, int64_t t, double tauSamples) {
        add({Type::Target, t, v, float(tauSamples > 0 ? std::exp(-1.0 / tauSamples) : 0.0)});
    }

    void cancelFrom(int64_t t) {
        int n = next_;
        while (n < count_ && ev_[n].time < t) ++n;
        count_ = n;
    }

    inline float next() {
        while (next_ < count_ && startOf(next_) <= now_) begin(next_++);
        const float out = v_;
        switch (seg_) {
            case Seg::Hold: break;
            case Seg::Linear:
                v_ += step_;
                if (--left_ <= 0) { v_ = goal_; seg_ = Seg::Hold; }
                break;
            case Seg::Exp:
                v_ *= step_;
                if (--left_ <= 0) { v_ = goal_; seg_ = Seg::Hold; }
                break;
            case Seg::Target:
                v_ = goal_ + (v_ - goal_) * step_;
                if (std::fabs(v_ - goal_) < 1e-7f) { v_ = goal_; seg_ = Seg::Hold; }
                break;
        }
        ++now_;
        return out;
    }

    /// Moves on n samples, ignoring the values (for a param read once per control block).
    inline float skip(int n) {
        float v = v_;
        for (int i = 0; i < n; ++i) v = next();
        return v;
    }

private:
    enum class Type : uint8_t { Set, Linear, Exp, Target };
    enum class Seg : uint8_t { Hold, Linear, Exp, Target };

    struct Event {
        Type type;
        int64_t time;
        float value;
        float coef;  // Target: per-sample factor exp(-1/tau)
    };

    void add(const Event& e) {
        if (count_ == kMaxEvents) compact();
        if (count_ == kMaxEvents) return;  // full of pending events: drop (never happens in the voices)
        ev_[count_++] = e;
    }

    /// Drops the events already begun, to make room.
    void compact() {
        int w = 0;
        for (int r = next_; r < count_; ++r) ev_[w++] = ev_[r];
        count_ = w;
        next_ = 0;
    }

    int64_t startOf(int i) const {
        const Event& e = ev_[i];
        if (e.type == Type::Set || e.type == Type::Target) return e.time;
        return i > 0 ? ev_[i - 1].time : now_;  // a ramp starts with the event before it
    }

    void begin(int i) {
        const Event& e = ev_[i];
        switch (e.type) {
            case Type::Set:
                v_ = e.value;
                seg_ = Seg::Hold;
                break;
            case Type::Target:
                goal_ = e.value;
                step_ = e.coef;
                seg_ = Seg::Target;
                break;
            case Type::Linear:
            case Type::Exp: {
                const int64_t n = e.time - now_;
                goal_ = e.value;
                if (n <= 0) { v_ = goal_; seg_ = Seg::Hold; break; }
                left_ = n;
                if (e.type == Type::Exp && v_ > 0 && goal_ > 0) {
                    step_ = float(std::pow(double(goal_) / double(v_), 1.0 / double(n)));
                    seg_ = Seg::Exp;
                } else {
                    step_ = (goal_ - v_) / float(n);
                    seg_ = Seg::Linear;
                }
                break;
            }
        }
    }

    Event ev_[kMaxEvents] = {};
    int count_ = 0;
    int next_ = 0;
    int64_t now_ = 0;

    float v_ = 0.0f;
    Seg seg_ = Seg::Hold;
    float goal_ = 0.0f;
    float step_ = 0.0f;
    int64_t left_ = 0;
};

}  // namespace dt
