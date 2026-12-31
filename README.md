# Hush

A macOS menu bar app that blocks ad and tracker domains in every app and browser.
Requires macOS 14 or later. Building needs only Apple's Command Line Tools.

    ./build.sh            # creates dist/Hush.app
    open dist/Hush.app

## How it works

- A small DNS server runs inside the app, on this Mac only. Blocked names get an empty address; everything else
  goes to the DNS servers your network already uses.
- Turning it on needs an administrator password. That adds one temporary DNS entry and starts a small watcher,
  which removes the entry when you turn Hush off, quit, or if it crashes. A restart also clears it.
- The blocklists are [StevenBlack/hosts](https://github.com/StevenBlack/hosts) and
  [HaGeZi](https://github.com/hagezi/dns-blocklists) Pro and Pop-Up Ads. Hush downloads them when turned on and
  refreshes them daily while it's on. A short built-in list is used until then.
- Rules and the list are kept in `~/Library/Application Support/Hush`. Activity is kept in memory only.

## Chrome extension

`extension/` stops sites from opening windows and tabs to other sites when you click. It also removes invisible
layers that catch clicks. Links you click, sign-in and payment windows, and same-site windows still open.

To install it: open `chrome://extensions`, turn on **Developer mode**, click **Load unpacked** and choose the
`extension` folder. Reload any open tabs. Chrome needs the folder to stay where it is.

It can't stop a site from sending the current tab to an ad.

## Limits

- Ads served from the same domain as the content, such as YouTube's, can't be blocked by DNS.
- DNS can't stop a site from opening a window. The Chrome extension below does that.
- Lookups that skip the system's DNS aren't filtered: iCloud Private Relay, some VPNs, and browsers set to use
  their own secure DNS provider.
- Hush has to be turned on again after a restart.
- The build is signed for this Mac only. Sharing it needs an Apple Developer ID and notarization.

## Tests

    swift build && python3 Tests/engine_test.py
    Tests/recovery_test.sh .build/debug/Hush

    node Tests/extension_test.mjs

None of these change this Mac's DNS settings. The extension test uses a temporary Chrome profile.
