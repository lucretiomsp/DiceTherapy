// The session as plain data, in the web app's snapshot format v2 (js/persistence/snapshot.js):
// pitches instead of degree references. Same JSON as the web, so patterns can move between them.
//
// Phase 2 writes snapshots (the golden tests compare them with the web's); restoring them, the
// pattern bank and undo come with the AU state in Phase 5.

public struct Snapshot: Codable, Equatable, Sendable {
    public var v = 2
    public var scale: String
    public var rootPc: Int
    public var steps: Int
    public var bpm: Double
    public var rnd: Double
    public var micro: Bool
    /// degree index of each bar's chord
    public var harmony: [Int]
    public var tracks: [TrackSnapshot]
}

public struct TrackSnapshot: Codable, Equatable, Sendable {
    public var len: Int
    public var gates: [Int]
    public var notes: [Double?]
    public var vel: [Double]
    public var dur: [Int]
    public var src: RhythmSource
    public var edited: Bool
    public var muted: Bool
    public var solo: Bool
    public var gate: Double
    public var gateSet: Bool
}

extension RhythmSource: Codable {
    private enum Key: String, CodingKey { case kind, name, origin, prob, density }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "world": self = .world(name: try c.decode(String.self, forKey: .name), origin: try c.decodeIfPresent(String.self, forKey: .origin) ?? "")
        case "drum": self = .drum(name: try c.decode(String.self, forKey: .name), density: try c.decode(Int.self, forKey: .density))
        default: self = .random(prob: try c.decodeIfPresent(Int.self, forKey: .prob) ?? 50)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case let .world(name, origin):
            try c.encode("world", forKey: .kind); try c.encode(name, forKey: .name); try c.encode(origin, forKey: .origin)
        case let .random(prob):
            try c.encode("random", forKey: .kind); try c.encode(prob, forKey: .prob)
        case let .drum(name, density):
            try c.encode("drum", forKey: .kind); try c.encode(name, forKey: .name); try c.encode(density, forKey: .density)
        }
    }
}

extension Track {
    public var snapshot: TrackSnapshot {
        TrackSnapshot(len: len, gates: gates.map { $0 ? 1 : 0 }, notes: notes.map { $0?.m }, vel: vel, dur: dur, src: src,
                      edited: edited, muted: muted, solo: solo, gate: gate, gateSet: gateSet)
    }
}

extension Session {
    /// nil before the first roll
    public func snapshot() -> Snapshot? {
        guard let ctx else { return nil }
        return Snapshot(scale: ctx.scale.key, rootPc: ctx.rootPc, steps: steps, bpm: bpm, rnd: rnd, micro: micro,
                        harmony: harmony.map(\.j), tracks: tracks.map(\.snapshot))
    }
}
