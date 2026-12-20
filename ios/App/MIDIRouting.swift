import CoreMIDI
import Foundation

/// Joins the Output panel's port choices (MIDIPortSettings) to the app's MIDI out (VirtualMIDIOut) and the AU's
/// clock out, and keeps the choices across launches.
///
/// A chosen destination is remembered by its unique ID (and name, to show it while it is away). While it is
/// unplugged its stream goes nowhere and the choice stays: it plays again when the destination comes back, as
/// the web app waits for its last port.
@MainActor
final class MIDIRouting {
    let settings: MIDIPortSettings
    private let out: VirtualMIDIOut
    /// Switches the AU's clock out (the kernel sends no clock at all while off).
    var setClockOut: ((Bool) -> Void)? { didSet { apply() } }

    private static let notesKey = "MIDIRouting.notes"
    private static let clockKey = "MIDIRouting.clock"
    private static let namesKey = "MIDIRouting.names"   // unique ID → name of the ports chosen

    init(out: VirtualMIDIOut) {
        self.out = out
        settings = MIDIPortSettings(sourceName: out.name)
        let defaults = UserDefaults.standard
        settings.set(notes: Self.decode(defaults.string(forKey: Self.notesKey)) ?? .virtualSource,
                     clock: Self.decode(defaults.string(forKey: Self.clockKey)) ?? .off)
        settings.onChange = { [weak self] in self?.userChanged() }
        out.onSetupChange = { [weak self] in
            Task { @MainActor in self?.apply() }
        }
        apply()
    }

    /// The destinations now, the menus refreshed, the routes and the clock switch applied.
    func apply() {
        let destinations = VirtualMIDIOut.destinations()
        let names = UserDefaults.standard.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
        var ports = destinations.map { MIDIPortSettings.Port(id: $0.uniqueID, name: $0.name, connected: true) }
        for choice in [settings.notes, settings.clock] {
            if case .port(let id) = choice, !ports.contains(where: { $0.id == id }) {
                ports.append(.init(id: id, name: names[String(id)] ?? "MIDI port", connected: false))
            }
        }
        if settings.ports != ports { settings.ports = ports }

        func route(_ choice: MIDIPortSettings.Choice) -> VirtualMIDIOut.Route {
            switch choice {
            case .off: return .off
            case .virtualSource: return .source
            case .port(let id):
                return VirtualMIDIOut.Route(destination: destinations.first { $0.uniqueID == id }?.endpoint ?? 0)
            }
        }
        out.setRoutes(.init(notes: route(settings.notes), clock: route(settings.clock)))
        setClockOut?(settings.clock != .off)
    }

    private func userChanged() {
        let defaults = UserDefaults.standard
        defaults.set(Self.encode(settings.notes), forKey: Self.notesKey)
        defaults.set(Self.encode(settings.clock), forKey: Self.clockKey)
        var names = defaults.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
        for choice in [settings.notes, settings.clock] {
            if case .port(let id) = choice, let p = settings.ports.first(where: { $0.id == id }) { names[String(id)] = p.name }
        }
        defaults.set(names, forKey: Self.namesKey)
        apply()
    }

    private static func encode(_ c: MIDIPortSettings.Choice) -> String {
        switch c {
        case .off: return "off"
        case .virtualSource: return "source"
        case .port(let id): return "port:\(id)"
        }
    }

    private static func decode(_ s: String?) -> MIDIPortSettings.Choice? {
        switch s {
        case "off": return .off
        case "source": return .virtualSource
        case let s? where s.hasPrefix("port:"): return Int32(s.dropFirst(5)).map { .port($0) }
        default: return nil
        }
    }
}
