import Foundation

// The tunings the scales are written in (js/data/tunings.js): each step of the tuning in semitones.

/// Tuning.partch: Harry Partch's 43-tone just intonation
public let PARTCH_R = "1/1 81/80 33/32 21/20 16/15 12/11 11/10 10/9 9/8 8/7 7/6 32/27 6/5 11/9 5/4 14/11 9/7 21/16 4/3 27/20 11/8 7/5 10/7 16/11 40/27 3/2 32/21 14/9 11/7 8/5 18/11 5/3 27/16 12/7 7/4 16/9 9/5 20/11 11/6 15/8 40/21 64/33 160/81"
    .split(separator: " ")

public struct Tuning: Sendable {
    public let label: String
    public let semis: [Double]
}

public let TUNING: [Int: Tuning] = [
    12: Tuning(label: "12-TET", semis: (0..<12).map(Double.init)),
    24: Tuning(label: "24-TET", semis: (0..<24).map { Double($0) / 2 }),
    43: Tuning(label: "Partch 43 JI", semis: PARTCH_R.map { r in
        let ab = r.split(separator: "/").map { Double($0)! }
        return 12 * log2(ab[0] / ab[1])
    }),
]
