import Foundation
import XCTest
@testable import DiceSequencer

// Golden tests: the web app's sequencer, run by tools/golden/generate.mjs with seeded random numbers,
// against this port run with the same seeds. Every case must come out the same: the snapshot
// (rhythms, notes, velocities, lengths, gates), the spelling and chord labels, and the flat pattern.

final class GoldenTests: XCTestCase {
    private static let golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "golden", withExtension: "json")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    private var cases: [[String: Any]] { Self.golden["cases"] as! [[String: Any]] }

    /// Bit for bit: every value is n / 2^32, so compare n (JSONSerialization may round the last digit).
    func testMulberry32MatchesJS() {
        let n = { (x: Double) in UInt32((x * 4_294_967_296).rounded()) }
        for entry in Self.golden["prng"] as! [[String: Any]] {
            var g = Mulberry32(seed: Int32((entry["seed"] as! NSNumber).intValue))
            let values = (entry["values"] as! [NSNumber]).map(\.doubleValue)
            XCTAssertEqual(values.map { _ in n(g.next()) }, values.map(n), "seed \(entry["seed"]!)")
        }
    }

    func testCasesMatchJS() throws {
        var failures: [String] = []
        for c in cases {
            if let problem = try check(c) { failures.append("\(c["name"]!): \(problem)") }
        }
        XCTAssertEqual(cases.count, 189)
        XCTAssertTrue(failures.isEmpty, "\(failures.count) of \(cases.count) cases differ:\n" + failures.prefix(20).joined(separator: "\n"))
    }

    /// The comparison itself must catch a different pattern: another seed fails every kind of case.
    func testCheckDetectsDifferences() throws {
        for name in ["roll-1", "edits-1", "scale-major", "restore-tracks-other-scale-1", "restore-partial-1"] {
            var c = cases.first { $0["name"] as? String == name }!
            c["seed"] = (c["seed"] as! NSNumber).intValue + 1
            XCTAssertNotNil(try check(c), name)
        }
    }

    func testPatternLayout() {
        XCTAssertEqual(MemoryLayout<DTStep>.size, 12)
        XCTAssertEqual(MemoryLayout<DTLane>.size, 8)
        XCTAssertEqual(MemoryLayout<DTPattern>.size, 16 + 16 * 8 + 16 * 128 * 12)
    }

    func testRollSpeed() {
        let session = Session(dice: Dice(seed: 7))
        session.setStepsBeforeRoll(128)
        measure { for _ in 0..<5 { session.roll() } }
    }

    /* ------------------------------------------------------------------ */

    /// nil when the case matches, else the first difference
    private func check(_ c: [String: Any]) throws -> String? {
        let session = Session(dice: Dice(seed: Int32((c["seed"] as! NSNumber).intValue)))
        var saved: [String: Snapshot] = [:]
        let results = (c["ops"] as! [[Any]]).map { apply(session, $0, &saved) }
        if let d = diff(results, c["results"]!, "results") { return d }

        let snap = try JSONSerialization.jsonObject(with: JSONEncoder().encode(session.snapshot()!))
        if let d = diff(snap, c["snapshot"]!, "snapshot") { return d }
        if let d = diff(labels(session), c["labels"]!, "labels") { return d }
        if let golden = c["pattern"], let d = diff(pattern(session), golden, "pattern", tolerance: 1e-5) { return d }
        if let golden = c["coverage"], let d = diff(session.tracks.map { coverage($0).owner }, golden, "coverage") { return d }
        if let golden = c["coypu"] as? String, coypuCode(session) != golden {
            return "coypu: got\n\(coypuCode(session) ?? "nil")\nexpected\n\(golden)"
        }
        return nil
    }

    /// saved: snapshots kept by "save" for a later "restore" / "restoreTracks". They go through JSON,
    /// as the web's do, so writing and reading are tested together.
    private func apply(_ s: Session, _ op: [Any], _ saved: inout [String: Snapshot]) -> Any {
        let name = op[0] as! String
        func int(_ i: Int) -> Int { (op[i] as! NSNumber).intValue }
        func dbl(_ i: Int) -> Double { (op[i] as! NSNumber).doubleValue }
        switch name {
        case "save": saved[op[1] as! String] = Snapshot.fromJSON(s.snapshot()!.json())!
        case "restore": return s.restore(saved[op[1] as! String]!)
        case "restoreTracks": return s.restoreTracks(saved[op[1] as! String]!.tracks)
        case "restoreDoc":
            let data = try! JSONSerialization.data(withJSONObject: op[1])
            guard let d = Snapshot.fromJSON(data), Session.canRestore(d) else { return false }
            return s.restore(d)
        case "set":
            switch op[1] as! String {
            case "steps": s.setStepsBeforeRoll(int(2))
            case "rnd": s.rnd = dbl(2)
            case "bpm": s.bpm = dbl(2)
            case "micro": s.micro = (op[2] as! NSNumber).boolValue
            default: XCTFail("unknown setting \(op[1])")
            }
        case "ctx": s.ctx = buildCtx(SCALES.first { $0.key == op[1] as! String }!, int(2))
        case "roll": s.roll()
        case "regenerate": s.regenerate()
        case "rerollTrack": s.rerollTrack(int(1))
        case "setMaster": return s.setMaster(int(1))
        case "setTrackLen": return s.setTrackLen(int(1), int(2))
        case "toggleStep": s.toggleStep(int(1), int(2))
        case "setDur": return s.setDur(int(1), int(2), int(3))
        case "rotateTrack": return s.rotateTrack(int(1), int(2))
        case "setGate": s.setGate(int(1), dbl(2))
        case "toggleMute": return s.toggleMute(int(1))
        case "toggleSolo": return s.toggleSolo(int(1))
        case "toggleGroup": s.toggleGroup(op[1] as! String == "drum" ? .drum : .synth, op[2] as! String == "muted" ? .muted : .solo)
        default: XCTFail("unknown op \(name)")
        }
        return NSNull()
    }

    private func labels(_ s: Session) -> [String: Any] {
        let ctx = s.ctx!
        return [
            "root": pcName(ctx.root),
            "tonic": ctx.tonic,
            "degrees": ctx.degs.map { d -> [String: Any] in
                ["name": pcName(d.sp), "cents": d.sp.cents, "s": d.s, "asc": d.asc, "desc": d.desc, "ai": d.ai]
            },
            "chords": s.harmony.map { chordLabel(ctx, $0) },
            "harmony": harmonyText(ctx, s.harmony),
            "noteNames": s.tracks[0..<FIRST_DRUM].map { tr in tr.notes.map { n -> Any in n.map { noteName($0.m, $0.d!.sp) } ?? NSNull() } },
        ]
    }

    private func pattern(_ s: Session) -> [String: Any] {
        var p = s.makePattern()
        let steps = Int(p.steps)
        return withUnsafeMutablePointer(to: &p) { pp -> [String: Any] in
            let lanes = (0..<s.tracks.count).map { k -> [String: Any] in
                let lane = DTPatternLane(pp, Int32(k))!.pointee
                let events = (0..<steps).compactMap { g -> [Any]? in
                    let st = DTPatternStep(pp, Int32(k), Int32(g))!.pointee
                    return st.on == 0 ? nil : [g, Double(st.note), Double(st.velocity), Int(st.length)]
                }
                return ["audible": lane.audible != 0, "gate": Double(lane.gate), "events": events]
            }
            return ["steps": steps, "lanes": lanes]
        }
    }

    /// The first difference between two JSON-like values, with its path. Numbers compare with a
    /// relative tolerance (the golden file keeps 12 significant digits).
    private func diff(_ a: Any, _ b: Any, _ path: String, tolerance: Double = 1e-9) -> String? {
        switch (a, b) {
        case (is NSNull, is NSNull):
            return nil
        case let (x as String, y as String):
            return x == y ? nil : "\(path): \(x) ≠ \(y)"
        case let (x as NSNumber, y as NSNumber):
            let u = x.doubleValue, v = y.doubleValue
            return abs(u - v) <= tolerance * max(1, abs(u), abs(v)) ? nil : "\(path): \(u) ≠ \(v)"
        case let (x as [Any], y as [Any]):
            if x.count != y.count { return "\(path): \(x.count) items ≠ \(y.count)" }
            for i in x.indices { if let d = diff(x[i], y[i], "\(path)[\(i)]", tolerance: tolerance) { return d } }
            return nil
        case let (x as [String: Any], y as [String: Any]):
            for key in Set(x.keys).union(y.keys).sorted() {
                guard let u = x[key], let v = y[key] else { return "\(path).\(key): missing on one side" }
                if let d = diff(u, v, "\(path).\(key)", tolerance: tolerance) { return d }
            }
            return nil
        default:
            return "\(path): \(a) ≠ \(b) (types differ)"
        }
    }
}
