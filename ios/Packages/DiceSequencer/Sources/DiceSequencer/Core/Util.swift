// Small numeric helpers (js/core/util.js), plus the few places where JavaScript's arithmetic differs
// from Swift's and the port must follow JavaScript.

import Foundation

@inlinable func clamp<T: Comparable>(_ x: T, _ a: T, _ b: T) -> T { min(b, max(a, x)) }

/// JavaScript `%` on numbers: the sign follows the dividend (like fmod).
@inlinable func jsRem(_ x: Double, _ m: Double) -> Double { x.truncatingRemainder(dividingBy: m) }

@inlinable func mod12(_ x: Double) -> Double { jsRem(jsRem(x, 12) + 12, 12) }

@inlinable func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

/// Math.round: halves go up (towards +infinity), unlike Swift's .rounded().
@inlinable func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

/// Math.sign
@inlinable func jsSign(_ x: Double) -> Double { x > 0 ? 1 : x < 0 ? -1 : 0 }

/// Math.floor to an Int
@inlinable func floorInt(_ x: Double) -> Int { Int(x.rounded(.down)) }

extension Array {
    /// Array.prototype.sort is stable; Swift's sort does not promise it.
    func stableSorted(by less: (Element, Element) -> Bool) -> [Element] {
        enumerated()
            .sorted { less($0.element, $1.element) || (!less($1.element, $0.element) && $0.offset < $1.offset) }
            .map(\.element)
    }
}
