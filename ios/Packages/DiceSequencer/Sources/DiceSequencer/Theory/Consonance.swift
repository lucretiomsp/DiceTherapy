import Foundation

// Consonance of an interval (semitones, any tuning): peaks at just ratios and their 12/24-TET
// neighbours, Gaussian falloff (sigma 0.15 semitone). As js/theory/consonance.js.

private let ANCHORS: [(Double, Double)] = [
    (0, 1), (7.02, 0.92), (7, 0.92), (3.86, 0.8), (4, 0.8), (3.16, 0.78), (3, 0.78),
    (8.84, 0.66), (9, 0.66), (4.98, 0.62), (5, 0.62), (3.47, 0.6), (3.5, 0.6), (8.14, 0.58), (8, 0.58),
    (9.69, 0.5), (8.53, 0.45), (8.5, 0.45), (10, 0.45), (2.67, 0.42), (10.18, 0.42), (9.96, 0.42),
    (2.04, 0.4), (2, 0.4), (4.35, 0.4), (1.82, 0.36), (9.5, 0.34), (10.49, 0.32), (10.5, 0.32),
    (5.51, 0.3), (2.5, 0.3), (4.5, 0.28), (10.88, 0.28), (11, 0.28), (7.5, 0.26), (1.51, 0.25), (1.5, 0.25),
    (5.83, 0.25), (5.5, 0.24), (6.17, 0.22), (6.49, 0.2), (6.5, 0.2), (6, 0.18), (11.5, 0.16),
    (1.12, 0.12), (1, 0.12), (0.5, 0.1),
]

/// Polymetric lanes ask for the same intervals many times. Shared by every session, so it is locked
/// (the app and the AU may generate on different threads; never the audio thread).
private final class ConsonanceMemo: @unchecked Sendable {
    private var map: [Int: Double] = [:]
    private let lock = NSLock()

    func value(_ key: Int, _ make: () -> Double) -> Double {
        lock.lock()
        defer { lock.unlock() }
        if let hit = map[key] { return hit }
        let v = make()
        map[key] = v
        return v
    }
}

private let memo = ConsonanceMemo()

public func cons(_ iv: Double) -> Double {
    let x = mod12(iv)
    return memo.value(Int(jsRound(x * 1e4))) {
        var best = 0.05
        for (a, w) in ANCHORS {
            var d = abs(x - a)
            if d > 6 { d = 12 - d }
            if d > 0.5 { continue }
            let v = w * exp(-d * d * 44.4)
            if v > best { best = v }
        }
        return best
    }
}
