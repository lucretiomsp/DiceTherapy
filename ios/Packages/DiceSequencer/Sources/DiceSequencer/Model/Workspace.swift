// Everything a user works with besides the sound: the session, the pattern bank, undo/redo and the
// checkpoint (SAVE / RELOAD), and the document they are saved in. The web app's js/app.js logic for
// slots, undo and the temporary save, without the UI. Main thread only, like the Session.
//
// One difference from the web: picking another slot while playing switches the session at once, and
// the audio unit holds the new pattern until the next bar line (DTPattern.section). So the slot you
// see is always the slot you edit, and edits made while the switch waits go to the new slot.

import Foundation

/// What a host project (the AU's fullState) and the standalone app save: the live session, the pattern
/// bank and the checkpoint. Undo history is not saved, as on the web.
public struct SequencerDocument: Codable, Equatable, Sendable {
    public var v = 1
    public var current: Snapshot
    public var bank: PatternBank
    public var checkpoint: SessionState?

    public init(current: Snapshot, bank: PatternBank, checkpoint: SessionState? = nil) {
        self.current = current; self.bank = bank; self.checkpoint = checkpoint
    }

    public func json() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }

    public static func fromJSON(_ data: Data) -> SequencerDocument? { try? JSONDecoder().decode(SequencerDocument.self, from: data) }
}

public final class Workspace {
    public let session: Session
    public let history: History
    public private(set) var bank = PatternBank()
    public private(set) var checkpoint: SessionState?
    /// Goes up whenever the session moves to another slot or to an undone, reloaded, imported or preset
    /// state: a pattern of a new section is one the audio unit may hold back until the bar line.
    public private(set) var section: UInt32 = 0

    public init(session: Session = Session(), history: History = History()) {
        self.session = session
        self.history = history
    }

    public var activeSlot: Int { bank.active }
    public func slotIsStored(_ i: Int) -> Bool { bank.has(i) }

    /// Starts from a document; without one (or if it cannot be read), from a fresh roll. Clears undo.
    /// As the web's start(): the live session, else the bank's active slot, else a roll.
    public func start(_ doc: SequencerDocument?) {
        history.clear()
        bank = doc?.bank ?? PatternBank()
        checkpoint = doc?.checkpoint
        section &+= 1
        let fromCurrent = doc.map { Session.canRestore($0.current) && session.restore($0.current) } ?? false
        if !fromCurrent {
            let b = bank
            let fromBank = b.globals.map(session.restoreGlobals) == true && b.get(b.active).map { session.restoreTracks($0) } == true
            if !fromBank { session.roll() }
        }
        if !bank.has(bank.active) { storeActive() }   // first start: slot 1 is this pattern
    }

    public var document: SequencerDocument? {
        session.snapshot().map { SequencerDocument(current: $0, bank: bank, checkpoint: checkpoint) }
    }

    /* ------------------------------ edits ----------------------------- */

    /// Every change to the pattern goes through here, so undo can take it back. Same key soon after:
    /// one undo step (see History).
    public func edit(key: String? = nil, _ fn: () -> Void) {
        history.change(key: key, capture: capture) { fn(); return true }
    }

    /// edit, for a change that may do nothing: fn returns false then, and no undo step is taken.
    @discardableResult
    public func tryEdit(key: String? = nil, _ fn: () -> Bool) -> Bool {
        history.change(key: key, capture: capture, fn)
    }

    /* -------------------------- pattern slots ------------------------- */

    /// The session's tracks into the active slot, the globals beside them.
    public func storeActive() {
        bank.put(bank.active, session.snapshotTracks())
        bank.globals = session.snapshotGlobals()
    }

    /// Leaving a slot saves it; an empty slot starts as a copy of the one you leave. Undo goes back to
    /// the slot you left. False if i is already the active slot.
    @discardableResult
    public func selectSlot(_ i: Int) -> Bool {
        guard i != bank.active, i >= 0, i < PatternBank.slotCount else { return false }
        storeActive()
        edit {
            if !(bank.get(i).map { session.restoreTracks($0) } ?? false) { bank.put(i, session.snapshotTracks()) }
            bank.active = i
        }
        section &+= 1
        return true
    }

    /* ------------------- undo, temporary save, reload ------------------ */

    public var canUndo: Bool { history.canUndo }
    public var canRedo: Bool { history.canRedo }
    public var hasCheckpoint: Bool { checkpoint != nil }

    @discardableResult
    public func undo() -> Bool {
        guard let s = history.undo(current: capture()) else { return false }
        apply(s)
        return true
    }

    @discardableResult
    public func redo() -> Bool {
        guard let s = history.redo(current: capture()) else { return false }
        apply(s)
        return true
    }

    public func saveCheckpoint() { checkpoint = capture() }

    /// RELOAD can be undone too.
    @discardableResult
    public func reloadCheckpoint() -> Bool {
        guard let s = checkpoint else { return false }
        edit { apply(s) }
        return true
    }

    /// A web snapshot (or a preset) into the active slot, undoably. False (nothing changed) if it cannot
    /// be restored.
    @discardableResult
    public func load(_ d: Snapshot) -> Bool {
        guard Session.canRestore(d) else { return false }
        let ok = tryEdit { session.restore(d) }
        if ok { storeActive(); section &+= 1 }
        return ok
    }

    /* ----------------------------- private ---------------------------- */

    /// A state: the playing slot, the globals and that slot's tracks.
    private func capture() -> SessionState? {
        session.snapshotGlobals().map { SessionState(slot: bank.active, globals: $0, tracks: session.snapshotTracks()) }
    }

    /// Puts a state back: its slot becomes the playing one (the slot you were on is stored first), and
    /// the slot holds the state from now on.
    private func apply(_ s: SessionState) {
        if s.slot != bank.active { storeActive(); bank.active = min(PatternBank.slotCount - 1, max(0, s.slot)) }
        session.restoreGlobals(s.globals)
        session.restoreTracks(s.tracks)
        storeActive()
        section &+= 1
    }
}
