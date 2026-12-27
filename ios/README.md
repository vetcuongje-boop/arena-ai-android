# Arena.ai for iOS (unofficial port)

A UIKit + `WKWebView` port of the Android client (deliberately no SwiftUI:
current SDKs link `SwiftUICore`, which does not exist before iOS 17 and aborts
launch on iOS 16.x — see `ArenaAIApp.swift`). Like the Android app, it is a
chrome-free, full-screen web shell around [arena.ai](https://arena.ai): every screen
is rendered by the Arena web app, and native code only fills the capability gaps a
WebView cannot provide on its own (downloads, OAuth popups, JavaScript dialogs,
share sheet, pull-to-refresh gating, renderer recovery, offline reconnect).

> **Unofficial:** independent community port. Not affiliated with, maintained by,
> endorsed by, or sponsored by Arena, arena.ai, or LMSYS Org.

## Requirements

- A **Mac with Xcode 15 or newer** (iOS apps can only be built on macOS).
- An iPhone/iPad running **iOS 16 or newer** (16 through 27 verified by API audit), or the Xcode simulator.
- An Apple ID for signing (free personal team works — see below).

## Build & run

1. Open `ArenaAI.xcodeproj` in Xcode.
2. Select the `ArenaAI` target → **Signing & Capabilities**.
3. Under **Team**, pick your Apple ID / development team. Xcode fills in signing
   automatically (`CODE_SIGN_STYLE = Automatic`).
4. If Xcode complains that the bundle identifier `ai.arena.mobile` is already
   taken by another team (possible with a free Apple ID), change it to something
   unique, e.g. `ai.arena.mobile.yourname` — in both the Debug and Release
   configs (Xcode's Signing tab does this for you).
5. Plug in your device (trust the computer, and on the phone: Settings →
   General → VPN & Device Management → trust your developer certificate),
   select it as the run destination, and press **Run** (⌘R).

## Signing & distribution options

| Route | Cost | Certificate lifetime | Notes |
|---|---|---|---|
| Free Apple ID ("Personal Team") | $0 | **7 days** | Rebuild/re-sign weekly from Xcode; max 3 sideloaded apps; bundle ID must be unique. |
| Apple Developer Program | $99/year | 90 days (TestFlight) / 1 year (distribution) | TestFlight builds last 90 days; enables App Store distribution and push/app-clip entitlements. |
| Sideloading tools (AltStore, Sideloadly, …) | $0 (free Apple ID) | 7 days, auto-refreshed by the tool | Needs a free `.ipa` export: Xcode → Product → Archive → Distribute App → Development, or export the built `ArenaAI.app`. |

Versioning mirrors Android: `MARKETING_VERSION` = **1.0.4**, `CURRENT_PROJECT_VERSION`
(build number) = **5**, bundle ID `ai.arena.mobile`.

### Getting an unsigned IPA (GitHub Actions)

Building an `.ipa` requires macOS + Xcode. If you don't have a Mac, the
**`iOS IPA (unsigned)`** workflow (`.github/workflows/ios.yml`) builds one on a
GitHub macOS runner:

1. Push to this branch (or run the workflow manually from the **Actions** tab →
   *iOS IPA (unsigned)* → *Run workflow*). On forks, make sure Actions is enabled
   first (Settings → Actions → General → *Allow all actions*).
2. When the run finishes, download whichever **`ArenaAI-unsigned-ipa-*`** artifact the successful
   job produced (one per runner pool) and
   unzip it to get `ArenaAI.ipa`.
3. Sign + install it with your own Apple ID via
   [Sideloadly](https://sideloadly.io/) (Windows/macOS) or
   [AltStore](https://altstore.io/): connect the iPhone, pick the `.ipa`, enter
   your Apple ID. The free-Apple-ID certificate expires after 7 days —
   re-sideload (or refresh in AltStore) when prompted.

When a build succeeds, its `ArenaAI.ipa` is also committed at the repository
root (checksum in `SHA256SUMS`) so you can grab it without opening Actions.
It is **unsigned** — see above. Note: GitHub's free macOS runners are
frequently saturated; a run that gets canceled after ~15 minutes waiting in
the queue ("job was not acquired by Runner") just needs to be re-run.

### Localization

The UI is localized in **English (`en.lproj`)** and **Vietnamese (`vi.lproj`)**,
selected automatically from the system language: toasts/dialog strings live in
`Localizable.strings`, the permission- usage descriptions in
`InfoPlist.strings`, and the offline reconnect screen has a dedicated
Vietnamese variant (`OfflinePage.vi.html`).

### Crash logs

The app records timestamped milestone lines to `Documents/CrashLogs/app.log`
(browsable in the Files app — UI file sharing is enabled) and captures
uncaught exceptions and fatal signals with stack traces. If the previous
session crashed, the app shows the newest crash report on next launch (the
alert has a *Copy crash log* action). For failures before app code runs
(dyld/link errors), use the device log instead: Settings → Privacy &
Security → Analytics & Improvements → Analytics Data → the newest
`ArenaAI-*` entry.

On jailbroken devices (e.g. Dopamine rootless on iOS 16), a tweak injecting
into the app or WebKit can kill the launch before app code runs; if the
crash backtrace names a tweak library, exclude Arena AI from tweak
injection (e.g. a Choicy denylist entry) and retry.

## Feature parity with Android

| Android (`MainActivity.java` / `DownloadHandler.java`) | iOS port |
|---|---|
| WebView → `https://arena.ai`, hardened settings | `WKWebView` via `WebViewContainer` + `ArenaWebViewCoordinator` |
| Host allow-list (+ auth/internal sub-lists) | `HostPolicy` — identical lists |
| Session cookies persist | `WKWebsiteDataStore.default()` (persistent by default, shared with popups) |
| File chooser bridge (multi-file, `ClipData`) | Built into `WKWebView` — `<input type=file>` presents the system picker (Photos/Files), multiple selection honoured |
| Camera capture for `<input capture>` | Honoured by the system picker on recent iOS versions; there is no custom camera button like Android's capture intent |
| HTTPS downloads via `DownloadManager` + cookies | `WKDownload` (shares the web view's cookie store); finished file goes to the Files export picker |
| `blob:` / `data:` downloads resolved in-page | Blob shim intercepts the click, posts the data URL to native, `DownloadHandler` writes it and opens the export picker (~48 MB cap, same as Android) |
| `navigator.share` bridge → share sheet | `WebShims.share` → `UIActivityViewController` (origin-locked to Arena hosts) |
| Viewport shim gates pull-to-refresh | Same shim + `UIRefreshControl`; gesture is swallowed unless the page reports "at top" and idle |
| Offline page + 5s→30s exponential HEAD-probe retry | Same `OfflinePage.html`, same backoff, plus instant retry via `NWPathMonitor` when connectivity returns |
| JS alert/confirm/prompt/beforeunload dialogs | `WKUIDelegate` native alerts (`alert`/`confirm`/`prompt`; `beforeunload` surfaces through the alert panel) |
| OAuth popup windows (`onCreateWindow`) | `createWebViewWith` → full-screen sheet with a Done button, same first-navigation hand-off to the main web view |
| Fullscreen HTML5 video (`onShowCustomView`) | Native to `WKWebView` (inline playback enabled; fullscreen on rotate/tap) |
| Back button → `canGoBack` | Edge-swipe back/forward gestures (`allowsBackForwardNavigationGestures`) |
| `intent://` deep links + browser fallback URL | `intent://` fallback URL is parsed and opened; other schemes go to `UIApplication.open` |
| Renderer crash recovery (`onRenderProcessGone`) | `webViewWebContentProcessDidTerminate` → reload page (popup closes instead) |
| SSL errors: cancel + toast | WebKit fails closed by default; delegate toasts "Secure connection failed…" |
| Geolocation disabled, no media-permission grants | Geolocation/media-capture requests are denied in `WKUIDelegate` |
| UA cleanup (strip `; wv`) | Not needed: stock Safari user-agent is the honest iOS WebKit identity |
| Localization | English + Tiếng Việt (`Localizable.strings`, `InfoPlist.strings`, Vietnamese offline page) |
| **In-app self-updater (APK install)** | **Not possible on iOS** — Apple forbids sideloaded self-updates. Updates ship through Xcode rebuilds, TestFlight, or sideloading tools. |

## Known differences / limitations

- **Downloads land via the Files picker.** iOS sandboxes apps, so the app cannot
  silently write into a public Downloads folder the way Android's `DownloadManager`
  does. Pick "Downloads" (or any iCloud/On My iPhone location) in the export
  picker; the file is copied there.
- **No self-updater.** See the parity table — this is an Apple platform rule, not
  a missing feature.
- **File upload UI is the system picker.** `WKWebView` owns the `<input type=file>`
  experience (Photos + Files tabs, multi-select on iOS 15+). There is no custom
  camera-first chooser like Android's `EXTRA_INITIAL_INTENTS` capture shortcut;
  pages using the `capture` attribute get the camera through the system flow.
- **Voice input** on Arena pages uses WebKit's speech recognition, which is
  unaffected by the denied `getUserMedia` requests.

### Newer websites (e.g. Claude) and bundled engines

`WKWebView` always uses the WebKit shipped with the user's iOS version, so on
iOS 16.x some modern sites refuse to run — Claude, for example, requires
iOS 18+. Bundling a modern engine (the approach of the open-source
[Reynard browser](https://github.com/minh-ton/reynard-browser), which embeds
Gecko) means shipping a ~100 MB engine framework and reimplementing this
shell on that engine's raw API — a separate project, not a patch, and one
that needs a Mac build loop to verify. For general open-web browsing on old
iOS, use Reynard itself; this app stays Arena-focused on the system engine,
with a small document-start polyfill set (`WebShims.polyfills`) covering
common missing JS APIs.

**Confirmed on iOS 16.3 (device `jserror` log):** arena.ai's current Next.js
bundle itself uses class static blocks (`static { … }`, e.g. in its
`ErrorBoundary`) — syntax WebKit only gained in Safari 16.4. On iOS ≤16.3 the
chunk fails to parse (`SyntaxError: Unexpected token '{'`), so the page renders
its server HTML and scrolls, but React never hydrates and no button responds —
in Safari and `WKWebView` alike. No polyfill can fix a parse error (the code
never runs), and `WKWebView` offers no supported way to rewrite subresource
responses, so on iOS ≤16.3 the practical options are Reynard (above) or moving
to iOS 16.4+; this same build hydrates normally from iOS 16.4 on. The app
automates the Reynard path: on iOS <16.4 it hands arena.ai to Reynard at
launch (`reynard://open?url=…`, the scheme Reynard registers) when that
browser is installed, falling back to the in-app web view plus an explanatory
toast otherwise; the in-app load still proceeds behind the handoff, so
returning to the app shows the rendered page.

An experimental track to embed Reynard's Gecko engine directly in the app
(instead of handing off) lives in [`../ios-gecko`](../ios-gecko) — extraction
script, entitlements, container scaffold and playbook; not wired into the app
target yet.

## Native chat (official Arena API)

The app's main screen is now a native UIKit chat UI
(`NativeChatViewController`) talking to Arena's official API
(`https://api.arena.ai/v1`: `GET /models`, streaming
`POST /chat/completions`, Bearer-key auth — see
<https://platform.arena.ai/docs/api>). No web engine is involved, so agent
chat and model answers work on every supported iOS version, including 16.3
whose WebKit cannot parse arena.ai's bundle. The Reynard handoff for the web
shell is gone; the WKWebView container/shims remain in the target for a
possible future browser mode but are no longer the launch screen.

To use it, create an API key at platform.arena.ai (API Keys page) and paste
it in via the gear button. Note the abuse/resources model differs from the
free web chat: API requests are billed to the workspace balance (check for
promotional credits on signup), and direct models need funds. v1 limits:
text chat only — no battle A/B voting (not in the API), uploads, image
generation, web history sync, or markdown rendering; the conversation lives
in memory for the session, and the key is stored in UserDefaults (move to
Keychain before shipping more broadly).

## Layout

```
ios/
├── ArenaAI.xcodeproj/project.pbxproj   # classic explicit-references project (no XcodeGen needed)
└── ArenaAI/
    ├── ArenaAIApp.swift                # @main UIKit app delegate (window bootstrap)
    ├── RootViewController.swift        # full-screen host + toast overlay
    ├── ToastCenter.swift               # transient messages (Android Toasts)
    ├── CrashLogger.swift               # crash/session logs (Documents/CrashLogs)
    ├── Info.plist                      # manual plist (legacy lifecycle, no scene manifest)
    ├── WebViewContainer.swift          # WKWebView shell + ArenaWebViewCoordinator
    ├── NativeChatViewController.swift  # native chat UI (official API, no web)
    ├── ArenaAPIClient.swift            # api.arena.ai client (models + streaming)
    │                                   #   (policy, dialogs, popups, offline engine, PTR)
    ├── DownloadHandler.swift           # WKDownload + blob:/data: saves → Files picker
    ├── WebShims.swift                  # share / viewport / blobDownload JS shims
    ├── OfflinePage.html                # reconnect screen (ported verbatim from Android)
    ├── OfflinePage.vi.html             # Vietnamese reconnect screen
    ├── en.lproj/ · vi.lproj/           # Localizable.strings + InfoPlist.strings (EN/VI)
    └── Assets.xcassets/                # AppIcon (rendered from official_favicon.svg) + AccentColor
```

`WebShims.swift` was ported from the `SHARE_SHIM_JS` / `VIEWPORT_SHIM_JS` constants in
`MainActivity.java`, with the Android WebMessage bridge (`window.arenaAndroid`)
adapted to `WKScriptMessageHandler` (`window.webkit.messageHandlers.arenaNative`).
If you change the Android shims, re-port them here — the page-side guards
(`window.__arenaNativeShim`, …) are intentionally kept identical.
