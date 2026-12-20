import Foundation

// Melody lanes: which note each hit plays (js/sequencer/melody.js).

/// The pitches of the scale context inside [lo, hi], sorted, each with its scale degree.
public func poolFor(_ ctx: ScaleContext, _ lo: Double, _ hi: Double) -> [Pitch] {
    var out: [Pitch] = []
    for o in 0...10 {
        for d in ctx.degs {
            let m = Double(12 * o + ctx.rootPc) + d.s
            if m >= lo - 1e-6 && m <= hi + 1e-6 { out.append(Pitch(m: m, d: d)) }
        }
    }
    return out.stableSorted { $0.m < $1.m }
}

/// Scale steps between two pitches, honouring ascending/descending forms
private func stepsBetween(_ pool: [Pitch], _ a: Double, _ b: Double) -> Int {
    if near(a, b) { return 0 }
    let lo = min(a, b), hi = max(a, b), up = b > a
    var n = 1
    for q in pool where q.m > lo + 1e-6 && q.m < hi - 1e-6 && (up ? q.d!.asc : q.d!.desc) { n += 1 }
    return n
}

private func melodic(_ p: Pitch, _ prev: Pitch, _ role: RoleKind, _ lastLeap: Double, _ pool: [Pitch]) -> Double {
    let L = p.m - prev.m, A = abs(L), n = stepsBetween(pool, prev.m, p.m)
    if role == .bass {
        if n == 0 { return 1 }
        if abs(A - 12) < 0.3 { return 0.9 }
        if abs(A - 7) < 0.3 || abs(A - 5) < 0.3 { return 0.75 }
        if n == 1 { return 0.6 }
        return 0.5 * exp(-A / 7)
    }
    var w = n == 0 ? (role == .mid ? 0.6 : 0.42) : n == 1 ? 1 : n == 2 ? 0.75 : n == 3 ? 0.5 : 0.36 * exp(-Double(n - 4) / 2.2)
    if abs(A - 12) < 0.3 { w = max(w, 0.3) }
    if abs(lastLeap) > 4.5 && n > 0 {                       // leap recovery
        if jsSign(L) == -jsSign(lastLeap) {
            if n <= 2 { w *= 1.6 }
        } else {
            w *= 0.55
        }
    }
    return w
}

/// What each lane plays at each pattern position, following its own loop: at[lane][g].
public struct VoiceRefs: Sendable {
    public let at: [[Double?]]

    func at(_ lane: Int, _ g: Int) -> Double? {
        guard at.indices.contains(lane), at[lane].indices.contains(g) else { return nil }
        return at[lane][g]
    }
}

/// The note being chosen: where it is heard and what is around it.
struct NoteContext {
    /// the pattern positions where this step is heard
    var occ: [Int]
    var prev: Pitch?
    var lastLeap: Double = 0
    /// how many times prev has repeated; 0 when unknown (counts as 1)
    var run: Int = 0
    /// the lane's first note, when this is its last: lead back into the loop
    var next: Pitch?
    var isFirst: Bool
    var refs: VoiceRefs
}

/// o.occ: the pattern positions where this step is heard. With lanes shorter than the pattern a step
/// comes back over several chords, so the vertical fit (chord, metric strength, the lanes in the role's
/// `fit`) is a geometric mean over all of them: one bad clash pulls a note down.
func noteWeights(_ k: Int, _ pool: [Pitch], _ o: NoteContext, _ harmony: [Chord], _ ctx: ScaleContext) -> [Double] {
    let R = ROLE[k]
    struct Heard { let root: Double; let tones: Set<Int>; let e: Double; let at: [Double?] }
    let per = o.occ.map { g -> Heard in
        let chord = chordAt(harmony, g), s = BEAT[g % 16]
        var e = R.role == .bass ? 0.8 + 2.4 * s : 0.5 + 1.8 * s
        if o.isFirst { e = max(e, R.role == .bass ? 2.6 : 1.6) }
        return Heard(root: Double(ctx.rootPc) + chord.r, tones: chord.tones, e: e, at: R.fit.map { o.refs.at($0.lane, g) })
    }
    let chord0 = chordAt(harmony, o.occ[0])
    var center = R.center ?? 0
    if R.role == .bass {
        let low = pool.first { $0.d!.ai == chord0.j }
        center = (low?.m ?? R.lo + 5) + 5
    }
    let run = o.run == 0 ? 1 : o.run
    return pool.map { p in
        let d = p.d!
        if let prev = o.prev {
            let L = p.m - prev.m
            if (L > 1e-6 && !d.asc) || (L < -1e-6 && !d.desc) { return 0 }
        } else if !d.asc {
            return 0
        }
        var lw = 0.0
        for q in per {
            var h = cons(p.m - q.root)
            if q.tones.contains(d.ai) { h += (1 - h) * 0.45 }
            var v = pow(h, q.e)
            for (n, f) in R.fit.enumerated() {                // against the lanes below
                guard let r = q.at[n] else { continue }
                v *= pow(cons(p.m - r), f.strength)
                if f.avoidUnison && near(p.m, r) { v *= 0.25 }
            }
            lw += log(v + 1e-12)
        }
        var w = exp(lw / Double(per.count))
        if let prev = o.prev {
            w *= melodic(p, prev, R.role, o.lastLeap, pool)
            if near(p.m, prev.m) { w *= R.role == .bass ? pow(0.8, Double(max(0, run - 1))) : pow(0.5, Double(run)) }
        }
        if let next = o.next { w *= 0.45 + 0.55 * melodic(next, p, R.role, 0, pool) }   // lead back into the loop
        let z = (p.m - center) / R.spread
        return w * exp(-z * z)
    }
}

/// Only lanes some role listens to are worked out.
private let LISTENED = Set(ROLE.flatMap { $0.fit.map(\.lane) })

/// The bass (lane 0) is held between notes; the other lanes count only where a note starts.
/// Positions past the pattern end are filled too, for lane steps the pattern never reaches.
public func voiceRefs(_ tracks: [Track], _ steps: Int) -> VoiceRefs {
    let G = max(steps, MAXL)
    let at = tracks.enumerated().map { k, tr -> [Double?] in
        var a = [Double?](repeating: nil, count: G)
        if !LISTENED.contains(k) { return a }
        let L = tr.len
        if k == 0 {
            var held = [Double?](repeating: nil, count: L)
            var last: Double?
            for i in 0..<L where isNote(tr, i) { last = tr.notes[i]!.m }   // the loop's last note carries into its start
            for i in 0..<L {
                if isNote(tr, i) { last = tr.notes[i]!.m }
                held[i] = last
            }
            for g in 0..<G { a[g] = held[g % L] }
        } else {
            for g in 0..<G where isNote(tr, g % L) { a[g] = tr.notes[g % L]!.m }
        }
        return a
    }
    return VoiceRefs(at: at)
}

/// Notes, velocities and durations for steps 0..len-1 of lane k in an M-step pattern; steps past its
/// length are cleared and get notes when the lane grows over them.
func genNotes(_ k: Int, _ tr: inout Track, _ ctx: ScaleContext, _ harmony: [Chord], _ rf: VoiceRefs, _ M: Int, _ dice: Dice) {
    let R = ROLE[k], L = tr.len, pool = poolFor(ctx, R.lo, R.hi)
    tr.notes = [Pitch?](repeating: nil, count: MAXL)
    let hits = (0..<L).filter { tr.gates[$0] }
    var prev: Pitch?, lastLeap = 0.0, first: Pitch?, run = 0
    for (h, step) in hits.enumerated() {
        let oc = occ(step, L, M)
        let newBar = h == 0 || hits[h - 1] / 16 != step / 16
        var c: Pitch?
        if R.role == .bass && newBar && dice.random() < 0.85 {           // anchor each bar on the chord root...
            let js = Set(oc.map { chordAt(harmony, $0).j })
            if js.count == 1 {                                            // ...when it meets the same chord every time
                let j = oc.isEmpty ? 0 : chordAt(harmony, oc[0]).j
                let roots = pool.filter { $0.d!.ai == j }
                if !roots.isEmpty { c = roots.count > 1 && dice.random() < 0.2 ? roots[1] : roots[0] }
            }
        }
        if c == nil {
            let isLast = h == hits.count - 1 && hits.count > 2
            let o = NoteContext(occ: oc, prev: prev, lastLeap: lastLeap, run: run, next: isLast ? first : nil, isFirst: h == 0, refs: rf)
            c = dice.wpick(pool, noteWeights(k, pool, o, harmony, ctx).map { pow($0, R.tau) })
        }
        guard let c else { continue }                                     // only with an empty pool
        if let prev { lastLeap = c.m - prev.m }
        run = prev.map { near(c.m, $0.m) } == true ? run + 1 : 1
        prev = c
        if first == nil { first = c }
        tr.notes[step] = c
        tr.vel[step] = clamp(0.7 + 0.3 * BEAT[step % 16] + dice.rand(-0.06, 0.06), 0.45, 1)
    }
    for step in hits { tr.dur[step] = genDur(R, step, gapIn(tr, step), dice) }
}
