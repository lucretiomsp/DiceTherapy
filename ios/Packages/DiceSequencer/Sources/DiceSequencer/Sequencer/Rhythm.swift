// Melody-lane rhythms (js/sequencer/rhythm.js): a world rhythm or a random one.

private func tile(_ pat: [Int], _ N: Int) -> [Bool] { (0..<N).map { pat[$0 % pat.count] != 0 } }
private func count(_ g: ArraySlice<Bool>) -> Int { g.reduce(0) { $0 + ($1 ? 1 : 0) } }

/// Gates are made for all MAXL steps; at least two hits must fall inside the lane length L.
/// A world rhythm is tiled, so the first L steps are exactly Coypu's `L name`.
/// pRandom: chance of a random rhythm; used: world rhythm names other lanes already have.
func makeRhythm(_ L: Int, _ pRandom: Double, _ used: inout Set<String>, _ dice: Dice) -> (gates: [Bool], src: RhythmSource) {
    if dice.random() >= pRandom {
        let fits = { (w: WorldRhythm) in count(tile(w.pat, L)[...]) >= 2 }
        let fresh = WORLD.filter { !used.contains($0.name) && fits($0) }
        if let w = dice.pick(fresh.isEmpty ? WORLD.filter(fits) : fresh) {
            used.insert(w.name)
            return (tile(w.pat, MAXL), .world(name: w.name, origin: w.origin))
        }
    }
    let prob = Int(jsRound(dice.rand(15, 70)))
    var g: [Bool], tries = 0
    repeat {
        g = (0..<MAXL).map { _ in dice.random() < Double(prob) / 100 }
        tries += 1
    } while count(g[0..<L]) < 2 && tries < 40
    if count(g[0..<L]) < 2 { g[0] = true; g[L / 2] = true }
    return (g, .random(prob: prob))
}
