// The model: everything the dice decided and everything the user edited (js/sequencer/session.js).
// No UI, no audio. Methods that change the pattern return false when nothing changed, so the
// caller can skip a redraw.
//
// Not thread-safe: use a session from one thread (never the audio thread). The kernel gets a copy
// of it as a DTPattern (see Pattern.swift).

import Foundation

public enum LaneGroup: Sendable { case synth, drum }
public enum MixFlag: Sendable { case muted, solo }

public final class Session {
    /// scale context, see buildCtx; nil until the first roll
    public var ctx: ScaleContext?
    /// pattern length, one of MASTERS
    public internal(set) var steps = 16
    public var bpm = 136.0
    /// % of lanes that get a random rhythm instead of a world rhythm
    public var rnd = 60.0
    /// microtonal scales allowed
    public var micro = true
    /// one chord per bar
    public var harmony: [Chord] = []
    /// one per LANES: melody lanes, then drum lanes
    public var tracks: [Track] = []

    public let dice: Dice

    public init(dice: Dice = Dice()) { self.dice = dice }

    public var stepDuration: Double { 60 / bpm / 4 }

    public func availableScales() -> [Scale] { SCALES.filter { micro || $0.ppo == 12 } }

    public func refs() -> VoiceRefs { voiceRefs(tracks, steps) }

    /// The pattern length before a roll (setMaster keeps the lanes in step; this does not).
    public func setStepsBeforeRoll(_ M: Int) {
        precondition(MASTERS.contains(M))
        steps = M
    }

    /* ------------------------------ dice ------------------------------ */

    public func roll() {
        ctx = buildCtx(pickScale(), floorInt(dice.random() * 12))
        regenerate()
    }

    public func regenerate() {
        harmony = makeHarmony(ctx!, barsOf(steps), dice)
        var used = Set<String>(), drumUsed = Set<String>()   // melody and drum lanes each avoid repeating a world rhythm
        for k in LANES.indices {
            if isDrum(k) { genTrack(k, &drumUsed) } else { genTrack(k, &used) }
        }
    }

    public func rerollTrack(_ k: Int) {
        var used = worldUsed(k)
        genTrack(k, &used)
    }

    /* ----------------------------- lengths ---------------------------- */

    /// New pattern length: new chords for the new number of bars, lanes that matched the old length
    /// follow it, rhythms stay, notes and durations are picked again for the new chords.
    @discardableResult
    /// False (nothing changed) before the first roll or restore: there is no scale to pick notes from yet.
    public func setMaster(_ M: Int) -> Bool {
        guard let ctx, tracks.count == LANES.count, MASTERS.contains(M), M != steps else { return false }
        let follow = min(steps, MAXL)
        steps = M
        for k in tracks.indices where tracks[k].len == follow { tracks[k].len = min(M, MAXL) }
        harmony = makeHarmony(ctx, barsOf(M), dice)
        for k in 0..<FIRST_DRUM {
            let rf = refs()
            genNotes(k, &tracks[k], ctx, harmony, rf, steps, dice)
        }
        return true
    }

    /// Lane length: shorter hides steps without deleting them; longer brings back the hidden steps,
    /// or continues the rhythm with new notes where there were none.
    @discardableResult
    public func setTrackLen(_ k: Int, _ n: Int) -> Bool {
        let old = tracks[k].len
        let n = clamp(n == 0 ? old : n, MINL, MAXL)
        if n == old { return false }
        tracks[k].len = n
        var fresh: [Int] = []
        for i in stride(from: old, to: n, by: 1) where tracks[k].gates[i] && tracks[k].notes[i] == nil {
            pickNoteAt(k, i)
            fresh.append(i)
        }
        for i in fresh { tracks[k].dur[i] = genDur(LANES[k].def, i, gapIn(tracks[k], i), dice) }
        return true
    }

    /* ------------------------------ edits ----------------------------- */

    /// A tap on a note removes it; on an empty or held step it starts a one-step note there.
    public func toggleStep(_ k: Int, _ i: Int) {
        if isNote(tracks[k], i) {
            tracks[k].gates[i] = false
            tracks[k].notes[i] = nil
        } else {
            tracks[k].gates[i] = true
            pickNoteAt(k, i)
            tracks[k].dur[i] = 1
        }
        tracks[k].edited = true
    }

    @discardableResult
    public func setDur(_ k: Int, _ i: Int, _ d: Int) -> Bool {
        let tr = tracks[k]
        if !isNote(tr, i) { return false }
        let v = clamp(d, 1, gapIn(tr, i))
        if v == effDur(tr, i) && v == tr.dur[i] { return false }
        tracks[k].dur[i] = v
        return true
    }

    /// Shift lane k's pattern by d steps inside its own loop: + to the right (later), − to the left.
    /// Notes travel with their velocity and length; steps past the lane length stay where they are.
    @discardableResult
    public func rotateTrack(_ k: Int, _ d: Int) -> Bool {
        let L = tracks[k].len
        let d = ((d % L) + L) % L
        if d == 0 { return false }
        func rotate<T>(_ a: inout [T]) {
            let head = Array(a[0..<L])
            for i in 0..<L { a[(i + d) % L] = head[i] }
        }
        rotate(&tracks[k].gates)
        rotate(&tracks[k].notes)
        rotate(&tracks[k].vel)
        rotate(&tracks[k].dur)
        tracks[k].edited = true
        return true
    }

    public func setGate(_ k: Int, _ v: Double) {
        tracks[k].gate = roundGate(v)
        tracks[k].gateSet = true
    }

    /// Returns whether the lane is now muted.
    @discardableResult
    public func toggleMute(_ k: Int) -> Bool {
        tracks[k].muted.toggle()
        return tracks[k].muted
    }

    /// Returns whether the lane is now soloed.
    @discardableResult
    public func toggleSolo(_ k: Int) -> Bool {
        tracks[k].solo.toggle()
        return tracks[k].solo
    }

    public func groupLanes(_ group: LaneGroup) -> [Int] { tracks.indices.filter { isDrum($0) == (group == .drum) } }

    private func flag(_ k: Int, _ prop: MixFlag) -> Bool { prop == .muted ? tracks[k].muted : tracks[k].solo }

    /// A whole pane at once: if every lane in it is already muted (or soloed), switch them all off,
    /// otherwise switch them all on.
    public func toggleGroup(_ group: LaneGroup, _ prop: MixFlag) {
        let ks = groupLanes(group), all = ks.allSatisfy { flag($0, prop) }
        for k in ks {
            if prop == .muted { tracks[k].muted = !all } else { tracks[k].solo = !all }
        }
    }

    public enum GroupState: Sendable { case none, mixed, all }

    public func groupState(_ group: LaneGroup, _ prop: MixFlag) -> GroupState {
        let ks = groupLanes(group), n = ks.filter { flag($0, prop) }.count
        return n == 0 ? .none : n == ks.count ? .all : .mixed
    }

    public var anySolo: Bool { tracks.contains { $0.solo } }

    /// Whether lane k is heard: not muted, and soloed whenever any lane is. Mute wins.
    public func isAudible(_ k: Int) -> Bool {
        let tr = tracks[k]
        return !tr.muted && (!anySolo || tr.solo)
    }

    /* ----------------------------- private ---------------------------- */

    private func pickScale() -> Scale {
        let list = availableScales()
        var s: Scale
        repeat { s = dice.pick(list)! } while list.count > 1 && ctx != nil && s.key == ctx!.scale.key
        return s
    }

    /// world rhythms the other lanes of the same kind (melody or drum) already use
    func worldUsed(_ k: Int) -> Set<String> {
        Set(tracks.indices.compactMap { i in i != k && isDrum(i) == isDrum(k) ? tracks[i].src.worldName : nil })
    }

    /// A lane keeps its length, its mute and solo, and once you have set it, its gate across rerolls.
    /// Drum lanes only get a new rhythm: every hit is the same note.
    func genTrack(_ k: Int, _ used: inout Set<String>) {
        let lane = LANES[k], R = lane.def
        let old = tracks.indices.contains(k) ? tracks[k] : nil
        let len = old?.len ?? min(steps, MAXL)
        let r: (gates: [Bool], src: RhythmSource)
        switch lane {
        case .drum(let D): r = makeDrumRhythm(D, len, rnd / 100, &used, dice)
        case .synth: r = makeRhythm(len, rnd / 100, &used, dice)
        }
        let gateSet = old?.gateSet ?? false
        let tr = Track(
            len: len, gates: r.gates,
            notes: [Pitch?](repeating: nil, count: MAXL), vel: [Double](repeating: 0, count: MAXL), dur: [Int](repeating: 1, count: MAXL),
            src: r.src, edited: false, muted: old?.muted ?? false, solo: old?.solo ?? false,
            gate: gateSet ? old!.gate : randGate(R, dice), gateSet: gateSet
        )
        if k < tracks.count { tracks[k] = tr } else { tracks.append(tr) }
        if case .drum(let D) = lane {
            drumHits(k, D)
        } else {
            let rf = refs()
            genNotes(k, &tracks[k], ctx!, harmony, rf, steps, dice)
        }
    }

    private func drumHits(_ k: Int, _ D: Drum) {
        let len = tracks[k].len
        for i in 0..<MAXL {
            tracks[k].notes[i] = i < len && tracks[k].gates[i] ? DRUM_PITCH : nil
            if tracks[k].notes[i] != nil { tracks[k].vel[i] = drumVel(D, i, dice) }
        }
        for i in 0..<len where tracks[k].notes[i] != nil { tracks[k].dur[i] = genDur(D, i, gapIn(tracks[k], i), dice) }
    }

    private func pickNoteAt(_ k: Int, _ i: Int) {
        if case .drum(let D) = LANES[k] {
            tracks[k].notes[i] = DRUM_PITCH
            tracks[k].vel[i] = drumVel(D, i, dice)
            return
        }
        let tr = tracks[k], R = ROLE[k], L = tr.len, pool = poolFor(ctx!, R.lo, R.hi)
        var prev: Pitch?, next: Pitch?
        for d in stride(from: 1, to: L, by: 1) where prev == nil {
            let j = (i - d + L) % L
            if isNote(tr, j) { prev = tr.notes[j] }
        }
        for d in stride(from: 1, to: L, by: 1) where next == nil {
            let j = (i + d) % L
            if isNote(tr, j) { next = tr.notes[j] }
        }
        let o = NoteContext(occ: occ(i, L, steps), prev: prev, next: next, isFirst: prev == nil, refs: refs())
        tracks[k].notes[i] = dice.wpick(pool, noteWeights(k, pool, o, harmony, ctx!).map { pow($0, R.tau) })
        tracks[k].vel[i] = clamp(0.7 + 0.3 * BEAT[i % 16], 0.45, 1)
    }
}
