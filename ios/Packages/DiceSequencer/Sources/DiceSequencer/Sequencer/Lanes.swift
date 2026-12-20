// All lanes in one list, as the session, the mixer, MIDI and the UI index them (js/sequencer/lanes.js):
// 0..7 melody lanes (ROLE), 8..15 drum lanes (DRUMS). Melody lanes come first so they are generated
// first, and so a melody lane can only listen to melody lanes before it.

public enum Lane: Sendable {
    case synth(Role)
    case drum(Drum)

    public var def: LaneDef {
        switch self {
        case .synth(let r): return r
        case .drum(let d): return d
        }
    }
}

public let LANES: [Lane] = ROLE.map(Lane.synth) + DRUMS.map(Lane.drum)
public let FIRST_DRUM = ROLE.count
public func isDrum(_ k: Int) -> Bool { k >= FIRST_DRUM }
