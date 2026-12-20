// The session as plain data, in the web app's snapshot format v2 (js/persistence/snapshot.js):
// pitches instead of degree references. Same JSON as the web, so patterns can move between them.
//
// It comes in two parts, so pattern slots can store the tracks alone:
//   SnapshotGlobals  scale, root, tempo, pattern length, chords: shared by every slot
//   [TrackSnapshot]  the 16 lanes: rhythms, notes, lengths, gates, mute and solo
// A whole Snapshot is the two side by side in one JSON object, as the web writes it.
//
// Writing is strict (exactly the web's fields). Reading is as lenient as the web's restore: missing
// fields take the web's defaults, v1 snapshots (`gateFrac`, no lengths) and shorter arrays load. What
// a value then means (a length of 0 is 16, a gate of 0 is .8...) is decided in Restore.swift, as in
// restoreGlobals / restoreTracks.

import Foundation

public struct SnapshotGlobals: Codable, Equatable, Sendable {
    public var v = 2
    public var scale: String
    public var rootPc: Int
    public var steps: Int
    public var bpm: Double
    public var rnd: Double
    public var micro: Bool
    /// degree index of each bar's chord
    public var harmony: [Int]

    public init(v: Int = 2, scale: String, rootPc: Int, steps: Int, bpm: Double, rnd: Double, micro: Bool, harmony: [Int]) {
        self.v = v; self.scale = scale; self.rootPc = rootPc; self.steps = steps
        self.bpm = bpm; self.rnd = rnd; self.micro = micro; self.harmony = harmony
    }

    private enum Key: String, CodingKey { case v, scale, rootPc, steps, bpm, rnd, micro, harmony }

    /// Missing numbers read as 0 (the web's `+undefined || default` then gives the default), micro as true.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        v = c.lenientInt(.v) ?? 0
        scale = try c.decode(String.self, forKey: .scale)
        rootPc = c.lenientInt(.rootPc) ?? 0
        steps = c.lenientInt(.steps) ?? 0
        bpm = c.lenientDouble(.bpm) ?? 0
        rnd = c.lenientDouble(.rnd) ?? 0
        micro = (try? c.decode(Bool.self, forKey: .micro)) ?? true
        harmony = (try? c.decode([Int].self, forKey: .harmony)) ?? []
    }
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

    public init(len: Int, gates: [Int], notes: [Double?], vel: [Double], dur: [Int], src: RhythmSource,
                edited: Bool, muted: Bool, solo: Bool, gate: Double, gateSet: Bool) {
        self.len = len; self.gates = gates; self.notes = notes; self.vel = vel; self.dur = dur; self.src = src
        self.edited = edited; self.muted = muted; self.solo = solo; self.gate = gate; self.gateSet = gateSet
    }

    private enum Key: String, CodingKey { case len, gates, notes, vel, dur, src, edited, muted, solo, gate, gateFrac, gateSet }

    /// Arrays are padded to MAXL as the web's `pad` does: a missing or null entry is the fill value
    /// (gate 0, no note, velocity .85, duration 0). v1's `gateFrac` reads as the gate.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func pad<T>(_ a: [T?]?, _ fill: T) -> [T] { (0..<MAXL).map { i in a.flatMap { i < $0.count ? $0[i] : nil } ?? fill } }
        len = c.lenientInt(.len) ?? 0
        gates = pad(c.lenientArray(.gates)?.map { $0.map { $0 != 0 ? 1 : 0 } }, 0)
        notes = pad(c.lenientArray(.notes)?.map { $0.map(Optional.some) }, nil)
        vel = pad(c.lenientArray(.vel), 0.85)
        dur = pad(c.lenientArray(.dur)?.map { $0.map(safeInt) }, 0)
        src = (try? c.decode(RhythmSource.self, forKey: .src)) ?? .random(prob: 50)
        edited = c.lenientBool(.edited)
        muted = c.lenientBool(.muted)
        solo = c.lenientBool(.solo)
        gate = c.lenientDouble(.gateFrac) ?? c.lenientDouble(.gate) ?? 0
        gateSet = c.lenientBool(.gateSet)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(len, forKey: .len); try c.encode(gates, forKey: .gates); try c.encode(notes, forKey: .notes)
        try c.encode(vel, forKey: .vel); try c.encode(dur, forKey: .dur); try c.encode(src, forKey: .src)
        try c.encode(edited, forKey: .edited); try c.encode(muted, forKey: .muted); try c.encode(solo, forKey: .solo)
        try c.encode(gate, forKey: .gate); try c.encode(gateSet, forKey: .gateSet)
    }
}

/// Globals and tracks in one object (the web's `snapshot()`); `kick` only in old documents.
public struct Snapshot: Codable, Equatable, Sendable {
    public var globals: SnapshotGlobals
    public var tracks: [TrackSnapshot]
    /// v1 documents with fewer lanes: false when their kick was switched off
    public var kick: Bool?

    public init(globals: SnapshotGlobals, tracks: [TrackSnapshot], kick: Bool? = nil) {
        self.globals = globals; self.tracks = tracks; self.kick = kick
    }

    private enum Key: String, CodingKey { case tracks, kick }

    public init(from decoder: Decoder) throws {
        globals = try SnapshotGlobals(from: decoder)
        let c = try decoder.container(keyedBy: Key.self)
        tracks = try c.decode([TrackSnapshot].self, forKey: .tracks)
        kick = try? c.decodeIfPresent(Bool.self, forKey: .kick)
    }

    public func encode(to encoder: Encoder) throws {
        try globals.encode(to: encoder)
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(tracks, forKey: .tracks)
        if let kick { try c.encode(kick, forKey: .kick) }
    }

    /// From web JSON (snapshot v1 or v2); nil if it is not one.
    public static func fromJSON(_ data: Data) -> Snapshot? {
        guard let s = try? JSONDecoder().decode(Snapshot.self, from: data), s.globals.v == 1 || s.globals.v == 2 else { return nil }
        return s
    }

    /// The web's JSON (keys sorted, so equal snapshots give equal bytes).
    public func json() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }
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

/* ------------------------------ writing ------------------------------ */

extension Track {
    public var snapshot: TrackSnapshot {
        TrackSnapshot(len: len, gates: gates.map { $0 ? 1 : 0 }, notes: notes.map { $0?.m }, vel: vel, dur: dur, src: src,
                      edited: edited, muted: muted, solo: solo, gate: gate, gateSet: gateSet)
    }
}

extension Session {
    /// nil before the first roll (snapshotGlobals)
    public func snapshotGlobals() -> SnapshotGlobals? {
        guard let ctx else { return nil }
        return SnapshotGlobals(scale: ctx.scale.key, rootPc: ctx.rootPc, steps: steps, bpm: bpm, rnd: rnd, micro: micro,
                               harmony: harmony.map(\.j))
    }

    /// snapshotTracks
    public func snapshotTracks() -> [TrackSnapshot] { tracks.map(\.snapshot) }

    /// nil before the first roll
    public func snapshot() -> Snapshot? {
        snapshotGlobals().map { Snapshot(globals: $0, tracks: snapshotTracks()) }
    }
}

/* -------------------------- lenient decoding -------------------------- */
// The web reads numbers with `+x` and flags with `!!x`; old documents have booleans where v2 has 0/1.

private enum Loose: Decodable {
    case num(Double), bool(Bool), null, other

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let d = try? c.decode(Double.self) { self = .num(d) }
        else { self = .other }
    }

    var number: Double? {
        switch self {
        case .num(let d): return d
        case .bool(let b): return b ? 1 : 0
        case .null, .other: return nil
        }
    }

    var truthy: Bool {
        switch self {
        case .num(let d): return d != 0 && !d.isNaN
        case .bool(let b): return b
        case .null: return false
        case .other: return true
        }
    }
}

/// Int(x) that cannot trap: truncated like `x | 0`, out-of-range values clamped, NaN 0
private func safeInt(_ x: Double) -> Int { x.isFinite ? Int(max(-1e9, min(1e9, x))) : 0 }

extension KeyedDecodingContainer {
    fileprivate func lenientDouble(_ key: Key) -> Double? { (try? decodeIfPresent(Loose.self, forKey: key))?.number }
    fileprivate func lenientInt(_ key: Key) -> Int? { lenientDouble(key).map(safeInt) }
    fileprivate func lenientBool(_ key: Key) -> Bool { (try? decodeIfPresent(Loose.self, forKey: key))?.truthy ?? false }
    /// numbers (booleans count as 0/1), nil where an entry is null; nil if there is no array
    fileprivate func lenientArray(_ key: Key) -> [Double?]? {
        (try? decodeIfPresent([Loose].self, forKey: key))?.map(\.number)
    }
}
