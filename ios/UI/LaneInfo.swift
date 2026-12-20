import DiceSequencer
import Foundation

/// What a lane view shows, as plain values: built from the session after every change, so a lane whose
/// data did not change is not drawn again (LaneRow is Equatable). As lanes-view.js updateLane.
struct LaneInfo: Equatable, Identifiable {
    enum CellKind: Equatable { case off, note, hold, holdEnd }

    struct Cell: Equatable {
        var kind: CellKind
        /// note name (melody notes only)
        var name = ""
        /// cents from 12-TET (Partch notes), 0 otherwise
        var cents = 0
        /// past the pattern end: not played
        var out = false
        /// the step's note: itself, the note holding it, or -1
        var owner = -1
        /// a note's length in steps (effDur)
        var dur = 1
    }

    let id: Int
    var isDrum: Bool
    var name: String
    var key: String
    /// "bass · MIDI 24-48", "kick · C3"
    var range: String
    var len: Int
    /// pattern length
    var steps: Int
    var cells: [Cell]
    var muted: Bool
    var solo: Bool
    var audible: Bool
    var gate: Double
    var sourceTag: String
    var sourceText: String
    var sourceNote: String

    /// MIDI channel, 1-based (lane k goes out on channel k + 1)
    var channel: Int { id + 1 }

    init(session s: Session, lane k: Int) {
        let tr = s.tracks[k], lane = LANES[k], drum = DiceSequencer.isDrum(k), M = s.steps
        id = k
        isDrum = drum
        name = lane.def.name
        key = lane.def.key
        switch lane {
        case .drum(let D): range = "\(D.tag) · C3"
        case .synth(let R): range = "\(R.tag) · MIDI \(Int(R.lo))-\(Int(R.hi))"
        }
        len = tr.len
        steps = M
        let cov = coverage(tr)
        cells = (0..<tr.len).map { i in
            if isNote(tr, i) {
                var c = Cell(kind: .note, out: i >= M, owner: i, dur: effDur(tr, i))
                if !drum, let n = tr.notes[i], let d = n.d {
                    c.name = noteName(n.m, d.sp)
                    c.cents = Int(d.sp.cents)
                }
                return c
            }
            let own = cov.owner[i]
            if own >= 0 { return Cell(kind: cov.end[i] ? .holdEnd : .hold, out: i >= M, owner: own) }
            return Cell(kind: .off, out: i >= M)
        }
        muted = tr.muted
        solo = tr.solo
        audible = s.isAudible(k)
        gate = tr.gate
        let edited = tr.edited ? " · edited" : ""
        switch tr.src {
        case let .world(name, origin):
            sourceTag = "world"; sourceText = "\(tr.len) \(name)"; sourceNote = " · \(origin)\(edited)"
        case let .drum(name, density):
            sourceTag = "feel"; sourceText = "\(tr.len) \(name) pattern"; sourceNote = " · density \(density)%\(edited)"
        case let .random(prob):
            sourceTag = "random"; sourceText = "\(tr.len) randomTrigsWithProbability: \(prob)"; sourceNote = edited
        }
    }

    /// VoiceOver text for step i, as the web's aria-labels.
    func label(_ i: Int) -> String {
        let c = cells[i], out = c.out ? " (past the pattern end, not played)" : ""
        let noteName = { (j: Int) in isDrum ? "hit" : cells[j].name }
        switch c.kind {
        case .note:
            let d = c.dur
            return "\(name) step \(i + 1): \(noteName(i)), \(d) step\(d > 1 ? "s" : "")\(out)"
        case .hold, .holdEnd:
            return "\(name) step \(i + 1): \(c.owner >= 0 ? noteName(c.owner) : "") held\(out)"
        case .off:
            return "\(name) step \(i + 1): off\(out)"
        }
    }
}
