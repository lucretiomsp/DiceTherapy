import CoreMIDI
import Foundation

/// Standalone MIDI out: a CoreMIDI virtual source ("DiceTherapy") that other apps can pick as input.
/// The app feeds it the AU's MIDI output, i.e. the same stream a host like AUM sees as "DiceTherapy Out".
///
/// `send` is called from the audio thread. It only builds a small event list on the stack and hands it
/// to CoreMIDI with the event's host time (from the render timestamp, see DTAudioUnit's
/// hostTimeMIDIOutputBlock), so the receiving app gets sample-accurate timing. Timestamp 0 means "now".
final class VirtualMIDIOut: @unchecked Sendable {
    let name: String
    private(set) var isReady = false
    private var client = MIDIClientRef()
    private var source = MIDIEndpointRef()

    private static let uniqueIDKey = "VirtualMIDIOut.uniqueID"

    init(name: String = "DiceTherapy") {
        self.name = name
        guard MIDIClientCreateWithBlock(name as CFString, &client, nil) == noErr,
              MIDISourceCreateWithProtocol(client, name as CFString, ._1_0, &source) == noErr else { return }
        keepUniqueID()
        isReady = true
    }

    deinit {
        if source != 0 { MIDIEndpointDispose(source) }
        if client != 0 { MIDIClientDispose(client) }
    }

    /// Sends one MIDI 1.0 channel voice message (as passed to an AUMIDIOutputEventBlock).
    func send(_ bytes: UnsafePointer<UInt8>, length: Int, at hostTime: MIDITimeStamp = 0) {
        guard isReady, length >= 2 else { return }
        let status = bytes[0]
        guard status >= 0x80, status < 0xF0 else { return }  // channel voice only; no sysex/realtime yet
        let data1 = UInt32(bytes[1] & 0x7F)
        let data2 = length >= 3 ? UInt32(bytes[2] & 0x7F) : 0
        // UMP "MIDI 1.0 channel voice" (type 2), group 0.
        var word: UInt32 = 0x2000_0000 | (UInt32(status) << 16) | (data1 << 8) | data2

        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, hostTime, 1, &word)
        MIDIReceivedEventList(source, &list)
    }

    /// Reuses the same unique ID on every launch, so other apps remember their connection to us.
    private func keepUniqueID() {
        let defaults = UserDefaults.standard
        if let saved = defaults.object(forKey: Self.uniqueIDKey) as? Int32,
           MIDIObjectSetIntegerProperty(source, kMIDIPropertyUniqueID, saved) == noErr {
            return
        }
        var assigned: Int32 = 0
        if MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &assigned) == noErr {
            defaults.set(assigned, forKey: Self.uniqueIDKey)
        }
    }
}
