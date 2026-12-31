const find = (id) => document.getElementById(id);

(async () => {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!/^https?:/.test(tab?.url ?? "")) {
    find("status").textContent = "Popups can't be blocked on this page.";
    return;
  }
  const host = new URL(tab.url).hostname;
  const name = HushShared.site(host);
  const { allowed } = await chrome.storage.local.get({ allowed: [] });
  const count = Number(await chrome.action.getBadgeText({ tabId: tab.id })) || 0;
  find("site").textContent = name;
  find("choice").hidden = false;
  find("on").checked = !allowed.includes(name);
  const active = await chrome.tabs.sendMessage(tab.id, { type: "active" }, { frameId: 0 }).catch(() => undefined);
  if (active === undefined) find("status").textContent = "Not protected yet. Reload this page to start blocking.";
  else if (!active) find("status").textContent = "Popups are allowed on this site.";
  else find("status").textContent = count === 1 ? "1 popup blocked on this page" : `${count} popups blocked on this page`;
  find("on").addEventListener("change", async (event) => {
    await chrome.runtime.sendMessage({ type: "set", host, allow: !event.target.checked });
    await chrome.tabs.reload(tab.id);
    window.close();
  });
})();
