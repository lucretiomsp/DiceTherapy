import Foundation

// Chords and progressions, as js/theory/chords.js.

public struct Chord: Hashable, Sendable {
    /// degree index (into ctx.asc) of the root
    public let j: Int
    /// root in semitones above the scale root
    public let r: Double
    /// third and fifth above the root, in semitones (nil when the scale has none)
    public let iv3: Double?
    public let iv5: Double?
    /// degrees that count as chord tones
    public let tones: Set<Int>
}

/// The chord on degree j of the scale: root, third and fifth (the most consonant ones in
/// non-heptatonic scales), and the set of degrees that count as chord tones.
public func chordOn(_ ctx: ScaleContext, _ j: Int) -> Chord {
    let P = ctx.asc, n = P.count, r = P[j]
    var t: Int?, f: Int?
    if n == 7 {
        t = (j + 2) % 7; f = (j + 4) % 7
    } else {
        var wt = 0.0, wf = 0.0
        for k in 0..<n where k != j {
            let iv = mod12(P[k] - r), c = cons(iv)
            if iv > 2.6 && iv < 4.6 && c > wt { wt = c; t = k }
            if iv > 5.9 && iv < 8.1 && c > wf { wf = c; f = k }
        }
    }
    let ivOf = { (k: Int?) -> Double? in k.map { mod12(P[$0] - r) } }
    var tones: Set<Int> = [j]
    for k in [t, f] { if let k, cons(ivOf(k)!) >= 0.3 { tones.insert(k) } }
    return Chord(j: j, r: r, iv3: ivOf(t), iv5: ivOf(f), tones: tones)
}

public func chordLabel(_ ctx: ScaleContext, _ ch: Chord) -> String {
    let sp = ctx.degs[ch.j].sp, name = pcName(sp)
    if ctx.scale.ppo == 43 {
        return name + (sp.cents != 0 ? "\(sp.cents > 0 ? "+" : "−")\(Int(abs(sp.cents)))¢" : "")
    }
    if ctx.scale.ppo != 12 { return name }
    let a = ch.iv3, b = ch.iv5
    if a == 3 { return name + (b == 6 ? "°" : "m") }
    if a == 4 { return name + (b == 8 ? "+" : "") }
    if a == 2 { return name + "sus2" }
    if a == 5 { return name + "sus4" }
    return name + (b == 7 ? "5" : "")
}

/// A progression as text: repeats are folded ("Am ▸ F ×2").
public func harmonyText(_ ctx: ScaleContext, _ h: [Chord]) -> String {
    let labels = h.map { chordLabel(ctx, $0) }, n = labels.count
    if n == 1 { return labels[0] }
    if h.allSatisfy({ $0.j == h[0].j }) { return "\(labels[0]) \(n == 2 ? "both bars" : "all bars")" }
    for P in [2, 4] where P < n && n % P == 0 && h.indices.allSatisfy({ h[$0].j == h[$0 % P].j }) {
        return "\(labels[0..<P].joined(separator: " ▸ ")) ×\(n / P)"
    }
    return labels.joined(separator: " ▸ ")
}

/// Root motion preference from the tonic: IV, V, bVII, bVI, vi, bIII...
private let MOTION: [(Double, Double)] = [(5, 1), (7, 0.9), (10, 0.8), (8, 0.75), (9, 0.6), (3, 0.6), (2, 0.45), (1, 0.4), (4, 0.35), (11, 0.15), (6, 0.08)]

private func motionW(_ iv: Double) -> Double {
    var b = 0.05
    for (a, w) in MOTION {
        var d = abs(iv - a)
        d = min(d, 12 - d)
        b = max(b, w * exp(-d * d * 4))
    }
    return b
}

private func pickChordDegree(_ ctx: ScaleContext, _ dice: Dice) -> Int {
    let idx = Array(ctx.asc.indices)
    let t0 = ctx.asc[ctx.tonic]
    let ws = ctx.asc.enumerated().map { j, s -> Double in
        if j == ctx.tonic { return 0 }
        let ch = chordOn(ctx, j)
        let q5 = ch.iv5.map(cons) ?? 0.15
        let q3 = ch.iv3.map { 0.55 + 0.45 * cons($0) } ?? 0.5
        return motionW(mod12(s - t0)) * q5 * q3
    }
    return dice.wpick(idx, ws)!
}

/// One chord per bar. Up to 4 bars the progression is new; 8 bars repeat it, sometimes with a
/// different last bar as a turnaround.
public func makeHarmony(_ ctx: ScaleContext, _ bars: Int, _ dice: Dice) -> [Chord] {
    let T = chordOn(ctx, ctx.tonic)
    if bars <= 1 { return [T] }
    let P = min(bars, 4)
    var phrase = [T]
    while phrase.count < P {
        phrase.append(dice.random() < (P == 2 ? 0.3 : 0.15) ? T : chordOn(ctx, pickChordDegree(ctx, dice)))
    }
    var h = (0..<bars).map { phrase[$0 % P] }
    if bars > P && dice.random() < 0.5 { h[bars - 1] = chordOn(ctx, pickChordDegree(ctx, dice)) }
    return h
}
