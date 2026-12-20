// PatternExchange: lock-free handover of patterns from the UI thread to the audio thread.
//
// Preallocated DTPatterns, handed over by index. The writer (one thread: the main thread) fills its
// back slot and publishes it with one atomic exchange; the reader (the audio thread) takes the newest
// published slot with one atomic exchange. Neither side ever waits, allocates or sees a slot the other
// is using. A pattern published twice before the reader looks is simply replaced by the newer one.
//
// The reader owns two slots: the pattern playing (current) and one taken but not yet playing
// (waiting), so the player can hold a new pattern back, e.g. until the bar line, without copying it.
// fetch() takes the newest into waiting (replacing an older waiting one), promote() makes it current;
// update() does both.
//
// Plain C++ (no AudioToolbox), so it can be tested on the Mac (see ios/Tests/Kernel).
#pragma once

#include <atomic>
#include <cstring>
#include <utility>

#include "DTPattern.h"

namespace dt {

class PatternExchange {
public:
    PatternExchange() { std::memset(slots_, 0, sizeof(slots_)); }

    // --- Writer (main thread only) ---------------------------------------------------------------

    /// The slot to fill; the reader never touches it until publish().
    DTPattern* writeSlot() { return &slots_[back_]; }

    /// Hands the filled slot to the reader.
    void publish() { back_ = middle_.exchange(back_ | kFresh, std::memory_order_acq_rel) & kIndex; }

    // --- Reader (audio thread only) --------------------------------------------------------------

    /// Takes the newest published pattern into waiting, if there is one. True when there was.
    bool fetch() {
        if (!(middle_.load(std::memory_order_acquire) & kFresh)) return false;
        spare_ = middle_.exchange(spare_, std::memory_order_acq_rel) & kIndex;
        waiting_ = true;
        return true;
    }

    /// The pattern taken but not playing yet, or null.
    const DTPattern* waiting() const { return waiting_ ? &slots_[spare_] : nullptr; }

    /// The waiting pattern becomes the current one (nothing if none waits).
    void promote() {
        if (!waiting_) return;
        std::swap(front_, spare_);
        waiting_ = false;
    }

    /// Takes the newest pattern now. Returns true when the pattern changed.
    bool update() {
        fetch();
        const bool changed = waiting_;
        promote();
        return changed;
    }

    const DTPattern& current() const { return slots_[front_]; }

private:
    static constexpr int kIndex = 3;   // low bits: slot index
    static constexpr int kFresh = 4;   // set by the writer, cleared by the reader

    DTPattern slots_[4];
    int front_ = 0;                    // reader: playing
    int spare_ = 3;                    // reader: waiting (when waiting_), else free
    bool waiting_ = false;
    std::atomic<int> middle_{1};       // the slot in between, plus kFresh
    int back_ = 2;                     // writer's slot
};

}  // namespace dt
