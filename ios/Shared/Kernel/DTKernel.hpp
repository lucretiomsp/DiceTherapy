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

#include "Mixer.hpp"
#include "PatternPlayer.hpp"
#include "TestToneVoice.hpp"
#include "VoiceBank.hpp"

namespace dt {

/// Parameter addresses: the master gain, then four per lane at kParamLaneBase + lane * kLaneParamCount + field.
/// Hosts store automation by address: never renumber.
enum ParameterAddress : AUParameterAddress {
    kParamMasterGain = 0,
    kParamLaneBase = 100,
};
enum LaneParam : AUParameterAddress {
    kLaneParamGain = 0,     // linear, 0..2
    kLaneParamPan = 1,      // -1..1
    kLaneParamMute = 2,     // 0 / 1
    kLaneParamOutput = 3,   // 0 Internal, 1 MIDI, 2 Both (LaneOutput - 1)
    kLaneParamCount = 4,
};

/// Called for every MIDI event the kernel sends out: the sequencer lanes, and live MIDI input passed through.
/// `context` is whatever was given to setMIDIOutput (the AU wires it to the host's MIDIOutputEventBlock).
/// Cable 0: notes (and live input); kClockCable: MIDI clock (PatternPlayer::setClockOut), so the app can send it
/// to a port of its own. Hosts get cable 0 only.
using MIDIOutputFn = void (*)(void* context, AUEventSampleTime sampleTime, uint8_t cable,
                              const uint8_t* bytes, int length);
constexpr uint8_t kClockCable = 1;

class DTKernel : private PlayerOutput {
public:
    // --- Not real-time (main / host thread) ---------------------------------------------------

    void allocate(double sampleRate, int channelCount, AUAudioFrameCount maxFrames) {
        sampleRate_ = sampleRate;
        channelCount_ = std::max(1, channelCount);
        maxFrames_ = maxFrames;
        scratch_.assign(size_t(channelCount_) * maxFrames, 0.0f);
        left_.assign(maxFrames, 0.0f);
        right_.assign(maxFrames, 0.0f);
        live_.assign(maxFrames, 0.0f);
        voice_.init(float(sampleRate));
        bank_.init(float(sampleRate));
        mixer_.init(sampleRate, maxFrames);
        player_.init(sampleRate, this);
    }

    void deallocate() {
        for (auto* v : {&scratch_, &left_, &right_, &live_}) { v->clear(); v->shrink_to_fit(); }
    }

    /// Any thread (AUAudioUnit reset, which hosts call on stop and seek): the next buffer ends every note,
    /// the sequencer's (MIDI note-offs, All Notes Off) and live input's. The transport goes on.
    void reset() {
        player_.requestReset();
        liveReset_.store(true, std::memory_order_relaxed);
    }

    void setMIDIOutput(MIDIOutputFn fn, void* context) {
        midiOutContext_ = context;
        midiOut_.store(fn, std::memory_order_release);
    }

    /// Any thread (atomics): from the parameter tree on the main thread, from render events on the audio thread.
    void setParameter(AUParameterAddress address, AUValue value) {
        if (address == kParamMasterGain) { masterGain_.store(value, std::memory_order_relaxed); return; }
        int k;
        AUParameterAddress field;
        if (!laneParam(address, k, field)) return;
        switch (field) {
            case kLaneParamGain: mixer_.setLaneGain(k, value); break;
            case kLaneParamPan: mixer_.setLanePan(k, value); break;
            case kLaneParamMute:
                mixer_.setLaneMute(k, value >= 0.5f);
                player_.setLaneMute(k, value >= 0.5f);
                break;
            case kLaneParamOutput:
                player_.setLaneOutput(k, uint8_t(std::clamp(int(std::lround(value)), 0, 2) + 1));
                break;
            default: break;
        }
    }

    AUValue getParameter(AUParameterAddress address) const {
        if (address == kParamMasterGain) return masterGain_.load(std::memory_order_relaxed);
        int k;
        AUParameterAddress field;
        if (!laneParam(address, k, field)) return 0.0f;
        switch (field) {
            case kLaneParamGain: return mixer_.laneGain(k);
            case kLaneParamPan: return mixer_.lanePan(k);
            case kLaneParamMute: return mixer_.laneMute(k) ? 1.0f : 0.0f;
            case kLaneParamOutput: return AUValue(int(player_.laneOutput(k)) - 1);
            default: return 0.0f;
        }
    }

    static AUParameterAddress laneParamAddress(int lane, LaneParam field) {
        return kParamLaneBase + AUParameterAddress(lane) * kLaneParamCount + field;
    }

    /// Pattern handover, internal transport, playhead, lane output modes: see PatternPlayer.
    PatternPlayer& player() { return player_; }
    /// Lane gain and pan: see Mixer.
    Mixer& mixer() { return mixer_; }

    // --- Real-time (audio thread) ---------------------------------------------------------------

    AUAudioFrameCount maxFrames() const { return maxFrames_; }

    /// Fills `out` with `frameCount` frames. Host events and the sequencer's notes are applied at their
    /// sample offsets: rendering is split at each one.
    void process(const AudioTimeStamp* timestamp, const ClockInfo& clock, AUAudioFrameCount frameCount,
                 const AURenderEvent* events, AudioBufferList* out) {
        bindOutput(out, frameCount);

        const AUEventSampleTime start = AUEventSampleTime(timestamp->mSampleTime);
        if (liveReset_.exchange(false, std::memory_order_relaxed)) voice_.allNotesOff();
        player_.begin(clock, start, frameCount);
        mixer_.setStepSeconds(player_.stepSeconds());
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

    void laneNoteOn(int lane, float note, float velocity, float durSeconds) override {
        bank_.trigger(lane, note, velocity, durSeconds);
        if (lane == kLaneKick) mixer_.duck();
    }
    void laneNoteOff(int lane) override { bank_.release(lane); }
    void laneMIDI(int64_t sampleTime, const uint8_t* bytes, int length) override { sendMIDI(sampleTime, 0, bytes, length); }
    void clockMIDI(int64_t sampleTime, uint8_t status) override { sendMIDI(sampleTime, kClockCable, &status, 1); }

    void sendMIDI(AUEventSampleTime t, uint8_t cable, const uint8_t* bytes, int length) {
        if (auto fn = midiOut_.load(std::memory_order_acquire)) fn(midiOutContext_, t, cable, bytes, length);
    }

    static bool laneParam(AUParameterAddress address, int& lane, AUParameterAddress& field) {
        if (address < kParamLaneBase || address >= kParamLaneBase + DT_LANE_COUNT * kLaneParamCount) return false;
        lane = int((address - kParamLaneBase) / kLaneParamCount);
        field = (address - kParamLaneBase) % kLaneParamCount;
        return true;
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
        const int n = int(frames);
        for (int i = 0; i < n; ++i) live_[i] = voice_.process() * kLiveGain;
        mixer_.render(bank_, player_.patterns().current().lanes, masterGain_.load(std::memory_order_relaxed),
                      live_.data(), left_.data(), right_.data(), n);
        // Stereo out; a mono host gets the left channel, extra channels alternate left / right.
        for (UInt32 c = 0; c < out->mNumberBuffers; ++c) {
            float* ch = static_cast<float*>(out->mBuffers[c].mData) + offset;
            const float* src = (c % 2 == 0 || out->mNumberBuffers == 1) ? left_.data() : right_.data();
            std::copy(src, src + n, ch);
        }
    }

    static constexpr float kLiveGain = 0.25f;  // the test tone (live MIDI input), next to the voices

    double sampleRate_ = 44100.0;
    int channelCount_ = 2;
    AUAudioFrameCount maxFrames_ = 0;
    std::vector<float> scratch_;
    std::vector<float> left_, right_, live_;

    TestToneVoice voice_;   // live MIDI input (the app's keyboard, a host's keyboard)
    VoiceBank bank_;        // the 16 lane instruments
    Mixer mixer_;
    PatternPlayer player_;
    std::atomic<float> masterGain_{0.8f};
    std::atomic<bool> liveReset_{false};

    std::atomic<MIDIOutputFn> midiOut_{nullptr};
    void* midiOutContext_ = nullptr;
};

}  // namespace dt
