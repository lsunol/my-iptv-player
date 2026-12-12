import Foundation
import Observation

/// One programme of a channel's guide. Times are absolute (UTC epoch from the
/// provider), rendered in the device's time zone.
struct EpgProgramme: Hashable {
    let title: String
    let start: Date
    let end: Date
}

/// What a channel is airing now and what comes after it.
struct NowNext: Hashable {
    let now: EpgProgramme?
    let next: EpgProgramme?

    init(_ programmes: [EpgProgramme], at date: Date) {
        let current = programmes.first { $0.start <= date && date < $0.end }
        now = current
        next = programmes.first { $0.start >= (current?.end ?? date) }
    }

    var isEmpty: Bool { now == nil && next == nil }

    /// "Now / Next" as one line for the scrolling text of a channel row.
    var line: String {
        var parts: [String] = []
        if let now {
            parts.append("\(EpgFormat.time(now.start))–\(EpgFormat.time(now.end))  \(now.title)")
        }
        if let next {
            parts.append(L("ios_epg_next", EpgFormat.time(next.start), next.title))
        }
        return parts.joined(separator: "   ·   ")
    }

    var accessibilityText: String {
        var parts: [String] = []
        if let now { parts.append(L("ios_epg_now_cd", now.title, EpgFormat.time(now.end))) }
        if let next { parts.append(L("ios_epg_next", EpgFormat.time(next.start), next.title)) }
        return parts.joined(separator: ". ")
    }
}

enum EpgFormat {
    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

// MARK: - Source

/// The Xtream `player_api.php` account behind a list, when it has one: an
/// Xtream list, or a pasted `get.php?username=..&password=..` URL. Plain M3U
/// lists have no per-channel guide endpoint and return nil.
func epgAccount(_ config: PlaylistConfig) -> PlaylistConfig? {
    switch config.kind {
    case .xtream:
        return xtreamBaseUrl(config.server) == nil ? nil : config
    case .url:
        guard let raw = config.url?.trimmed,
              let components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host,
              components.path.lowercased().hasSuffix("/get.php")
        else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            items.first { $0.name.lowercased() == name }?.value?.nonBlank
        }
        guard let username = value("username"), let password = value("password") else { return nil }
        let port = components.port.map { ":\($0)" } ?? ""
        let path = String(components.path.dropLast("/get.php".count))
        return PlaylistConfig(id: config.id, name: config.name, kind: .xtream,
                              server: "\(scheme)://\(host)\(port)\(path)",
                              username: username, password: password)
    }
}

/// The numeric stream id of an Xtream live URL (`.../live/U/P/123.m3u8`,
/// `.../U/P/123.ts` or `.../U/P/123`), or nil when the last path segment is
/// not a number. Scans the string from the end: called from list rows.
func xtreamStreamId(_ url: String) -> Int64? {
    var end = url.endIndex
    if let query = url.firstIndex(where: { $0 == "?" || $0 == "#" }) { end = query }
    let path = url[..<end]
    guard let slash = path.lastIndex(of: "/") else { return nil }
    var segment = path[path.index(after: slash)...]
    if let dot = segment.firstIndex(of: ".") { segment = segment[..<dot] }
    guard !segment.isEmpty, segment.count <= 18, segment.allSatisfy(\.isASCII), segment.allSatisfy(\.isNumber) else {
        return nil
    }
    return Int64(segment)
}

// MARK: - Parsing

/// `get_short_epg`: `{"epg_listings":[{"title":"<base64>","start_timestamp":"..",
/// "stop_timestamp":".."}, ...]}`. Untrusted input: a listing without epoch
/// timestamps is skipped (the `start`/`end` strings are in the server's own,
/// unstated time zone), and a title that is not base64 is used as it comes.
enum ShortEpgParser {
    static func parse(_ data: Data) -> [EpgProgramme] {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return [] }
        let listings: [Any]
        if let object = root as? [String: Any], let array = object["epg_listings"] as? [Any] {
            listings = array
        } else if let array = root as? [Any] {
            listings = array
        } else {
            return []
        }
        var programmes: [EpgProgramme] = []
        for case let item as [String: Any] in listings {
            let start = Flex.long(item["start_timestamp"])
            let stop = Flex.long(item["stop_timestamp"] ?? item["end_timestamp"])
            guard start > 0, stop > start else { continue }
            guard let title = decodeText(Flex.string(item["title"])) else { continue }
            programmes.append(EpgProgramme(
                title: title,
                start: Date(timeIntervalSince1970: TimeInterval(start)),
                end: Date(timeIntervalSince1970: TimeInterval(stop))
            ))
        }
        return programmes.sorted { $0.start < $1.start }
    }

    /// Base64 (with or without padding) decoded as UTF-8, else the raw text.
    static func decodeText(_ raw: String) -> String? {
        let text = raw.trimmed
        if text.isEmpty { return nil }
        var padded = text
        let remainder = padded.count % 4
        if remainder != 0 { padded += String(repeating: "=", count: 4 - remainder) }
        if let data = Data(base64Encoded: padded),
           let decoded = String(data: data, encoding: .utf8),
           !decoded.contains("\u{FFFD}") {
            return decoded.replacingOccurrences(of: "\n", with: " ").nonBlank
        }
        return text
    }
}

// MARK: - Guide

/// Now/Next for the live channels on screen, fetched lazily per channel from
/// the provider's `get_short_epg` and kept in memory for the active list only.
/// Rows ask for their channel when they appear; a short settle delay skips
/// rows that only flash by during a fling, and a few requests run at a time.
@MainActor
@Observable
final class EpgGuide {
    private struct Entry {
        let programmes: [EpgProgramme]
        let fetchedAt: Date
    }

    /// Advances every 30 s so rows move to the next programme on their own.
    private(set) var clock = Date()
    private var entries: [Int64: Entry] = [:]

    @ObservationIgnored private var account: PlaylistConfig?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var inFlight: Set<Int64> = []
    @ObservationIgnored private var running = 0
    @ObservationIgnored private let client: XtreamClient

    private static let maxConcurrent = 4
    private static let settleDelay: Duration = .milliseconds(350)
    /// A channel without a current programme is asked again after this.
    private static let retryAfter: TimeInterval = 10 * 60

    init(client: XtreamClient) {
        self.client = client
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self else { return }
                self.clock = Date()
            }
        }
    }

    var isEnabled: Bool { account != nil }

    /// Switches the guide to [config]'s account (or off) and forgets the old one.
    func configure(_ config: PlaylistConfig?) {
        let next = config.flatMap(epgAccount)
        if next == account { return }
        account = next
        generation += 1
        entries = [:]
        inFlight = []
    }

    func nowNext(_ streamId: Int64) -> NowNext? {
        guard let entry = entries[streamId] else { return nil }
        let value = NowNext(entry.programmes, at: clock)
        return value.isEmpty ? nil : value
    }

    /// Fetches [streamId]'s guide unless it is fresh or already on its way.
    /// Call from the row's `task`: a row that leaves the screen cancels it.
    func load(_ streamId: Int64) async {
        guard let account, needsFetch(streamId), !inFlight.contains(streamId) else { return }
        inFlight.insert(streamId)
        let generation = self.generation
        defer { if generation == self.generation { inFlight.remove(streamId) } }

        do {
            try await Task.sleep(for: Self.settleDelay)
            while running >= Self.maxConcurrent {
                try await Task.sleep(for: .milliseconds(150))
            }
        } catch {
            return
        }
        guard generation == self.generation else { return }
        running += 1
        defer { running -= 1 }
        let programmes: [EpgProgramme]
        do {
            programmes = ShortEpgParser.parse(try await client.fetchShortEpg(account, streamId: streamId))
        } catch {
            // A failed request is remembered as "no guide" and retried later;
            // the guide is decoration, never an error the user has to handle.
            programmes = []
        }
        guard generation == self.generation else { return }
        entries[streamId] = Entry(programmes: programmes, fetchedAt: Date())
    }

    private func needsFetch(_ streamId: Int64) -> Bool {
        guard let entry = entries[streamId] else { return true }
        let now = Date()
        if NowNext(entry.programmes, at: now).now != nil { return false }
        return now.timeIntervalSince(entry.fetchedAt) > Self.retryAfter
    }
}
