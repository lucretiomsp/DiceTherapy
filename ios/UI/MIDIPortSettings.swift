import Foundation

/// The standalone app's MIDI ports: where the notes and the MIDI clock go. Inside a host there is none
/// (the host routes the AU's MIDI output and has its own clock), so the Output panel shows it only when given.
/// The app fills `ports` and applies the choices (App/MIDIRouting.swift); this is the UI's side only.
@MainActor
final class MIDIPortSettings: ObservableObject {
    enum Choice: Hashable {
        case off
        case virtualSource      // the app's virtual source: other apps pick it as their input
        case port(Int32)        // one destination, by its CoreMIDI unique ID
    }
    struct Port: Identifiable, Hashable {
        let id: Int32
        let name: String
        let connected: Bool     // false: picked before, unplugged now (it comes back when it does)
    }

    /// The virtual source's name, for the menus.
    let sourceName: String
    /// The destinations to pick from (connected ones, plus a chosen one that is not connected now).
    @Published var ports: [Port] = []
    /// Where the notes go: the virtual source or one destination.
    @Published var notes: Choice = .virtualSource { didSet { if notes != oldValue { onChange?() } } }
    /// Where the clock goes (24 ppqn, Start, Stop with the transport), off by default.
    @Published var clock: Choice = .off { didSet { if clock != oldValue { onChange?() } } }
    /// Called after the user changes a choice.
    var onChange: (() -> Void)?

    init(sourceName: String) {
        self.sourceName = sourceName
    }

    func label(_ choice: Choice) -> String {
        switch choice {
        case .off: return "Off"
        case .virtualSource: return "Virtual source “\(sourceName)”"
        case .port(let id):
            guard let p = ports.first(where: { $0.id == id }) else { return "Not connected" }
            return p.connected ? p.name : "\(p.name) (not connected)"
        }
    }

    /// Sets a choice without calling onChange (loading the saved one, or the app's own changes).
    func set(notes: Choice, clock: Choice) {
        let handler = onChange
        onChange = nil
        self.notes = notes
        self.clock = clock
        onChange = handler
    }
}
