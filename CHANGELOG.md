# Changelog

## [Unreleased]

- **Repository: iOS app merged.** The SwiftUI port from branch `feature/ios-app` (iOS 1.0.0 and 1.1.0) now lives in `ios/` on `main`. `AGENTS.md`, the project agents and the README describe the two apps; `ios/AGENTS.md` explains how an AI assistant installs the iOS app with the user's own Apple ID (no App Store, by decision).
- **Website:** new iPhone tab ("ask your AI to install it", as for Samsung TV), iPhone in titles and hero. The Android download buttons now resolve the newest `v*` release with `open-iptv.apk`, so an iOS release marked "Latest" can no longer break them (it did on 2026-12-12).

## [1.5.0] - 2026-12-19

- **Send a list to the Samsung TV app:** editing a saved list now offers "Send this list to the TV". Pick the TV with the Open IPTV app and the list (M3U URL, or Xtream server, user and password) reaches the TV, which asks you to confirm with OK on the remote, checks the connection and makes it its active list; the phone shows the result (added, updated, cancelled, or a readable error such as wrong credentials). No more typing URLs and passwords with the remote. Needs the TV app version with this feature (contract section 2b); an older one is detected and you are asked to update it.
- **Continue watching:** remembers the last live channel opened for each playlist and offers a one-tap shortcut above the Live/All lists. It is hidden while searching, drops automatically if the provider removes the channel, and is cleared when that playlist is edited or deleted. The initial splash remains intentionally brief; no animation was added.

## [iOS 1.1.0] - 2026-12-12 (tag `ios-v1.1.0`)

- **iOS AirPlay to any TV:** while AirPlay sends the video to a TV, the channel goes through a small relay on the iPhone/iPad (`AirPlayRelay`): the TV downloads the playlists and segments from the device over the home Wi-Fi, and the device downloads them from the provider exactly as when it plays the channel itself. Providers that refuse the TV's own player (HTTP 403, as with a Xiaomi TV's AirPlay 2 receiver) now work. Each segment is downloaded once and shared by the TV and the device's own player, always with the newest token. The TV never sees the provider URL or its credentials. Verified on a Xiaomi TV with an Xtream live channel. iOS asks for local network access the first time.
- **iOS player:** AVKit's player is no longer subclassed (unsupported by Apple); the full-screen button is routed without it. While a TV plays, the stall watchdog waits 90 s, and a refused TV gets longer retries and a message that suggests closing the channel on other devices or Screen Mirroring.
- **iOS tests:** UI tests (`OpenIPTVUITests`) for fullscreen: rotation to landscape, AVKit's button returning to portrait, and no app buttons drawn over the native player. They run a public demo list (network needed).

- **iOS:** Now/Next also for plain M3U lists whose header names an XMLTV guide (`url-tvg`), matched by `tvg-id` and refreshed every 6 hours. Xtream lists keep their own guide.

- **iOS:** the launch screen is no longer white: it uses the app's dark background, followed by an animated welcome (the mark springs in with signal rings, then the name). Reduce Motion gets a still, shorter version.

- **iOS:** Now/Next card (with progress bar) under the title in the player; the guide line also shows in Favorites. "Continue watching" shortcut to the last live channel opened, per list, above the channel list (Live and All tabs, hidden while searching).

## [iOS 1.0.0] - 2026-12-12 (tag `ios-v1.0.0`)

First iOS release, built from source (see README, "iOS"). Separate numbering from
Android.

- **iPhone app (SwiftUI):** multiple named lists (M3U URL or Xtream), Live / Movies / Series / All tabs, accent-insensitive search, favorites, per-list cache, provider logos with initial fallback, and the Xtream catalogue (poster grid, series drill-down, sort/filters, movie detail). Texts in the 7 languages of the Android app.
- **Channel groups as folders:** a channel tab opens on the provider's groups in their own order, with "All channels" on top.
- **Playback:** native AVPlayer with automatic fallback to VLC for streams AVKit cannot play, stabilised HLS reconnects, mute, AirPlay, and a fullscreen that goes landscape and back.
- **Now/Next on live channels:** one scrolling line with the programme on air and the next, from the provider's Xtream `get_short_epg` (Xtream lists and pasted `get.php?username=&password=` URLs; no guide for plain M3U).
- **Fullscreen fixes:** AVKit's own full-screen button now uses the app's fullscreen (it used to black out the stream); fullscreen shows no permanent buttons.
- Not verified: a physical iPhone with a real provider, Cast/DLNA (not in the iOS app).

## [1.4.0] - 2026-12-08

- **Send to TV, easy to undo:** the list screens (Live, Movies, Series, All) now have an always-visible TV button in the top bar. Without a TV it opens "Send to TV" so you can pick one before opening a channel (nothing is sent yet; the next channel you open plays there). With a TV selected the icon is filled and tinted, announces "Sending to <TV>" to TalkBack, and opens the sheet with "Watch on phone" and the list to change TV. A discreet one-line strip under the bar ("Sending to <TV> · Watch on phone") does the same in one tap; its X only hides the strip (it does not stop sending) and it comes back when a TV is selected again. One shared action stops Cast, DLNA or the Samsung app session and forgets the TV, and the player's "Watch on phone" uses it too. The state lives in the Application, so rotation and language changes keep it.
- **Refresh** moved into the overflow menu (it keeps its spinner there, plus a ring around the menu button and the progress line while a refresh runs).
- Texts in all 7 languages. Version 1.4.0 (versionCode 10). Not verified on a real TV.

## [1.3.0] - 2026-12-08

- **Send to TV, Samsung app:** new destination "<TV name> · App IPTV" for the Open IPTV app on a Samsung (Tizen) TV. It appears next to Cast/DLNA when the app answers on the TV's local API and plays any format (`.m3u8`, `.ts`, mp4...) with the TV's native player, so providers that block DLNA clients work. The phone connects a WebSocket channel, and if the app is open it plays the channel straight away (changing channel is instant); if it is closed it launches it (about 9 s). The TV's errors are shown in plain words. Verified on a Samsung QE55QN95A (2026-12-08), including a cold launch, with no prompt on the TV. The TV receives the URL (with credentials) and the title over the LAN.
- **Android 17:** `ACCESS_LOCAL_NETWORK` is enforced even at targetSdk 36; opening "Send to TV" now explains and asks for it, and if denied offers the app settings. Cast is listed without it.
- **DLNA:** every request goes out through the Wi-Fi/Ethernet network (not a VPN or mobile data); before sending, a request without User-Agent tells you when the provider blocks the TV (HTTP 403) instead of a generic error; switching destination or "Watch on phone" really sends Stop to the TV; unexpected errors no longer crash the app and are logged (tag `OpenIptvDlna`, never stream URLs or hosts).
- Wording: "televisor" instead of "tele" in Catalan, Spanish and French; unified TV wording in it/pt/de.

## [1.2.0] - 2026-12-07

- Send to TV: the Cast button is now a single "Send to TV" button that lists
  Cast devices and DLNA/UPnP TVs found on the same Wi-Fi. Cast stays the default
  for HLS and MP4; raw `.ts` goes over DLNA. A TV found by both protocols is
  shown once only when the match is reliable, otherwise as "Name · Cast" and
  "Name · DLNA". If Cast fails to load, the error offers "Try over DLNA"; there
  is no automatic fallback. Needs no Google Play Services for DLNA. Not yet
  verified on a real TV, so which formats a given Samsung TV plays is unknown.
- New permissions: `CHANGE_WIFI_MULTICAST_STATE`, `ACCESS_NETWORK_STATE`,
  `ACCESS_LOCAL_NETWORK` (normal / not enforced at target 36; no prompt).
- Version 1.2.0 (versionCode 6).

## [1.1.0] - 2026-12-06

- Cast to a TV: the player has a Cast button (Media3 Cast, default receiver)
  that moves playback to a Chromecast / Google TV and back. HLS and MP4 only;
  other formats explain why they cannot be cast. Needs Google Play Services.
- Fullscreen: the top-right buttons and the `Sin sonido` badge now hide and
  show together with the player controls.

## [1.0.0] - 2026-11-17

First stable release.

- Ratings are now visible: poster cells show the rating as `7/10` in the
  top-left corner, white and bold with a text shadow over a soft top gradient so
  it reads on bright artwork. It deliberately has no star (the favourite star is
  the only star in the app); titles without a rating show nothing. Rows, the
  movie detail and the series header use the same `7/10` form. List rows show the facts the
  provider sent, in order: rating, year, genres (unified, in Spanish), episode
  runtime for series, and the date a movie was added while sorting by
  "Añadidas recientemente". A panel with less data just gets a shorter line.
- Choosing the active sort again reverses it. The tick in the sort menu is now
  an arrow (up = smallest/oldest/A first, down = best/newest/Z first), the
  count line shows the same arrow (`Mejor valoradas ↓`), and TalkBack announces
  the direction in words. Titles without a value stay last in both directions,
  and the direction is saved per list and tab.
- Movies and Series can be sorted (provider order, "Añadidas recientemente",
  "Estreno más reciente", "Mejor valoradas", A-Z) and filtered by language
  (derived from category prefixes such as `ESPAÑA - …` / `|EN| …`), genre
  (English and Spanish genres unified, shown in Spanish) and "Nota 7 o más".
  Every option is offered only when the loaded catalogue actually carries the
  data, so a panel without dates, ratings or genres gets fewer options instead
  of sorts that do nothing; a refresh that removes the data resets the choice
  with a notice. Choices persist, work in grid and list, and combine with the
  category chips, search and favorites.
- A long-press on a movie opens its detail (year, duration, genre, director,
  plot, cast) loaded lazily from `get_vod_info`; tap still plays directly.
  Series headers show the broadcast years computed from episode dates
  (`2008 – 2013`), rating and runtime, and `releaseDate` from `get_series` when
  the panel sends it.
- Metadata parsing tolerates numbers sent as strings, `""`/`"0"`/`N/A`,
  second or millisecond epochs, `YYYY`, `YYYY-MM-DD`, `DD/MM/YYYY`; bad values
  become "unknown" and sort last. Old catalogue caches still load.
- Playback errors where the provider answers a web page instead of video
  (seen on a real panel's VOD server: HTML "Server Error" with a 2xx status)
  now say so in Spanish instead of showing a raw Media3 error code.
- Catalogue artwork is normalized before it reaches the image loader: a
  PHP-serialized path leaked into the JSON (`s:308:/images/x.jpeg`), a
  root-relative path and a protocol-relative URL are resolved against the
  panel's server, and junk becomes the generated placeholder instead of a
  request that cannot succeed. Applies to movie and series posters and to the
  series detail cover.
- Posters whose image host refuses connections are explained instead of
  leaving a silent grid of initials: "N de M portadas no se pueden mostrar: el
  servidor de imágenes que indica el proveedor rechaza la conexión." After the
  first refused connection the host is skipped for 5 minutes (no socket per
  grid cell), then probed again. Some panels point series covers at a private
  Plex `:32400` server that is firewalled from the internet; the app cannot
  show those, and now it says so.
- Playback can be muted from the player, in the top bar and in fullscreen. It
  silences only the app's own output: the phone's volume and any other app
  playing audio are left alone, so a channel can be watched while listening to
  something else. The state is remembered across channels and restarts, and a
  "Sin sonido" badge keeps the silence explicit instead of looking like a
  broken stream.
- Episode titles are reduced to the episode name. Panels that send the whole
  line (`"<series> - S01E01 - <title>"`, the same string the M3U's `tvg-name`
  carries) no longer repeat the series name in every row and in the player's top
  bar; a title that legitimately contains a dash or a colon is left alone.
- The episode row's chip shows the episode number alone (`01`) instead of
  `S01E05`, which printed the same fact three times: the season pill above the
  list, the chip and the row's subtitle.
- Series detail now falls back to the `cover` returned by the lazy
  `get_series_info` call when the catalogued card carries none; the fetched
  poster used to be discarded.

- Large playlists no longer need to fit in memory to be loaded. The download is
  streamed straight to a file and parsed line by line from there, so peak memory
  now depends on the number of channels and not on the size of the document that
  describes them (a 35 MB list used to cost ~70-140 MB of transient heap on top
  of the channels). The 128 MiB ceiling is kept, now as a disk guard against a
  server that never stops sending. Startup from the cache reads the file the same
  way instead of loading it whole.
- Playlists are decoded with a stricter charset policy: byte order marks
  (UTF-8 and UTF-16) are honoured, and a list whose accents only appear after an
  all-ASCII beginning is re-read as ISO-8859-1 instead of showing replacement
  characters in channel and group names. A server that declares a charset the
  document does not actually use now fails with a readable error rather than
  quietly corrupting names.
- Fixed a UTF-8 byte order mark hiding an HTML error page, which was reported as
  an empty playlist instead of "the URL returned a web page".

## [0.3.0] - 2026-11-02

- Added multiple named lists (M3U URL or Xtream), with a picker, per-list cache
  and one active list at a time. Existing single-list settings and cache are
  migrated on first run; deleting a list does not touch favorites.
- Credentials are masked while typing or editing an Xtream URL, so usernames and
  passwords are not shown in full on screen.
- Fixed the display cutout leaking as a left inset after returning from
  fullscreen landscape on Android 15+.
- Fixed the phone staying in landscape after leaving fullscreen. The orientation
  in use before fullscreen is now remembered and restored explicitly, because
  the forced landscape request also rewrites the system user rotation on some
  OEM builds, so releasing the display to the system left it stuck sideways.
- Package renamed from `app.opentv` to `dev.lluissunol.iptv`. Android treats this
  as a different app: installed lists and favorites do not carry over, and the
  previous package stays installed until it is removed.
- Raised the downloaded-playlist ceiling from 32 MiB to 128 MiB. Provider Xtream
  dumps reach ~35 MB and were being rejected by a guard that dated from the first
  commit. The download also hands its buffer over without the extra copy a
  `ByteArrayOutputStream` forces, and a list that cannot fit in the heap now
  reports that it ran out of memory instead of killing the process.

## [0.2.0] - 2026-11-01

- Added per-category favorites (Live / Movies / Series / All) with a star on
  each channel, a Favorites screen, stable keys (`tvg-id` first), and on-device
  persistence.
- Channel logos now come exclusively from provider `tvg-logo` URLs; missing or
  broken logos fall back to a generated initial. No brand logos are bundled.
- Added a generated brand mark (play + broadcast arcs, mint/violet on navy),
  used for the adaptive and round launcher icons, the in-app header and the URL
  hero.
- Modern dark Material 3 UI with compact rows, pill tabs and contextual group
  filters.
- Cached playlist startup, refresh-with-fallback, fullscreen playback and
  rotation-safe player lifecycle.
- Added the `brand-designer` agent, the `logo-generation` skill and
  `tools/generate-logo.mjs`.
- Added feature research and roadmap documents.

## [0.1.0] - 2026-10-31

- Initial public release: one playlist URL, M3U/Xtream parsing, Live/Movies/
  Series tabs, search, group filters, Media3 playback, cache, fullscreen and
  Android debug APK.
