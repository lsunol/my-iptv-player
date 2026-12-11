import AVFoundation
import XCTest
@testable import OpenIPTV

final class HLSStabilizerTests: XCTestCase {
    // MARK: Ledger

    func testLedgerKeepsFirstURIWhenOnlyTheTokenChanges() {
        var ledger = SegmentLedger()
        let first = ledger.apply(panelSequence: 10, segments: ["http://h.invalid/a/s_10.ts", "http://h.invalid/a/s_11.ts"])
        XCTAssertEqual(first.sequence, 10)
        XCTAssertEqual(first.stabilized, 0)
        let reload = ledger.apply(panelSequence: 11, segments: ["http://h.invalid/b/s_11.ts", "http://h.invalid/b/s_12.ts"])
        XCTAssertEqual(reload.sequence, 11)
        XCTAssertEqual(reload.uris, ["http://h.invalid/a/s_11.ts", "http://h.invalid/b/s_12.ts"])
        XCTAssertEqual(reload.stabilized, 1)
    }

    func testLedgerKeepsNumbersWhenThePanelShiftsTheSequence() {
        var ledger = SegmentLedger()
        _ = ledger.apply(panelSequence: 10, segments: ["http://h.invalid/s_10.ts", "http://h.invalid/s_11.ts"])
        // Same segments, numbered one higher by the panel.
        let shifted = ledger.apply(panelSequence: 11, segments: ["http://h.invalid/s_10.ts", "http://h.invalid/s_11.ts"])
        XCTAssertEqual(shifted.sequence, 10)
        XCTAssertEqual(shifted.uris, ["http://h.invalid/s_10.ts", "http://h.invalid/s_11.ts"])
        // The next real segment continues from our numbering.
        let next = ledger.apply(panelSequence: 12, segments: ["http://h.invalid/s_11.ts", "http://h.invalid/s_12.ts"])
        XCTAssertEqual(next.sequence, 11)
    }

    func testLedgerFollowsThePanelWhenNamesCarryTheToken() {
        var ledger = SegmentLedger()
        _ = ledger.apply(panelSequence: 5, segments: ["http://h.invalid/x1.ts", "http://h.invalid/x2.ts"])
        let reload = ledger.apply(panelSequence: 6, segments: ["http://h.invalid/y2.ts", "http://h.invalid/y3.ts"])
        XCTAssertEqual(reload.sequence, 6)
        XCTAssertEqual(reload.uris, ["http://h.invalid/x2.ts", "http://h.invalid/y3.ts"])
    }

    func testLedgerNeverReusesNumbersAfterAGap() {
        var ledger = SegmentLedger()
        _ = ledger.apply(panelSequence: 5, segments: ["http://h.invalid/s_5.ts", "http://h.invalid/s_6.ts"])
        let late = ledger.apply(panelSequence: 9, segments: ["http://h.invalid/s_9.ts", "http://h.invalid/s_10.ts"])
        XCTAssertEqual(late.sequence, 9)
        XCTAssertEqual(late.stabilized, 0)
    }

    // MARK: Playlists

    func testRewriteMovesVariantsToTheCustomSchemeAndKeepsSegmentsOnHTTP() {
        var ledger = SegmentLedger()
        let base = URL(string: "http://h.invalid/hls/t/index.m3u8")!
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nlow.m3u8\n"
        XCTAssertEqual(HLSStabilizer.rewrite(master, base: base, ledger: &ledger).text,
                       "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\noiptv-http://h.invalid/hls/t/low.m3u8\n")
        let media = "#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:3\n#EXTINF:10,\nseg_3.ts\n"
        XCTAssertEqual(HLSStabilizer.rewrite(media, base: base, ledger: &ledger).text,
                       "#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:3\n#EXTINF:10,\nhttp://h.invalid/hls/t/seg_3.ts\n")
    }

    // MARK: TS streams

    /// One 188-byte TS packet starting a section on `pid`.
    private func packet(pid: Int, section: [UInt8]) -> [UInt8] {
        let head: [UInt8] = [0x47, 0x40 | UInt8(pid >> 8), UInt8(pid & 0xFF), 0x10, 0x00]
        return head + section + [UInt8](repeating: 0xFF, count: 188 - head.count - section.count)
    }

    /// PAT (`programs`: number, PMT PID) + PMT on 0x100 listing `types`.
    private func transportStream(programs: [(Int, Int)], types: [UInt8]) -> Data {
        let crc: [UInt8] = [0, 0, 0, 0]
        var entries: [UInt8] = []
        for (number, pid) in programs {
            entries += [UInt8(number >> 8), UInt8(number & 0xFF), 0xE0 | UInt8(pid >> 8), UInt8(pid & 0xFF)]
        }
        var pat: [UInt8] = [0x00, 0xB0, UInt8(5 + entries.count + 4), 0x00, 0x01, 0xC1, 0x00, 0x00]
        pat += entries
        pat += crc
        var streams: [UInt8] = []
        for (index, type) in types.enumerated() {
            streams += [type, 0xE1, UInt8(index + 1), 0xF0, 0x00]
        }
        var pmt: [UInt8] = [0x02, 0xB0, UInt8(9 + streams.count + 4), 0x00, 0x01, 0xC1, 0x00, 0x00, 0xE1, 0x01, 0xF0, 0x00]
        pmt += streams
        pmt += crc
        return Data(packet(pid: 0, section: pat) + packet(pid: 0x100, section: pmt))
    }

    func testStreamTypesReadsThePMT() {
        let hevc = transportStream(programs: [(1, 0x100)], types: [0x24, 0x0F])
        XCTAssertEqual(HLSStabilizer.streamTypes(inTS: hevc), [0x24, 0x0F])
        // Program 0 (the NIT) listed first is skipped.
        let withNIT = transportStream(programs: [(0, 0x10), (1, 0x100)], types: [0x1B, 0x0F])
        XCTAssertEqual(HLSStabilizer.streamTypes(inTS: withNIT), [0x1B, 0x0F])
        XCTAssertNil(HLSStabilizer.streamTypes(inTS: Data("#EXTM3U\n".utf8)))
        XCTAssertTrue(HLSStabilizer.videoAVPlayerCannotShow.contains(0x24))
        XCTAssertFalse(HLSStabilizer.videoAVPlayerCannotShow.contains(0x1B))
    }

    func testSegmentURLsSkipVariantPlaylists() {
        let media = "#EXTM3U\n#EXTINF:10,\nhttp://h.invalid/a.ts?t=1\n#EXTINF:10,\nhttp://h.invalid/b.ts\n"
        XCTAssertEqual(HLSStabilizer.segmentURLs(media).map(\.lastPathComponent), ["a.ts", "b.ts"])
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\noiptv-http://h.invalid/low.m3u8\n"
        XCTAssertTrue(HLSStabilizer.segmentURLs(master).isEmpty)
    }

    func testCustomURLRoundTrip() {
        let url = URL(string: "https://h.invalid:8080/live/u/p/1.m3u8?x=1")!
        let custom = HLSStabilizer.customURL(url)
        XCTAssertEqual(custom?.scheme, HLSStabilizer.secureScheme)
        XCTAssertEqual(custom.flatMap(HLSStabilizer.originalURL), url)
        XCTAssertNil(HLSStabilizer.customURL(URL(string: "rtmp://h.invalid/x")!))
    }

    // MARK: Playback against the local fake panel

    /// Started by hand: `python3 scripts/fake_hls_panel.py <dir of seg0.ts…seg15.ts> 8791`
    /// (10 s MPEG-TS segments, e.g. the first 16 of the public Mux stream in
    /// `samples/demo.m3u`). Without it these tests are skipped.
    private let panel = "http://127.0.0.1:8791"

    private func requirePanel() async throws {
        let health = URL(string: panel + "/health")!
        let ok = (try? await URLSession.shared.data(from: health)).map { ($0.1 as? HTTPURLResponse)?.statusCode == 200 }
        if ok != true { throw XCTSkip("fake panel not running on \(panel)") }
    }

    /// The failure itself: AVPlayer alone rejects the real panel's shape with
    /// -12312 within ~20-40 s of play (measured 2026-12-11; the token in the
    /// directory, in the name and a shifted sequence fail the same way).
    func testPlainAVPlayerBreaksOnQueryToken() async throws {
        try await requirePanel()
        let result = await play(AVURLAsset(url: URL(string: panel + "/live/1.m3u8?mode=querytoken")!), for: 75)
        XCTAssertEqual(result.failure, -12312)
    }

    /// The real panel's shape: same path, a fresh token in the query on
    /// every reload.
    func testStabilizedPlaysThroughQueryToken() async throws {
        try await requirePanel()
        let stabilizer = HLSStabilizer(userAgent: "test")
        let asset = try XCTUnwrap(stabilizer.asset(for: URL(string: panel + "/live/1.m3u8?mode=querytoken")!))
        let result = await play(asset, for: 75)
        XCTAssertNil(result.failure)
        XCTAssertGreaterThan(result.played, 55)
    }

    func testStabilizedPlaysThroughTokenInName() async throws {
        try await requirePanel()
        let stabilizer = HLSStabilizer(userAgent: "test")
        let asset = try XCTUnwrap(stabilizer.asset(for: URL(string: panel + "/live/1.m3u8?mode=tokenname")!))
        let result = await play(asset, for: 75)
        XCTAssertNil(result.failure)
        XCTAssertGreaterThan(result.played, 55)
    }

    func testStabilizedPlaysThroughRetokenedPlaylist() async throws {
        try await requirePanel()
        let stabilizer = HLSStabilizer(userAgent: "test")
        let asset = try XCTUnwrap(stabilizer.asset(for: URL(string: panel + "/live/1.m3u8?mode=token")!))
        let result = await play(asset, for: 75)
        XCTAssertNil(result.failure)
        XCTAssertGreaterThan(result.played, 55)
    }

    func testStabilizedPlaysThroughRenumberedPlaylist() async throws {
        try await requirePanel()
        let stabilizer = HLSStabilizer(userAgent: "test")
        let asset = try XCTUnwrap(stabilizer.asset(for: URL(string: panel + "/live/1.m3u8?mode=renumber")!))
        let result = await play(asset, for: 75)
        XCTAssertNil(result.failure)
        XCTAssertGreaterThan(result.played, 55)
    }

    /// The app's own path: an Xtream live URL through `PlayerModel` plays on
    /// AVPlayer and never leaves `.playing` (no reconnect, no engine switch).
    @MainActor
    func testPlayerModelPlaysLiveChannelWithoutCuts() async throws {
        try await requirePanel()
        let model = PlayerModel()
        model.start(url: panel + "/live/u/p/1.m3u8?mode=querytoken", title: "test", isLive: true, muted: true)
        defer { model.stop() }
        var reachedPlaying = false
        var cuts = 0
        let end = Date().addingTimeInterval(75)
        while Date() < end {
            try await Task.sleep(nanoseconds: 250_000_000)
            if model.state == .playing {
                reachedPlaying = true
            } else if reachedPlaying {
                cuts += 1
                reachedPlaying = false
            }
            if case .failed = model.state { break }
        }
        XCTAssertEqual(model.engine, .native)
        XCTAssertEqual(model.state, .playing)
        XCTAssertEqual(cuts, 0)
    }

    /// A live channel whose TS declares HEVC leaves AVPlayer (sound only
    /// there) for VLC within seconds, and starts on VLC the next time.
    @MainActor
    func testPlayerModelMovesHEVCChannelToVLC() async throws {
        try await requirePanel()
        let url = panel + "/live/u/p/2.m3u8?mode=hevc"
        let model = PlayerModel()
        model.start(url: url, title: "test", isLive: true, muted: true)
        let end = Date().addingTimeInterval(15)
        while Date() < end, model.engine != .vlc {
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        XCTAssertEqual(model.engine, .vlc)
        model.stop()
        model.start(url: url, title: "test", isLive: true, muted: true)
        XCTAssertEqual(model.engine, .vlc, "the channel should start on VLC once known")
        model.stop()
    }

    /// Plays `asset` for `seconds`. `failure` is the CoreMedia/AVFoundation
    /// code the item failed with, if it failed; `played` the position reached.
    @MainActor
    private func play(_ asset: AVURLAsset, for seconds: TimeInterval) async -> (failure: Int?, played: Double) {
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        final class Flag: @unchecked Sendable { var raised = false }
        let failed = Flag()
        let observer = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { _ in failed.raised = true }
        defer { NotificationCenter.default.removeObserver(observer) }
        player.play()
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !failed.raised, item.status != .failed {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let played = player.currentTime().seconds
        player.pause()
        guard failed.raised || item.status == .failed else { return (nil, played) }
        let code = item.errorLog()?.events.last?.errorStatusCode ?? (item.error as NSError?)?.code ?? 0
        return (code, played)
    }
}
