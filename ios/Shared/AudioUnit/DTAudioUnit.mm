#import "DTAudioUnit.h"

#import <AVFoundation/AVFoundation.h>
#include <mach/mach_time.h>

#include <algorithm>
#include <atomic>
#include <cstring>

#include "DTKernel.hpp"

static_assert(AUParameterAddress(DTParameterAddressMasterGain) == AUParameterAddress(dt::kParamMasterGain) &&
              AUParameterAddress(DTParameterAddressLaneBase) == AUParameterAddress(dt::kParamLaneBase) &&
              AUParameterAddress(DTLaneParameterCount) == AUParameterAddress(dt::kLaneParamCount) &&
              AUParameterAddress(DTLaneParameterGain) == AUParameterAddress(dt::kLaneParamGain) &&
              AUParameterAddress(DTLaneParameterPan) == AUParameterAddress(dt::kLaneParamPan) &&
              AUParameterAddress(DTLaneParameterMute) == AUParameterAddress(dt::kLaneParamMute) &&
              AUParameterAddress(DTLaneParameterOutput) == AUParameterAddress(dt::kLaneParamOutput),
              "parameter addresses must match");
static_assert(int(DTLaneOutputInternal) == int(dt::kLaneOutputInternal) && int(DTLaneOutputMIDI) == int(dt::kLaneOutputMIDI) &&
              int(DTLaneOutputBoth) == int(dt::kLaneOutputBoth), "lane output modes must match");

namespace {

/// Holds the host's MIDI output block(s) so the kernel can call them without touching `self`.
/// The per-buffer fields are written by the render block before the kernel runs.
struct MIDIOutBox {
    AUMIDIOutputEventBlock block = nil;
    DTHostTimeMIDIOutputBlock hostTimeBlock = nil;
    double ticksPerSample = 0;        // host-time ticks per sample
    std::atomic<uint64_t> latencyTicks{0};  // set from the main thread (route changes), read while rendering

    AUEventSampleTime bufferSampleTime = 0;
    uint64_t bufferHostTime = 0;      // 0: the timestamp had no host time
};

void sendMIDI(void* context, AUEventSampleTime sampleTime, uint8_t cable, const uint8_t* bytes, int length) {
    auto* box = static_cast<MIDIOutBox*>(context);
    if (box->hostTimeBlock) {
        uint64_t hostTime = 0;
        if (box->bufferHostTime != 0) {
            const double ticks = double(sampleTime - box->bufferSampleTime) * box->ticksPerSample;
            hostTime = box->bufferHostTime + box->latencyTicks.load(std::memory_order_relaxed) + uint64_t(std::max(0.0, ticks));
        }
        box->hostTimeBlock(hostTime, cable, length, bytes);
    } else if (box->block && cable == 0) {  // a host has one MIDI output ("DiceTherapy Out") and its own clock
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

NSString* const kStateDocumentKey = @"diceTherapy.document";
NSString* const kStateParametersKey = @"diceTherapy.parameters";
NSString* const kStateVersionKey = @"diceTherapy.stateVersion";
const NSInteger kStateVersion = 1;

/// Lane names for the parameter groups (ROLE and DRUMS in the sequencer).
NSString* const kLaneNames[DT_LANE_COUNT] = {
    @"Saw", @"Square", @"Tri", @"Bell", @"Acid", @"Pluck", @"Pad", @"Organ",
    @"Kick", @"Snare", @"Tom", @"Rim", @"Clap", @"Closed Hats", @"Open Hats", @"Rides",
};

const AudioUnitParameterOptions kRW = kAudioUnitParameterFlag_IsReadable | kAudioUnitParameterFlag_IsWritable;

AUParameter* makeParameter(NSString* identifier, NSString* name, AUParameterAddress address, AUValue min, AUValue max,
                           AudioUnitParameterUnit unit, AudioUnitParameterOptions flags, AUValue value,
                           NSArray<NSString*>* _Nullable valueStrings = nil) {
    AUParameter* p = [AUParameterTree createParameterWithIdentifier:identifier name:name address:address min:min max:max
                                                               unit:unit unitName:nil flags:flags
                                                       valueStrings:valueStrings dependentParameters:nil];
    p.value = value;
    return p;
}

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
    // Hosts set their own before allocating; this default covers one that does not. iOS renders 4096-frame
    // buffers with the screen locked, and a buffer above the maximum would render silence.
    self.maximumFramesToRender = 4096;
    return self;
}

/// Master volume, then a group per lane: volume, pan, mute, output. Initial values are the kernel's defaults.
- (void)setUpParameterTree {
    NSMutableArray<AUParameterNode*>* children = [NSMutableArray array];
    [children addObject:makeParameter(@"masterGain", @"Master Volume", DTParameterAddressMasterGain, 0, 1,
                                      kAudioUnitParameterUnit_LinearGain, kRW | kAudioUnitParameterFlag_CanRamp, 0.8f)];
    for (int k = 0; k < DT_LANE_COUNT; ++k) {
        NSString* name = kLaneNames[k];
        NSString* lane = [NSString stringWithFormat:@"lane%d", k];
        auto address = [k](DTLaneParameter field) { return DTLaneParameterAddress(k, field); };
        NSArray<AUParameterNode*>* params = @[
            makeParameter([lane stringByAppendingString:@"Gain"], [name stringByAppendingString:@" Volume"],
                          address(DTLaneParameterGain), 0, 2, kAudioUnitParameterUnit_LinearGain,
                          kRW | kAudioUnitParameterFlag_CanRamp, 1.0f),
            makeParameter([lane stringByAppendingString:@"Pan"], [name stringByAppendingString:@" Pan"],
                          address(DTLaneParameterPan), -1, 1, kAudioUnitParameterUnit_Pan,
                          kRW | kAudioUnitParameterFlag_CanRamp, dt::Mixer::kMix[k].pan),
            makeParameter([lane stringByAppendingString:@"Mute"], [name stringByAppendingString:@" Mute"],
                          address(DTLaneParameterMute), 0, 1, kAudioUnitParameterUnit_Boolean, kRW, 0),
            makeParameter([lane stringByAppendingString:@"Output"], [name stringByAppendingString:@" Output"],
                          address(DTLaneParameterOutput), 0, 2, kAudioUnitParameterUnit_Indexed,
                          kRW | kAudioUnitParameterFlag_ValuesHaveStrings | kAudioUnitParameterFlag_ExpertMode, 0,
                          @[ @"Internal", @"MIDI", @"Both" ]),
        ];
        [children addObject:[AUParameterTree createGroupWithIdentifier:lane name:name children:params]];
    }
    self.parameterTree = [AUParameterTree createTreeWithChildren:children];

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
- (BOOL)MIDIClockOut { return _kernel.player().clockOut(); }
- (void)setMIDIClockOut:(BOOL)on { _kernel.player().setClockOut(on); }
- (NSInteger)playheadStep { return _kernel.player().playhead(); }

/// Also usable while rendering: the app sets it again after a route change (a new output latency).
- (void)setHostTimeMIDIOutputLatency:(NSTimeInterval)latency {
    _hostTimeMIDIOutputLatency = latency;
    _midiOut.latencyTicks.store(uint64_t(std::max(0.0, latency) * hostTicksPerSecond()), std::memory_order_relaxed);
}

#pragma mark - Lanes

static bool validLane(NSInteger lane) { return lane >= 0 && lane < DT_LANE_COUNT; }

- (nullable AUParameter*)parameterForLane:(NSInteger)lane field:(DTLaneParameter)field {
    if (!validLane(lane) || field >= DTLaneParameterCount) return nil;
    return [self.parameterTree parameterWithAddress:DTLaneParameterAddress(lane, field)];
}

- (DTLaneOutput)outputForLane:(NSInteger)lane {
    AUParameter* p = [self parameterForLane:lane field:DTLaneParameterOutput];
    return p ? DTLaneOutput(std::lround(p.value) + 1) : DTLaneOutputInternal;
}
- (void)setOutput:(DTLaneOutput)output forLane:(NSInteger)lane {
    [self parameterForLane:lane field:DTLaneParameterOutput].value = AUValue(std::clamp(int(output), 1, 3) - 1);
}
- (float)gainForLane:(NSInteger)lane { return [self parameterForLane:lane field:DTLaneParameterGain].value; }
- (void)setGain:(float)gain forLane:(NSInteger)lane { [self parameterForLane:lane field:DTLaneParameterGain].value = gain; }
- (float)panForLane:(NSInteger)lane { return [self parameterForLane:lane field:DTLaneParameterPan].value; }
- (void)setPan:(float)pan forLane:(NSInteger)lane { [self parameterForLane:lane field:DTLaneParameterPan].value = pan; }

#pragma mark - State

/// super's state, plus every parameter by address (so the mix comes back whatever super stores) and the
/// sequencer document.
- (NSDictionary<NSString*, id>*)fullState {
    NSMutableDictionary<NSString*, id>* state = [[super fullState] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString*, NSNumber*>* params = [NSMutableDictionary dictionary];
    for (AUParameter* p in self.parameterTree.allParameters) params[[NSString stringWithFormat:@"%llu", p.address]] = @(p.value);
    state[kStateParametersKey] = params;
    state[kStateVersionKey] = @(kStateVersion);
    if (NSData* doc = self.documentData) state[kStateDocumentKey] = doc;
    return state;
}

- (void)setFullState:(NSDictionary<NSString*, id>*)fullState {
    [super setFullState:fullState];
    NSDictionary* params = fullState[kStateParametersKey];
    if ([params isKindOfClass:NSDictionary.class]) {
        for (id key in params) {
            NSNumber* value = params[key];
            if (![key isKindOfClass:NSString.class] || ![value isKindOfClass:NSNumber.class]) continue;
            AUParameter* p = [self.parameterTree parameterWithAddress:AUParameterAddress([key longLongValue])];
            if (p) p.value = std::clamp(value.floatValue, p.minValue, p.maxValue);
        }
    }
    NSData* doc = fullState[kStateDocumentKey];
    if ([doc isKindOfClass:NSData.class]) {
        self.documentData = doc;
        [self deliverDocument:doc change:DTDocumentChangeRestore];
    }
}

- (void)deliverDocument:(NSData*)data change:(DTDocumentChange)change {
    __weak DTAudioUnit* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        DTAudioUnit* unit = weakSelf;
        if (unit.documentHandler) unit.documentHandler(change, data);
    });
}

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
    self.hostTimeMIDIOutputLatency = self.hostTimeMIDIOutputLatency;  // into ticks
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

/// Hosts call it on stop and seek: every note ends at the next buffer (MIDI note-offs and All Notes Off too).
- (void)reset {
    [super reset];
    _kernel.reset();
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
