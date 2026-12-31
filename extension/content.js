// Runs beside the page, out of its reach: clears invisible layers, vouches for real clicks, and shows the notice.
(() => {
  const { site, mayOpen, isCover } = globalThis.HushShared;
  const ancestors = location.ancestorOrigins;
  const top = ancestors?.length ? ancestors[ancestors.length - 1] : location.href;
  const pageHost = URL.canParse(top) ? new URL(top).hostname : "";

  let wanted = [];                 // addresses the person chose to open
  let press = null;                // the latest real press: { target, x, y, type }
  let forwardOnClick = false;
  let host, root, timer, lastURL, name; // the notice
  const actions = new Map();
  let off = false;

  chrome.storage.local.get({ allowed: [] }).then(({ allowed }) => {
    if (!allowed.includes(site(pageHost))) return;
    off = true;
    document.dispatchEvent(new CustomEvent("hush:off"));
  });

  const send = (message) => chrome.runtime?.id && chrome.runtime.sendMessage(message).catch(() => {});
  const linkIn = (event) => event.composedPath().find((node) => node.localName === "a" && node.href);
  const want = (address, seconds) => {
    wanted = wanted.filter((item) => item.until > Date.now());
    if (address) wanted.push({ address: String(address), until: Date.now() + seconds * 1000 });
  };

  function remove(cover) {
    cover.style.setProperty("display", "none", "important");
    cover.style.setProperty("pointer-events", "none", "important");
  }

  /** Passes the click on to whatever the person was aiming at. */
  function forward() {
    const element = document.elementFromPoint(press.x, press.y);
    if (!element || isCover(element)) return;
    const link = element.closest("a[href]");
    if (link) want(link.href, 2);
    if (element instanceof HTMLElement) element.click();
    else element.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true }));
  }

  function blocked(address) {
    send({ type: "blocked", url: address });
    if (!press || Date.now() - press.time > 2000 || !isCover(press.target)) return;
    remove(press.target);
    // Blocked while the button is still down: wait for the click that follows.
    if (press.type === "click") setTimeout(forward, 0); else forwardOnClick = true;
  }

  // Clicks on the notice are handled here and never reach the site, which would treat them as another chance.
  for (const type of ["pointerdown", "mousedown", "pointerup", "mouseup", "click", "auxclick"]) {
    addEventListener(type, (event) => {
      if (!host || event.target !== host) return;
      event.stopImmediatePropagation();
      if (type !== "click" || !event.isTrusted) return;
      const aimed = event.detail ? root.elementFromPoint(event.clientX, event.clientY) : root.activeElement; // 0: keyboard
      actions.get(aimed)?.();
    }, true);
  }

  document.addEventListener("hush:blocked", (event) => {
    if (!off && typeof event.detail === "string" && /^https?:/.test(event.detail)) blocked(event.detail);
  });

  for (const type of ["pointerdown", "mousedown", "click", "auxclick", "contextmenu"]) {
    addEventListener(type, (event) => {
      if (!event.isTrusted) return;
      if (type === "click" && forwardOnClick) {
        forwardOnClick = false;
        event.preventDefault();
        event.stopImmediatePropagation();
        setTimeout(forward, 0);
        return;
      }
      press = { target: event.composedPath()[0], x: event.clientX, y: event.clientY, type, time: Date.now() };
      const link = linkIn(event);
      if (type === "contextmenu") {
        want(link?.href, 30);
        want(press.target.currentSrc || press.target.src, 30);
      } else if (!off && link && isCover(link) && !mayOpen(link.href, pageHost)) {
        if (type !== "click" && type !== "auxclick") return;
        event.preventDefault();
        event.stopImmediatePropagation();
        press.target = link;
        blocked(link.href);
      } else if (link) {
        want(link.href, 2);
      } else if (type === "click") {
        const button = event.composedPath().find((node) => node.form && node.type === "submit");
        if (button) want(button.hasAttribute("formaction") ? button.formAction : button.form.action, 2);
      }
    }, true);
  }

  // Ignores the query and fragment for forms, which add their fields to the address.
  const matches = (item, address) => item === address || item.split(/[?#]/)[0] === address.split(/[?#]/)[0];

  chrome.runtime.onMessage.addListener((message, _sender, reply) => {
    if (message.type === "active") reply(!off);
    if (message.type === "wanted") reply(wanted.some((item) => item.until > Date.now() && matches(item.address, message.url)));
    if (message.type === "notice" && window === window.top) notice(message.url);
  });

  // MARK: Notice

  function notice(address) {
    lastURL = address;
    if (!host) build();
    name.textContent = new URL(address).hostname;
    if (!host.isConnected) document.documentElement.append(host);
    clearTimeout(timer);
    timer = setTimeout(() => host.remove(), 6000);
  }

  function build() {
    host = document.createElement("hush-notice");
    host.style.cssText = "all:initial!important;position:fixed!important;right:16px!important;bottom:16px!important;z-index:2147483647!important";
    root = host.attachShadow({ mode: "closed" });
    const style = document.createElement("style");
    style.textContent = `
      :host { color-scheme: light dark; }
      div { font: 13px/1.4 system-ui, sans-serif; color: light-dark(#1d1d1f, #f5f5f7); background: light-dark(#fff, #2c2c2e);
            border: 1px solid light-dark(#d2d2d7, #48484a); border-radius: 10px; padding: 12px 14px; width: 280px;
            box-shadow: 0 4px 16px rgb(0 0 0 / .2); }
      p { margin: 0 0 10px; overflow-wrap: anywhere; }
      button { font: inherit; color: inherit; background: light-dark(#ececef, #48484a); border: 0; border-radius: 6px; padding: 5px 10px; margin-right: 6px; cursor: pointer; }
      button:hover { background: light-dark(#dedee3, #5a5a5e); }
      button:focus-visible { outline: 2px solid #0a84ff; outline-offset: 1px; }`;
    const card = document.createElement("div");
    card.setAttribute("role", "status");
    const line = document.createElement("p");
    name = document.createElement("strong");
    line.append("Popup blocked: ", name);
    card.append(line,
      button("Open anyway", () => { send({ type: "open", url: lastURL }); host.remove(); }),
      button("Allow on this site", () => send({ type: "allow" })));
    root.append(style, card);
  }

  function button(label, action) {
    const element = document.createElement("button");
    element.textContent = label;
    actions.set(element, action);
    return element;
  }
})();
