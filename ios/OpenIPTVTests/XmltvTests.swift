import Foundation
import Testing
@testable import OpenIPTV

/// Synthetic guides only: never a real provider, account or URL (AGENTS.md).
struct XmltvTests {
    private func writeTemp(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xmltv-\(UUID().uuidString).xml")
        try Data(text.utf8).write(to: url)
        return url
    }

    /// 2026-12-12 12:00 UTC: the fixed "now" of every test.
    private let now = Date(timeIntervalSince1970: 1_797_076_800)

    @Test func keepsOnlyWantedChannelsInsideTheWindow() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <programme start="20261212110000 +0000" stop="20261212123000 +0000" channel="News.ES">
            <title lang="es">Telediario</title>
          </programme>
          <programme start="20261212123000 +0000" stop="20261212130000 +0000" channel="news.es">
            <title>Debate &amp; análisis</title>
          </programme>
          <programme start="20261212130000 +0000" stop="20261212140000 +0000" channel="other">
            <title>Not wanted</title>
          </programme>
          <programme start="20270101000000 +0000" stop="20270101010000 +0000" channel="news.es">
            <title>Far away</title>
          </programme>
          <programme start="20261212000000 +0000" stop="20261212010000 +0000" channel="news.es">
            <title>Long over</title>
          </programme>
        </tv>
        """
        let file = try writeTemp(xml)
        defer { try? FileManager.default.removeItem(at: file) }

        let parsed = try XmltvParser.parse(file: file, wanted: ["news.es"], now: now)
        let titles = parsed["news.es"]?.map(\.title)
        #expect(titles == ["Telediario", "Debate & análisis"])
        #expect(parsed["other"] == nil)
        #expect(parsed.count == 1)
    }

    @Test func timesWithoutOffsetAreUtcAndOffsetsAreHonoured() throws {
        let xml = """
        <tv>
          <programme start="20261212130000" stop="20261212140000" channel="a"><title>UTC</title></programme>
          <programme start="20261212130000 +0100" stop="20261212140000 +0100" channel="a"><title>Plus one</title></programme>
        </tv>
        """
        let file = try writeTemp(xml)
        defer { try? FileManager.default.removeItem(at: file) }

        let programmes = try #require(try XmltvParser.parse(file: file, wanted: ["a"], now: now)["a"])
        #expect(programmes[0].start == Date(timeIntervalSince1970: 1_797_080_400))
        #expect(programmes[1].start == Date(timeIntervalSince1970: 1_797_076_800))
    }

    @Test func capsProgrammesPerChannel() throws {
        var body = ""
        for hour in 12..<22 {
            body += #"<programme start="20261212\#(hour)0000 +0000" stop="20261212\#(hour + 1)0000 +0000" channel="x"><title>H\#(hour)</title></programme>"#
        }
        let file = try writeTemp("<tv>\(body)</tv>")
        defer { try? FileManager.default.removeItem(at: file) }
        let programmes = try #require(try XmltvParser.parse(file: file, wanted: ["x"], now: now)["x"])
        #expect(programmes.count == XmltvParser.perChannel)
    }

    @Test func malformedXmlThrows() throws {
        let file = try writeTemp("<tv><programme channel='x'>")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: (any Error).self) { try XmltvParser.parse(file: file, wanted: ["x"], now: now) }
    }

    @Test func gzipGuideIsRefusedNotParsed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("guide-\(UUID().uuidString).xml.gz")
        try Data([0x1f, 0x8b, 0x08, 0x00]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: (any Error).self) { try XmltvParser.parse(file: url, wanted: ["x"], now: now) }
    }

    @Test func headerNamesTheGuideOfAPlainPlaylist() {
        let text = """
        #EXTM3U x-tvg-url="https://guide.example.invalid/epg.xml.gz"
        #EXTINF:-1 tvg-id="a" group-title="G",A
        http://example.invalid/live/u/p/1.ts
        """
        #expect(PlaylistParser.parse(text: text).epgUrl == "https://guide.example.invalid/epg.xml.gz")

        let several = """
        #EXTM3U url-tvg="http://guide.example.invalid/one.xml,http://guide.example.invalid/two.xml"
        """
        #expect(PlaylistParser.parse(text: several).epgUrl == "http://guide.example.invalid/one.xml")
        #expect(PlaylistParser.parse(text: "#EXTM3U\n").epgUrl == nil)
    }
}
