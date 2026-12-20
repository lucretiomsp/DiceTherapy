// The pattern bank (js/persistence/pattern-bank.js): 16 slots, each the tracks of all 16 lanes, plus
// the globals they share (scale, root, tempo, pattern length, chords). The web keeps it in
// localStorage; here it is part of the document saved with the host project (SequencerDocument).
//
// active: the slot being played and edited. (The web's `pending`, a slot waiting for the bar line, is
// the audio unit's business here: see Workspace.)

public struct PatternBank: Codable, Equatable, Sendable {
    public static let slotCount = 16

    public var slots: [[TrackSnapshot]?] = Array(repeating: nil, count: slotCount)
    public var globals: SnapshotGlobals?
    public var active = 0

    public init() {}

    public func has(_ i: Int) -> Bool { slots.indices.contains(i) && slots[i] != nil }
    public func get(_ i: Int) -> [TrackSnapshot]? { slots.indices.contains(i) ? slots[i] : nil }
    public mutating func put(_ i: Int, _ tracks: [TrackSnapshot]) { if slots.indices.contains(i) { slots[i] = tracks } }

    private enum Key: String, CodingKey { case v, active, globals, slots }

    /// As the web's persist(): `{ v: 1, active, globals, slots }`.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(1, forKey: .v)
        try c.encode(active, forKey: .active)
        try c.encodeIfPresent(globals, forKey: .globals)
        try c.encode(slots, forKey: .slots)
    }

    /// As the web's load(): any number of slots read (16 kept), unreadable slots empty, active clamped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        globals = try? c.decodeIfPresent(SnapshotGlobals.self, forKey: .globals)
        let read = (try? c.decodeIfPresent([OptionalTracks].self, forKey: .slots)) ?? []
        slots = (0..<Self.slotCount).map { i in i < read.count ? read[i].tracks : nil }
        active = min(Self.slotCount - 1, max(0, (try? c.decodeIfPresent(Int.self, forKey: .active)) ?? 0))
    }

    /// One slot that may be null or unreadable.
    private struct OptionalTracks: Decodable {
        let tracks: [TrackSnapshot]?
        init(from decoder: Decoder) throws { tracks = try? decoder.singleValueContainer().decode([TrackSnapshot].self) }
    }
}
