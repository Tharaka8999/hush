// Tests the extension with real clicks in a temporary Chrome profile. Your own Chrome isn't touched.
// Usage: node Tests/extension_test.mjs [folder for a screenshot]
// Set PART=0/2 and PART=1/2 to split the cases between two runs.
import { spawn } from "node:child_process";
import http from "node:http";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

const AD = "http://ads.example/landing";
const page = (body, script = "") => `<!doctype html><meta charset=utf-8><style>body{margin:0;font:16px sans-serif}
  #real{position:absolute;left:100px;top:100px;width:200px;height:60px}</style>${body}<script>window.hits=0;${script}</script>`;
const REAL = `<button id=real onclick="hits++">Play</button>`;
const cover = (tag = "div", more = "") => `<${tag} id=cover ${more} style="position:fixed;inset:0;z-index:99;display:block"></${tag}>`;

// Each case clicks at (200,130), where the real button or link sits.
const cases = [
  ["blocks window.open on click", page(REAL, `document.addEventListener("click",()=>window.open("${AD}"))`), { created: 0, tabs: 0, hits: 1, notice: true }],
  ["invisible layer: first click reaches the button", page(REAL + cover(), `cover.onclick=()=>window.open("${AD}")`), { created: 0, tabs: 0, hits: 1, notice: true }],
  ["invisible layer acting on mousedown", page(REAL + cover(), `cover.onmousedown=()=>window.open("${AD}")`), { created: 0, tabs: 0, hits: 1, notice: true }],
  ["invisible ad link over the page", page(REAL + cover("a", `href="${AD}" target=_blank`)), { created: 0, tabs: 0, hits: 1, notice: true }],
  ["scripted link click", page(REAL, `document.addEventListener("click",e=>{if(!e.isTrusted)return;const a=document.createElement("a");a.href="${AD}";a.target="_blank";a.click()})`), { created: 0, tabs: 0, hits: 1, notice: true }],
  ["scripted link event", page(REAL, `real.addEventListener("click",()=>{const a=document.createElement("a");a.href="${AD}";a.target="_blank";document.body.append(a);a.dispatchEvent(new MouseEvent("click",{bubbles:true}))})`), { created: 0, tabs: 0, hits: 1, notice: true }],
  ["window.open borrowed from a fresh frame", page(REAL, `real.addEventListener("click",()=>{const f=document.createElement("iframe");document.body.append(f);f.contentWindow.open("${AD}")})`), { tabs: 0, hits: 1, notice: true }],
  ["blank window sent to an ad", page(REAL, `real.addEventListener("click",()=>{const w=window.open("about:blank");setTimeout(()=>{w.location="${AD}"},200)})`), { tabs: 0, hits: 1, notice: true }],
  ["popup from an embedded frame", page(`<iframe src="http://player.example/frame" style="position:absolute;inset:0;width:600px;height:400px;border:0"></iframe>`), { created: 0, tabs: 0, notice: true }],
  ["popup on a link still follows the link", page(`<a id=real href="/next">Next</a>`, `document.addEventListener("click",()=>window.open("${AD}"))`), { created: 0, tabs: 0, url: "/next" }],
  ["normal link to another site opens", page(`<a id=real href="http://other.example/article" target=_blank>Read</a>`), { tabs: 1, notice: false }],
  ["link opened by the site's own script", page(`<a id=real href="http://other.example/article">Read</a>`, `real.onclick=e=>{e.preventDefault();window.open(real.href)}`), { tabs: 1, notice: false }],
  ["Command-click on a link", page(`<a id=real href="http://other.example/article">Read</a>`), { tabs: 1, notice: false, meta: true }],
  ["same-site window opens", page(REAL, `real.addEventListener("click",()=>window.open("http://help.site.example/chat"))`), { tabs: 1, hits: 1, notice: false }],
  ["Google sign-in window opens", page(REAL, `real.addEventListener("click",()=>{window.w=window.open("https://accounts.google.com/o/oauth2/auth")})`), { tabs: 1, hits: 1, notice: false }],
  ["blank window the site writes to", page(REAL, `real.addEventListener("click",()=>{window.open("").document.write("<p>Receipt")})`), { tabs: 1, hits: 1, notice: false }],
  ["form that opens another site", page(`<form action="http://other.example/search" target=_blank><button id=real name=q value=1>Search</button></form>`), { tabs: 1, notice: false }],
  ["visible dialog background is kept", page(REAL + `<div id=cover style="position:fixed;inset:0;z-index:99;background:rgba(0,0,0,.5)"></div>`, `cover.onclick=()=>window.open("${AD}")`), { created: 0, tabs: 0, hits: 0, notice: true, cover: true }],
];

const server = http.createServer((request, response) => {
  response.setHeader("content-type", "text/html");
  if (request.url === "/generate_204") { response.statusCode = 204; return response.end(); } // Chrome's own network check
  const index = request.url.match(/^\/case(\d+)/)?.[1];
  if (index) return response.end(cases[index][1]);
  if (request.url === "/frame") return response.end(page(REAL, `document.addEventListener("click",()=>window.open("${AD}"))`));
  response.end("<title>ok</title>ok");
});
await new Promise((done) => server.listen(0, "127.0.0.1", done));

const profile = mkdtempSync(path.join(tmpdir(), "hush-chrome-"));
const chrome = spawn("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", [
  "--headless=new", "--remote-debugging-pipe", "--enable-unsafe-extension-debugging", `--user-data-dir=${profile}`, "--no-first-run",
  "--disable-background-networking", "--disable-popup-blocking", "--window-size=900,700",
  `--host-resolver-rules=MAP * 127.0.0.1:${server.address().port}`, "about:blank",
], { stdio: ["ignore", "ignore", "ignore", "pipe", "pipe"] });

let nextId = 0, buffer = "", created = 0;
const waiting = new Map();
chrome.stdio[4].on("data", (chunk) => {
  buffer += chunk;
  const parts = buffer.split("\0");
  buffer = parts.pop();
  for (const part of parts) {
    const message = JSON.parse(part);
    if (message.method === "Target.targetCreated" && message.params.targetInfo.type === "page") created++;
    const entry = waiting.get(message.id);
    if (!entry) continue;
    waiting.delete(message.id);
    message.error ? entry.fail(new Error(message.error.message)) : entry.done(message.result);
  }
});
const call = (method, params = {}, sessionId) => new Promise((done, fail) => {
  waiting.set(++nextId, { done, fail });
  chrome.stdio[3].write(JSON.stringify({ id: nextId, method, params, sessionId }) + "\0");
  setTimeout(() => fail(new Error(`${method} timed out`)), 10000).unref();
});
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const pages = async () => (await call("Target.getTargets")).targetInfos.filter((target) => target.type === "page");

async function open(url) {
  const { targetId } = await call("Target.createTarget", { url });
  const { sessionId } = await call("Target.attachToTarget", { targetId, flatten: true });
  const evaluate = async (expression) => (await call("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true }, sessionId)).result.value;
  for (let i = 0; i < 40 && (await evaluate("document.readyState")) !== "complete"; i++) await sleep(50);
  await sleep(250);
  const click = async (x, y, modifiers = 0) => {
    for (const type of ["mouseMoved", "mousePressed", "mouseReleased"]) {
      await call("Input.dispatchMouseEvent", { type, x, y, modifiers, button: type === "mouseMoved" ? "none" : "left", clickCount: 1 }, sessionId);
    }
  };
  return { targetId, sessionId, evaluate, click };
}

let failed = 0;
const check = (label, ok, detail) => { console.log(`${ok ? "PASS" : "FAIL"} ${label}${ok ? "" : "  " + JSON.stringify(detail)}`); if (!ok) failed++; };

try {
  await call("Extensions.loadUnpacked", { path: path.resolve(import.meta.dirname, "../extension") });
  await call("Target.setDiscoverTargets", { discover: true });
  await sleep(1000);
  const [part, parts] = (process.env.PART ?? "0/1").split("/").map(Number);
  const folder = path.resolve(import.meta.dirname, "../extension");
  check("page script has the current rules", readFileSync(`${folder}/shared.js`, "utf8") === readFileSync(`${folder}/shared-page.js`, "utf8"));

  for (const [index, [label, , want]] of cases.entries()) {
    if (index % parts !== part) continue;
    const tab = await open(`http://www.site.example/case${index}`);
    const before = new Set((await pages()).map((target) => target.targetId));
    created = 0;
    await tab.click(200, 130, want.meta ? 4 : 0);
    await sleep(900);
    // Closing a tab after the fact can take a second on a busy Mac, so a mismatch gets a little longer.
    let extra, got, ok;
    for (const deadline = Date.now() + 2500; ; await sleep(150)) {
      extra = (await pages()).filter((target) => !before.has(target.targetId));
      got = {
        created,
        tabs: extra.length,
        hits: await tab.evaluate("window.hits"),
        notice: await tab.evaluate(`!!document.querySelector("hush-notice")`),
        url: await tab.evaluate("location.pathname"),
        cover: await tab.evaluate(`!!document.querySelector("#cover")?.offsetWidth`),
      };
      ok = Object.entries(want).every(([key, value]) => key === "meta" || got[key] === value);
      if (ok || Date.now() > deadline) break;
    }
    check(label, ok, { got, opened: extra.map((target) => target.url) });
    if (index === 0 && process.argv[2]) {
      const { data } = await call("Page.captureScreenshot", { format: "png" }, tab.sessionId);
      writeFileSync(path.join(process.argv[2], "notice.png"), Buffer.from(data, "base64"));
    }
    for (const target of [...extra, tab]) await call("Target.closeTarget", { targetId: target.targetId }).catch(() => {});
  }

  // The notice sits 16px from the bottom right corner; its buttons are along the bottom.
  const size = async (tab) => JSON.parse(await tab.evaluate("JSON.stringify([innerWidth,innerHeight])"));
  let tab = await open("http://www.site.example/case0");
  await tab.click(200, 130); await sleep(600);
  let [width, height] = await size(tab), before = (await pages()).length;
  await tab.click(width - 16 - 250, height - 16 - 26); await sleep(700);
  created = 0; await sleep(300);
  check("clicking the notice isn't passed to the site", (await tab.evaluate("window.hits")) === 1 && !(await tab.evaluate(`!!document.querySelector("hush-notice")`)), await tab.evaluate("window.hits"));
  check("Open anyway opens the page", (await pages()).length === before + 1 && (await pages()).some((target) => target.url === AD), await pages());

  await tab.click(200, 130); await sleep(600);
  before = (await pages()).length;
  await tab.click(width - 16 - 100, height - 16 - 26); await sleep(1200);
  await tab.click(200, 130); await sleep(900);
  check("Allow on this site stops blocking there", (await pages()).length === before + 1, (await pages()).map((target) => target.url));
} catch (error) {
  console.log("FAIL", error.message); failed++;
} finally {
  chrome.kill(); server.close();
  await new Promise((done) => chrome.exitCode === null && chrome.signalCode === null ? chrome.once("exit", done) : done());
  rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
console.log(failed ? `\n${failed} failed` : "\nAll passed");
process.exit(failed ? 1 : 0);
