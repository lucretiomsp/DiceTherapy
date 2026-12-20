// Exporter: the session as a Coypu (Pharo) script (js/export/coypu.js). The golden tests compare the
// text with the web's, character for character.

import Foundation

/// A number as JavaScript's String() writes it: no ".0" on whole numbers.
func jsNumberString(_ x: Double) -> String {
    if x == x.rounded(), abs(x) < 1e15 { return String(Int(x)) }
    return "\(x)"
}

private func fmtNote(_ m: Double) -> String {
    near(m, jsRound(m)) ? jsNumberString(jsRound(m)) : jsNumberString(jsRound(m * 100) / 100)
}

private func fmtNum(_ x: Double) -> String { jsNumberString(jsRound(x * 100) / 100) }

/// Notes of a lane over `span` steps as Coypu plays them: one entry per trig, with its length cut at
/// the next trig. Coypu loops each sequencer on its own size with no pattern restart, so a lane whose
/// length does not divide the pattern is written out over the whole pattern.
private func laneEvents(_ tr: Track, _ span: Int) -> [(g: Int, m: Double, d: Int)] {
    var ev: [(g: Int, m: Double, d: Int)] = []
    for g in 0..<span {
        let i = g % tr.len
        if isNote(tr, i) { ev.append((g, tr.notes[i]!.m, min(tr.dur[i] > 0 ? tr.dur[i] : 1, gapAhead(tr, g, span)))) }
    }
    return ev
}

/// The session as a Coypu script; nil before the first roll.
public func coypuCode(_ session: Session) -> String? {
    guard let ctx = session.ctx else { return nil }
    let M = session.steps, bpm = jsNumberString(session.bpm)
    var L: [String] = []
    L.append("\"Scale Dice: \(asciiName(pcName(ctx.root))) \(ctx.scale.key) (Scale.\(ctx.scale.key)), \(bpm) bpm, \(M)-step pattern. Rename the track keys to your instruments. durations: are in steps, gateTimes: is the share of each duration that sounds.\"")
    L.append("p := Performance uniqueInstance.")
    L.append("p freq: \(bpm) bpm.")
    for (k, tr) in session.tracks.enumerated() {
        let n = tr.len, fits = M % n == 0, span = fits ? n : M, key = LANES[k].def.key
        let ev = laneEvents(tr, span)
        if ev.isEmpty { L.append("\"\(key): no notes\""); continue }
        let gates = (0..<span).map { isNote(tr, $0 % n) ? "1" : "0" }
        let rhythm: String
        if fits, case .world(let name, _) = tr.src, !tr.edited {
            rhythm = "\(n) \(name)"
        } else {
            rhythm = "#(\(gates.joined(separator: " "))) asSeq"
        }
        let why = fits ? "" : " \"\(n) steps written out to \(M), so it restarts with the pattern\""
        let muted = tr.muted ? "\"muted\" " : ""
        if isDrum(k) { L.append("\(muted)\(rhythm) to: #\(key).\(why)"); continue }   // drums: triggers only
        let durs = ev.map { String($0.d) }.joined(separator: " "), notes = ev.map { fmtNote($0.m) }.joined(separator: " ")
        L.append("\(muted)((\(rhythm) durations: #(\(durs))) gateTimes: \(fmtNum(tr.gate))) notes: #(\(notes)) to: #\(key).\(why)")
    }
    L.append("p playFor: 16 bars.")
    return L.joined(separator: "\n")
}
