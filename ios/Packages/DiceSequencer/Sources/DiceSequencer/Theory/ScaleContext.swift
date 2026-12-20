import Foundation

// The scale context: a scale on a root, with its degrees in semitones, their spelling and the tonic.
// As js/theory/scale-context.js.

public struct Degree: Hashable, Sendable {
    /// semitones above the root
    public let s: Double
    public let sp: Spelling
    /// used going up / going down
    public let asc: Bool
    public let desc: Bool
    /// index in the ascending form, -1 for a note only the descending form has
    public let ai: Int
    /// step of the tuning
    public let step: Int
}

public struct ScaleContext: Sendable {
    public let scale: Scale
    public let rootPc: Int
    public let root: Spelling
    /// ascending degrees in semitones
    public let asc: [Double]
    public let degs: [Degree]
    /// index into asc of the degree the music centres on
    public let tonic: Int
}

public func buildCtx(_ scale: Scale, _ rootPc: Int) -> ScaleContext {
    let T = TUNING[scale.ppo]!.semis
    let asc = scale.deg.map { T[$0] }
    let desc = scale.desc.map { $0.map { T[$0] } }
    let major = asc.contains { abs($0 - 4) < 0.05 }
    var cands = ROOTS[rootPc]
    if (rootPc == 1 || rootPc == 8) && major { cands.reverse() }

    typealias Best = (root: Spelling, a: [Spelling], d: [Spelling]?, cost: Double)
    func tryMode(_ strict: Bool) -> Best {
        var best: Best?
        for (L, acc) in cands {
            let root = Spelling(L: L, acc: acc)
            let a = spellList(asc, rootPc, root, scale.ppo, strict)
            let d = desc.map { spellList($0, rootPc, root, scale.ppo, strict) }
            var cost = 0.0
            for sp in a + (d ?? []) { cost += abs(sp.acc) + (abs(sp.acc) > 1.5 ? 100 : 0) }
            if best == nil || cost < best!.cost - 1e-9 { best = (root, a, d, cost) }
        }
        return best!
    }
    var sp = asc.count == 7 ? tryMode(true) : nil
    if sp == nil || sp!.cost >= 100 { sp = tryMode(false) }
    let spelled = sp!

    var degs = asc.indices.map { i in
        let s = asc[i]
        return Degree(s: s, sp: spelled.a[i], asc: true, desc: desc == nil || desc!.contains { near($0, s) },
                      ai: i, step: scale.deg[i])
    }
    if let desc, let descSteps = scale.desc {
        for (i, s) in desc.enumerated() where !asc.contains(where: { near($0, s) }) {
            degs.append(Degree(s: s, sp: spelled.d![i], asc: false, desc: true, ai: -1, step: descSteps[i]))
        }
    }

    // Partch otonalities: degree 0 can be a high harmonic, so centre on the degree most consonant
    // with the others (the fundamental of the series).
    var tonic = 0
    if scale.ppo == 43 {
        var best = -1.0
        for (j, s) in asc.enumerated() {
            var sum = 0.0, b3 = 0.0, b5 = 0.0
            for (k, x) in asc.enumerated() where k != j {
                let iv = mod12(x - s), c = cons(iv)
                sum += c
                if iv > 2.6 && iv < 4.6 { b3 = max(b3, c) }
                if iv > 5.9 && iv < 8.1 { b5 = max(b5, c) }
            }
            if sum + b3 + b5 > best + 1e-9 { best = sum + b3 + b5; tonic = j }
        }
    }
    return ScaleContext(scale: scale, rootPc: rootPc, root: spelled.root, asc: asc, degs: degs, tonic: tonic)
}
