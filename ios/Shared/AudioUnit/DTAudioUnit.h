// DTAudioUnit: the DiceTherapy AUv3 instrument (aumu) with MIDI output.
// Shared by the extension (loaded by hosts) and the container app (registered in-process).
//
// Keep DTPattern.h out of this header: Swift already sees DTPattern through the DiceSequencer package,
// and would see it twice through the bridging header. Patterns cross as raw bytes instead.
#import <AudioToolbox/AudioToolbox.h>

NS_ASSUME_NONNULL_BEGIN

/// Parameter addresses: the master gain, then four per lane (DTLaneParameterAddress). Hosts store
/// automation by address: never renumber.
typedef NS_ENUM(AUParameterAddress, DTParameterAddress) {
    DTParameterAddressMasterGain = 0,
    DTParameterAddressLaneBase = 100,
};

typedef NS_ENUM(AUParameterAddress, DTLaneParameter) {
    DTLaneParameterGain = 0,     // linear, 0..2, default 1
    DTLaneParameterPan = 1,      // -1 left .. 1 right, default: the web app's mix
    DTLaneParameterMute = 2,     // 0 / 1; mirrors the pattern's mute (the session's `muted`)
    DTLaneParameterOutput = 3,   // indexed: 0 Internal, 1 MIDI, 2 Both (= DTLaneOutput - 1); saved, not for automation
    DTLaneParameterCount = 4,
};

static inline AUParameterAddress DTLaneParameterAddress(NSInteger lane, DTLaneParameter field) {
    return DTParameterAddressLaneBase + (AUParameterAddress)lane * DTLaneParameterCount + field;
}

/// Where a lane's notes go: its built-in voice, MIDI out (channel = lane + 1), or both.
typedef NS_ENUM(NSInteger, DTLaneOutput) {
    DTLaneOutputInternal = 1,
    DTLaneOutputMIDI = 2,
    DTLaneOutputBoth = 3,
};

/// How a sequencer document reaches the Swift side (see documentHandler).
typedef NS_ENUM(NSInteger, DTDocumentChange) {
    DTDocumentChangeRestore = 0,      // a whole SequencerDocument (host project, user preset): start from it
    DTDocumentChangeLoadPattern = 1,  // a Snapshot (factory preset): load it into the active slot, undoably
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

/// MIDI clock out (24 ppqn, Start on a bar line, Stop) with the internal transport, on cable 1 of
/// hostTimeMIDIOutputBlock (notes are on cable 0). For the standalone app; never sent to a host. Off by default.
@property (nonatomic) BOOL MIDIClockOut;

/// The pattern step heard now, -1 when stopped. Cheap: poll it from a timer.
@property (nonatomic, readonly) NSInteger playheadStep;

/// Lane k's parameter (k in 0..15: 8 melody, then 8 drums), or nil.
- (nullable AUParameter*)parameterForLane:(NSInteger)lane field:(DTLaneParameter)field;

/// Shortcuts to the lane parameters (they set the parameter's value, so observers hear of it).
/// Main thread.
- (DTLaneOutput)outputForLane:(NSInteger)lane;
- (void)setOutput:(DTLaneOutput)output forLane:(NSInteger)lane;   // default: Internal
- (float)gainForLane:(NSInteger)lane;
- (void)setGain:(float)gain forLane:(NSInteger)lane;
- (float)panForLane:(NSInteger)lane;
- (void)setPan:(float)pan forLane:(NSInteger)lane;

#pragma mark State

/// The sequencer document (SequencerDocument JSON) saved in fullState, beside the parameter values.
/// The Swift side keeps it up to date after every change, so fullState never calls into Swift and works
/// from any thread. nil until the Swift side sets it, or a host restores a state.
@property (atomic, copy, nullable) NSData* documentData;

/// Called on the main thread when a document arrives from a host (fullState) or a preset. Set by the
/// Swift side when it is ready; a state that arrives before that waits in documentData.
@property (nonatomic, copy, nullable) void (^documentHandler)(DTDocumentChange change, NSData* data);

/// Hands data to documentHandler on the main thread (later, even from the main thread). Any thread.
- (void)deliverDocument:(NSData*)data change:(DTDocumentChange)change;

/// Set by a host that wants MIDI output in host time (the standalone app). Set before render resources are
/// allocated. When set, it is used instead of MIDIOutputEventBlock.
@property (nonatomic, copy, nullable) DTHostTimeMIDIOutputBlock hostTimeMIDIOutputBlock;

/// Added to the host times given to hostTimeMIDIOutputBlock, so MIDI lands with the audio (the output latency).
/// Can be changed while rendering (e.g. after a route change). Main thread.
@property (nonatomic) NSTimeInterval hostTimeMIDIOutputLatency;

@end

NS_ASSUME_NONNULL_END
