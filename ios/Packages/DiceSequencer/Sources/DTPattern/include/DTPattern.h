// The pattern as the real-time kernel plays it: plain C data, no pointers, fixed size, so it can be
// copied into a preallocated buffer and handed over with one atomic swap.
//
// Filled by DiceSequencer (Swift) from the Session; read by the kernel (C++) on the audio thread.
// For pattern step g, lane k plays grid[k][g] if `on`: `note` (float MIDI note, microtonal) for
// `length` steps times the lane's `gate`. The sequencer has already resolved each lane's own loop
// (g % lane length) and cut every note at the lane's next note, across the pattern restart too.
//
// A new pattern takes over on the next step, except one with `startOnBar` set whose `section` differs
// from the playing pattern's: that one waits for the next bar line (a pattern slot switch while playing).
// Later patterns of the same section wait with it, so edits made meanwhile cannot start it early.
#ifndef DTPATTERN_H
#define DTPATTERN_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    DT_LANE_COUNT = 16,          // 8 melody lanes, then 8 drum lanes
    DT_FIRST_DRUM_LANE = 8,
    DT_MAX_PATTERN_STEPS = 128,  // the longest pattern (MASTERS in js/sequencer/timeline.js)
};

typedef struct DTStep {
    float note;                  // MIDI note, C4 = 60; drums always 48
    float velocity;              // 0..1
    uint16_t length;             // in steps (16ths), >= 1
    uint8_t on;                  // 1: a note starts on this step
    uint8_t reserved;
} DTStep;

typedef struct DTLane {
    float gate;                  // fraction of the note length that sounds, 0.25..1
    uint8_t audible;             // not muted, and soloed whenever any lane is
    uint8_t isDrum;
    uint8_t reserved[2];
} DTLane;

typedef struct DTPattern {
    uint32_t steps;              // pattern length in 16ths: 16, 32, 64 or 128
    float bpm;                   // the session's tempo (the standalone app's clock; hosts set their own)
    uint32_t section;            // patterns of one section follow each other on the next step
    uint8_t startOnBar;          // 1: a new section waits for the next bar line (16 steps on the host timeline)
    uint8_t reserved[3];
    DTLane lanes[DT_LANE_COUNT];
    DTStep grid[DT_LANE_COUNT][DT_MAX_PATTERN_STEPS];
} DTPattern;

// Swift sees the fixed arrays as tuples; these give it plain pointers.
static inline DTStep *DTPatternStep(DTPattern *p, int lane, int step) { return &p->grid[lane][step]; }
static inline DTLane *DTPatternLane(DTPattern *p, int lane) { return &p->lanes[lane]; }

#ifdef __cplusplus
}
#endif

#endif
