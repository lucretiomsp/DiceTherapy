import Foundation

// The synth lanes (js/sequencer/roles.js). Index k is used everywhere: track k, voice k, MIDI channel k.
// Lanes are generated in this order, so a lane can only listen to lanes before it.
//
// role: .bass anchors bars on the chord root and prefers octaves and fifths; .mid tolerates repeated
//   notes; every other role moves like a melody (steps, leap recovery).
// tag: the short register text on the lane.
// fit: the lanes this one must sound good against. Lane 0 is heard as held (the bass carries under
//   everything), the others where their notes start.
// hold: notes usually last until the next one, up to this many steps; maxDur, longP: occasional long
// notes, likelier on strong beats; shortP: chance of a single step; gf: gate range

/// What melody and drum lanes have in common: how long their notes are.
public protocol LaneDef: Sendable {
    var key: String { get }
    var name: String { get }
    var tag: String { get }
    var hold: Int { get }
    var maxDur: Int { get }
    var longP: Double { get }
    var shortP: Double { get }
    var gf: (Double, Double) { get }
}

public enum RoleKind: String, Sendable {
    case bass, mid, lead, bell, acid, pluck, pad, organ
}

public struct Fit: Sendable {
    public let lane: Int
    public let strength: Double
    public let avoidUnison: Bool
}

public struct Role: LaneDef {
    public let key: String
    public let name: String
    public let role: RoleKind
    public let tag: String
    public let lo: Double
    public let hi: Double
    /// register centre (the bass centres on the chord root instead)
    public let center: Double?
    public let spread: Double
    public let tau: Double
    public let hold: Int
    public let maxDur: Int
    public let longP: Double
    public let shortP: Double
    public let gf: (Double, Double)
    public let fit: [Fit]
}

private func fits(_ f: [(Int, Double, Bool)]) -> [Fit] { f.map { Fit(lane: $0.0, strength: $0.1, avoidUnison: $0.2) } }

public let ROLE: [Role] = [
    Role(key: "saw", name: "Saw", role: .bass, tag: "bass", lo: 24, hi: 48, center: nil, spread: 10, tau: 1.45,
         hold: 2, maxDur: 4, longP: 0.15, shortP: 0.35, gf: (0.55, 0.9), fit: []),
    Role(key: "square", name: "Square", role: .mid, tag: "mid", lo: 48, hi: 70, center: 59, spread: 7, tau: 1.2,
         hold: 2, maxDur: 4, longP: 0.2, shortP: 0.3, gf: (0.45, 0.85), fit: fits([(0, 1.3, false)])),
    Role(key: "tri", name: "Tri", role: .lead, tag: "lead", lo: 62, hi: 86, center: 73, spread: 8, tau: 1.15,
         hold: 3, maxDur: 8, longP: 0.35, shortP: 0.15, gf: (0.6, 0.95), fit: fits([(0, 1.3, false), (1, 1.1, true)])),
    // a sparkle line above the lead: short gates, the bell's own decay gives it length
    Role(key: "bell", name: "Bell", role: .bell, tag: "sparkle", lo: 72, hi: 96, center: 84, spread: 7, tau: 1.3,
         hold: 1, maxDur: 6, longP: 0.25, shortP: 0.5, gf: (0.3, 0.7), fit: fits([(0, 1.3, false), (1, 0.8, false), (2, 1.1, true)])),
    // a squelchy line just above the bass: short, busy, off the bass's notes
    Role(key: "acid", name: "Acid", role: .acid, tag: "low line", lo: 36, hi: 60, center: 47, spread: 7, tau: 1.3,
         hold: 1, maxDur: 3, longP: 0.1, shortP: 0.6, gf: (0.35, 0.7), fit: fits([(0, 1.3, true)])),
    // staccato figures in the middle, kept off the square and the acid
    Role(key: "pluck", name: "Pluck", role: .pluck, tag: "figures", lo: 55, hi: 79, center: 67, spread: 7, tau: 1.25,
         hold: 1, maxDur: 3, longP: 0.1, shortP: 0.6, gf: (0.3, 0.6), fit: fits([(0, 1.3, false), (1, 1, true), (4, 0.8, true)])),
    // long, soft notes: the harmony's glue
    Role(key: "pad", name: "Pad", role: .pad, tag: "sustain", lo: 50, hi: 74, center: 62, spread: 6, tau: 1.2,
         hold: 6, maxDur: 12, longP: 0.5, shortP: 0.05, gf: (0.85, 1), fit: fits([(0, 1.3, false), (1, 1.1, true)])),
    // a counter-line between square and tri
    Role(key: "organ", name: "Organ", role: .organ, tag: "counter", lo: 60, hi: 84, center: 71, spread: 7, tau: 1.2,
         hold: 2, maxDur: 6, longP: 0.3, shortP: 0.25, gf: (0.6, 0.95), fit: fits([(0, 1.3, false), (1, 0.9, false), (2, 1.1, true), (6, 0.9, true)])),
]

/// Metric weight of each 16th in a bar
public let BEAT: [Double] = [1, 0.2, 0.45, 0.25, 0.75, 0.2, 0.45, 0.25, 0.9, 0.2, 0.45, 0.25, 0.75, 0.2, 0.45, 0.25]

public func roundGate(_ x: Double) -> Double { clamp(jsRound(x * 20) / 20, 0.25, 1) }

func randGate(_ R: LaneDef, _ dice: Dice) -> Double { roundGate(dice.rand(R.gf.0, R.gf.1)) }

func genDur(_ R: LaneDef, _ step: Int, _ gap: Int, _ dice: Dice) -> Int {
    let cap = min(gap, R.maxDur)
    var d = min(gap, R.hold)
    if cap > d && dice.random() < R.longP * (0.4 + BEAT[step % 16]) {
        d += 1 + floorInt(dice.random() * Double(cap - d))
    } else if d > 1 && dice.random() < R.shortP {
        d = 1
    }
    return d
}
