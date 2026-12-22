// Answers Retouche, through native messaging: only the app on this Mac can ask, never a page.
//
// Chrome and Firefox start a relay, and both ways go through its port. In Safari, the port brings
// what the app asks, and the answer goes to the extension's native part, inside the app.
const HOST = "app.retouche.link";
const BROWSER = { "safari-web-extension:": "safari", "moz-extension:": "firefox" }[new URL(chrome.runtime.getURL("")).protocol] ?? "chromium";
let port = null;

function connect() {
  if (port) return;
  port = chrome.runtime.connectNative(HOST);
  port.onMessage.addListener(async (message) => {
    const request = message.userInfo ?? message;
    if (request.type !== "snapshot") return;
    let snapshot;
    try {
      snapshot = await takeSnapshot();
    } catch (error) {
      console.warn("Retouche: no snapshot,", error.message);
    }
    const answer = { id: request.id, browser: BROWSER, snapshot };
    if (BROWSER === "safari") await chrome.runtime.sendNativeMessage(HOST, answer);
    else port?.postMessage(answer);
  });
  port.onDisconnect.addListener(() => {
    // Not set up yet, or Retouche moved: the alarm tries again.
    void chrome.runtime.lastError;
    port = null;
  });
}

// Whether Retouche is there to ask.
async function isConnected() {
  connect();
  if (BROWSER === "safari") {
    const answer = await chrome.runtime.sendNativeMessage(HOST, { type: "status" }).catch(() => undefined);
    return answer?.connected === true;
  }
  // A relay that cannot start hangs up at once.
  await new Promise((done) => setTimeout(done, 300));
  return port !== null;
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
  const registered = await chrome.scripting.getRegisteredContentScripts();
  if (registered.length) await chrome.scripting.unregisterContentScripts({ ids: registered.map(({ id }) => id) });
  if (!matches.length) return;
  const scripts = [{ id: "sites", matches, js: ["page.js"], runAt: "document_start", world: "MAIN" }];
  if (BROWSER === "safari") scripts.push({ id: "wake", matches, js: ["wake.js"], runAt: "document_start" });
  await chrome.scripting.registerContentScripts(scripts);
}

chrome.runtime.onInstalled.addListener(() => { registerSites(); connect(); });
chrome.runtime.onStartup.addListener(connect);
chrome.permissions.onAdded.addListener(registerSites);
chrome.permissions.onRemoved.addListener(registerSites);
chrome.runtime.onMessage.addListener((message, _sender, reply) => {
  if (message === "wake") connect();
  if (message !== "status") return;
  isConnected().then((connected) => reply({ connected }));
  return true;
});
chrome.alarms?.create("connect", { periodInMinutes: 1 });
chrome.alarms?.onAlarm.addListener(connect);
connect();
