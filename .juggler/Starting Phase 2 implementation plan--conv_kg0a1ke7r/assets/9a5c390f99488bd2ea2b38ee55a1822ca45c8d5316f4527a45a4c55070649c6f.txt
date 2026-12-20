// The drum lanes (js/sequencer/drums.js). Every hit is the same note (DRUM_NOTE); the dice only
// decide the rhythm.
//
// feel: how likely a hit is on each 16th of a bar (0..1), the instrument's habits:
//   kick on the downbeats, snare and clap on the backbeat, hats on the 8ths, and so on.
// density: the dice pick a scale for the feel in this range, from sparse to busy.
// accent: how much the feel also shapes velocity (strong positions hit harder).
// gf: gate range (how much of a step the hit lasts, mostly for the open hat and MIDI).

/// C3 (this app counts C4 = MIDI 60)
public let DRUM_NOTE = 48.0
let DRUM_PITCH = Pitch(m: DRUM_NOTE, d: nil)

public struct Drum: LaneDef {
    public let key: String
    public let name: String
    public let tag: String
    public let density: (Double, Double)
    public let accent: Double
    public let hold: Int
    public let maxDur: Int
    public let longP: Double
    public let shortP: Double
    public let gf: (Double, Double)
    public let feel: [Double]
}

//                           1    e    &    a    2    e    &    a    3    e    &    a    4    e    &    a
private let KICK: [Double] = [1, 0, 0.1, 0.15, 0.5, 0, 0.2, 0.1, 0.9, 0, 0.35, 0.1, 0.5, 0.05, 0.2, 0.15]
private let SNARE: [Double] = [0, 0, 0.05, 0, 0.95, 0.05, 0.05, 0.15, 0, 0.1, 0.05, 0.05, 0.95, 0.1, 0.15, 0.25]
private let TOM: [Double] = [0, 0, 0, 0.05, 0, 0, 0.1, 0.1, 0, 0.05, 0.1, 0.15, 0.2, 0.4, 0.45, 0.5]
private let RIM: [Double] = [0.1, 0, 0, 0.6, 0, 0.15, 0.5, 0, 0, 0.2, 0.6, 0, 0.1, 0.5, 0, 0.2]
private let CLAP: [Double] = [0, 0, 0, 0, 0.7, 0, 0, 0.05, 0, 0, 0, 0.1, 0.95, 0, 0.05, 0.15]
private let CLOSED_HATS: [Double] = [0.9, 0.3, 0.9, 0.3, 0.9, 0.3, 0.9, 0.3, 0.9, 0.3, 0.9, 0.3, 0.9, 0.3, 0.9, 0.35]
private let OPEN_HATS: [Double] = [0, 0, 0.8, 0, 0, 0, 0.8, 0, 0, 0, 0.8, 0, 0, 0, 0.8, 0.1]
private let RIDES: [Double] = [0.9, 0, 0.45, 0, 0.9, 0, 0.45, 0.1, 0.9, 0, 0.45, 0, 0.9, 0, 0.45, 0.1]

public let DRUMS: [Drum] = [
    Drum(key: "kick", name: "Kick", tag: "low drum", density: (0.75, 1.15), accent: 0.5, hold: 1, maxDur: 1, longP: 0, shortP: 0, gf: (0.5, 0.8), feel: KICK),
    Drum(key: "snare", name: "Snare", tag: "backbeat", density: (0.8, 1.1), accent: 0.6, hold: 1, maxDur: 1, longP: 0, shortP: 0, gf: (0.5, 0.8), feel: SNARE),
    Drum(key: "tom", name: "Tom", tag: "fills", density: (0.4, 1), accent: 0.4, hold: 1, maxDur: 2, longP: 0.2, shortP: 0, gf: (0.5, 0.9), feel: TOM),
    Drum(key: "rim", name: "Rim", tag: "syncopation", density: (0.5, 1), accent: 0.3, hold: 1, maxDur: 1, longP: 0, shortP: 0, gf: (0.3, 0.6), feel: RIM),
    Drum(key: "clap", name: "Clap", tag: "backbeat", density: (0.6, 1), accent: 0.5, hold: 1, maxDur: 1, longP: 0, shortP: 0, gf: (0.5, 0.8), feel: CLAP),
    Drum(key: "closedHats", name: "Closed Hats", tag: "8ths and 16ths", density: (0.5, 1.1), accent: 0.45, hold: 1, maxDur: 1, longP: 0, shortP: 0, gf: (0.3, 0.6), feel: CLOSED_HATS),
    Drum(key: "openHats", name: "Open Hats", tag: "off-beats", density: (0.45, 1), accent: 0.3, hold: 2, maxDur: 2, longP: 0.3, shortP: 0.5, gf: (0.5, 0.9), feel: OPEN_HATS),
    Drum(key: "rides", name: "Rides", tag: "pulse", density: (0.6, 1.1), accent: 0.4, hold: 2, maxDur: 4, longP: 0.3, shortP: 0.4, gf: (0.6, 1), feel: RIDES),
]

func drumVel(_ D: Drum, _ i: Int, _ dice: Dice) -> Double {
    clamp(0.6 + D.accent * D.feel[i % 16] + dice.rand(-0.05, 0.05), 0.35, 1)
}

/// 1 in 4 rolls a drum lane like a melody lane (world rhythm or random, by the Rhythm source
/// slider); otherwise it follows the instrument's feel.
private let FEEL_SHARE = 0.75

/// Gates for all MAXL steps. A feel pattern is one bar repeated, with a fresh last beat on every 4th
/// bar as a small fill. At least one hit falls inside the lane length L.
func makeDrumRhythm(_ D: Drum, _ L: Int, _ pRandom: Double, _ used: inout Set<String>, _ dice: Dice) -> (gates: [Bool], src: RhythmSource) {
    if dice.random() >= FEEL_SHARE { return makeRhythm(L, pRandom, &used, dice) }
    let dens = dice.rand(D.density.0, D.density.1)
    let hit = { (i: Int) -> Bool in dice.random() < clamp(D.feel[i % 16] * dens, 0, 1) }
    let bar = (0..<16).map(hit)
    let fill = (0..<4).map { hit(12 + $0) }
    var gates = (0..<MAXL).map { (i: Int) -> Bool in
        let isFill = (i / 16) % 4 == 3 && i % 16 >= 12
        return isFill ? fill[i % 16 - 12] : bar[i % 16]
    }
    if !gates[0..<L].contains(true) {                       // never an empty lane: its strongest step
        let best = D.feel.firstIndex(of: D.feel.max()!)!
        for i in stride(from: best % L, to: MAXL, by: 16) { gates[i] = true }
    }
    return (gates, .drum(name: D.key, density: Int(jsRound(dens * 100))))
}
