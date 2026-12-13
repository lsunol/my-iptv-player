# Open IPTV

A small, transparent IPTV player for Android, with a separate iOS port.

This repository holds **two apps of the same product**: the Android app
(`app/`, Kotlin + Compose, the reference implementation) and the iPhone/iPad app
(`ios/`, SwiftUI), which exists thanks to [ctari](https://github.com/ctari). They share the product rules and the
translations, not code. The iOS app is not on the App Store and will not be: to
get it, ask an AI assistant to follow [`ios/AGENTS.md`](ios/AGENTS.md) (see
[iOS](#ios-build-from-source) below).

**Status: functional Android player with multiple lists, favorites and a custom
brand mark.** Paste one or more playlist URLs, browse Live/Movies/Series,
search, play with Media3, save per-category favorites, and use
provider-supplied channel logos. Tested on a physical Android 16 device.

## Download

APKs will be published as **GitHub Releases**, which is the only supported
download channel:

```text
https://github.com/lsunol/my-iptv-player/releases/latest
```

Every release is signed with the project release key, so newer versions install
over older ones, and each release lists the SHA-256 of its APK so you can verify
what you downloaded. The latest release is available at the link above; you can
also build from source with the development instructions below.

Do **not** distribute `app-debug.apk`. It is signed with the public Android
debug key, so anyone can forge an "update" for it, and it cannot be upgraded in
place by a release-signed build.

## What it does

1. Paste one or more playlist URLs (M3U/M3U8 or Xtream `get.php`), give each a
   name, and switch between them.
2. See Live / Movies / Series tabs and the channel count.
3. Search by name (accents and case do not matter), filter by group.
4. Tap a channel and watch it, in portrait or fullscreen landscape.
5. Understand every failure: bad URL, expired subscription, HTTP 403, timeout,
   malformed playlist, unsupported codec.
6. Keep the last working list on disk; opening the app does not re-download it.
   **Actualizar** refreshes it, and a failed refresh keeps the old list.
7. Mark channels as favorites and open a per-category **Favoritos** screen.
8. Send a channel to a TV from the player: Cast (Chromecast / Google TV, HLS and
   MP4) or DLNA/UPnP (smart TVs on the same Wi-Fi, including raw `.ts`).
9. Use provider-supplied channel logos when they exist; otherwise show a
   generated initial. No brand logos are bundled.

No account, no backend, no ads, no analytics, no cloud sync.

## What this app does not do

It ships **empty**. There is no bundled channel list, no demo provider, and no
"free TV" catalogue, and it will never help you find one. Open IPTV is a
player: you paste a source you are entitled to use. It is not affiliated with,
endorsed by, or sponsored by any provider, and no brand logos are bundled in
the APK or the repository.

## Why

IPTV playlists are often huge, inconsistent, and full of duplicate variants.
Most players hide what is happening. Open IPTV is intentionally simple and
explains itself.

The app is designed for large mixed playlists: tens of thousands of entries,
many groups, and duplicate quality variants. That shape drives the design:
stream-parsing off the main thread, a Live-first list, precomputed search keys,
and no expensive work per row.

## Quick start (development)

Prerequisites: JDK 17, Android SDK with platform 36, `adb`, and Node.js 22+ for
the probe tool. A phone with USB debugging is recommended.

```bash
# 1. Point Gradle at your Android SDK (git-ignored)
cp local.properties.example local.properties
# edit sdk.dir in local.properties if your SDK lives elsewhere

# 2. Agent harness (Pi)
pi install npm:pi-subagents
pi install npm:pi-web-access
cd my-iptv-player
pi --approve

# 3. Probe the sample playlist
node .pi/skills/stream-probe/probe.mjs samples/demo.m3u --limit 3

# 4. Build
./gradlew :app:assembleDebug

# 5. Install
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

The full harness rationale, agent roster, model routing, and bootstrap commands
are in [`docs/AGENT_SETUP.md`](docs/AGENT_SETUP.md). Project rules for agents are
in [`AGENTS.md`](AGENTS.md). The feature research and backlog are in
[`docs/FEATURE_RESEARCH.md`](docs/FEATURE_RESEARCH.md) and
[`docs/ROADMAP.md`](docs/ROADMAP.md). Changes are listed in
[`CHANGELOG.md`](CHANGELOG.md).

## Install

**From a release (recommended).** Download the APK from
[Releases](https://github.com/lsunol/my-iptv-player/releases/latest), open it on
the phone, and allow installing from that source when Android asks. Releases are
signed with the project release key, so newer versions install over older ones.
Check the published SHA-256 if you want to verify the download.

**From your own build.** On the phone, enable **Developer options** and **USB
debugging**. Connect a **data** USB cable and choose **File transfer / MTP**
(not charge-only). Accept the RSA authorization prompt.

```bash
./gradlew :app:assembleDebug
adb devices -l
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell am start -n dev.lluissunol.iptv/.MainActivity
```

If `adb devices` is empty, the phone is not visible to Windows yet: try another
cable/port, unlock the phone, or use wireless debugging (`adb pair` +
`adb connect`).

### iOS (build from source)

The iOS app exists thanks to [ctari](https://github.com/ctari).

The easy way: open an AI coding assistant (Claude Code, GitHub Copilot,
opencode, pi…) and paste:

```text
Clone https://github.com/lsunol/my-iptv-player and follow ios/AGENTS.md to install the Open IPTV app on my iPhone. Ask me for anything only I can do.
```

On a Mac it builds and signs the app with your free Apple ID; on Windows it
sideloads the unsigned IPA from the latest `ios-v*` release. The manual steps
are below.

The iPhone app (SwiftUI, in `ios/`) is distributed as source and as an unsigned
IPA: there is no App Store or TestFlight build, by decision (fees and review are
not worth it for a free hobby app). You need Xcode, an iPhone or simulator running
iOS 17+, and your own Apple development team for a physical device.

```bash
sh ios/scripts/fetch_vlckit.sh      # once: downloads VideoLAN's MobileVLCKit
open ios/OpenIPTV.xcodeproj         # pick a signing team, then Run
```

It has the same lists, tabs, search, favorites and Xtream catalogue as the
Android app, plus Now/Next on live channels for Xtream lists. Cast and DLNA are
Android only. Not yet verified on a physical iPhone with a real provider.

To build an unsigned IPA for sideloading (no Apple developer account needed):

```bash
sh ios/scripts/build-ipa.sh         # writes ios/build/dist/OpenIPTV-<version>.ipa
```

#### Install the IPA on an iPhone or iPad

The IPA is not signed. iOS only runs apps signed with an Apple ID, so each user
signs it with their own free Apple ID using one of these tools:

- **SideStore** (recommended): refreshes the signature on the device itself, so
  the app does not expire every 7 days once it is set up.
- **AltStore**: refreshes automatically while AltServer runs on a Mac or PC on
  the same Wi-Fi.
- **Sideloadly**: installs from a computer over USB. You must reinstall it
  every 7 days.

Steps: enable Developer Mode on the device (Settings › Privacy & Security ›
Developer Mode, iOS 16+), install the IPA with the tool and your Apple ID, then
trust the profile in Settings › General › VPN & Device Management.

A free Apple ID signature lasts **7 days**. Without a refresh, the app stops
opening until it is signed again. Its data (lists, favorites) stays on the
device unless you reinstall it with a different Apple ID.

## Repository layout

```text
.
├── AGENTS.md                 # project rules for AI agents (both apps)
├── app/                      # Android app (Kotlin, Compose, Media3)
├── ios/                      # iOS app (SwiftUI); its own AGENTS.md
├── CHANGELOG.md              # release notes
├── LICENSE                   # GPLv3
├── .pi/
│   ├── settings.json         # model routing, packages, subagent config
│   ├── agents/               # android-architect, android-dev, iptv-engineer,
│   │                         # apk-smith, qa-reviewer, brand-designer,
│   │                         # ui-designer
│   └── skills/
│       ├── iptv-playlists/   # M3U/Xtream parsing and search
│       ├── media3-hls/       # ExoPlayer, HLS/TS, lifecycle
│       ├── android-apk/      # build, sign, verify, install
│       ├── stream-probe/     # probe.mjs CLI
│       └── logo-generation/  # OpenRouter image logo workflow
├── docs/AGENT_SETUP.md       # why this harness, how to reproduce it
├── docs/FEATURE_RESEARCH.md  # EPG, radio, logos, favorites research
├── docs/ROADMAP.md           # done, next and discarded features
├── design/                   # app icon masters (brand/), UI specs, old logo concepts
├── tools/generate-logo.mjs   # OpenRouter image generator
├── local/                    # optional local playlists (git-ignored)
└── samples/                  # public test streams only
```

## Privacy and security

- The app only contacts the playlist URL, channel streams, and channel logos.
- No telemetry, accounts, ads, or analytics SDKs.
- **Casting to a TV** uses Google Play Services (Google Cast, via
  `media3-cast`), which is closed-source; without Play Services the Cast button
  simply does not appear. When you cast, the TV receives the stream URL, which
  for Xtream providers contains your credentials, and other devices on your
  network that can join the Cast session may see it. Only HLS and MP4 streams
  can be cast. Some providers block playback on other devices.
- **DLNA / UPnP** (the other half of "Send to TV") needs no Google service:
  the app searches your local network (SSDP multicast) for TVs and sends the
  stream URL to the one you choose, which then downloads the stream itself.
  The phone and the TV must be on the **same Wi-Fi** (not a guest network, no
  client isolation). The TV receives the URL, which for Xtream providers
  contains your credentials, and the channel title. The app only talks to
  devices on private addresses of your own network, and only when the picker is
  open or a channel is being sent. Samsung TVs may ask you to accept the phone
  on the TV the first time.
- **TV app (Samsung/Tizen)**: if the Open IPTV app
  ([open-iptv-tizen](https://github.com/lsunol/open-iptv-tizen), built and signed
  with your own Samsung developer certificate) is installed on a Samsung TV on the same Wi-Fi, "Send to TV" also lists it as "TV name ·
  App IPTV". The phone talks to the TV's local API (HTTP on port 8001 and a
  WebSocket, falling back to port 8002 with a self-signed certificate that is
  accepted only for that private address). The TV receives the stream URL, which
  for Xtream providers contains your credentials, and the channel title over
  your local network; over `ws://` it travels unencrypted. Verified on a Samsung
  QN95A (2021).
- Local playlists live in `local/` and are never committed.
- Playlist credentials are redacted from logs and errors.
- HTTP cleartext is enabled because user-supplied IPTV lists commonly use
  `http://`; this is documented as a tradeoff.

## Toolchain

Pinned for reproducibility: Gradle 8.14.6, AGP 8.13.2, Kotlin 2.2.21, Compose
BOM 2026.06.01, Media3 1.11.1, compileSdk/targetSdk 36, minSdk 24, JDK 17.

Do not upgrade to AGP 9 / Compose 1.12 without an explicit decision: Compose 1.12
requires compileSdk 37 and AGP 9.1+, and AGP 9's built-in Kotlin complicates the
Compose compiler alignment. See
[`.pi/skills/android-apk/references/versions.md`](.pi/skills/android-apk/references/versions.md).

## License

GNU General Public License v3.0. See [`LICENSE`](LICENSE).

Copyright (C) 2026 Open IPTV contributors.
