import { $ } from "./dom.js";

// The keys at the top right: UNDO, SAVE, RELOAD (and PLAY, which ControlsView drives).
// UNDO is greyed out with nothing to undo, RELOAD with no temporary save yet.
//
// actions: { undo(), saveTemp(), reloadTemp() }
export class HeaderView {
  constructor() {
    this.undoBtn = $("#undo");
    this.saveBtn = $("#tempSave");
    this.reloadBtn = $("#tempReload");
  }

  bind(actions) {
    this.undoBtn.addEventListener("click", actions.undo);
    this.saveBtn.addEventListener("click", actions.saveTemp);
    this.reloadBtn.addEventListener("click", actions.reloadTemp);
  }

  render({ canUndo, hasSave }) {
    this.undoBtn.disabled = !canUndo;
    this.reloadBtn.disabled = !hasSave;
  }
}
