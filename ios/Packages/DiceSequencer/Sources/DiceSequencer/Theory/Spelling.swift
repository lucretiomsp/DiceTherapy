import Foundation

// Note spelling: letter + accidental (quarter tones included) and cents for JI. As js/theory/spelling.js.

public let LET = ["C", "D", "E", "F", "G", "A", "B"]
public let NAT: [Double] = [0, 2, 4, 5, 7, 9, 11]

/// A spelled pitch class: letter index into LET, accidental in semitones (halves for quarter tones),
/// and for JI notes the deviation in cents from the 12-TET pitch they are spelled as.
public struct Spelling: Hashable, Sendable {
    public var L: Int
    public var acc: Double
    public var cents: Double = 0
}

public func accStr(_ a: Double) -> String {
    let v = jsRound(a * 2) / 2
    guard v.isFinite else { return "" }
    switch Int(v * 2) {
    case -4: return "𝄫"
    case -3: return "♭↓"
    case -2: return "♭"
    case -1: return "↓"
    case 0: return ""
    case 1: return "↑"
    case 2: return "♯"
    case 3: return "♯↑"
    case 4: return "𝄪"
    default: return ""
    }
}

private func normAcc(_ a: Double) -> Double { jsRem(jsRem(a, 12) + 18, 12) - 6 }
private func wrap7(_ L: Int) -> Int { ((L % 7) + 7) % 7 }
private func pitchClass(_ v: Double) -> Int { Int(mod12((v + 1e-9).rounded(.down))) }

/// Letter offset for an interval in a non-heptatonic scale (S = set of semitone classes).
private func letterOffset(_ iv: Int, _ S: Set<Int>) -> Int {
    switch iv {
    case 0: return 0
    case 1, 2: return 1
    case 3: return S.contains(4) && !S.contains(2) ? 1 : 2
    case 4: return 2
    case 5: return 3
    case 6: return S.contains(5) ? 4 : 3
    case 7: return 4
    case 8: return S.contains(7) || S.contains(9) ? 5 : 4
    case 9: return 5
    default: return 6
    }
}

private func spellAt(_ target: Double, _ Lp: Int, _ strict: Bool) -> Spelling {
    var L = wrap7(Lp), acc = normAcc(target - NAT[L])
    if !strict && abs(acc) > 1 {
        for d in [-1, 1] {
            let L2 = wrap7(Lp + d), a2 = normAcc(target - NAT[L2])
            if abs(a2) < abs(acc) { L = L2; acc = a2 }
        }
    }
    return Spelling(L: L, acc: acc)
}

/// strict: one letter per degree (7-note scales). JI notes are spelled by the nearest 12-TET pitch
/// and keep their deviation in cents.
func spellList(_ semis: [Double], _ rootPc: Int, _ root: Spelling, _ ppo: Int, _ strict: Bool) -> [Spelling] {
    let ji = ppo == 43
    let vals = semis.map { ji ? jsRound($0) : $0 }
    let S = Set(vals.map(pitchClass))
    return semis.indices.map { i in
        let s = semis[i], v = vals[i]
        let Lp = root.L + (strict ? i : letterOffset(pitchClass(v), S))
        var sp = spellAt(Double(rootPc) + v, Lp, strict)
        sp.cents = ji ? jsRound((s - v) * 100) : 0
        return sp
    }
}

/// candidate spellings (letter, accidental) for each pitch class of the root
let ROOTS: [[(L: Int, acc: Double)]] = [
    [(0, 0)], [(0, 1), (1, -1)], [(1, 0)], [(2, -1), (1, 1)], [(2, 0)], [(3, 0)],
    [(3, 1), (4, -1)], [(4, 0)], [(4, 1), (5, -1)], [(5, 0)], [(6, -1), (5, 1)], [(6, 0)],
]

public func pcName(_ sp: Spelling) -> String { LET[sp.L] + accStr(sp.acc) }

public func noteName(_ m: Double, _ sp: Spelling) -> String {
    let oct = Int(jsRound((m - sp.cents / 100 - sp.acc - NAT[sp.L]) / 12)) - 1
    return LET[sp.L] + accStr(sp.acc) + String(oct)
}

/// ASCII form for Coypu comments
public func asciiName(_ s: String) -> String {
    s.replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
        .replacingOccurrences(of: "↑", with: "+").replacingOccurrences(of: "↓", with: "-")
}
