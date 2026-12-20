// Snapshot back into the session (js/persistence/snapshot.js restoreGlobals, restoreTracks, restore).
// Line by line with the web, defaults included, so a document loads the same on both.

extension Session {
    /// Scale, root, tempo, pattern length, chords. False (session unchanged) if the scale is unknown.
    /// Chords that do not fit the scale or the number of bars are rolled again.
    @discardableResult
    public func restoreGlobals(_ d: SnapshotGlobals) -> Bool {
        guard let sc = SCALES.first(where: { $0.key == d.scale }) else { return false }
        steps = MASTERS.contains(d.steps) ? d.steps : 16
        bpm = clamp(d.bpm != 0 && !d.bpm.isNaN ? d.bpm : 124, 70, 170)
        rnd = clamp(d.rnd.isNaN ? 0 : d.rnd, 0, 100)
        micro = d.micro
        let ctx = buildCtx(sc, (d.rootPc % 12 + 12) % 12)   // the web: (rootPc | 0) % 12
        self.ctx = ctx
        let nb = barsOf(steps), hj = d.harmony
        harmony = hj.count == nb && hj.allSatisfy({ $0 >= 0 && $0 < ctx.asc.count }) ? hj.map { chordOn(ctx, $0) } : makeHarmony(ctx, nb, dice)
        return true
    }

    /// Tracks onto the session's current globals (call restoreGlobals first, or have rolled). A melody
    /// note that is not in the current scale (a slot made under another scale) moves to the nearest
    /// pitch of the scale in the lane's range.
    /// v1 (16/32 steps, no lengths or durations): every lane gets the pattern length and each note is
    /// held until the next one, up to its role's hold, as v1 played it.
    /// Fewer lanes (3 or 4 melody lanes, or no drums) load with the missing lanes generated; from
    /// those, a kick that was switched off (`kickOff`) comes back as a muted Kick drum lane.
    @discardableResult
    public func restoreTracks(_ tracks: [TrackSnapshot], v1: Bool = false, kickOff: Bool = false) -> Bool {
        guard let ctx, tracks.count >= 3, tracks.count <= LANES.count else { return false }
        self.tracks = tracks.enumerated().map { k, t in
            let R = LANES[k].def
            let pool = isDrum(k) ? [] : poolFor(ctx, ROLE[k].lo, ROLE[k].hi)
            func pitch(_ m: Double?) -> Pitch? {
                guard let m else { return nil }
                if isDrum(k) { return DRUM_PITCH }
                if let p = pool.first(where: { near($0.m, m) }) { return p }
                return pool.dropFirst().reduce(pool.first) { a, p in abs(p.m - m) < abs(a!.m - m) ? p : a }
            }
            let len = v1 ? steps : t.len
            var tr = Track(
                len: clamp(len != 0 ? len : 16, MINL, MAXL),
                gates: t.gates.map { $0 != 0 }, notes: t.notes.map(pitch), vel: t.vel,
                dur: v1 ? [Int](repeating: 0, count: MAXL) : t.dur,
                src: t.src, edited: t.edited, muted: t.muted, solo: t.solo,
                gate: roundGate(t.gate != 0 && !t.gate.isNaN ? t.gate : 0.8), gateSet: t.gateSet
            )
            for i in 0..<MAXL where isNote(tr, i) && !(tr.dur[i] >= 1) { tr.dur[i] = min(gapIn(tr, i), R.hold) }
            return tr
        }
        let hadDrums = tracks.count > FIRST_DRUM
        fillMissingTracks()
        if !hadDrums && kickOff { self.tracks[FIRST_DRUM].muted = true }
        return true
    }

    /// A whole snapshot (globals and tracks). False if it cannot be read; the session may then be half
    /// restored, as on the web, so check `canRestore` first when that matters.
    @discardableResult
    public func restore(_ d: Snapshot) -> Bool {
        guard Self.canRestore(d) else { return false }
        return restoreGlobals(d.globals) && restoreTracks(d.tracks, v1: d.globals.v == 1, kickOff: d.kick == false)
    }

    /// Whether restore(d) will succeed: a known version and scale, and 3...16 lanes.
    public static func canRestore(_ d: Snapshot) -> Bool {
        (d.globals.v == 1 || d.globals.v == 2) && d.tracks.count >= 3 && d.tracks.count <= LANES.count
            && SCALES.contains { $0.key == d.globals.scale }
    }

    /// Lanes a document did not have are generated, as on a roll.
    public func fillMissingTracks() {
        for k in tracks.count..<LANES.count {
            var used = worldUsed(k)
            genTrack(k, &used)
        }
    }
}
