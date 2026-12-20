@_exported import DTPattern

// The session flattened for the kernel: what each lane plays on each pattern step, worked out the way
// the web transport does it (js/audio/transport.js #playStep). Each lane reads its own step g % len;
// a note lasts its duration, cut at the lane's next note (also across the pattern restart).

extension Session {
    /// Writes the pattern into p (for a preallocated buffer). Runs off the audio thread.
    /// section / startOnBar: see DTPattern.h (a pattern slot switch waits for the bar line).
    public func writePattern(into p: UnsafeMutablePointer<DTPattern>, section: UInt32 = 0, startOnBar: Bool = false) {
        let M = steps
        p.pointee.steps = UInt32(M)
        p.pointee.bpm = Float(bpm)
        p.pointee.section = section
        p.pointee.startOnBar = startOnBar ? 1 : 0
        let anySolo = anySolo
        for k in 0..<Int(DT_LANE_COUNT) {
            let lane = DTPatternLane(p, Int32(k))!
            lane.pointee = DTLane()
            for g in 0..<Int(DT_MAX_PATTERN_STEPS) { DTPatternStep(p, Int32(k), Int32(g))!.pointee = DTStep() }
            guard tracks.indices.contains(k) else { continue }
            let tr = tracks[k]
            lane.pointee.gate = Float(tr.gate)
            lane.pointee.audible = !tr.muted && (!anySolo || tr.solo) ? 1 : 0
            lane.pointee.isDrum = isDrum(k) ? 1 : 0
            for g in 0..<M {
                let i = g % tr.len
                guard isNote(tr, i), let note = tr.notes[i] else { continue }
                let length = min(tr.dur[i] > 0 ? tr.dur[i] : 1, gapAhead(tr, g, M))
                DTPatternStep(p, Int32(k), Int32(g))!.pointee = DTStep(
                    note: Float(note.m), velocity: Float(tr.vel[i] != 0 ? tr.vel[i] : 0.85), length: UInt16(length), on: 1, reserved: 0)
            }
        }
    }

    public func makePattern(section: UInt32 = 0, startOnBar: Bool = false) -> DTPattern {
        var p = DTPattern()
        withUnsafeMutablePointer(to: &p) { writePattern(into: $0, section: section, startOnBar: startOnBar) }
        return p
    }
}
