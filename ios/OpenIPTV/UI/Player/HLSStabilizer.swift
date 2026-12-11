import AVFoundation
import Foundation
import OSLog
import UniformTypeIdentifiers

private let log = Logger(subsystem: "dev.lluissunol.iptv", category: "player")

/// Serves a live HLS stream's playlists to AVPlayer and keeps every segment's
/// URI stable across playlist reloads.
///
/// Many IPTV panels put a fresh token in every segment URI each time the live
/// playlist is reloaded. HLS forbids it (RFC 8216 §6.2.1: a media sequence
/// number keeps its URI), and AVPlayer enforces it: the item fails with
/// CoreMedia -12312 ("Media Entry URL not match previous playlist") and the
/// stream cuts every ~40 s. Players that do not check (VLC, ExoPlayer) play
/// the same stream without a cut.
///
/// The playlists reach AVPlayer through a custom scheme and this
/// `AVAssetResourceLoaderDelegate`: each one is downloaded here, its URIs made
/// absolute, and every segment gets the URI AVPlayer saw first for its media
/// sequence number. Variant playlists stay on the custom scheme so their
/// reloads come here too. Segments, keys and init sections keep their http(s)
/// URIs: AVPlayer downloads them itself. One instance per player item.
final class HLSStabilizer: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let scheme = "oiptv-http"
    static let secureScheme = "oiptv-https"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    let queue = DispatchQueue(label: "dev.lluissunol.iptv.hls-stabilizer")
    private let userAgent: String
    // Everything below is touched on `queue` only.
    /// Playlist (original URL) -> what its segments were served as.
    private var ledgers: [String: SegmentLedger] = [:]
    /// Playlist (original URL) -> where its redirects ended last time. Reloads
    /// go there, like AVPlayer itself does, so the panel keeps one session.
    private var resolvedURL: [String: URL] = [:]
    private var tasks: [ObjectIdentifier: URLSessionDataTask] = [:]
    private var stabilized = 0
    private var sniffed = false

    /// Called once (on `queue`) with the MPEG-TS stream types of the first
    /// segment, when it is TS. AVPlayer plays HLS whose TS video it cannot
    /// show (HEVC, MPEG-2) as sound alone, with no error: this is how the
    /// player learns it in time. Set before `asset(for:)`.
    var onStreamTypes: (@Sendable ([UInt8]) -> Void)?

    /// TS video stream types AVPlayer does not show inside HLS: MPEG-1/2
    /// video, and HEVC (Apple's HLS only takes HEVC in fMP4).
    static let videoAVPlayerCannotShow: Set<UInt8> = [0x01, 0x02, 0x24]

    /// `userAgent` is sent on playlist requests; AVPlayer's own (segments)
    /// is `AppleCoreMedia/…`, and some panels refuse unknown agents.
    init(userAgent: String) {
        self.userAgent = userAgent
    }

    /// The asset AVPlayer plays through this stabilizer, or nil for a URL
    /// that is not http(s).
    func asset(for url: URL) -> AVURLAsset? {
        guard let custom = HLSStabilizer.customURL(url) else { return nil }
        let asset = AVURLAsset(url: custom)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    // MARK: AVAssetResourceLoaderDelegate

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let custom = loadingRequest.request.url, let original = HLSStabilizer.originalURL(custom) else {
            return false
        }
        let key = original.absoluteString
        fetch(resolvedURL[key] ?? original, original: original, key: key, request: loadingRequest)
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }

    // MARK: Fetch

    private func fetch(_ url: URL, original: URL, key: String, request: AVAssetResourceLoadingRequest) {
        var urlRequest = URLRequest(url: url)
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let id = ObjectIdentifier(request)
        let task = HLSStabilizer.session.dataTask(with: urlRequest) { [weak self] data, response, error in
            guard let self else { return }
            self.queue.async {
                self.tasks[id] = nil
                guard !request.isFinished, !request.isCancelled else { return }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if error == nil, (200..<300).contains(status), let data, let finalURL = response?.url,
                   let text = HLSStabilizer.playlistText(data) {
                    self.resolvedURL[key] = finalURL
                    self.respond(text, base: finalURL, key: key, request: request)
                } else if url != original {
                    // The panel's session URL expired: start again from the
                    // playlist URL, which hands out a new one.
                    log.info("hls stabilizer: session playlist refused (\(status)), reopening")
                    self.resolvedURL[key] = nil
                    self.fetch(original, original: original, key: key, request: request)
                } else {
                    log.info("hls stabilizer: playlist failed (http \(status))")
                    request.finishLoading(with: HLSStabilizer.loadError(status: status, error: error))
                }
            }
        }
        tasks[id] = task
        task.resume()
    }

    private func respond(_ text: String, base: URL, key: String, request: AVAssetResourceLoadingRequest) {
        var ledger = ledgers[key] ?? SegmentLedger()
        let result = HLSStabilizer.rewrite(text, base: base, ledger: &ledger)
        ledgers[key] = ledger
        if result.stabilized > 0 || result.renumbered {
            stabilized += result.stabilized
            log.info("hls stabilizer: kept \(result.stabilized) segment URIs (\(self.stabilized) so far), renumbered: \(result.renumbered, privacy: .public)")
        }
        let body = Data(result.text.utf8)
        if let info = request.contentInformationRequest {
            info.contentType = UTType.m3uPlaylist.identifier
            info.contentLength = Int64(body.count)
            info.isByteRangeAccessSupported = false
        }
        request.dataRequest?.respond(with: body)
        request.finishLoading()
        if !sniffed, onStreamTypes != nil, let segment = HLSStabilizer.segmentURLs(result.text).last {
            sniffed = true
            sniff(segment)
        }
    }

    /// Reads the start of one segment for its PMT. The segment is a separate
    /// request, like AVPlayer's own segment downloads.
    private func sniff(_ url: URL) {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("bytes=0-399999", forHTTPHeaderField: "Range")
        HLSStabilizer.session.dataTask(with: request) { [weak self] data, _, _ in
            guard let self, let data, let types = HLSStabilizer.streamTypes(inTS: data) else { return }
            self.queue.async {
                log.info("hls stabilizer: ts streams \(types.map { String(format: "0x%02x", $0) }.joined(separator: ","), privacy: .public)")
                self.onStreamTypes?(types)
            }
        }.resume()
    }

    /// The http(s) segment URLs of a rewritten media playlist (variant
    /// playlists are on the custom scheme and not listed).
    static func segmentURLs(_ playlist: String) -> [URL] {
        playlist.split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("#") }
            .compactMap { URL(string: String($0)) }
            .filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    /// The stream types the first PMT of an MPEG-TS chunk lists, or nil when
    /// the data is not TS or carries no PMT.
    static func streamTypes(inTS data: Data) -> [UInt8]? {
        let bytes = [UInt8](data)
        let size = 188
        var pmtPID: Int?
        var offset = 0
        while offset + size <= bytes.count {
            defer { offset += size }
            let packet = bytes[offset..<offset + size]
            let p = packet.startIndex
            // Sync byte, and a payload that starts a section.
            guard bytes[p] == 0x47, bytes[p + 1] & 0x40 != 0, bytes[p + 3] & 0x10 != 0 else { continue }
            let pid = Int(bytes[p + 1] & 0x1F) << 8 | Int(bytes[p + 2])
            var start = p + 4
            if bytes[p + 3] & 0x20 != 0 { start += 1 + Int(bytes[p + 4]) }
            guard start < p + size else { continue }
            let section = start + 1 + Int(bytes[start])   // pointer field
            guard section + 12 <= p + size else { continue }
            if pid == 0, pmtPID == nil, bytes[section] == 0x00 {
                // PAT: the first program that is not 0 (0 points to the NIT).
                let length = Int(bytes[section + 1] & 0x0F) << 8 | Int(bytes[section + 2])
                let end = min(section + 3 + length - 4, p + size)
                var entry = section + 8
                while entry + 4 <= end, pmtPID == nil {
                    let program = Int(bytes[entry]) << 8 | Int(bytes[entry + 1])
                    if program != 0 { pmtPID = Int(bytes[entry + 2] & 0x1F) << 8 | Int(bytes[entry + 3]) }
                    entry += 4
                }
            } else if let pmtPID, pid == pmtPID, bytes[section] == 0x02 {
                let length = Int(bytes[section + 1] & 0x0F) << 8 | Int(bytes[section + 2])
                let programInfo = Int(bytes[section + 10] & 0x0F) << 8 | Int(bytes[section + 11])
                let end = min(section + 3 + length - 4, p + size)
                var entry = section + 12 + programInfo
                var types: [UInt8] = []
                while entry + 5 <= end {
                    types.append(bytes[entry])
                    entry += 5 + (Int(bytes[entry + 3] & 0x0F) << 8 | Int(bytes[entry + 4]))
                }
                return types
            }
        }
        return nil
    }

    /// An error AVPlayer reports and `PlaybackErrors.message` maps: HTTP
    /// refusals as their URL-loading equivalents, network errors as they are.
    static func loadError(status: Int, error: Error?) -> NSError {
        if let error = error as NSError? { return error }
        let code: Int
        switch status {
        case 401, 403: code = NSURLErrorNoPermissionsToReadFile
        case 404, 410: code = NSURLErrorFileDoesNotExist
        default: code = NSURLErrorBadServerResponse
        }
        return NSError(domain: NSURLErrorDomain, code: code, userInfo: ["httpStatus": status])
    }

    // MARK: Pure helpers (unit-tested)

    static func customURL(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        switch parts.scheme?.lowercased() {
        case "http": parts.scheme = scheme
        case "https": parts.scheme = secureScheme
        default: return nil
        }
        return parts.url
    }

    static func originalURL(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        switch parts.scheme?.lowercased() {
        case scheme: parts.scheme = "http"
        case secureScheme: parts.scheme = "https"
        default: return nil
        }
        return parts.url
    }

    /// The body as text when it is an HLS playlist (UTF-8, or Latin-1).
    static func playlistText(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }
        let trimmed = text.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
        return trimmed.hasPrefix("#EXTM3U") ? String(trimmed) : nil
    }

    static let sequenceTag = "#EXT-X-MEDIA-SEQUENCE:"

    /// Rewrites one playlist for AVPlayer.
    /// - Master: variant and rendition playlists move to the custom scheme.
    /// - Media: segments go through `ledger` (see `SegmentLedger`), and the
    ///   media sequence becomes the ledger's.
    /// Every URI is made absolute against `base` (the URL after redirects).
    static func rewrite(_ text: String, base: URL, ledger: inout SegmentLedger)
        -> (text: String, stabilized: Int, renumbered: Bool) {
        var lines = text.components(separatedBy: .newlines)
        let isMaster = lines.contains { $0.hasPrefix("#EXT-X-STREAM-INF") || $0.hasPrefix("#EXT-X-MEDIA:") }
        var segmentLines: [Int] = []
        for index in lines.indices {
            let line = lines[index]
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                let wantsCustom = line.hasPrefix("#EXT-X-MEDIA:") || line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:")
                lines[index] = rewriteURIAttribute(line, base: base, custom: wantsCustom)
            } else if isMaster {
                let absolute = URL(string: line, relativeTo: base)?.absoluteURL
                lines[index] = absolute.flatMap(customURL)?.absoluteString ?? line
            } else {
                lines[index] = URL(string: line, relativeTo: base)?.absoluteURL.absoluteString ?? line
                segmentLines.append(index)
            }
        }
        guard !isMaster, !segmentLines.isEmpty else { return (lines.joined(separator: "\n"), 0, false) }

        let sequenceLine = lines.firstIndex { $0.hasPrefix(sequenceTag) }
        let panelSequence = sequenceLine.flatMap {
            Int(lines[$0].dropFirst(sequenceTag.count).trimmingCharacters(in: .whitespaces))
        } ?? 0
        let result = ledger.apply(panelSequence: panelSequence, segments: segmentLines.map { lines[$0] })
        for (index, uri) in zip(segmentLines, result.uris) { lines[index] = uri }
        let tag = sequenceTag + String(result.sequence)
        if let sequenceLine {
            lines[sequenceLine] = tag
        } else if let header = lines.firstIndex(where: { $0.hasPrefix("#EXTM3U") }) {
            lines.insert(tag, at: header + 1)
        }
        return (lines.joined(separator: "\n"), result.stabilized, result.sequence != panelSequence)
    }

    /// `URI="…"` in a tag, made absolute (and moved to the custom scheme for
    /// renditions). Other schemes (`skd://`, `data:`) are left alone.
    private static func rewriteURIAttribute(_ line: String, base: URL, custom: Bool) -> String {
        guard let start = line.range(of: "URI=\""),
              let end = line[start.upperBound...].firstIndex(of: "\"") else { return line }
        let value = String(line[start.upperBound..<end])
        guard let absolute = URL(string: value, relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(absolute.scheme?.lowercased() ?? "") else { return line }
        let replaced = custom ? (customURL(absolute) ?? absolute) : absolute
        return line.replacingCharacters(in: start.upperBound..<end, with: replaced.absoluteString)
    }
}

/// What one live media playlist's segments were served to AVPlayer as.
///
/// A segment is recognised by its file name (the last path component: panels
/// put their token in the query or in a directory, not in the name). When a
/// reload repeats a segment under a new URI, AVPlayer gets the first one; when
/// the panel numbers the same segments differently, they keep their number.
/// Names that cannot identify segments (repeated within one playlist, or never
/// matching while the panel's numbers overlap: a token inside the name) fall
/// back to the panel's numbering.
struct SegmentLedger {
    /// Segments remembered behind the oldest one of the current playlist.
    static let keptBehind = 50

    /// Our media sequence number -> the URI AVPlayer got for it.
    private(set) var uris: [Int: String] = [:]
    /// Segment name -> our media sequence number.
    private(set) var ids: [String: Int] = [:]
    /// Our sequence number minus the panel's, as of the last reload.
    private var offset = 0
    /// The panel's number for the last segment of the last reload.
    private var lastPanelEnd: Int?

    /// Numbers this reload's segments and returns the URIs AVPlayer must see,
    /// with the media sequence of the first one.
    mutating func apply(panelSequence: Int, segments: [String]) -> (sequence: Int, uris: [String], stabilized: Int) {
        let names = segments.map(SegmentLedger.name)
        let present = names.compactMap { $0 }
        var usable = present.count == names.count && Set(present).count == present.count
        let anchor = usable
            ? names.enumerated().lazy.compactMap { index, name in name.flatMap { ids[$0] }.map { $0 - index } }.first
            : nil
        var base = panelSequence + offset
        if let anchor {
            base = anchor
        } else if let end = lastPanelEnd, panelSequence <= end {
            // The panel's numbers overlap the last reload but no name
            // matched: the names carry the token. Follow the panel.
            usable = false
        } else if let newest = uris.keys.max() {
            // Only new segments (a late reload): never reuse a number.
            base = max(base, newest + 1)
        }

        var out: [String] = []
        out.reserveCapacity(segments.count)
        var stabilized = 0
        for (index, uri) in segments.enumerated() {
            let sequence = base + index
            let name = usable ? names[index] : nil
            let sameSegment = name.map { ids[$0] == sequence } ?? true
            if let first = uris[sequence], sameSegment {
                if first != uri { stabilized += 1 }
                out.append(first)
            } else {
                uris[sequence] = uri
                if let name { ids[name] = sequence }
                out.append(uri)
            }
        }
        offset = base - panelSequence
        lastPanelEnd = panelSequence + segments.count - 1
        let oldest = base - SegmentLedger.keptBehind
        uris = uris.filter { $0.key >= oldest }
        ids = ids.filter { $0.value >= oldest }
        return (base, out, stabilized)
    }

    /// The segment's file name, without directories, query or fragment.
    static func name(_ uri: String) -> String? {
        guard let url = URL(string: uri) else { return nil }
        let last = url.lastPathComponent
        return last.isEmpty || last == "/" ? nil : last
    }
}
