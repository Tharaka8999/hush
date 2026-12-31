// Runs inside the page before its own scripts, so it can refuse new windows before they open.
(() => {
  const { mayOpen, isCover } = globalThis.HushShared;
  delete globalThis.HushShared;

  const nativeOpen = window.open;
  const nativeClick = HTMLElement.prototype.click;
  const nativeDispatch = EventTarget.prototype.dispatchEvent;
  const nativeSubmit = HTMLFormElement.prototype.submit;
  const ancestors = location.ancestorOrigins;
  const pageHost = ancestors?.length ? hostOf(ancestors[ancestors.length - 1]) : location.hostname;
  let clicked = { href: "", time: 0 };
  let off = false;
  // Sent on allowed sites. A page that fakes it still faces the background worker's check.
  document.addEventListener("hush:off", () => { off = true; });

  function hostOf(address) { try { return new URL(address).hostname; } catch { return ""; } }

  // Remembers the link a person really clicked, so sites that open it with a script still work.
  for (const type of ["pointerdown", "click"]) {
    addEventListener(type, (event) => {
      if (!event.isTrusted) return;
      const link = event.composedPath().find((node) => node.localName === "a" && node.href);
      clicked = { href: link && !isCover(link) ? String(link.href) : "", time: Date.now() };
    }, true);
  }

  function refuse(address) {
    if (off || mayOpen(address, pageHost)) return false;
    if (clicked.href === address && Date.now() - clicked.time < 2000) return false;
    nativeDispatch.call(document, new CustomEvent("hush:blocked", { detail: address }));
    return true;
  }

  // Ad scripts retry on the next click if they get nothing back, so they get a window that does nothing.
  function pretendWindow() {
    const nothing = () => {};
    const pretend = {
      closed: false, opener: null, name: "", location: { href: "about:blank", assign: nothing, replace: nothing, reload: nothing },
      document: { write: nothing, writeln: nothing, open: nothing, close: nothing },
      close() { pretend.closed = true; },
    };
    for (const name of ["focus", "blur", "postMessage", "moveTo", "resizeTo", "addEventListener", "removeEventListener"]) pretend[name] = nothing;
    setTimeout(() => { pretend.closed = true; }, 3000);
    return pretend;
  }

  const absolute = (address) => { try { return new URL(address, document.baseURI).href; } catch { return ""; } };
  const staysHere = (name) => /^_(self|top|parent)$/i.test(name ?? "");

  window.open = function open(address, name, ...rest) {
    if (address && !staysHere(name) && refuse(absolute(String(address)))) return pretendWindow();
    return nativeOpen.call(this ?? window, ...arguments);
  };

  function opensElsewhere(node, event) {
    const link = node instanceof Element && node.closest("a[href], area[href]");
    if (!link || link.hasAttribute("download")) return false;
    const target = link.target || document.querySelector("base[target]")?.target || "";
    const newTab = (target && !staysHere(target)) || event?.ctrlKey || event?.metaKey || event?.shiftKey || event?.button === 1;
    return newTab && refuse(String(link.href));
  }

  HTMLElement.prototype.click = function click() {
    if (!opensElsewhere(this)) return nativeClick.call(this);
  };
  EventTarget.prototype.dispatchEvent = function dispatchEvent(event) {
    if (event instanceof MouseEvent && event.type === "click" && opensElsewhere(this, event)) return true;
    return nativeDispatch.call(this, event);
  };
  HTMLFormElement.prototype.submit = function submit() {
    const target = this.getAttribute("target");
    if (target && !staysHere(target) && refuse(absolute(this.getAttribute("action") ?? ""))) return;
    return nativeSubmit.call(this);
  };
})();
