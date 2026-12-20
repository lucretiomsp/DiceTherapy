// DTKernel: the real-time part of the DiceTherapy audio unit.
//
// Runs on the audio thread: no allocation, no locks, no Objective-C/Swift calls, no logging.
// Buffers are allocated in allocate(), called from allocateRenderResources (not real-time).
//
// Include only from Objective-C++ (.mm): AURenderEvent comes from an Objective-C header.
#pragma once

#import <AudioToolbox/AudioToolbox.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <vector>

#include "PatternPlayer.hpp"
#include "TestToneVoice.hpp"

namespace dt {

enum ParameterAddress : AUParameterAddress {
    kParamMasterGain = 0,
};

/// Called for every MIDI event the kernel sends out: the sequencer lanes, and live MIDI input passed through.
/// `context` is whatever was given to setMIDIOutput (the AU wires it to the host's MIDIOutputEventBlock).
using MIDIOutputFn = void (*)(void* context, AUEventSampleTime sampleTime, uint8_t cable,
                              const uint8_t* bytes, int length);

class DTKernel : private PlayerOutput {
public:
    // --- Not real-time (main / host thread) ---------------------------------------------------

    void allocate(double sampleRate, int channelCount, AUAudioFrameCount maxFrames) {
        sampleRate_ = sampleRate;
        channelCount_ = std::max(1, channelCount);
        maxFrames_ = maxFrames;
        scratch_.assign(size_t(channelCount_) * maxFrames, 0.0f);
        voice_.init(float(sampleRate));
        for (auto& v : laneVoices_) v.init(float(sampleRate));
        player_.init(sampleRate, this);
    }

    void deallocate() { scratch_.clear(); scratch_.shrink_to_fit(); }

    void setMIDIOutput(MIDIOutputFn fn, void* context) {
        midiOutContext_ = context;
        midiOut_.store(fn, std::memory_order_release);
    }

    void setParameter(AUParameterAddress address, AUValue value) {
        if (address == kParamMasterGain) masterGain_.store(value, std::memory_order_relaxed);
    }

    AUValue getParameter(AUParameterAddress address) const {
        if (address == kParamMasterGain) return masterGain_.load(std::memory_order_relaxed);
        return 0.0f;
    }

    /// Pattern handover, internal transport, playhead: see PatternPlayer.
    PatternPlayer& player() { return player_; }

    // --- Real-time (audio thread) ---------------------------------------------------------------

    AUAudioFrameCount maxFrames() const { return maxFrames_; }

    /// Fills `out` with `frameCount` frames. Host events and the sequencer's notes are applied at their
    /// sample offsets: rendering is split at each one.
    void process(const AudioTimeStamp* timestamp, const ClockInfo& clock, AUAudioFrameCount frameCount,
                 const AURenderEvent* events, AudioBufferList* out) {
        bindOutput(out, frameCount);

        const AUEventSampleTime start = AUEventSampleTime(timestamp->mSampleTime);
        player_.begin(clock, start, frameCount);
        AUAudioFrameCount done = 0;
        const AURenderEvent* ev = events;

        while (done < frameCount) {
            // Apply every event due at (or before) the current frame.
            while (ev && offsetOf(ev, start, frameCount) <= done) {
                handleEvent(ev, start + done);
                ev = ev->head.next;
            }
            player_.fire(done);
            AUAudioFrameCount next = std::min<AUAudioFrameCount>(ev ? offsetOf(ev, start, frameCount) : frameCount,
                                                                 player_.nextOffset(done));
            next = std::max(next, done + 1);
            render(out, done, next - done);
            done = next;
        }
        // Events stamped past the buffer end (should not happen) are still applied.
        for (; ev; ev = ev->head.next) handleEvent(ev, start + frameCount);
    }

private:
    // --- PlayerOutput (called by the player on the audio thread) ---------------------------------

    void laneNoteOn(int lane, float note, float velocity) override { laneVoices_[lane].play(note, velocity); }
    void laneNoteOff(int lane) override { laneVoices_[lane].release(); }
    void laneMIDI(int64_t sampleTime, const uint8_t* bytes, int length) override { sendMIDI(sampleTime, 0, bytes, length); }

    void sendMIDI(AUEventSampleTime t, uint8_t cable, const uint8_t* bytes, int length) {
        if (auto fn = midiOut_.load(std::memory_order_acquire)) fn(midiOutContext_, t, cable, bytes, length);
    }

    static AUAudioFrameCount offsetOf(const AURenderEvent* ev, AUEventSampleTime start,
                                      AUAudioFrameCount frameCount) {
        AUEventSampleTime t = ev->head.eventSampleTime;
        if (t <= start) return 0;  // late, or AUEventSampleTimeImmediate
        return AUAudioFrameCount(std::min<AUEventSampleTime>(t - start, frameCount));
    }

    void bindOutput(AudioBufferList* out, AUAudioFrameCount frameCount) {
        // A host may pass null buffers: render into our own.
        for (UInt32 i = 0; i < out->mNumberBuffers; ++i) {
            AudioBuffer& b = out->mBuffers[i];
            if (b.mData == nullptr && i < UInt32(channelCount_)) b.mData = scratch_.data() + size_t(i) * maxFrames_;
            b.mDataByteSize = frameCount * sizeof(float);
        }
    }

    void handleEvent(const AURenderEvent* ev, AUEventSampleTime now) {
        switch (ev->head.eventType) {
            case AURenderEventParameter:
            case AURenderEventParameterRamp:
                setParameter(ev->parameter.parameterAddress, ev->parameter.value);
                break;
            case AURenderEventMIDI:
                handleMIDI(ev->MIDI.data, ev->MIDI.length);
                sendMIDI(now, ev->MIDI.cable, ev->MIDI.data, ev->MIDI.length);
                break;
            default:
                break;  // MIDI 2.0 event lists: later phases.
        }
    }

    void handleMIDI(const uint8_t* d, int length) {
        if (length < 1) return;
        const uint8_t status = d[0] & 0xF0;
        if (status == 0x90 && length >= 3) voice_.noteOn(d[1], d[2]);
        else if (status == 0x80 && length >= 3) voice_.noteOff(d[1]);
        else if (status == 0xB0 && length >= 3 && (d[1] == 120 || d[1] == 123)) voice_.allNotesOff();
    }

    void render(AudioBufferList* out, AUAudioFrameCount offset, AUAudioFrameCount frames) {
        if (frames == 0) return;
        const float gain = masterGain_.load(std::memory_order_relaxed) * kHeadroom;
        float* ch0 = static_cast<float*>(out->mBuffers[0].mData) + offset;
        for (AUAudioFrameCount i = 0; i < frames; ++i) {
            float lanes = 0.0f;
            for (auto& v : laneVoices_) lanes += v.process();
            ch0[i] = std::tanh((voice_.process() + lanes * kLaneGain) * gain);
        }
        for (UInt32 c = 1; c < out->mNumberBuffers; ++c) {
            float* ch = static_cast<float*>(out->mBuffers[c].mData) + offset;
            std::copy(ch0, ch0 + frames, ch);
        }
    }

    static constexpr float kHeadroom = 0.4f;
    static constexpr float kLaneGain = 0.3f;  // 16 test tones at once: keep the sum out of hard clipping

    double sampleRate_ = 44100.0;
    int channelCount_ = 2;
    AUAudioFrameCount maxFrames_ = 0;
    std::vector<float> scratch_;

    TestToneVoice voice_;                       // live MIDI input (the app's keyboard, a host's keyboard)
    TestToneVoice laneVoices_[DT_LANE_COUNT];   // Phase 3 stand-in for the VoiceBank: one test tone per lane
    PatternPlayer player_;
    std::atomic<float> masterGain_{0.8f};

    std::atomic<MIDIOutputFn> midiOut_{nullptr};
    void* midiOutContext_ = nullptr;
};

}  // namespace dt
