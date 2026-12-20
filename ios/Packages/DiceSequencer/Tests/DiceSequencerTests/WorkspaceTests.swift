import Foundation
import XCTest
@testable import DiceSequencer

// History (undo/redo), the pattern bank and the Workspace that ties them to the session, and the
// saved document.

final class HistoryTests: XCTestCase {
    private var clock = 0.0

    private func state(_ n: Int) -> SessionState {
        SessionState(slot: n, globals: SnapshotGlobals(scale: "major", rootPc: 0, steps: 16, bpm: 120, rnd: 0, micro: true, harmony: [0]), tracks: [])
    }

    private func makeHistory(limit: Int = 50) -> History { History(limit: limit, merge: 1.5, now: { [unowned self] in clock }) }

    func testStepsMergeAndUnchanged() {
        let h = makeHistory()
        var captures = 0
        let capture = { () -> SessionState? in captures += 1; return self.state(captures) }
        XCTAssertTrue(h.change(key: "bpm", capture: capture) { true })
        clock += 1
        XCTAssertTrue(h.change(key: "bpm", capture: capture) { true })   // same key, soon after: merged
        XCTAssertEqual(captures, 1)
        clock += 2
        XCTAssertTrue(h.change(key: "bpm", capture: capture) { true })   // too late to merge
        XCTAssertTrue(h.change(key: nil, capture: capture) { true })     // no key: never merges
        XCTAssertTrue(h.change(key: nil, capture: capture) { true })
        XCTAssertFalse(h.change(key: nil, capture: capture) { false })   // nothing changed: no step
        XCTAssertEqual(captures, 5)
        var undone: [Int] = []
        while let s = h.undo(current: nil) { undone.append(s.slot) }
        XCTAssertEqual(undone, [4, 3, 2, 1])
    }

    func testLimit() {
        let h = makeHistory(limit: 3)
        for n in 1...5 { h.change(key: nil, capture: { self.state(n) }) { true } }
        var undone: [Int] = []
        while let s = h.undo(current: nil) { undone.append(s.slot) }
        XCTAssertEqual(undone, [5, 4, 3])
    }

    func testRedo() {
        let h = makeHistory()
        h.change(key: nil, capture: { self.state(1) }) { true }
        h.change(key: nil, capture: { self.state(2) }) { true }
        XCTAssertEqual(h.undo(current: state(3))?.slot, 2)
        XCTAssertEqual(h.undo(current: state(2))?.slot, 1)
        XCTAssertTrue(h.canRedo)
        XCTAssertEqual(h.redo(current: state(1))?.slot, 2)
        XCTAssertEqual(h.redo(current: state(2))?.slot, 3)
        XCTAssertNil(h.redo(current: state(3)))
        XCTAssertEqual(h.undo(current: state(3))?.slot, 2)
        h.change(key: nil, capture: { self.state(9) }) { true }          // a new change drops redo
        XCTAssertFalse(h.canRedo)
        XCTAssertEqual(h.undo(current: nil)?.slot, 9)
    }

    func testUndoBreaksMerge() {
        let h = makeHistory()
        var captures = 0
        let capture = { () -> SessionState? in captures += 1; return self.state(captures) }
        h.change(key: "len:2", capture: capture) { true }
        _ = h.undo(current: state(0))
        h.change(key: "len:2", capture: capture) { true }
        XCTAssertEqual(captures, 2)
    }
}

final class WorkspaceTests: XCTestCase {
    private func makeWorkspace(seed: Int32 = 11) -> Workspace {
        Workspace(session: Session(dice: Dice(seed: seed)), history: History(now: { 0 }))
    }

    private func tracks(_ w: Workspace) -> [TrackSnapshot] { w.session.snapshotTracks() }

    func testStartRollsAndStoresSlotOne() {
        let w = makeWorkspace()
        w.start(nil)
        XCTAssertEqual(w.session.tracks.count, LANES.count)
        XCTAssertEqual(w.activeSlot, 0)
        XCTAssertTrue(w.slotIsStored(0))
        XCTAssertFalse(w.slotIsStored(1))
        XCTAssertFalse(w.canUndo)
    }

    func testSlotSwitching() {
        let w = makeWorkspace()
        w.start(nil)
        let a = tracks(w)
        XCTAssertTrue(w.selectSlot(1))                    // empty slot: a copy of the one you leave
        XCTAssertEqual(tracks(w), a)
        XCTAssertTrue(w.slotIsStored(1))
        w.edit { w.session.rerollTrack(3) }
        w.edit { w.session.toggleMute(10) }
        let b = tracks(w)
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(w.selectSlot(0))                    // leaving slot 2 saves it
        XCTAssertEqual(tracks(w), a)
        XCTAssertTrue(w.selectSlot(1))
        XCTAssertEqual(tracks(w), b)
        XCTAssertFalse(w.selectSlot(1))                   // already there
        XCTAssertFalse(w.selectSlot(16))
    }

    func testSlotSwitchMovesSection() {
        let w = makeWorkspace()
        w.start(nil)
        let s0 = w.section
        w.edit { w.session.rerollTrack(1) }
        XCTAssertEqual(w.section, s0)                     // an edit stays in its section
        w.selectSlot(3)
        XCTAssertNotEqual(w.section, s0)
    }

    func testUndoRedoAcrossSlots() {
        let w = makeWorkspace()
        w.start(nil)
        let a = tracks(w)
        w.selectSlot(2)
        w.edit { w.session.rerollTrack(0) }
        let b = tracks(w)
        XCTAssertTrue(w.undo())                           // the reroll
        XCTAssertEqual(tracks(w), a)
        XCTAssertEqual(w.activeSlot, 2)
        XCTAssertTrue(w.undo())                           // the slot switch
        XCTAssertEqual(w.activeSlot, 0)
        XCTAssertEqual(tracks(w), a)
        XCTAssertFalse(w.undo())
        XCTAssertTrue(w.redo())
        XCTAssertEqual(w.activeSlot, 2)
        XCTAssertTrue(w.redo())
        XCTAssertEqual(tracks(w), b)
        XCTAssertFalse(w.redo())
    }

    func testUndoRestoresGlobals() {
        let w = makeWorkspace()
        w.start(nil)
        let g = w.session.snapshotGlobals()
        w.edit { w.session.roll() }
        XCTAssertNotEqual(w.session.snapshotGlobals(), g)
        w.undo()
        XCTAssertEqual(w.session.snapshotGlobals(), g)
    }

    func testCheckpoint() {
        let w = makeWorkspace()
        w.start(nil)
        XCTAssertFalse(w.reloadCheckpoint())
        w.saveCheckpoint()
        let saved = w.session.snapshot()
        w.edit { w.session.roll() }
        w.selectSlot(5)
        XCTAssertTrue(w.reloadCheckpoint())
        XCTAssertEqual(w.session.snapshot(), saved)
        XCTAssertEqual(w.activeSlot, 0)
        XCTAssertTrue(w.undo())                           // reload can be undone
        XCTAssertEqual(w.activeSlot, 5)
    }

    func testLoadWebSnapshot() {
        let w = makeWorkspace()
        w.start(nil)
        let other = Session(dice: Dice(seed: 99))
        other.roll()
        let json = other.snapshot()!.json()
        XCTAssertTrue(w.load(Snapshot.fromJSON(json)!))
        XCTAssertEqual(w.session.snapshot()!.json(), json)
        XCTAssertEqual(w.document?.bank.get(0), other.snapshotTracks())   // stored in the active slot
        XCTAssertTrue(w.undo())
        XCTAssertNotEqual(w.session.snapshot()!.json(), json)
        XCTAssertNil(Snapshot.fromJSON(Data("{\"v\":3}".utf8)))
        XCTAssertNil(Snapshot.fromJSON(Data("not json".utf8)))
    }

    /// The saved document brings back the exact session, bank and checkpoint, and the same pattern for
    /// the audio unit.
    func testDocumentRoundTrip() throws {
        let w = makeWorkspace()
        w.start(nil)
        w.tryEdit { w.session.setMaster(64) }
        w.saveCheckpoint()
        w.selectSlot(4)
        w.edit { w.session.rerollTrack(6) }
        w.edit { w.session.toggleSolo(2) }
        w.tryEdit { w.session.setTrackLen(9, 11) }
        let doc = try XCTUnwrap(w.document)
        let data = doc.json()

        let back = try XCTUnwrap(SequencerDocument.fromJSON(data))
        XCTAssertEqual(back, doc)
        let w2 = makeWorkspace(seed: 1234)
        w2.start(back)
        XCTAssertEqual(w2.document, doc)
        XCTAssertEqual(w2.activeSlot, 4)
        XCTAssertTrue(w2.hasCheckpoint)
        XCTAssertFalse(w2.canUndo)

        var p1 = w.session.makePattern(), p2 = w2.session.makePattern()
        XCTAssertEqual(memcmp(&p1, &p2, MemoryLayout<DTPattern>.size), 0)
    }

    func testStartFromBankWhenCurrentIsBad() throws {
        let w = makeWorkspace()
        w.start(nil)
        w.selectSlot(3)
        w.edit { w.session.rerollTrack(1) }
        w.storeActive()
        var doc = try XCTUnwrap(w.document)
        doc.current.globals.scale = "no-such-scale"
        let w2 = makeWorkspace(seed: 5)
        w2.start(doc)
        XCTAssertEqual(w2.activeSlot, 3)
        XCTAssertEqual(w2.session.snapshotTracks(), w.session.snapshotTracks())
    }

    func testFactoryPresets() throws {
        let all = FactoryPreset.all
        XCTAssertEqual(Set(all.map(\.name)).count, all.count)
        for p in all {
            let s = p.snapshot()
            XCTAssertEqual(s, p.snapshot(), "\(p.name): the same every time")
            XCTAssertEqual(s.globals.steps, p.steps)
            XCTAssertEqual(s.globals.bpm, p.bpm)
            XCTAssertTrue(Session.canRestore(s), p.name)
            if !p.micro { XCTAssertEqual(SCALES.first { $0.key == s.globals.scale }?.ppo, 12, p.name) }
            let doc = p.document()
            XCTAssertEqual(doc.current, s)
            XCTAssertEqual(doc.bank.get(0), s.tracks)
        }
        // loading one into a running workspace: undoable, into the active slot
        let w = makeWorkspace()
        w.start(nil)
        w.selectSlot(2)
        XCTAssertTrue(w.load(all[7].snapshot()))
        XCTAssertEqual(w.session.steps, 128)
        XCTAssertEqual(w.document?.bank.get(2), all[7].snapshot().tracks)
        w.undo()
        XCTAssertEqual(w.session.steps, 16)
    }

    func testBankDecodesLeniently() throws {
        let json = #"{"v":1,"active":42,"slots":[null,"junk",[]]}"#
        let bank = try JSONDecoder().decode(PatternBank.self, from: Data(json.utf8))
        XCTAssertEqual(bank.active, 15)
        XCTAssertEqual(bank.slots.count, 16)
        XCTAssertFalse(bank.has(0))
        XCTAssertFalse(bank.has(1))
        XCTAssertTrue(bank.has(2))
        XCTAssertNil(bank.globals)
    }
}

/// A session before its first roll or restore has no scale: edits that need one must do nothing, not crash.
final class UnrolledSessionTests: XCTestCase {
    func testSetMasterBeforeRollDoesNothing() {
        let s = Session(dice: Dice(seed: 1))
        XCTAssertFalse(s.setMaster(32))
        XCTAssertEqual(s.steps, 16)
        s.roll()
        XCTAssertTrue(s.setMaster(32))
        XCTAssertEqual(s.steps, 32)
    }
}
