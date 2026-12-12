import Foundation
import Testing
@testable import OpenIPTV

/// Synthetic fixtures only: never a real provider, account or URL (AGENTS.md).
struct EpgTests {
    private func b64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    @Test func parsesBase64TitlesAndEpochTimes() {
        let json = """
        {"epg_listings":[
          {"title":"\(b64("Telediario 2"))","start":"2026-12-12 21:00:00","end":"2026-12-12 21:45:00",
           "start_timestamp":"1765573200","stop_timestamp":"1765575900"},
          {"title":"\(b64("Película: Ñandú"))","start_timestamp":1765575900,"stop_timestamp":1765582200}
        ]}
        """
        let programmes = ShortEpgParser.parse(Data(json.utf8))
        #expect(programmes.map(\.title) == ["Telediario 2", "Película: Ñandú"])
        #expect(programmes[0].start == Date(timeIntervalSince1970: 1_765_573_200))
        #expect(programmes[1].end == Date(timeIntervalSince1970: 1_765_582_200))
    }

    @Test func skipsListingsWithoutUsableTimesAndKeepsPlainTitles() {
        let json = """
        {"epg_listings":[
          {"title":"\(b64("No times"))","start":"2026-12-12 21:00:00","end":"2026-12-12 22:00:00"},
          {"title":"\(b64("Backwards"))","start_timestamp":"200","stop_timestamp":"100"},
          {"title":"Plain title!","start_timestamp":"100","stop_timestamp":"200"},
          "not an object"
        ]}
        """
        let programmes = ShortEpgParser.parse(Data(json.utf8))
        #expect(programmes.map(\.title) == ["Plain title!"])
    }

    @Test func malformedResponsesGiveNoGuide() {
        #expect(ShortEpgParser.parse(Data()).isEmpty)
        #expect(ShortEpgParser.parse(Data("<html>".utf8)).isEmpty)
        #expect(ShortEpgParser.parse(Data(#"{"epg_listings":[]}"#.utf8)).isEmpty)
        #expect(ShortEpgParser.parse(Data(#"{"user_info":{"auth":0}}"#.utf8)).isEmpty)
    }

    @Test func nowNextPicksTheProgrammeOnAir() {
        let a = EpgProgramme(title: "A", start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 100))
        let b = EpgProgramme(title: "B", start: Date(timeIntervalSince1970: 100), end: Date(timeIntervalSince1970: 200))
        let c = EpgProgramme(title: "C", start: Date(timeIntervalSince1970: 300), end: Date(timeIntervalSince1970: 400))

        let during = NowNext([a, b, c], at: Date(timeIntervalSince1970: 50))
        #expect(during.now == a)
        #expect(during.next == b)

        let atBoundary = NowNext([a, b, c], at: Date(timeIntervalSince1970: 100))
        #expect(atBoundary.now == b)
        #expect(atBoundary.next == c)

        let inGap = NowNext([a, b, c], at: Date(timeIntervalSince1970: 250))
        #expect(inGap.now == nil)
        #expect(inGap.next == c)

        #expect(NowNext([a, b, c], at: Date(timeIntervalSince1970: 500)).isEmpty)
    }

    @Test func streamIdComesFromTheLastNumericSegment() {
        #expect(xtreamStreamId("http://example.invalid/live/user/pass/123.m3u8") == 123)
        #expect(xtreamStreamId("http://example.invalid:8080/user/pass/456.ts") == 456)
        #expect(xtreamStreamId("http://example.invalid/user/pass/789") == 789)
        #expect(xtreamStreamId("http://example.invalid/live/user/pass/12.m3u8?token=x.y") == 12)
        #expect(xtreamStreamId("http://example.invalid/hls/channel.m3u8") == nil)
        #expect(xtreamStreamId("http://example.invalid/live/user/pass/") == nil)
        #expect(xtreamStreamId("no slashes") == nil)
    }

    @Test func accountFromXtreamListOrPastedGetPhpUrl() throws {
        let xtream = PlaylistConfig(id: "a", name: "A", kind: .xtream, server: "example.invalid:8080",
                                    username: "u", password: "p")
        #expect(epgAccount(xtream) == xtream)

        let pasted = PlaylistConfig(id: "b", name: "B", kind: .url,
                                    url: "http://example.invalid:8080/get.php?username=u%40x&password=p&type=m3u_plus")
        let account = try #require(epgAccount(pasted))
        #expect(account.kind == .xtream)
        #expect(account.server == "http://example.invalid:8080")
        #expect(account.username == "u@x")
        #expect(account.password == "p")

        let plain = PlaylistConfig(id: "c", name: "C", kind: .url, url: "http://example.invalid/list.m3u")
        #expect(epgAccount(plain) == nil)
        let noCredentials = PlaylistConfig(id: "d", name: "D", kind: .url, url: "http://example.invalid/get.php?type=m3u")
        #expect(epgAccount(noCredentials) == nil)
    }
}

struct LastChannelTests {
    @Test func lastChannelIsStoredPerListAndClearedWithTheList() throws {
        let suite = "oiptv.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, dir: FileManager.default.temporaryDirectory)

        #expect(store.lastChannelId("a") == nil)
        store.setLastChannelId("a", "id-1")
        store.setLastChannelId("b", "id-2")
        #expect(store.lastChannelId("a") == "id-1")
        #expect(store.lastChannelId("b") == "id-2")

        store.clearCatalogControls("a")
        #expect(store.lastChannelId("a") == nil)
        #expect(store.lastChannelId("b") == "id-2")
    }
}
