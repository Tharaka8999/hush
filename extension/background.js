importScripts("shared.js");
const { site, mayOpen } = HushShared;

const allowedSites = async () => (await chrome.storage.local.get({ allowed: [] })).allowed;
const hostOf = (address) => { try { return new URL(address).hostname; } catch { return ""; } };

async function setAllowed(host, allow) {
  const name = site(host);
  const others = (await allowedSites()).filter((item) => item !== name);
  await chrome.storage.local.set({ allowed: allow ? [...others, name] : others });
}

// MARK: Backup for windows that get past the page script

const blankTabs = new Map(); // new empty tabs, waiting to see where they go

chrome.webNavigation.onCreatedNavigationTarget.addListener((details) => {
  if (/^https?:/.test(details.url)) judge(details, details.url);
  else blankTabs.set(details.tabId, { ...details, until: Date.now() + 10000 });
});
chrome.webNavigation.onBeforeNavigate.addListener(({ tabId, frameId, url }) => {
  const source = frameId === 0 && /^https?:/.test(url) && blankTabs.get(tabId);
  if (!source) return;
  blankTabs.delete(tabId);
  if (source.until > Date.now()) judge(source, url);
});
chrome.tabs.onRemoved.addListener((tabId) => blankTabs.delete(tabId));

/** Closes a new tab unless the address is fine or the person clicked a link to it. */
async function judge({ sourceTabId, sourceFrameId, tabId }, url) {
  const source = await chrome.tabs.get(sourceTabId).catch(() => null);
  const host = hostOf(source?.url);
  if (mayOpen(url, host) || (await allowedSites()).includes(site(host))) return;
  const ask = (frameId) => chrome.tabs.sendMessage(sourceTabId, { type: "wanted", url }, { frameId }).catch(() => undefined);
  const answers = await Promise.all([...new Set([0, sourceFrameId])].map(ask));
  // No answer means the page loaded before Hush did, so there's nothing to go on.
  if (answers.includes(true) || !answers.includes(false)) return;
  await chrome.tabs.remove(tabId).catch(() => {});
  report(sourceTabId, url);
}

// MARK: Messages

async function report(tabId, url) {
  chrome.tabs.sendMessage(tabId, { type: "notice", url }, { frameId: 0 }).catch(() => {});
  const count = Number(await chrome.action.getBadgeText({ tabId }).catch(() => 0)) || 0;
  chrome.action.setBadgeText({ tabId, text: String(Math.min(count + 1, 999)) }).catch(() => {});
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  const tab = sender.tab;
  const opens = /^https?:/.test(message.url ?? "");
  if (message.type === "blocked" && tab && opens) {
    allowedSites().then((list) => { if (!list.includes(site(hostOf(tab.url)))) report(tab.id, message.url); });
  } else if (message.type === "open" && tab && opens) {
    chrome.tabs.create({ url: message.url, openerTabId: tab.id, index: tab.index + 1 });
  } else if (message.type === "allow" && tab) {
    setAllowed(hostOf(tab.url), true).then(() => chrome.tabs.reload(tab.id));
  } else if (message.type === "set" && !tab) { // from the toolbar panel
    setAllowed(message.host, message.allow).then(() => reply(true));
    return true;
  }
});
