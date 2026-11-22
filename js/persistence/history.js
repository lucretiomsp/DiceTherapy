import { loadPref, savePref } from "../core/storage.js";

// A "state" here is one plain JSON object: { slot, globals, tracks } — the playing pattern slot,
// the shared globals (snapshotGlobals) and that slot's 16 tracks (snapshotTracks).

// Undo: the states from before each change, newest last (memento stack).
// Changes that come in a stream (dragging a note longer, moving the tempo slider, clicking Shift
// several times) share one undo step: a change with the same key within `merge` ms of the last
// one adds no new step.
export class History {
  #states = [];
  #lastKey = null;
  #lastAt = 0;

  constructor({ limit = 50, merge = 1500 } = {}) {
    this.limit = limit;
    this.merge = merge;
  }

  get canUndo() { return this.#states.length > 0; }

  // Run a change. The state from before it becomes an undo step, unless fn returns false
  // (nothing changed) or the change merges with the previous one (same key, soon after).
  // capture is only called when a step is really taken, so merged changes cost nothing.
  change(key, capture, fn) {
    const now = performance.now();
    const merging = key != null && key === this.#lastKey && now - this.#lastAt < this.merge;
    const before = merging ? null : capture();
    const result = fn();
    if (result === false) return false;
    if (before) {
      this.#states.push(before);
      if (this.#states.length > this.limit) this.#states.shift();
    }
    this.#lastKey = key;
    this.#lastAt = now;
    return result;
  }

  pop() {
    this.#lastKey = null;
    return this.#states.pop() || null;
  }
}

// The temporary save (SAVE / RELOAD): one state, kept in localStorage so it outlives a page reload.
const CHECKPOINT_KEY = "diceTherapy.checkpoint";
export const Checkpoint = {
  save(state) { savePref(CHECKPOINT_KEY, JSON.stringify(state)); },
  load() {
    try {
      const s = JSON.parse(loadPref(CHECKPOINT_KEY) || "null");
      return s && s.globals && Array.isArray(s.tracks) ? s : null;
    } catch (e) { return null; }
  },
  get exists() { return !!this.load(); },
};
