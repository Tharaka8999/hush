// Rules used by every part of the extension. Chrome loads a file only once per page, so the page script
// needs its own copy: after editing shared.js, run  cp extension/shared.js extension/shared-page.js
globalThis.HushShared = (() => {
  const secondLevel = new Set(["co", "com", "org", "net", "gov", "edu", "ac", "or", "ne", "go"]);

  // Sign-in, payment and sharing windows that sites legitimately open.
  const trusted = [
    ["accounts.google.com"], ["pay.google.com"], ["appleid.apple.com"], ["login.microsoftonline.com"], ["login.live.com"],
    ["github.com", "/login"], ["gitlab.com", "/oauth"], ["discord.com", "/oauth2"], ["slack.com", "/oauth"],
    ["facebook.com", "/dialog"], ["facebook.com", "/login"], ["facebook.com", "/sharer"], ["linkedin.com", "/oauth"],
    ["api.twitter.com", "/oauth"], ["x.com", "/i/oauth2"], ["x.com", "/intent"], ["twitter.com", "/intent"],
    ["paypal.com"], ["checkout.stripe.com"], ["hooks.stripe.com"], ["auth0.com"], ["okta.com"],
  ];

  /** "www.shop.co.uk" -> "shop.co.uk". An approximation that covers common country domains. */
  function site(host) {
    const labels = host.toLowerCase().split(".");
    if (labels.length < 3 || /^[\d.]+$/.test(host) || host.includes(":")) return labels.join(".");
    const [second, top] = labels.slice(-2);
    return labels.slice(top.length === 2 && secondLevel.has(second) ? -3 : -2).join(".");
  }

  /** Whether a page on pageHost may open this address without the person having clicked a link to it. */
  function mayOpen(address, pageHost) {
    let url;
    try { url = new URL(address); } catch { return true; }
    if (!/^https?:$/.test(url.protocol) || !pageHost) return true;
    if (site(url.hostname) === site(pageHost)) return true;
    const path = url.pathname.replace(/^\/v\d+(\.\d+)?(?=\/)/, ""); // facebook.com/v19.0/dialog/oauth
    return trusted.some(([host, prefix = "/"]) =>
      (url.hostname === host || url.hostname.endsWith("." + host)) &&
      (path === prefix || path.startsWith(prefix.endsWith("/") ? prefix : prefix + "/") || (prefix === "/sharer" && path.startsWith(prefix))));
  }

  /** A large element with nothing visible in it, placed over the page to catch clicks. */
  function isCover(element) {
    if (!(element instanceof Element) || element === document.body || element === document.documentElement) return false;
    const box = element.getBoundingClientRect();
    const large = box.width * box.height >= innerWidth * innerHeight * 0.4;
    const linkSized = element.localName === "a" && box.width >= 100 && box.height >= 100;
    if (!large && !linkSized) return false;
    const style = getComputedStyle(element);
    if (Number(style.opacity) < 0.1) return true;
    const clear = /^(transparent|rgba\(.*, 0(\.0\d*)?\))$/.test(style.backgroundColor) && style.backgroundImage === "none";
    const positioned = style.position === "fixed" || style.position === "absolute";
    return clear && positioned && !element.innerText?.trim() &&
      !element.matches("video, canvas, iframe, img, svg, object, embed, input, textarea, select, button") &&
      !element.querySelector("video, canvas, iframe, img, svg, object, embed, input, textarea, select, button");
  }

  return { site, mayOpen, isCover };
})();
