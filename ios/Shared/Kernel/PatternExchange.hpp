// PatternExchange: lock-free handover of patterns from the UI thread to the audio thread.
//
// A triple buffer of preallocated DTPatterns. The writer (one thread: the main thread) fills its back
// slot and publishes it with one atomic exchange; the reader (the audio thread) takes the newest
// published slot with one atomic exchange. Neither side ever waits, allocates or sees a slot the other
// is using. A pattern published twice before the reader looks is simply replaced by the newer one.
//
// Plain C++ (no AudioToolbox), so it can be tested on the Mac (see ios/Tests/Kernel).
#pragma once

#include <atomic>
#include <cstring>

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

    /// Takes the newest published pattern, if there is one. Returns true when the pattern changed.
    bool update() {
        if (!(middle_.load(std::memory_order_acquire) & kFresh)) return false;
        front_ = middle_.exchange(front_, std::memory_order_acq_rel) & kIndex;
        return true;
    }

    const DTPattern& current() const { return slots_[front_]; }

private:
    static constexpr int kIndex = 3;   // low bits: slot index
    static constexpr int kFresh = 4;   // set by the writer, cleared by the reader

    DTPattern slots_[3];
    int front_ = 0;                    // reader's slot
    std::atomic<int> middle_{1};       // the slot in between, plus kFresh
    int back_ = 2;                     // writer's slot
};

}  // namespace dt
