import XCTest
@testable import OpenIPTV

/// Synthetic fixtures only: never a real provider list or URL (AGENTS.md).
final class ParserTests: XCTestCase {
    private let sample = """
    \u{FEFF}#EXTM3U
    #EXTINF:-1 tvg-id="news.es" tvg-name="Noticias HD" tvg-logo="http://img.example.invalid/n.png" group-title="ES - Noticias",Noticias HD
    http://example.invalid/live/user/pass/101.ts
    #EXTINF:-1 tvg-id="" group-title="ESPAÑA - Drama",Película, con coma
    http://example.invalid/movie/user/pass/202.mp4
    #EXTINF:-1 group-title="Series",Show S01E01
    http://example.invalid/series/user/pass/303.mkv
    http://example.invalid/orphan.ts
    #EXTINF:-1,Relative
    relative/stream.m3u8
    """

    func testParsesEntriesTypesAndWarnings() {
        let playlist = PlaylistParser.parse(text: sample, baseUrl: "http://example.invalid/lists/get.php")
        XCTAssertEqual(playlist.channels.count, 4)
        XCTAssertEqual(playlist.count(.live), 1)
        XCTAssertEqual(playlist.count(.movie), 1)
        XCTAssertEqual(playlist.count(.series), 1)
        XCTAssertEqual(playlist.count(.other), 1)

        let news = playlist.channels[0]
        XCTAssertEqual(news.name, "Noticias HD")
        XCTAssertEqual(news.group, "ES - Noticias")
        XCTAssertEqual(news.logoUrl, "http://img.example.invalid/n.png")
        XCTAssertEqual(news.qualityTag, "HD")
        XCTAssertEqual(news.favoriteKey, "tvg:news.es")

        // The comma inside the display name is kept; an empty tvg-id is ignored.
        XCTAssertEqual(playlist.channels[1].name, "Película, con coma")
        XCTAssertTrue(playlist.channels[1].favoriteKey.hasPrefix("url:"))

        // Relative URLs resolve against the playlist URL.
        XCTAssertEqual(playlist.channels[3].url, "http://example.invalid/lists/relative/stream.m3u8")

        // URL without #EXTINF is reported with its line number.
        XCTAssertEqual(playlist.warnings, [UiText("warning_url_without_extinf", .int(8))])
    }

    func testFoldersKeepProviderOrderAndCollectUngrouped() {
        let playlist = PlaylistParser.parse(text: """
        #EXTM3U
        #EXTINF:-1 group-title="ES - FUTBOL",Uno
        http://example.invalid/live/u/p/1.ts
        #EXTINF:-1 group-title="ES - DEPORTES",Dos
        http://example.invalid/live/u/p/2.ts
        #EXTINF:-1 group-title="EN - SPORTS",Tres
        http://example.invalid/live/u/p/3.ts
        #EXTINF:-1 group-title="EN - SPORTS",Cuatro
        http://example.invalid/live/u/p/4.ts
        #EXTINF:-1 group-title="EN - SPORTS",Cinco
        http://example.invalid/live/u/p/5.ts
        #EXTINF:-1,Seis
        http://example.invalid/live/u/p/6.ts
        """)
        // The picker sorts by size; the folders keep the provider's order.
        XCTAssertEqual(playlist.groupsFor(.live).first?.name, "EN - SPORTS")
        let folders = playlist.foldersFor(.live)
        XCTAssertEqual(folders.map(\.name), ["ES - FUTBOL", "ES - DEPORTES", "EN - SPORTS", ungroupedGroup])
        XCTAssertEqual(folders.map(\.count), [1, 1, 3, 1])
        XCTAssertEqual(playlist.foldersFor(nil).map(\.name), folders.map(\.name))

        let ungrouped = AppModel.filterChannels(playlist.channels, type: .live, group: ungroupedGroup, query: "")
        XCTAssertEqual(ungrouped.map(\.name), ["Seis"])
    }

    func testFavoriteKeyMatchesAndroid() {
        // Integer.toHexString("hello".hashCode()) == "5e918d2"
        XCTAssertEqual("hello".javaHashHex, "5e918d2")
        // Negative hashes are unsigned hex, like Java.
        XCTAssertEqual("polygenelubricants".javaHashCode, Int32.min)
        XCTAssertEqual("polygenelubricants".javaHashHex, "80000000")
        XCTAssertEqual(PlaylistParser.favoriteKey(tvgId: " News.ES ", url: "x"), "tvg:news.es")
    }

    func testSearchKeyIsAccentAndCaseInsensitive() {
        XCTAssertEqual(SearchNormalizer.key("Fútbol"), "futbol")
        XCTAssertEqual(SearchNormalizer.key("M+ LaLiga TV"), "m laliga tv")
        XCTAssertEqual(SearchNormalizer.key("  ESPAÑA - Drama  "), "espana drama")
        let playlist = PlaylistParser.parse(text: sample)
        let hits = AppModel.filterChannels(playlist.channels, type: nil, group: nil, query: SearchNormalizer.query("espana"))
        XCTAssertEqual(hits.map(\.name), ["Película, con coma"])
    }

    func testAttributesTolerateUnquotedValuesAndQuotedEquals() {
        let attrs = PlaylistParser.parseAttributes(#"-1 tvg-id=abc group-title="A=B" tvg-logo="""#)
        XCTAssertEqual(attrs["tvg-id"], "abc")
        XCTAssertEqual(attrs["group-title"], "A=B")
        XCTAssertEqual(attrs["tvg-logo"], "")
    }

    func testFileParseHandlesCRLFAndLatin1() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 300 KB of ASCII before the first accent, so the UTF-8 probe passes
        // and the strict parse must fall back to Latin-1 later in the file.
        var text = "#EXTM3U\r\n"
        for i in 0..<3000 {
            text += "#EXTINF:-1 group-title=\"Live TV\",Channel \(i)\r\nhttp://example.invalid/live/u/p/\(i).m3u8\r\n"
        }
        text += "#EXTINF:-1 group-title=\"Películas\",Acción\r\nhttp://example.invalid/movie/u/p/1.m3u8"
        let file = dir.appendingPathComponent("list.m3u")
        try XCTUnwrap(text.data(using: .isoLatin1)).write(to: file)

        let playlist = try PlaylistParser.parse(file: file, baseUrl: nil)
        XCTAssertEqual(playlist.channels.count, 3001)
        XCTAssertEqual(playlist.channels.last?.name, "Acción")
        XCTAssertEqual(playlist.channels.last?.group, "Películas")
        XCTAssertEqual(playlist.channels[0].name, "Channel 0")
    }

    func testLargeSyntheticListParsesQuickly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("big.m3u")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("#EXTM3U\n".utf8))
        let kinds = ["live", "movie", "series"]
        var chunk = ""
        for i in 0..<50_000 {
            let kind = kinds[i % 3]
            chunk += "#EXTINF:-1 tvg-id=\"c\(i)\" tvg-logo=\"http://img.example.invalid/\(i).png\" group-title=\"ESPAÑA - Grupo \(i % 40)\",Canal \(i) FHD\n"
            chunk += "http://example.invalid/\(kind)/user/pass/\(i).m3u8\n"
            if i % 1000 == 999 {
                try handle.write(contentsOf: Data(chunk.utf8))
                chunk = ""
            }
        }
        try handle.write(contentsOf: Data(chunk.utf8))
        try handle.close()

        let start = Date()
        let playlist = try PlaylistParser.parse(file: file, baseUrl: nil)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(playlist.channels.count, 50_000)
        XCTAssertEqual(playlist.count(.live), 16_667)
        XCTAssertEqual(playlist.groups.count, 40)
        XCTAssertLessThan(elapsed, 20, "50k entries took \(elapsed)s")
    }
}

final class XtreamTests: XCTestCase {
    func testXtreamUrlsEncodeOnlyCredentials() {
        XCTAssertEqual(
            buildXtreamUrl(server: "example.invalid:8080/portal/", username: "a b", password: "p&ss"),
            "http://example.invalid:8080/portal/get.php?username=a%20b&password=p%26ss&type=m3u_plus&output=m3u8"
        )
        XCTAssertNil(buildXtreamUrl(server: "  ", username: "u", password: "p"))
        XCTAssertTrue(looksLikeFullXtreamUrl("http://x/get.php?username=u"))
        XCTAssertEqual(
            buildXtreamStreamUrl(server: "https://h", username: "u", password: "p", type: "movie", streamId: "7"),
            "https://h/movie/u/p/7.m3u8"
        )
    }

    func testDisplayHostNeverShowsCredentials() {
        let config = PlaylistConfig(id: "1", name: "n", kind: .url, url: "http://user:pass@host.invalid:81/get.php?username=u&password=p")
        XCTAssertEqual(config.displayHost, "host.invalid:81")
        XCTAssertEqual(redactUrl("http://host.invalid:81/live/u/p/1.ts"), "host.invalid:81")
    }

    func testStreamIdMatcherAndArtwork() {
        XCTAssertTrue(XtreamStreamMatcher.extractStreamId("http://h/movie/u/p/123.m3u8")! == ("movie", "123"))
        XCTAssertTrue(XtreamStreamMatcher.extractStreamId("http://h/series/u/p/ep-55.m3u8")! == ("series", "55"))
        XCTAssertNil(XtreamStreamMatcher.extractStreamId("http://h/live/u/p/1.m3u8"))
        XCTAssertEqual(normalizeArtworkUrl("s:12:/images/a.jpg", serverBase: "http://h:8080/x"), "http://h:8080/images/a.jpg")
        XCTAssertEqual(normalizeArtworkUrl("//cdn.invalid/p.jpg", serverBase: nil), "http://cdn.invalid/p.jpg")
        XCTAssertNil(normalizeArtworkUrl("[]", serverBase: "http://h"))
    }

    func testCatalogueMergeUsesM3uUrlsAndFallback() {
        let playlist = PlaylistParser.parse(text: """
        #EXTM3U
        #EXTINF:-1 tvg-id="m1",Movie One HD
        http://h.invalid/movie/u/p/1.m3u8
        """)
        let matcher = XtreamStreamMatcher(channels: playlist.channels)
        var vod1 = VodStreamDto(); vod1.name = "Movie One"; vod1.streamId = 1; vod1.rating5Based = "4"
        var vod2 = VodStreamDto(); vod2.name = "Movie Two"; vod2.streamId = 2; vod2.rating = 85
        var dup = VodStreamDto(); dup.name = "Dup"; dup.streamId = 2
        let api = XtreamApiCatalog(vodStreams: [vod1, vod2, dup], seriesList: [], vodCategories: [], seriesCategories: [], warnings: [])
        let catalog = buildVodCatalog(api: api, matcher: matcher, fallbackUrl: { type, id in "http://h.invalid/\(type)/u/p/\(id).m3u8" },
                                      serverBase: "http://h.invalid")
        XCTAssertEqual(catalog.movies.count, 2)
        XCTAssertEqual(catalog.movies[0].favoriteKey, "tvg:m1")
        XCTAssertEqual(catalog.movies[0].qualityTag, "HD")
        XCTAssertEqual(catalog.movies[0].rating, 8)
        XCTAssertEqual(catalog.movies[1].playbackUrl, "http://h.invalid/movie/u/p/2.m3u8")
        XCTAssertEqual(catalog.movies[1].rating, 8.5)
    }

    func testSeriesInfoGroupsSeasonsAndCleansTitles() {
        let root: [String: Any] = [
            "info": "{\"name\":\"White Rabbit\",\"plot\":\"P\"}",
            "episodes": [
                "1": [["id": "10", "episode_num": 1, "title": "White Rabbit - S01E01 - Heist!"],
                      ["id": "10", "episode_num": 2, "title": ""]],
                "02": [["id": "ep-20", "episode_num": "1", "title": "1x01 Pilot"]]
            ]
        ]
        let info = makeSeriesInfo(root, seriesId: 5, defaultName: "x", matcher: nil,
                                  fallbackUrl: { type, id in "http://h/\(type)/u/p/\(id).m3u8" }, serverBase: nil)
        XCTAssertEqual(info.name, "White Rabbit")
        XCTAssertEqual(info.seasons.map(\.number), [1, 2])
        XCTAssertEqual(info.seasons[0].episodes.map(\.title), ["Heist!", "Episodio 2"])
        XCTAssertEqual(info.seasons[0].episodes.map(\.id), ["10", "10#2"])
        XCTAssertEqual(info.seasons[1].episodes[0].title, "Pilot")
        XCTAssertEqual(info.seasons[1].episodes[0].playbackUrl, "http://h/series/u/p/20.m3u8")
    }

    func testCatalogValues() {
        let now: Int64 = 1_765_000_000 // 2025-12
        XCTAssertEqual(parseReleaseKey("2019-05-03", currentYear: 2025), 20190503)
        XCTAssertEqual(parseReleaseKey("03/05/2019", currentYear: 2025), 20190000) // ambiguous: year only
        XCTAssertEqual(parseReleaseKey("25/05/2019", currentYear: 2025), 20190525)
        XCTAssertEqual(parseReleaseKey("2999", currentYear: 2025), 0)
        XCTAssertEqual(parseEpochSeconds("1700000000000", nowEpochSec: now), 1_700_000_000)
        XCTAssertEqual(parseEpochSeconds("n/a", nowEpochSec: now), 0)
        XCTAssertEqual(parseDurationSeconds(nil, "01:30:00"), 5400)
        XCTAssertEqual(parseRuntimeMinutes("2700"), 45)
        XCTAssertEqual(normalizeRating10(0, "3.5"), 7)
        XCTAssertEqual(GenreNormalizer.labels("Acción, Drama / N/A"), [.known(.ACTION), .known(.DRAMA)])
        XCTAssertEqual(extractCategoryPrefix("|ES| Drama"), CategoryPrefix(token: "ES", stripped: "Drama"))
        XCTAssertNil(extractCategoryPrefix("Sci-Fi"))
    }
}

final class PlaybackTests: XCTestCase {
    func testAttemptOrder() {
        let native = PlaybackEngine.native, vlc = PlaybackEngine.vlc
        // Xtream live: HLS in AVPlayer (stabilized) first, then raw TS in VLC,
        // then HLS in VLC.
        let live = [PlaybackAttempt(engine: native, url: "http://h.invalid/live/u/p/1.m3u8?x=1"),
                    PlaybackAttempt(engine: vlc, url: "http://h.invalid/live/u/p/1.ts?x=1"),
                    PlaybackAttempt(engine: vlc, url: "http://h.invalid/live/u/p/1.m3u8?x=1")]
        XCTAssertEqual(PlayerModel.attempts(for: "http://h.invalid/live/u/p/1.ts?x=1"), live)
        XCTAssertEqual(PlayerModel.attempts(for: "http://h.invalid/live/u/p/1.m3u8?x=1"), live)
        // Xtream VOD raw TS: HLS in AVPlayer first, then the original in VLC.
        XCTAssertEqual(PlayerModel.attempts(for: "http://h.invalid/movie/u/p/1.ts"),
                       [PlaybackAttempt(engine: native, url: "http://h.invalid/movie/u/p/1.m3u8"),
                        PlaybackAttempt(engine: vlc, url: "http://h.invalid/movie/u/p/1.ts")])
        // HLS: AVPlayer, VLC as fallback for codecs AVPlayer cannot decode.
        XCTAssertEqual(PlayerModel.attempts(for: "http://h.invalid/hls/1.m3u8"),
                       [PlaybackAttempt(engine: native, url: "http://h.invalid/hls/1.m3u8"),
                        PlaybackAttempt(engine: vlc, url: "http://h.invalid/hls/1.m3u8")])
        // Formats AVPlayer never opens go straight to VLC.
        XCTAssertEqual(PlayerModel.attempts(for: "http://h.invalid/stream.ts"),
                       [PlaybackAttempt(engine: vlc, url: "http://h.invalid/stream.ts")])
        XCTAssertEqual(PlayerModel.attempts(for: "http://h.invalid/movie/u/p/9.mkv"),
                       [PlaybackAttempt(engine: vlc, url: "http://h.invalid/movie/u/p/9.mkv")])
    }

    func testAttemptsLearnFromProvider() {
        let native = PlaybackEngine.native, vlc = PlaybackEngine.vlc
        let live = PlayerModel.attempts(for: "http://h.invalid/live/u/p/1.m3u8")
        let hls = "http://h.invalid/live/u/p/1.m3u8"
        // No raw TS: straight to HLS.
        XCTAssertEqual(PlayerModel.reordered(live, skipRawTS: true, avPlayerBreaksHLS: false),
                       [PlaybackAttempt(engine: native, url: hls), PlaybackAttempt(engine: vlc, url: hls)])
        // No raw TS and AVPlayer breaks on its HLS: VLC first, AVPlayer kept last.
        XCTAssertEqual(PlayerModel.reordered(live, skipRawTS: true, avPlayerBreaksHLS: true),
                       [PlaybackAttempt(engine: vlc, url: hls), PlaybackAttempt(engine: native, url: hls)])
        // A VLC-only channel is never emptied.
        let only = PlayerModel.attempts(for: "http://h.invalid/stream.ts")
        XCTAssertEqual(PlayerModel.reordered(only, skipRawTS: true, avPlayerBreaksHLS: true), only)
        // VLC gets no data from the provider: AVPlayer first, even when its
        // HLS breaks; VLC kept last.
        let ts = "http://h.invalid/live/u/p/1.ts"
        XCTAssertEqual(PlayerModel.reordered(live, skipRawTS: false, avPlayerBreaksHLS: true, vlcNoData: true),
                       [PlaybackAttempt(engine: native, url: hls), PlaybackAttempt(engine: vlc, url: ts),
                        PlaybackAttempt(engine: vlc, url: hls)])
        XCTAssertEqual(PlayerModel.reordered(only, skipRawTS: false, avPlayerBreaksHLS: false, vlcNoData: true), only)
    }

    func testRedactedDropsUrlWords() {
        XCTAssertEqual(PlaybackErrors.redacted("HTTP 403 for http://h.invalid/live/u/p/1.ts?token=x"), "HTTP 403 for")
        XCTAssertEqual(PlaybackErrors.redacted("cannot connect to user@h.invalid"), "cannot connect to")
    }

    func testFinalErrorPrefersHttpThenNetwork() {
        XCTAssertEqual(PlaybackErrors.final([UiText("player_err_codec"), PlaybackErrors.http(403), UiText("ios_player_err_vlc")]).key,
                       "player_err_auth")
        XCTAssertEqual(PlaybackErrors.final([UiText("player_err_codec"), UiText("player_err_timeout")]).key, "player_err_timeout")
        XCTAssertEqual(PlaybackErrors.final([UiText("player_err_codec"), UiText("ios_player_err_vlc")]).key, "ios_player_err_vlc")
        XCTAssertFalse(L("ios_player_err_vlc").hasPrefix("ios_"))
    }

    func testErrorsAreLocalizedAndActionable() {
        XCTAssertNotEqual(PlaylistError.http(403).userMessage.resolved, "err_http_auth")
        XCTAssertTrue(PlaylistError.http(403).userMessage.resolved.contains("403"))
        XCTAssertEqual(PlaybackErrors.http(404).key, "player_err_not_found")
        XCTAssertTrue(L("filters_show_results", 1).contains("1"))
    }
}
