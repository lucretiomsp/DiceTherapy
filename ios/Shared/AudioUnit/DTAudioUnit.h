// DTAudioUnit: the DiceTherapy AUv3 instrument (aumu) with MIDI output.
// Shared by the extension (loaded by hosts) and the container app (registered in-process).
//
// Keep DTPattern.h out of this header: Swift already sees DTPattern through the DiceSequencer package,
// and would see it twice through the bridging header. Patterns cross as raw bytes instead.
#import <AudioToolbox/AudioToolbox.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(AUParameterAddress, DTParameterAddress) {
    DTParameterAddressMasterGain = 0,
};

/// Where a lane's notes go: its built-in voice, MIDI out (channel = lane + 1), or both.
typedef NS_ENUM(NSInteger, DTLaneOutput) {
    DTLaneOutputInternal = 1,
    DTLaneOutputMIDI = 2,
    DTLaneOutputBoth = 3,
};

/// MIDI output stamped with host time (mach_absolute_time ticks) instead of sample time; 0 means "now".
/// Called on the render thread. For the standalone app, which passes it on to a CoreMIDI virtual source.
typedef void (^DTHostTimeMIDIOutputBlock)(uint64_t hostTime, uint8_t cable, NSInteger length, const uint8_t* midiBytes);

@interface DTAudioUnit : AUAudioUnit

/// Hands a new pattern to the kernel; it starts playing on the next step. `pattern` points to a DTPattern
/// and `size` must be sizeof(DTPattern). Call from the main thread only.
- (void)setPattern:(const void*)pattern size:(NSUInteger)size;

/// Internal transport, used when the host has none (the standalone app). Tempo: the pattern's bpm.
@property (nonatomic) BOOL internalTransportPlaying;

/// The host has a transport, so the pattern follows it and internalTransportPlaying is ignored.
/// Known once the AU renders.
@property (nonatomic, readonly) BOOL followsHostTransport;

/// The pattern step heard now, -1 when stopped. Cheap: poll it from a timer.
@property (nonatomic, readonly) NSInteger playheadStep;

/// Lanes 0..15 (8 melody, then 8 drums). Safe from the main thread at any time; not yet saved in the
/// AU state (Phase 5 makes them parameters).
- (DTLaneOutput)outputForLane:(NSInteger)lane;
- (void)setOutput:(DTLaneOutput)output forLane:(NSInteger)lane;   // default: Both
- (float)gainForLane:(NSInteger)lane;
- (void)setGain:(float)gain forLane:(NSInteger)lane;              // linear, default 1
- (float)panForLane:(NSInteger)lane;
- (void)setPan:(float)pan forLane:(NSInteger)lane;                // -1 left .. 1 right, default: the web app's mix

/// Set by a host that wants MIDI output in host time (the standalone app). Set before render resources are
/// allocated. When set, it is used instead of MIDIOutputEventBlock.
@property (nonatomic, copy, nullable) DTHostTimeMIDIOutputBlock hostTimeMIDIOutputBlock;

/// Added to the host times given to hostTimeMIDIOutputBlock, so MIDI lands with the audio (the output latency).
@property (nonatomic) NSTimeInterval hostTimeMIDIOutputLatency;

@end

NS_ASSUME_NONNULL_END
