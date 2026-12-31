<div align="center">

<img src="extension/icon128.png" width="96" alt="">

# Hush

**Blocks ads and trackers across your whole Mac, and stops popup windows in Chrome.**

<img src="docs/activity.png" width="300" alt="The Hush panel, showing recent lookups with ad domains blocked">

</div>

Hush has two parts that work on their own or together:

| | What it blocks | Where it works |
|---|---|---|
| **Menu bar app** | Ad, tracker and popup-ad domains | Every app and browser that uses the Mac's DNS settings |
| **Chrome extension** | New windows and tabs that sites open when you click | Chrome |

## Features

- **About 328,000 blocked domains** from well-known public lists, refreshed daily.
- **Live activity.** See what your Mac looks up, and allow or block any domain with one click.
- **Your own rules**, which always override the lists.
- **Pause** for 5 minutes or 1 hour when a site misbehaves.
- **Private.** Activity stays in memory and is never saved or sent anywhere. Allowed lookups go to the DNS servers
  your network already uses.
- **Cleans up after itself.** Your normal DNS settings return when you turn Hush off, quit it, or restart the Mac,
  and also if it crashes.

<div align="center">

<img src="docs/rules.png" width="300" alt="The My Rules tab, with one allowed and one blocked domain">
&nbsp;&nbsp;
<img src="docs/blocklist.png" width="300" alt="The Blocklist tab, with the number of domains and the list sources">

</div>

## Install the Mac app

You need macOS 14 or later and Apple's Command Line Tools (`xcode-select --install`). Full Xcode isn't required.

```bash
git clone https://github.com/Tharaka8999/hush.git
cd hush
./build.sh
open dist/Hush.app
```

Click the shield in the menu bar and flip the switch. macOS asks for an administrator password, and the first time,
Hush downloads about 9 MB of blocklists. Restart your browser so it forgets addresses it already looked up.

In Chrome, also turn off **Use secure DNS** in `chrome://settings/security`. Otherwise Chrome can skip Hush.

## Install the Chrome extension

1. Open `chrome://extensions` and turn on **Developer mode**.
2. Click **Load unpacked** and choose the `extension` folder.
3. Reload any tabs you already have open.

Chrome loads the extension from that folder, so keep it where it is. To use it in Incognito, open the extension's
**Details** and turn on **Allow in Incognito**.

<div align="center">

<img src="docs/popup-blocked.png" width="700" alt="A demo video page with a notice saying a popup was blocked, and buttons to open it anyway or allow the site">

</div>

When a site tries to open a window you didn't ask for, the extension stops it and shows a short notice. It also removes
invisible layers that catch your first clicks. These still open normally:

- links you click
- windows from the same site
- common sign-in, payment and sharing windows

## What it can't do

- **Ads from the same domain as the content**, such as YouTube's, can't be blocked by DNS.
- **iCloud Private Relay, some VPNs and browsers with their own secure DNS** skip the Mac's DNS settings, and so skip Hush.
- **After a restart,** you need to turn Hush on again.
- **Redirects in the current tab** aren't stopped by the extension.
- **The build is signed only for the Mac it was built on.** There's no ready-made download.

## How it works

The app runs a small DNS server that only this Mac can reach. Blocked names get an empty address, and everything else is
forwarded. The administrator password is used to add one temporary DNS entry and to start a small watcher that removes
it when Hush stops. The app itself runs without administrator rights. After turning on, Hush checks that macOS is really
using the filter, and restores your settings if it isn't.

The extension refuses unwanted windows inside the page, before they open. A second check in the background closes any
that get past the first.

| Folder | Contents |
|---|---|
| `Sources/HushCore` | DNS server, blocklists and rules |
| `Sources/Hush` | Menu bar app |
| `Sources/hush-cli` | Command-line version of the filter, for testing |
| `extension` | Chrome extension |

## Tests

```bash
swift build
python3 Tests/engine_test.py               # DNS filter
Tests/recovery_test.sh .build/debug/Hush   # restoring DNS settings
node Tests/extension_test.mjs              # extension, using a temporary Chrome profile
```

None of these change your Mac's DNS settings or your own Chrome profile.

## Credits

Blocklists come from [StevenBlack/hosts](https://github.com/StevenBlack/hosts) and
[HaGeZi's DNS blocklists](https://github.com/hagezi/dns-blocklists). Hush downloads them directly, and they aren't
included in this repository.

## License

[MIT](LICENSE). The blocklists have their own licenses.
