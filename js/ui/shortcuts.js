// Global keys: Space play/stop, D roll, R regenerate, Cmd/Ctrl + Z undo, Escape closes the dialog.
// actions: { togglePlay(), roll(), regenerate(), undo(), closeModal() }
export function bindShortcuts(actions) {
  const typing = e => e.target.matches("input, textarea, select");
  document.addEventListener("keydown", e => {
    if (typing(e)) return;
    if ((e.metaKey || e.ctrlKey) && !e.shiftKey && !e.altKey && (e.key === "z" || e.key === "Z")) { e.preventDefault(); actions.undo(); return; }
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    if (e.key === "Escape") { actions.closeModal(); return; }
    if (e.code === "Space") { e.preventDefault(); if (!e.repeat) actions.togglePlay(); }
    else if (e.key === "d" || e.key === "D") actions.roll();
    else if (e.key === "r" || e.key === "R") actions.regenerate();
  });
  document.addEventListener("keyup", e => { if (e.code === "Space" && !typing(e)) e.preventDefault(); });
}
