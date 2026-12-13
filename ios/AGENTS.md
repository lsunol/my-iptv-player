# Open IPTV for iOS — instructions for AI agents

Two audiences, one file:

1. **[Install on the user's iPhone or iPad](#install-on-the-users-iphone-or-ipad-for-ai-agents)**
   — a user said "install this on my iPhone". Follow that section end to end
   (Claude Code, pi, opencode, GitHub Copilot, …).
2. **[Development guide](#development-guide)** — you were asked to change the iOS code.

The product rules of the repository (`../AGENTS.md`: the app ships empty, privacy,
redaction, actionable errors, 7 languages, scope decisions) apply here too. The
Android-only technical sections of that file (Gradle, Compose, Media3, DLNA,
Cast, Samsung) do not.

## Distribution policy (owner decision, 2026-12-13)

There is **no App Store, TestFlight or paid Apple Developer Program** build, and
none is planned: publishing on Apple's store costs a yearly fee and review time
that a free hobby player is not worth. The iOS app is obtained like the Samsung
TV app: the user asks an AI assistant to build or sign it **with their own free
Apple ID** and install it. Do not propose App Store submission, store metadata,
notarization, enterprise certificates, paid signing services or "IPA signer"
websites. Never sign a build with someone else's team and hand it to a user.

## Install on the user's iPhone or iPad (for AI agents)

Goal: get Open IPTV running on the user's device, signed with the **user's own**
Apple ID. The user does not need to know Xcode, but a few steps can only be done
by a person (Apple ID sign-in, taps on the iPhone). **Ask for those explicitly,
one at a time, and wait for the reply.** Never ask for the Apple ID password, a
2FA code or an app-specific password in the chat: the user types them only in
Xcode or the sideloading tool.

> Status: the procedure below follows the README and Apple's free
> provisioning. Neither route has been verified end to end by the maintainer;
> report what fails and fix this file.

### Choose the route

| The user has… | Route |
|---|---|
| A **Mac** (macOS 14+ with enough disk for Xcode) | **A. Build from source with Xcode** (preferred: always the current code) |
| Only **Windows** (or a Mac without Xcode) | **B. Sideload the published unsigned IPA** |

Ask which one applies before doing anything. Linux-only users: route B needs a
tool that runs on Windows or macOS; tell them so.

### Prerequisites (both routes)

| Need | Check |
|---|---|
| iPhone or iPad on **iOS/iPadOS 17 or later** | Ask the user (Settings › General › About) |
| A **USB cable** (first install) | The user plugs it in and taps **Trust** on the device |
| A **free Apple ID** | Only the user signs in |

What only the user can do, in both routes:

- Sign in with their Apple ID (in Xcode › Settings › Accounts, or in the sideloading tool).
- Tap **Trust This Computer** on the device and enter the passcode.
- Turn on **Developer Mode** (Settings › Privacy & Security › Developer Mode; the
  device restarts and asks to confirm). The option appears only after the device
  has been connected to Xcode or a sideloading tool once.
- Trust the developer profile: Settings › General › VPN & Device Management ›
  their Apple ID › Trust.
- Add their own playlists in the app. Do not ask for playlist URLs or
  credentials in the chat.

### Route A — build from source on a Mac

Run from the repository root.

1. **Xcode.** `xcodebuild -version` must print Xcode 15 or later (16 recommended).
   If it is missing, the user installs it from the Mac App Store (it is large;
   say so), opens it once to accept the licence and install components, then
   `sudo xcode-select -s /Applications/Xcode.app` (the user types the password).
2. **VLC engine** (once; ~hundreds of MB, SHA-256 checked by the script):

   ```bash
   sh ios/scripts/fetch_vlckit.sh
   ```

3. **Apple ID in Xcode** (user): Xcode › Settings › Accounts › `+` › Apple ID.
   This creates a "Personal Team". Get its Team ID without asking the user to
   read it from a screen when possible:

   ```bash
   security find-identity -v -p codesigning     # "Apple Development: …" identities
   ```

   If Xcode has not created a certificate yet, the build in step 5 does it with
   `-allowProvisioningUpdates`. If the Team ID is still unknown, ask the user to
   open Xcode › Settings › Accounts › their team and read the 10-character ID.
4. **Device.** The user plugs in the device, unlocks it and taps Trust. Find it:

   ```bash
   xcrun devicectl list devices      # note the device identifier
   ```

5. **Build and sign with the user's team.** The project file carries the iOS
   author's team (`DEVELOPMENT_TEAM = J2YN9JGB9R`) and the bundle id
   `dev.lluissunol.iptv`, which is already registered to that team, so a free
   team cannot use it. Override both on the command line; **do not edit or
   commit `project.pbxproj` for this**:

   ```bash
   xcodebuild -project ios/OpenIPTV.xcodeproj -scheme OpenIPTV \
     -configuration Release -destination 'generic/platform=iOS' \
     -derivedDataPath ios/build/device -allowProvisioningUpdates \
     DEVELOPMENT_TEAM=<TEAM_ID> \
     PRODUCT_BUNDLE_IDENTIFIER=dev.lluissunol.iptv.<short-unique-suffix> \
     build
   ```

   Use a stable suffix (e.g. the user's initials) and remember it: reinstalling
   with the **same** bundle id and Apple ID keeps the user's lists and favourites.
6. **Install and launch:**

   ```bash
   xcrun devicectl device install app --device <DEVICE_ID> \
     ios/build/device/Build/Products/Release-iphoneos/OpenIPTV.app
   ```

   The first launch fails until the user turns on Developer Mode and trusts the
   profile (see above). Then the app opens empty: the user adds a list.

Common failures: *"No Account for Team"* → step 3 not done; *"Failed to register
bundle identifier"* → choose another suffix; *"Maximum number of apps"* → a free
Apple ID can have at most 3 sideloaded apps on a device, the user removes one;
*Developer Mode missing* → connect the device once to Xcode (Window › Devices and
Simulators) and look again.

### Route B — sideload the published IPA (Windows or Mac)

1. Download the newest `OpenIPTV-<version>.ipa` from the latest **`ios-v*`**
   release (not the Android `v*` releases) and check its SHA-256 against the
   release notes:

   ```bash
   gh release list --repo lsunol/my-iptv-player          # pick the newest ios-v*
   gh release download ios-v<X.Y.Z> --repo lsunol/my-iptv-player --pattern '*.ipa'
   sha256sum OpenIPTV-*.ipa      # macOS: shasum -a 256 OpenIPTV-*.ipa
   ```

   Without `gh`, use the release page in a browser. If no `ios-v*` release has
   an IPA, route B is not possible: use route A.
2. The IPA is **unsigned on purpose**; the user signs it while installing with
   one of these (they install the tool themselves from its official site):
   - **Sideloadly** (Windows/macOS): simplest; reinstall every 7 days.
   - **AltStore** + AltServer (Windows/macOS): refreshes automatically while
     AltServer runs on the same Wi-Fi.
   - **SideStore**: refreshes on the device itself once set up (more steps).

   On Windows these tools need Apple's iTunes and iCloud **from Apple's website**
   (not the Microsoft Store versions); check that before starting.
3. The user picks the IPA, signs in with their Apple ID **in the tool** and
   installs. Then Developer Mode and profile trust as above.

### After installing (tell the user)

- A free Apple ID signature lasts **7 days**. After that the app does not open
  until it is reinstalled or refreshed; lists and favourites survive if the same
  Apple ID and bundle id are used.
- Updates: repeat route A after `git pull`, or route B with a newer IPA.
- Cast/DLNA and sending to the Samsung TV app are Android only; on iOS use AirPlay.

## Development guide

### What it is

A SwiftUI port of the Android app (thanks to [ctari](https://github.com/ctari), merged 2026-12-13), in
this folder only. It is a **separate implementation**, not shared code: no
Kotlin Multiplatform, no shared module. Behaviour should match Android unless an
iOS scope decision below says otherwise.

```text
ios/
├── AGENTS.md                      # this file
├── OpenIPTV.xcodeproj             # one app target + unit tests + UI tests
├── OpenIPTV-Info.plist            # ATS cleartext, background audio, local network text
├── OpenIPTV/
│   ├── App/                       # OpenIPTVApp, AppModel (state, lists, cache)
│   ├── Data/                      # parser, repository, Xtream client, EPG/XMLTV, storage
│   ├── UI/                        # Lists, Playlist (tabs, catalogue), Series, Player, Common
│   └── Resources/                 # Assets (icon, LogoMark), Localizable/InfoPlist.xcstrings
├── OpenIPTVTests/                 # parser, EPG, XMLTV, HLS stabilizer
├── OpenIPTVUITests/               # fullscreen UI tests (debug-only demo list seed)
└── scripts/
    ├── fetch_vlckit.sh            # downloads MobileVLCKit 3.7.5 into ios/Vendor/ (git-ignored)
    ├── build-ipa.sh               # unsigned IPA → ios/build/dist/
    ├── gen_strings.py             # Localizable.xcstrings from Android strings.xml
    └── fake_hls_panel.py          # local fake panel for the HLS stabilizer
```

Toolchain: Xcode 15+ (16 recommended), Swift/SwiftUI, deployment target
**iOS 17.0**, iPhone + iPad, "Designed for iPad" on Apple silicon Macs.
Playback: AVPlayer/AVKit, with automatic fallback to **MobileVLCKit** (LGPL-2.1,
VideoLAN's binary, fetched by script, never committed) for streams AVKit cannot
play. No CocoaPods/SPM dependencies besides that.

### Building and testing needs macOS

iOS code can only be compiled, tested and signed on a Mac with Xcode. The
maintainer works on **Windows**: there, an agent may read and edit Swift but
**must say the change is not compiled or tested** and must not claim it works.
Leave it for a Mac session (or a macOS CI runner, if one is ever added).

```bash
sh ios/scripts/fetch_vlckit.sh
xcodebuild -project ios/OpenIPTV.xcodeproj -scheme OpenIPTV \
  -destination 'platform=iOS Simulator,name=iPhone 16' test   # unit + UI tests
sh ios/scripts/build-ipa.sh                                    # unsigned IPA
```

UI tests use the public `samples/demo.m3u` and need network.

### Rules specific to iOS

- **Strings:** Android `app/src/main/res/values*/strings.xml` is the source of
  shared texts (same keys); iOS-only strings live in `IOS_EXTRA` in
  `scripts/gen_strings.py`, in all 7 languages. After changing Android strings,
  regenerate with `python3 -I ios/scripts/gen_strings.py .` (Python runs on
  Windows too). The generator drops the keys Xcode extracts by itself and its
  `extractionState` metadata, so commit the regenerated file only after opening
  it in Xcode on a Mac, or review the diff by hand. On 2026-12-13 five keys
  differed from Android (`filters_cd_active`, `filters_show_results`,
  `lists_count`, `player_err_auth`, `warning_count`): Android text changed after
  the port; resync on a Mac.
- **Brand:** the icon is `Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png`
  and the mark `LogoMark.imageset/logo-mark.svg`; a brand change must update them
  as well as the Android resources.
- **Signing in the repo:** keep `CODE_SIGN_STYLE = Automatic`; never commit a
  certificate, provisioning profile, `.p12`, or an Apple ID. Users override team
  and bundle id on the command line (install route A).
- **Privacy:** same redaction rules as Android: no provider URL, user, password
  or token in logs (`os_log`/`print`), errors or screenshots.
- **Network calls:** playlist, streams, logos, the provider's own Xtream API and
  XMLTV guide named by the list, and the AirPlay relay on the local Wi-Fi. No
  telemetry, no third-party metadata.

### iOS scope decisions on record

**EPG Now/Next (iOS)** (owner request 2026-12-12; supersedes "EPG" in the
out-of-scope list for this item only, iOS only). Live channel rows show the
programme on air and the next one as a single scrolling line. Source: the
provider's own Xtream `get_short_epg` (Xtream lists, or a pasted
`get.php?username=&password=` URL), fetched lazily per visible row, at most 4 at
a time, kept in memory for the active list only. Plain M3U lists whose header
names a guide (`#EXTM3U url-tvg="..."`) use that XMLTV, streamed from a temp
file (never the heap), matched by exact `tvg-id`, refreshed at most every 6 h or
on Actualizar; compressed `.xml.gz` guides are not supported yet. The same
Now/Next line shows in the channel list, in Favorites and in the player (a card
under the title). An EPG grid is not covered. A failed guide request is silent:
the guide is decoration, never an error.

**AirPlay relay (iOS)** (owner request 2026-12-12, after a provider refused a
Xiaomi TV's AirPlay player with HTTP 403): while AirPlay sends video to a TV, HLS
goes through `AirPlayRelay`, a small HTTP server on the device's Wi-Fi interface.
The TV downloads playlists and segments from the device; the device downloads
them from the provider with AVPlayer's own agent. Not an open proxy: only URLs
taken from the channel's playlists, behind opaque ids and a random per-session
secret; the TV never sees provider URLs or credentials. One upstream download
per segment, shared by the TV and the local player, with the newest token. Lives
as long as the player item. Requires the local network permission. The Android
"no proxy" rule for DLNA is unchanged.

Also iOS-only today: channel groups as folders, "Continue watching", VLC
fallback. Android-only: Chromecast, DLNA, Samsung TV app target, the TV
destination strip.

### Releases

- Own numbering, tags **`ios-vX.Y.Z`** (Android uses `vX.Y.Z`). Bump
  `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` of the app target, add a
  `## [iOS X.Y.Z]` entry to `../CHANGELOG.md`.
- Attach only the **unsigned** IPA from `build-ipa.sh`, with its SHA-256 in the
  notes. Never attach a build signed with any team.
- **Always create iOS releases with `--latest=false`.** The website's Android
  download button is `releases/latest/download/open-iptv.apk`; on 2026-12-12
  `ios-v1.0.0` became "Latest" and that button returned 404 until `v1.4.0` was
  set back as Latest.

  ```bash
  gh release create ios-v1.2.0 ios/build/dist/OpenIPTV-1.2.0.ipa \
    --latest=false --title "Open IPTV for iOS 1.2.0" --notes-file notes.md
  ```

### Verification status

Reported by the iOS author (commits and CHANGELOG, 2026-12-12): unit and UI
tests, running on a Mac ("Designed for iPad"), AirPlay relay verified on a
Xiaomi TV with an Xtream live channel. Not verified by the maintainer: anything
on his own devices, the install routes above, large (100k+) lists on a device.
Nothing in `ios/` has been compiled on the maintainer's (Windows) machine.
