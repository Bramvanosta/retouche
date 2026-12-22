// Safari puts the extension to sleep after two minutes, and what the app asks then never comes
// through. Whoever is about to capture a page moves the mouse over it first: that wakes it.
{
  let last = 0;
  const wake = () => {
    if (Date.now() - last < 15000) return;
    last = Date.now();
    // Fails once the extension was updated or turned off: the page keeps the old script.
    try { chrome.runtime.sendMessage("wake").catch(() => {}); } catch {}
  };
  for (const type of ["pointermove", "pointerdown", "keydown", "focus", "pageshow"]) {
    addEventListener(type, wake, { capture: true, passive: true });
  }
  wake();
}
