// Undo and redo (js/persistence/history.js, plus redo, which the web app does not have).
//
// A state is one SessionState: the playing pattern slot, the shared globals and that slot's tracks.
// Undo keeps the states from before each change, newest last (memento stack). Changes that come in a
// stream (dragging a note longer, moving the tempo slider, tapping Shift several times) share one
// undo step: a change with the same key within `merge` seconds of the last one adds no new step.

import Foundation

/// What undo, redo and the checkpoint (SAVE / RELOAD) put back.
public struct SessionState: Codable, Equatable, Sendable {
    public var slot: Int
    public var globals: SnapshotGlobals
    public var tracks: [TrackSnapshot]

    public init(slot: Int, globals: SnapshotGlobals, tracks: [TrackSnapshot]) {
        self.slot = slot; self.globals = globals; self.tracks = tracks
    }
}

public final class History {
    public let limit: Int
    /// seconds
    public let merge: Double
    private let now: () -> Double
    private var undoStates: [SessionState] = []
    private var redoStates: [SessionState] = []
    private var lastKey: String?
    private var lastAt = 0.0

    /// `now`: a clock in seconds (injectable for tests)
    public init(limit: Int = 50, merge: Double = 1.5, now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.limit = limit; self.merge = merge; self.now = now
    }

    public var canUndo: Bool { !undoStates.isEmpty }
    public var canRedo: Bool { !redoStates.isEmpty }

    /// Runs a change. The state from before it becomes an undo step, unless fn returns false (nothing
    /// changed) or the change merges with the previous one (same key, soon after). `capture` is only
    /// called when a step is really taken, so merged changes cost nothing. A change clears redo.
    @discardableResult
    public func change(key: String?, capture: () -> SessionState?, _ fn: () -> Bool) -> Bool {
        let t = now()
        let merging = key != nil && key == lastKey && t - lastAt < merge
        let before = merging ? nil : capture()
        guard fn() else { return false }
        if let before { push(before, to: &undoStates) }
        redoStates.removeAll()
        lastKey = key
        lastAt = t
        return true
    }

    /// The state to go back to; `current` (the state now) becomes the redo step.
    public func undo(current: SessionState?) -> SessionState? {
        lastKey = nil
        guard let s = undoStates.popLast() else { return nil }
        if let current { push(current, to: &redoStates) }
        return s
    }

    /// The state undo left; `current` becomes an undo step again.
    public func redo(current: SessionState?) -> SessionState? {
        lastKey = nil
        guard let s = redoStates.popLast() else { return nil }
        if let current { push(current, to: &undoStates) }
        return s
    }

    public func clear() {
        undoStates.removeAll()
        redoStates.removeAll()
        lastKey = nil
    }

    private func push(_ s: SessionState, to stack: inout [SessionState]) {
        stack.append(s)
        if stack.count > limit { stack.removeFirst() }
    }
}
