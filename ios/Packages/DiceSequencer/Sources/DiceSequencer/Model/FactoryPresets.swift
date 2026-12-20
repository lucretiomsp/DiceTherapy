// The audio unit's factory presets: each one a roll of the dice with a fixed seed and settings, so they
// need no data files and are the same on every device. (The scale is the dice's choice too.)

public struct FactoryPreset: Sendable {
    public let name: String
    public let seed: Int32
    public let steps: Int
    /// % of lanes with a random rather than a world rhythm
    public let rnd: Double
    public let micro: Bool
    public let bpm: Double

    public static let all: [FactoryPreset] = [
        FactoryPreset(name: "Classic 16", seed: 1601, steps: 16, rnd: 60, micro: true, bpm: 136),
        FactoryPreset(name: "Short & Steady", seed: 1602, steps: 16, rnd: 20, micro: false, bpm: 112),
        FactoryPreset(name: "Groove 32", seed: 3201, steps: 32, rnd: 40, micro: false, bpm: 124),
        FactoryPreset(name: "Wide Scales 32", seed: 3202, steps: 32, rnd: 60, micro: true, bpm: 118),
        FactoryPreset(name: "World Rhythms", seed: 3203, steps: 32, rnd: 0, micro: true, bpm: 104),
        FactoryPreset(name: "Random Rhythms", seed: 3204, steps: 32, rnd: 100, micro: false, bpm: 132),
        FactoryPreset(name: "Journey 64", seed: 6401, steps: 64, rnd: 50, micro: true, bpm: 128),
        FactoryPreset(name: "Epic 128", seed: 12801, steps: 128, rnd: 60, micro: true, bpm: 140),
    ]

    /// The preset's pattern, rolled afresh (a few ms). Any thread: it uses its own session.
    public func snapshot() -> Snapshot {
        let s = Session(dice: Dice(seed: seed))
        s.setStepsBeforeRoll(steps)
        s.rnd = rnd
        s.micro = micro
        s.bpm = bpm
        s.roll()
        return s.snapshot()!
    }

    /// A whole document with the preset in slot 1, for an audio unit whose workspace is not running yet.
    public func document() -> SequencerDocument {
        let w = Workspace(session: Session(dice: Dice(seed: seed)))
        let snap = snapshot()
        w.start(SequencerDocument(current: snap, bank: PatternBank()))
        return w.document!
    }
}
