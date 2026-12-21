(async () => {
  const status = document.getElementById("status");
  const button = document.getElementById("site");
  const { connected } = await chrome.runtime.sendMessage("status");
  status.textContent = connected
    ? "Connected to Retouche."
    : "Not connected. In Retouche, open Settings, Browsers, and set this browser up.";

  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  // Opening this popup gives access to the page in front (activeTab), so its address is known.
  const url = tab?.url && new URL(tab.url);
  if (!url || !["http:", "https:"].includes(url.protocol)) {
    button.hidden = false;
    button.textContent = "Allow on Other Sites…";
    button.onclick = () => chrome.permissions.request({ origins: ["http://*/*", "https://*/*"] });
    return;
  }
  const origins = [`${url.protocol}//${url.hostname}/*`];
  const allowed = await chrome.permissions.contains({ origins });
  button.hidden = false;
  button.disabled = allowed;
  button.textContent = allowed ? `On for ${url.hostname}` : `Turn On for ${url.hostname}`;
  button.onclick = async () => {
    if (await chrome.permissions.request({ origins })) {
      button.disabled = true;
      button.textContent = "On: reload the page";
    }
  };
})();
