# Open IPTV roadmap

This is the working backlog after the first functional release. It records what
is done, what is deliberately postponed, and what was discarded.

## Done

- One or more named lists (M3U URL or Xtream), with a picker and one active list.
  The active list's channels are cached locally and loaded on startup without a
  network call.
- Manual **Actualizar** keeps the current list if the refresh fails.
- Live / Movies / Series / All tabs, search, group filters.
- Fullscreen playback and rotation without recreating the player.
- Modern dark Material 3 UI, compact rows, provider `tvg-logo` images with a
  generated initial fallback.
- **Favorites** per category (Live / Movies / Series / All), stored on-device.
- Neutral branding: a mint/violet play-and-signal mark, matching launcher icon
  and in-app header.
- Apache-2.0/MIT dependency set, compatible with the repo license (GPLv3).
- Release signing: the shared dev.lluissunol release keystore lives outside the
  repo in `~/.android-signing/dev.lluissunol/`, and `app/build.gradle.kts` signs
  release builds from its `keystore.properties` and fails fast when it is missing, so a release
  build can never fall back to the debug key. First release-signed APK: 0.3.0.
- **Xtream catalogue (Movies/Series)**: for Xtream lists the app also calls
  `player_api.php` (`get_vod_streams`, `get_series`, both category lists and the
  lazy `get_series_info`). Playback URLs still come from the downloaded M3U
  (`output=m3u8`, so HLS); the API contributes metadata only. The merged
  catalogue is cached per list (`files/xtream-<listId>.json`, atomic write on
  full success only), so a Wi-Fi-off relaunch should show the grid without a
  network call. (The code path is wired and reviewed, but a Wi-Fi-off relaunch
  showing the grid has **not** been verified on a device yet.)
- **Poster grid** for Movies/Series: 3-column `LazyVerticalGrid`, persisted
  list/grid toggle (`v1_vod_layout`, grid by default), provider category chips
  replacing group pills on those tabs (a catalogue tab whose provider sends no
  categories shows no pills at all, instead of M3U group pills that the
  catalogue branch would ignore), and a series drill-down screen
  (series -> seasons -> episodes). Episodes map to the existing `Channel` shape,
  so the player is unchanged. If the API fails while the M3U works, the flat
  list is shown with a one-line warning.
- **Streamed playlist load/parse**: the download goes straight to a temp file
  (16 KB copy buffer, never a byte array) and is then parsed line by line from
  the file through a small reader; the raw document never enters the heap, so
  peak memory depends only on the parsed channel count. The old cost was
  actually raw bytes plus the decoded `String` (the `List<String>` of lines
  `lineSequence()` was once blamed for never materialised one); a 35 MB list
  paid ~70-140 MB of transient heap on top of the channels. The staged temp
  file is committed to the per-list cache atomically after a fully successful
  parse, so a failed Actualizar keeps the working cache. Startup parses the
  cached file the same way instead of reading it into a `ByteArray`+`String`.
  Charset policy: BOM > `Content-Type` charset > strict UTF-8 probe of the
  first 256 KB; if a malformed sequence appears later (a Latin-1 list whose
  accents live in the VOD groups), the file is re-read as ISO-8859-1 rather
  than emitting U+FFFD. The `MAX_BYTES` download ceiling stays, but only as a
  disk/anti-endless-stream guard, not a heap guard. Measured on an emulator with
  a 32.2 MB / 165,000-entry list: opening the cached list went from a 168.1 MB
  peak to 75.9 MB, and an `Actualizar` with the list loaded, which crashed the
  old build with `OutOfMemoryError` under the AVD's 192 MB heap limit, now peaks
  at 147.2 MB and finishes. Reproduce with
  `scripts/generate-large-playlist.mjs` (see the verification log in AGENTS.md).

### Catalogue follow-ups (not done yet)

- **Favourites**: the Favorites screen lists catalogue-only favourites as well,
  not just M3U channels, so a starred series (`series:<id>`) appears and opens
  its drill-down, and a movie whose fallback URL is not in the M3U
  (`url:<hash>`) appears and plays — both can be counted and un-starred there.
  Known gap: an *episode* whose stream is not in the M3U has the same invisible
  `url:<hash>` key and is only un-starrable from the row that starred it.
  Covering it needs the episode list of every starred series (one network call
  per series), so it waits for a batch/persisted episode cache.
- Deduplication/quality-variant grouping of grid items is still v1.1.
- Ratings and movie plot screens are not rendered in the grid.

## Next: alphabetical fast-scroll index (requested 2026-11-03)

Goal: a vertical A–Z rail on the right edge of the three big lists — Live/All
channels, the Movies grid and the Series grid — that shows which letter you are
in and lets you jump to another one without flinging through tens of thousands
of rows.

Blocked on a decision, because **none of the three lists is alphabetical today**.
Channels keep the provider's M3U order (only group counts are sorted, see
`PlaylistParser`), and the catalogue keeps the API's order. An index over an
unsorted list cannot jump anywhere: the letters would not be monotonic.

- Option A: sort the *visible* list by display name and index that. Cheapest and
  the rail behaves as expected, but it changes the order users see today, and it
  separates the quality variants (`FHD`/`HD`/`HEVC`) the provider keeps adjacent.
- Option B: keep the provider order and offer an explicit "sort A–Z" toggle in
  the header; the rail only appears (or only works) when it is on. Honest, more UI.
- Option C: index by group on the Live tab and by name on Movies/Series.

Implementation notes, once the decision is made:

- Letters come from the same normalized key the search already precomputes per
  channel (`SearchNormalizer`), so `Á`/`A` group together and no extra pass is
  needed per row; the bucket boundaries are computed once per filtered list, off
  the main thread.
- A `LazyListState`/`LazyGridState` `scrollToItem` jump per letter, plus the
  Material 3 pattern of a letter bubble while the index is dragged.
- The rail must not become per-row state and must not be rebuilt on every
  recomposition: one `derivedStateOf` for the current letter, like
  `rememberPosterCellSize` in `PosterGrid`.
- Must stay usable with the search box and the category chips: the index is
  derived from what is *currently displayed*, so it must be recomputed on every
  filter change and disappear when the result set is too short to need it.
- Touch target ≥ 48 dp wide including the drag area, and it must not swallow
  taps meant for the rows underneath.

## Next: EPG (low priority, do not disturb the current list screen)

Goal: show **Now / Next** for a channel without making the main screen busy.

- Source: provider XMLTV or Xtream `xmltv.php` first.
- Map programmes by exact `tvg-id`; fall back only if necessary.
- Parse with XmlPullParser/SAX off the main thread; store UTC timestamps.
- Store in Room once Room is introduced; show Now/Next in the channel row or a
  detail sheet, not as a permanent block on the clean list.
- Phase 2: a separate EPG screen with a lazy channel × time grid and search.
- Risks: `tvg-id` mismatch, timezones, large XMLTV documents, update cadence.
- Research: see `docs/FEATURE_RESEARCH.md` section 3.

## Next: radio overlay and time-shift

Goal: play a user-supplied radio stream over muted TV audio, with a 50–120 s
sync slider.

- Phase 1: two Media3 players, TV muted, radio audio; fixed offset. If the TV
  stream is HLS with enough DVR, time-shift the TV instead of the radio.
- Phase 2: local ring buffer/recording of the radio stream for arbitrary
  50–120 s delay. This is the only robust approach for Icecast; it costs CPU,
  battery and buffer lifecycle work.
- Do not bundle radio stations. The user supplies a legal stream URL. Add a
  disclaimer about broadcast rights and personal time-shifting.
- Research: see `docs/FEATURE_RESEARCH.md` section 5.

## Discarded for now

- **Global “most played” channels**: would require telemetry/backend, consent,
  privacy policy, GDPR and Play Data Safety work. The app stays no-telemetry.
- **Local most-played**: the user is not interested in per-device statistics.
- **Bundled brand logos** (Movistar, DAZN, etc.): trademark/copyright risk. The
  app only uses provider-supplied `tvg-logo` URLs and a generic fallback.

**Multi-list management** used to be listed here as "the product is
intentionally one list". That decision was reversed on 2026-11-01; the feature
shipped and now lives under **Done** above.

## Next: signed release and GitHub Releases (top priority)

Distribution is **GitHub Releases**. There is no Play Store track: the app ships
empty, needs cleartext HTTP for user-supplied sources, and Play would add policy
review without adding reach that matters here.

Remaining work:

- Wire the existing release keystore into CI with GitHub Secrets, so a tagged
  build on a clean runner can sign without a local `signing/` directory.
- Enable `isMinifyEnabled` / `shrinkResources` for `release` and verify the
  parser and Media3 still work under R8.
- Add a GitHub Actions workflow that runs `:app:testDebugUnitTest` and
  `:app:assembleRelease` on tags, then attaches the APK to a Release.
- Publish the APK SHA-256 and the signing certificate fingerprint in each
  release so downloads can be verified independently.
- Keep `versionCode` monotonically increasing and tag releases `vX.Y.Z`.

Link to a Release asset, never an expiring workflow artifact, and never the
debug APK:

```text
https://github.com/lsunol/my-iptv-player/releases/latest/download/app-release.apk
```

Optional, once releases exist: submit to **IzzyOnDroid** (an F-Droid-compatible
repo that consumes your already-signed release APK) and mention that
**Obtainium** can follow the releases for automatic updates.

## Platform parity (Android ↔ iOS)

The iOS app (`ios/`) is a separate SwiftUI port merged on 2026-12-13. Gaps are
listed here so neither app drifts silently; porting one is an explicit decision.

| Feature | Android | iOS |
|---|---|---|
| Chromecast, DLNA, Samsung TV app target, TV destination strip | yes | no (AirPlay instead) |
| AirPlay (with local relay) | no | yes |
| EPG Now/Next (Xtream `get_short_epg`, XMLTV `url-tvg`) | no | yes |
| Channel groups as folders | no (group pills) | yes |
| "Continue watching" shortcut | yes | yes |
| Send a saved list to the Samsung TV app (`cast.source`) | yes | no |
| VLC fallback for streams the native player refuses | no | yes |
| Texts | source (`strings.xml`) | generated; 5 keys behind on 2026-12-13 |

## Suggested order

1. Signed release + GitHub Actions (see above). Nothing is distributable until
   this exists.
2. Alphabetical fast-scroll index (needs the sort-order decision first).
3. EPG Now/Next (when the UI can stay clean).
4. Radio overlay Phase 1.
5. EPG grid and radio Phase 2 only if the simpler versions are solid.
