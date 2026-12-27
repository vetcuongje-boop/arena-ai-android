# ios-gecko — embedding Reynard's Gecko engine in Arena AI (experimental)

Status: **experimental scaffold. Nothing here is wired into the
`ios/ArenaAI` target yet** — the shipping app (WKWebView + Reynard handoff on
iOS < 16.4, see [`../ios/README.md`](../ios/README.md)) is untouched. This
track exists to answer one question: can arena.ai run *inside* our IPA on an
iOS version whose WebKit cannot parse its bundle, by embedding the Gecko
engine the way the [Reynard browser](https://github.com/minh-ton/reynard-browser)
does?

Why this is needed at all: arena.ai's current Next.js bundle uses class static
blocks (`static { … }`), which WebKit only parses from Safari 16.4. On older
iOS the page renders but React never hydrates (confirmed by a device
`jserror` log). Gecko has no such gap — hence Reynard works there.

## What we verified in Reynard's source (main branch)

- Engine: Gecko built from Firefox source (`engine/firefox` submodule) for
  `aarch64-apple-ios`, deployment target 13.0, via `./mach build`
  (`tools/development/build-gecko.sh`). No prebuilt framework is committed.
- Swift wrapper module `GeckoView` (`browser/GeckoView`, ~40 files) exposing
  an Android-GeckoView-style API over a native bridge
  (`SwiftGeckoViewRuntime`, `MainProcessInit` / `ChildProcessInit`):
  - `GeckoRuntime.main(argc:argv:)` — called from a top-level `main.swift`
    (replaces the `@main`/`UIApplicationMain` flow), plus a `JITController`
    that spawns an unsandboxed ptrace-based JIT helper.
  - `GeckoSession()` → set delegates → `open()` → `load(urlString)`;
    `GeckoView` (a `UIView`) renders the session.
  - `NavigationDelegate.onLoadRequest(...) async -> AllowOrDeny`,
    `PromptDelegate.onPrompt(...) async -> PromptResponse?`
    (`.button(Int)`, `.text(String)`, …) — both with default implementations,
    so a minimal container is small (see `GeckoWebContainer.swift` here).
- Child processes run through a Helper XPC extension target
  (`browser/Helper`) with its own entitlements.
- Entitlements (private build, `browser/Reynard/Entitlements/`):
  `platform-application`, `com.apple.private.security.no-sandbox`,
  `get-task-allow`, `com.apple.developer.kernel.extended-virtual-addressing`,
  `increased-memory-limit`, GPU IOKit classes, `com.apple.developer.web-browser`.
- Licence: **Reynard is GPL-3.0**; Gecko itself is MPL-2.0.

## Legal note (decide before copying anything)

Copying Reynard's `browser/GeckoView` wrapper (GPL-3.0) into this repo makes
the combined app GPL-3.0. This repo is currently Apache-2.0. Using only the
engine binaries (MPL) with our own thin Swift layer avoids that, but then we
must write the bridge ourselves — much more work. Pick deliberately.

## Signing reality (the hard constraint)

Private entitlements like the ones above are **stripped/rejected by
free-certificate Xcode signing**. The engine's child processes and JIT helper
will not run under a plain AltStore/Xcode free profile. Reynard ships builds
meant for entitlement-applying installers (TrollStore / jailbreak sideloaders,
e.g. its `Reynard-Jailbroken.ipa` / `Reynard-TrollStore.tipa`). Any embedded
build will need the same treatment: sign with
`ArenaGecko.entitlements` applied by such an installer (e.g. `ldid`-style
re-signing), not just Xcode's automatic signing.

## Getting the engine binaries — two options

### A. Extract from a Reynard release IPA (fast, recommended first step)

```sh
ios-gecko/fetch-gecko.sh            # optional version arg: ./fetch-gecko.sh 0.26.1
```

Downloads `Reynard.ipa` for the pinned release, unzips it, and copies its
`Frameworks/` and `PlugIns/` (helper extension) into
`ios-gecko/vendor/reynard-<version>/` (git-ignored). Then send the printed
`find` listing back so the Xcode wiring can be written against the real
framework names/layout instead of guesses.

### B. Build Gecko from source (slow, reproducible)

Clone Reynard *with submodules* (`engine/firefox` is a full Firefox tree),
then run its scripts: `tools/development/build-deps.sh` (third-party libs)
and `tools/development/build-gecko.sh` (`./mach build`). Expect multiple
hours and tens of GB on an M2 Mac, plus `rustup`/`sccache` setup.

## Integration checklist (once binaries exist)

1. Add Reynard's `browser/GeckoView` Swift sources as a `GeckoView` module
   (framework or static library) in Xcode; link the vendor frameworks.
   *(GPL decision above applies.)*
2. Add the Helper app-extension target (from `browser/Helper`), bundle id
   `<app-bundle-id>.helper` style, `ArenaGecko.entitlements`-derived profile.
3. Replace the app entry point: top-level `main.swift` calling
   `GeckoRuntime.main(argc: CommandLine.argc, argv: CommandLine.unsafeArgv)`
   (adapt Reynard's `main.swift`: JIT controller start, `MOZ_APP_DATA` /
   sandbox-extension setup). Keep `AppDelegate` only if `MainProcessInit`
   expects UIKit to boot through it — verify against Reynard's behaviour.
4. Swap `WebViewContainerView` for `GeckoWebContainer.swift` (scaffold in
   this folder): session lifecycle is `init → delegates → open() → attach
   GeckoView → load(...)`; `close()` in `deinit`.
5. Sign/install with entitlements via TrollStore/jailbreak installer; test
   on the iOS 16.3 device. Xcode free-signing is **not** sufficient.
6. Iterate on build/runtime errors (paste them back for fixes).

## Parity TODO vs the WKWebView container

- Host policy: reuse `HostPolicy` from `ios/ArenaAI/WebViewContainer.swift`
  in `onLoadRequest` (scaffold currently allows all http/https).
- OAuth popups: implement `onNewSession` (child session in a sheet) —
  scaffold relies on the default (denied).
- Downloads: `blob:`/uploads/prompts — Gecko has native file-picker prompts
  (`.file` request) instead of our JS shims; needs mapping.
- Prompts: alert/text/button are implemented in the scaffold; auth, choice,
  color, dateTime, share, beforeUnload return `nil` (cancelled) for now.
- Fullscreen, cert errors (`onLoadError`), crash recovery
  (`ContentDelegate.onCrash`), pull-to-refresh, share shim: unimplemented.

## Files here

- `fetch-gecko.sh` — Option A extraction script (run on the Mac).
- `vendor/` (created by the script, git-ignored) — extracted frameworks.
- `ArenaGecko.entitlements` — adapted from Reynard's private entitlements.
- `GeckoWebContainer.swift` — container scaffold written against Reynard's
  verified `GeckoView` API. **Not compiled yet** (no module to compile
  against in this repo’s current target); expect first-build fixes.
