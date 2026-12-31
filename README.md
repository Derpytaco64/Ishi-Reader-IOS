> This has been deprecated by adding to home screen from safari on IOS. You should be able to use audiobooks offline at the moment but nothing more.

# Ishi Reader (iOS)

A native iOS client for [Ishi-Read](https://github.com/Derpytaco64/Ishi-Read), ported from
[Ishi Reader for Android](https://github.com/Derpytaco64/Ishi-Reader-Android). Distributed as an
**unsigned IPA** for sideloading with [SideStore](https://sidestore.io).

> **Status: Phase 0 — pipeline proof.** The build/release pipeline is in place and the app launches,
> but it does nothing yet. No networking, no reader, no library. See [PORT_PLAN.md](PORT_PLAN.md)
> for the phase plan.

## Required companion server

This app is a **client only** — it needs a running Ishi-Read server to log into, sync against, and
stream/download books from. You cannot use this app without one.

- **Ishi-Read (server):** https://github.com/Derpytaco64/Ishi-Read

## Installing

1. Download `IshiReader-<version>-unsigned.ipa` from the
   [latest release](../../releases/latest).
2. Install it with SideStore, which re-signs the app on-device using your own Apple ID.

No paid Apple Developer account is needed. Free Apple ID limits apply: the app **expires after 7
days** unless SideStore refreshes it, you can have **3 sideloaded apps** installed at once, and
**10 App IDs per rolling 7-day window**.

Requires **iOS 17.0** or newer (iPhone XS and later).

## Building

Everything is built on GitHub Actions `macos-15` runners — this project is authored on Windows and
has no Mac in the loop at all. There are three workflows:

| Workflow | Trigger | What it does |
|---|---|---|
| `check` | every push | Compiles for device, runs unit tests. This is the compiler. |
| `snapshot` | manual / PR | Renders every screen to PNG and uploads them as an artifact. **This is the only way to see the UI** without a Simulator. |
| `release` | `v*` tag | Builds Release unsigned and attaches the IPA to a GitHub Release. |

**There is no `.xcodeproj` in this repo.** [`project.yml`](project.yml) is the source of truth and
the project is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen). Because `sources`
globs directories, adding a Swift file never requires touching project metadata — which is what
makes authoring without Xcode practical.

If you do have a Mac:

```sh
brew install xcodegen
xcodegen generate
open IshiReader.xcodeproj
```

Signing is disabled project-wide, so override `CODE_SIGNING_ALLOWED` and set your own team if you
want to run on a device from Xcode directly.

## Built on

- **[Readium Swift toolkit](https://github.com/readium/swift-toolkit)** — the EPUB/CBZ parsing,
  rendering and navigation engine (arriving in Phase 3). This project's GPLv3 licensing follows
  from that dependency, as it does on Android.
- **[Ishi-Read](https://github.com/Derpytaco64/Ishi-Read)** — the Next.js server this app is a
  client for.
- **[Ishi Reader for Android](https://github.com/Derpytaco64/Ishi-Reader-Android)** — the reference
  implementation. The Android app is the spec; behaviour is cross-checked against it.

## Platform differences from the Android app

A handful of Android features have no iOS equivalent and are handled differently. These are
deliberate, not omissions — see PORT_PLAN.md for the full list.

- **Dictionary lookup** — Android sends selected text to any installed dictionary app via
  `ACTION_PROCESS_TEXT`. iOS has no such mechanism; the system Look Up sheet is used instead, and
  the per-device dictionary-app picker does not exist.
- **Theming** — Android uses Material You dynamic colour for its base palette. iOS has no
  equivalent, so it ships a fixed palette and keeps the user accent override.

## License

GNU General Public License v3.0 — see [LICENSE](LICENSE).
