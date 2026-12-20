import CoreMIDI
import Foundation
import os

/// Standalone MIDI out: a CoreMIDI virtual source ("DiceTherapy") that other apps can pick as input, and an
/// output port to send to one destination (a device or another app's input) chosen in the app.
/// The app feeds it the AU's MIDI output, i.e. the same stream a host like AUM sees as "DiceTherapy Out", plus
/// the MIDI clock (cable 1), which can go somewhere else than the notes (as the web app's clock port).
///
/// `send` is called from the audio thread. It reads the routes without waiting (a try-lock; if the main thread
/// holds it, the routes of the last call are used), builds a small event list on the stack and hands it to
/// CoreMIDI with the event's host time (from the render timestamp, see DTAudioUnit's hostTimeMIDIOutputBlock),
/// so the receiver gets sample-accurate timing. Timestamp 0 means "now".
final class VirtualMIDIOut: @unchecked Sendable {
    /// Where one stream (notes or clock) goes: the virtual source, a destination, both or nowhere.
    struct Route: Equatable, Sendable {
        var toSource = false
        var destination: MIDIEndpointRef = 0
        static let source = Route(toSource: true)
        static let off = Route()
    }
    struct Routes: Equatable, Sendable {
        var notes = Route.source
        var clock = Route.off
    }
    /// A place to send to: a device or another app's virtual input.
    struct Destination: Sendable {
        let uniqueID: MIDIUniqueID
        let name: String
        let endpoint: MIDIEndpointRef
    }

    let name: String
    private(set) var isReady = false
    /// Main thread: MIDI devices or apps came or went (the destinations changed).
    var onSetupChange: (() -> Void)?

    private var client = MIDIClientRef()
    private var source = MIDIEndpointRef()
    private var port = MIDIPortRef()
    private let routes = OSAllocatedUnfairLock(initialState: Routes())
    private var audioRoutes = Routes()   // audio thread only: the routes last read

    private static let uniqueIDKey = "VirtualMIDIOut.uniqueID"
    private static let clockCable: UInt8 = 1   // dt::kClockCable

    init(name: String = "DiceTherapy") {
        self.name = name
        let status = MIDIClientCreateWithBlock(name as CFString, &client) { [weak self] notification in
            guard notification.pointee.messageID == .msgSetupChanged else { return }
            DispatchQueue.main.async { self?.onSetupChange?() }
        }
        guard status == noErr,
              MIDISourceCreateWithProtocol(client, name as CFString, ._1_0, &source) == noErr else { return }
        keepUniqueID()
        _ = MIDIOutputPortCreate(client, (name + " Out") as CFString, &port)   // 0 on failure: no destinations
        isReady = true
    }

    deinit {
        if port != 0 { MIDIPortDispose(port) }
        if source != 0 { MIDIEndpointDispose(source) }
        if client != 0 { MIDIClientDispose(client) }
    }

    /// Main thread. Takes effect from the next message.
    func setRoutes(_ new: Routes) {
        routes.withLock { $0 = new }
    }

    /// The destinations there are now (devices, network sessions, other apps' virtual inputs).
    static func destinations() -> [Destination] {
        (0..<MIDIGetNumberOfDestinations()).compactMap { i in
            let endpoint = MIDIGetDestination(i)
            guard endpoint != 0 else { return nil }
            var id: MIDIUniqueID = 0
            MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &id)
            var name: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name)
            return Destination(uniqueID: id, name: (name?.takeRetainedValue() as String?) ?? "MIDI \(i + 1)",
                               endpoint: endpoint)
        }
    }

    /// Sends one MIDI 1.0 channel voice or real-time (clock, Start, Stop) message, as passed to an
    /// AUMIDIOutputEventBlock. Cable 1 is the clock, anything else the notes.
    func send(_ bytes: UnsafePointer<UInt8>, length: Int, at hostTime: MIDITimeStamp = 0, cable: UInt8 = 0) {
        guard isReady, length >= 1 else { return }
        if let r = routes.withLockIfAvailable({ $0 }) { audioRoutes = r }
        let route = cable == Self.clockCable ? audioRoutes.clock : audioRoutes.notes
        guard route.toSource || route.destination != 0 else { return }

        let status = bytes[0]
        var word: UInt32
        if status >= 0xF8 {
            // UMP "system real time" (type 1), group 0.
            word = 0x1000_0000 | (UInt32(status) << 16)
        } else if status >= 0x80, status < 0xF0, length >= 2 {
            let data1 = UInt32(bytes[1] & 0x7F)
            let data2 = length >= 3 ? UInt32(bytes[2] & 0x7F) : 0
            // UMP "MIDI 1.0 channel voice" (type 2), group 0.
            word = 0x2000_0000 | (UInt32(status) << 16) | (data1 << 8) | data2
        } else {
            return  // no sysex or system common
        }

        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, hostTime, 1, &word)
        if route.toSource { MIDIReceivedEventList(source, &list) }
        if route.destination != 0, port != 0 { MIDISendEventList(port, route.destination, &list) }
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
