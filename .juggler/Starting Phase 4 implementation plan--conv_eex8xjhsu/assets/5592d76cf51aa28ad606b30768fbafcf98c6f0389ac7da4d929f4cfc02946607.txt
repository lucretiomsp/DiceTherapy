#import "DTAudioUnit.h"

#import <AVFoundation/AVFoundation.h>
#include <mach/mach_time.h>

#include <cstring>

#include "DTKernel.hpp"

static_assert(AUParameterAddress(DTParameterAddressMasterGain) == AUParameterAddress(dt::kParamMasterGain), "parameter addresses must match");
static_assert(int(DTLaneOutputInternal) == int(dt::kLaneOutputInternal) && int(DTLaneOutputMIDI) == int(dt::kLaneOutputMIDI) &&
              int(DTLaneOutputBoth) == int(dt::kLaneOutputBoth), "lane output modes must match");

namespace {

/// Holds the host's MIDI output block(s) so the kernel can call them without touching `self`.
/// The per-buffer fields are written by the render block before the kernel runs.
struct MIDIOutBox {
    AUMIDIOutputEventBlock block = nil;
    DTHostTimeMIDIOutputBlock hostTimeBlock = nil;
    double ticksPerSample = 0;        // host-time ticks per sample
    uint64_t latencyTicks = 0;

    AUEventSampleTime bufferSampleTime = 0;
    uint64_t bufferHostTime = 0;      // 0: the timestamp had no host time
};

void sendMIDI(void* context, AUEventSampleTime sampleTime, uint8_t cable, const uint8_t* bytes, int length) {
    auto* box = static_cast<MIDIOutBox*>(context);
    if (box->hostTimeBlock) {
        uint64_t hostTime = 0;
        if (box->bufferHostTime != 0) {
            const double ticks = double(sampleTime - box->bufferSampleTime) * box->ticksPerSample;
            hostTime = box->bufferHostTime + box->latencyTicks + uint64_t(std::max(0.0, ticks));
        }
        box->hostTimeBlock(hostTime, cable, length, bytes);
    } else if (box->block) {
        box->block(sampleTime, cable, length, bytes);
    }
}

/// The host's clock: tempo and beat position, transport state. Both blocks are optional.
struct HostClockBlocks {
    AUHostMusicalContextBlock musicalContext = nil;
    AUHostTransportStateBlock transportState = nil;

    dt::ClockInfo read() const {
        dt::ClockInfo c;
        if (musicalContext) {
            double tempo = 0, beat = 0;
            if (musicalContext(&tempo, nullptr, nullptr, &beat, nullptr, nullptr)) {
                c.hasTempo = tempo > 0;
                c.tempo = tempo;
                c.hasBeat = true;
                c.beat = beat;
            }
        }
        if (transportState) {
            AUHostTransportStateFlags flags = 0;
            if (transportState(&flags, nullptr, nullptr, nullptr)) {
                c.hasTransport = true;
                c.playing = (flags & AUHostTransportStateMoving) != 0;
                c.changed = (flags & AUHostTransportStateChanged) != 0;
            }
        }
        return c;
    }
};

double hostTicksPerSecond() {
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    return 1e9 * double(tb.denom) / double(tb.numer);
}

}  // namespace

@implementation DTAudioUnit {
    dt::DTKernel _kernel;
    MIDIOutBox _midiOut;
    HostClockBlocks _clock;
    AUAudioUnitBus* _outputBus;
    AUAudioUnitBusArray* _outputBusArray;
}

- (instancetype)initWithComponentDescription:(AudioComponentDescription)componentDescription
                                     options:(AudioComponentInstantiationOptions)options
                                       error:(NSError**)outError {
    self = [super initWithComponentDescription:componentDescription options:options error:outError];
    if (!self) return nil;

    AVAudioFormat* format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:44100 channels:2];
    _outputBus = [[AUAudioUnitBus alloc] initWithFormat:format error:outError];
    if (!_outputBus) return nil;
    _outputBus.maximumChannelCount = 8;
    _outputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self
                                                             busType:AUAudioUnitBusTypeOutput
                                                              busses:@[ _outputBus ]];
    [self setUpParameterTree];
    self.maximumFramesToRender = 512;
    return self;
}

- (void)setUpParameterTree {
    AUParameter* gain = [AUParameterTree createParameterWithIdentifier:@"masterGain"
                                                                  name:@"Master Volume"
                                                               address:DTParameterAddressMasterGain
                                                                   min:0
                                                                   max:1
                                                                  unit:kAudioUnitParameterUnit_LinearGain
                                                              unitName:nil
                                                                 flags:kAudioUnitParameterFlag_IsReadable |
                                                                       kAudioUnitParameterFlag_IsWritable |
                                                                       kAudioUnitParameterFlag_CanRamp
                                                          valueStrings:nil
                                                   dependentParameters:nil];
    gain.value = 0.8f;
    self.parameterTree = [AUParameterTree createTreeWithChildren:@[ gain ]];

    dt::DTKernel* kernel = &_kernel;
    self.parameterTree.implementorValueObserver = ^(AUParameter* param, AUValue value) {
        kernel->setParameter(param.address, value);
    };
    self.parameterTree.implementorValueProvider = ^AUValue(AUParameter* param) {
        return kernel->getParameter(param.address);
    };
}

#pragma mark - Sequencer

- (void)setPattern:(const void*)pattern size:(NSUInteger)size {
    NSAssert(size == sizeof(DTPattern), @"setPattern: expects one DTPattern");
    if (size != sizeof(DTPattern)) return;
    dt::PatternExchange& exchange = _kernel.player().patterns();
    std::memcpy(exchange.writeSlot(), pattern, sizeof(DTPattern));
    exchange.publish();
}

- (BOOL)internalTransportPlaying { return _kernel.player().internalPlaying(); }
- (void)setInternalTransportPlaying:(BOOL)playing { _kernel.player().setInternalPlaying(playing); }
- (BOOL)followsHostTransport { return _kernel.player().followsHost(); }
- (NSInteger)playheadStep { return _kernel.player().playhead(); }

#pragma mark - Lanes

static bool validLane(NSInteger lane) { return lane >= 0 && lane < DT_LANE_COUNT; }

- (DTLaneOutput)outputForLane:(NSInteger)lane {
    return validLane(lane) ? DTLaneOutput(_kernel.player().laneOutput(int(lane))) : DTLaneOutputBoth;
}
- (void)setOutput:(DTLaneOutput)output forLane:(NSInteger)lane {
    if (validLane(lane)) _kernel.player().setLaneOutput(int(lane), uint8_t(output));
}
- (float)gainForLane:(NSInteger)lane { return validLane(lane) ? _kernel.mixer().laneGain(int(lane)) : 0; }
- (void)setGain:(float)gain forLane:(NSInteger)lane { _kernel.mixer().setLaneGain(int(lane), gain); }
- (float)panForLane:(NSInteger)lane { return validLane(lane) ? _kernel.mixer().lanePan(int(lane)) : 0; }
- (void)setPan:(float)pan forLane:(NSInteger)lane { _kernel.mixer().setLanePan(int(lane), pan); }

#pragma mark - Busses and capabilities

- (AUAudioUnitBusArray*)outputBusses { return _outputBusArray; }

- (NSArray<NSNumber*>*)channelCapabilities { return @[ @0, @2 ]; }  // no input, stereo out

- (NSArray<NSString*>*)MIDIOutputNames { return @[ @"DiceTherapy Out" ]; }

#pragma mark - Render resources

- (BOOL)allocateRenderResourcesAndReturnError:(NSError**)outError {
    if (![super allocateRenderResourcesAndReturnError:outError]) return NO;
    AVAudioFormat* format = _outputBus.format;
    _kernel.allocate(format.sampleRate, int(format.channelCount), self.maximumFramesToRender);
    // The host sets its blocks before allocating render resources.
    _midiOut.block = self.MIDIOutputEventBlock;
    _midiOut.hostTimeBlock = self.hostTimeMIDIOutputBlock;
    const double ticksPerSecond = hostTicksPerSecond();
    _midiOut.ticksPerSample = ticksPerSecond / format.sampleRate;
    _midiOut.latencyTicks = uint64_t(std::max(0.0, self.hostTimeMIDIOutputLatency) * ticksPerSecond);
    _kernel.setMIDIOutput(sendMIDI, &_midiOut);
    _clock.musicalContext = self.musicalContextBlock;
    _clock.transportState = self.transportStateBlock;
    return YES;
}

- (void)deallocateRenderResources {
    _kernel.setMIDIOutput(nullptr, nullptr);
    _midiOut.block = nil;
    _midiOut.hostTimeBlock = nil;
    _clock = HostClockBlocks{};
    _kernel.deallocate();
    [super deallocateRenderResources];
}

- (AUInternalRenderBlock)internalRenderBlock {
    dt::DTKernel* kernel = &_kernel;
    MIDIOutBox* midiOut = &_midiOut;
    const HostClockBlocks* clock = &_clock;
    return ^AUAudioUnitStatus(AudioUnitRenderActionFlags* actionFlags, const AudioTimeStamp* timestamp,
                              AUAudioFrameCount frameCount, NSInteger outputBusNumber,
                              AudioBufferList* outputData, const AURenderEvent* realtimeEventListHead,
                              AURenderPullInputBlock pullInputBlock) {
        if (frameCount > kernel->maxFrames()) return kAudioUnitErr_TooManyFramesToProcess;
        midiOut->bufferSampleTime = AUEventSampleTime(timestamp->mSampleTime);
        midiOut->bufferHostTime = (timestamp->mFlags & kAudioTimeStampHostTimeValid) ? timestamp->mHostTime : 0;
        kernel->process(timestamp, clock->read(), frameCount, realtimeEventListHead, outputData);
        return noErr;
    };
}

@end
