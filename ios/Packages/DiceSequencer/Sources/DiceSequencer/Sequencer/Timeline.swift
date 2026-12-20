// Pattern and lane lengths, the track, and the pure track queries built on them (js/sequencer/timeline.js).
//
// The pattern (MASTERS) sets the chord bars and restarts every lane when it ends. Each lane loops on
// its own length (MINL..MAXL) inside it. Lanes store MAXL steps, so shortening a lane and
// lengthening it again brings the same steps back.

public let MASTERS = [16, 32, 64, 128]
public let MINL = 3
public let MAXL = 64

public func barsOf(_ M: Int) -> Int { (M + 15) / 16 }
public func chordAt(_ harmony: [Chord], _ g: Int) -> Chord { harmony[(g / 16) % harmony.count] }

/// A note: its pitch and, for melody lanes, the scale degree it is (drums have none).
public struct Pitch: Hashable, Sendable {
    public let m: Double
    public let d: Degree?
}

/// Where a lane's rhythm came from.
public enum RhythmSource: Hashable, Sendable {
    case world(name: String, origin: String)
    case random(prob: Int)
    /// a drum lane's own feel; density in percent
    case drum(name: String, density: Int)

    var worldName: String? { if case .world(let name, _) = self { return name } else { return nil } }
}

public struct Track: Sendable {
    /// lane length in steps, MINL...MAXL
    public var len: Int
    /// MAXL entries each, so a lane can grow back over its hidden steps
    public var gates: [Bool]
    public var notes: [Pitch?]
    public var vel: [Double]
    public var dur: [Int]
    public var src: RhythmSource
    public var edited = false
    public var muted = false
    public var solo = false
    /// fraction of each note that sounds
    public var gate: Double
    public var gateSet = false
}

/// pattern positions where lane step i is heard (a step past the pattern end is judged where it sits)
public func occ(_ i: Int, _ L: Int, _ M: Int) -> [Int] {
    let out = Array(stride(from: i, to: M, by: L))
    return out.isEmpty ? [i] : out
}

public func isNote(_ tr: Track, _ i: Int) -> Bool { tr.gates[i] && tr.notes[i] != nil }

/// steps from note i to the next note in the lane's own loop
public func gapIn(_ tr: Track, _ i: Int) -> Int {
    let L = tr.len
    for d in stride(from: 1, to: L, by: 1) where isNote(tr, (i + d) % L) { return d }
    return L
}

/// steps from pattern step g to this lane's next note while playing (the lane restarts at the pattern end)
public func gapAhead(_ tr: Track, _ g: Int, _ M: Int) -> Int {
    for d in stride(from: 1, through: M, by: 1) where isNote(tr, ((g + d) % M) % tr.len) { return d }
    return M
}

/// a note never outlasts the gap to the next one, so lanes stay monophonic (as Coypu's asSeq does)
public func effDur(_ tr: Track, _ i: Int) -> Int { max(1, min(tr.dur[i] > 0 ? tr.dur[i] : 1, gapIn(tr, i))) }

/// for each step: the note holding it (-1 if none), and whether it is the note's last step
public func coverage(_ tr: Track) -> (owner: [Int], end: [Bool]) {
    let L = tr.len
    var owner = Array(repeating: -1, count: L), end = Array(repeating: false, count: L)
    for i in 0..<L where isNote(tr, i) {
        let d = effDur(tr, i)
        for s in stride(from: 1, to: d, by: 1) {
            let j = (i + s) % L
            owner[j] = i
            end[j] = s == d - 1
        }
    }
    return (owner, end)
}

/// note under step i: itself, the note holding it, or -1
public func ownerOf(_ tr: Track, _ i: Int) -> Int { isNote(tr, i) ? i : coverage(tr).owner[i] }

/// length of note `own` when dragged to step j: up to j going forward (across the loop end too),
/// the most it can have when dragged past the next note, one step when dragged back before it
public func dragDur(_ tr: Track, _ own: Int, _ j: Int) -> Int {
    let L = tr.len, gap = gapIn(tr, own), f = (j - own + L) % L
    if f < gap { return f + 1 }
    return j > own ? gap : 1
}
