// The random source behind every roll (Math.random in the web app).
//
// Everything random goes through one Dice, in the same order as the JS calls Math.random, so a
// seeded Dice makes exactly the web app's pattern for the same seed (the golden tests).

/// mulberry32: the generator tools/golden/generate.mjs installs as Math.random.
public struct Mulberry32 {
    private var a: UInt32

    public init(seed: Int32) { a = UInt32(bitPattern: seed) }

    public mutating func next() -> Double {
        a = a &+ 0x6D2B_79F5
        var t = (a ^ (a >> 15)) &* (1 | a)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296
    }
}

public final class Dice {
    private var source: () -> Double

    /// System randomness: what the app uses.
    public init() { source = { Double.random(in: 0..<1) } }

    /// Reproducible: the same seed gives the same numbers as the golden script.
    public init(seed: Int32) {
        var g = Mulberry32(seed: seed)
        source = { g.next() }
    }

    /// A number in [0, 1), like Math.random().
    public func random() -> Double { source() }

    /// rand(a, b): a + random * (b - a)
    public func rand(_ a: Double, _ b: Double) -> Double { a + random() * (b - a) }

    /// pick(a). Like the JS, it draws a number even from an empty list (and returns nil).
    public func pick<T>(_ a: [T]) -> T? {
        let i = Int((random() * Double(a.count)).rounded(.down))
        return a.indices.contains(i) ? a[i] : nil
    }

    /// Weighted pick; falls back to a uniform pick when no weight is positive.
    public func wpick<T>(_ items: [T], _ weights: [Double]) -> T? {
        var sum = 0.0
        for w in weights { sum += w }
        if !(sum > 0) { return pick(items) }
        var r = random() * sum
        for i in items.indices {
            r -= weights[i]
            if r <= 0 { return items[i] }
        }
        return items.last
    }
}
