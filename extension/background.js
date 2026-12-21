// Answers Retouche, through the relay the browser starts (native messaging): only the app on this
// Mac can ask, never a page.
const HOST = "app.retouche.link";
let port = null;

function connect() {
  if (port) return;
  port = chrome.runtime.connectNative(HOST);
  port.onMessage.addListener(async (request) => {
    if (request.type !== "snapshot") return;
    let snapshot;
    try {
      snapshot = await takeSnapshot();
    } catch (error) {
      console.warn("Retouche: no snapshot,", error.message);
    }
    port?.postMessage({ id: request.id, snapshot });
  });
  port.onDisconnect.addListener(() => {
    // Not set up yet, or Retouche moved: the alarm tries again.
    void chrome.runtime.lastError;
    port = null;
  });
}

async function takeSnapshot() {
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (!tab?.id) return undefined;
  const zoom = await chrome.tabs.getZoom(tab.id);
  const ask = () => chrome.scripting.executeScript({
    target: { tabId: tab.id }, world: "MAIN", args: [zoom],
    func: (zoom) => window.__retouche?.snapshot(zoom),
  });
  let [result] = await ask();
  if (!result?.result) {
    // Open since before the extension: its errors so far are lost, not its elements.
    await chrome.scripting.executeScript({ target: { tabId: tab.id }, world: "MAIN", files: ["page.js"] });
    [result] = await ask();
  }
  return result?.result ?? undefined;
}

// The sites the user added: their script is registered again after an update.
async function registerSites() {
  const { origins = [] } = await chrome.permissions.getAll();
  const local = new Set(chrome.runtime.getManifest().host_permissions);
  const matches = origins.filter((origin) => !local.has(origin));
  const [registered] = await chrome.scripting.getRegisteredContentScripts({ ids: ["sites"] });
  if (registered) await chrome.scripting.unregisterContentScripts({ ids: ["sites"] });
  if (matches.length) {
    await chrome.scripting.registerContentScripts([
      { id: "sites", matches, js: ["page.js"], runAt: "document_start", world: "MAIN" },
    ]);
  }
}

chrome.runtime.onInstalled.addListener(() => { registerSites(); connect(); });
chrome.runtime.onStartup.addListener(connect);
chrome.permissions.onAdded.addListener(registerSites);
chrome.permissions.onRemoved.addListener(registerSites);
chrome.runtime.onMessage.addListener((message, _sender, reply) => {
  if (message !== "status") return;
  connect();
  // A relay that cannot start hangs up at once.
  setTimeout(() => reply({ connected: port !== null }), 300);
  return true;
});
chrome.alarms?.create("connect", { periodInMinutes: 1 });
chrome.alarms?.onAlarm.addListener(connect);
connect();
