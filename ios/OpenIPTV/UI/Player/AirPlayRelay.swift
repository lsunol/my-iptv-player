import Darwin
import Foundation
import Network
import OSLog

private let log = Logger(subsystem: "dev.lluissunol.iptv", category: "player")

/// Serves the current HLS channel to an AirPlay TV from this device.
///
/// On AirPlay the TV's own player downloads the stream, and some providers
/// refuse it (HTTP 403) while they accept this device. The relay makes the TV
/// ask this device instead: a small HTTP server on the Wi-Fi interface serves
/// the playlists (rewritten like `HLSStabilizer` does, so segment URIs stay
/// stable) and the segments, which it downloads from the provider with the
/// same agent AVPlayer uses here. The provider only ever sees this device.
///
/// Not an open proxy: every URL it serves is one it registered itself from a
/// playlist, behind an opaque id and a random per-session secret in the path.
/// The TV never sees the provider URL (or the credentials in it). It lives as
/// long as the player item that uses it.
final class AirPlayRelay: @unchecked Sendable {
    private let userAgent: String
    private let queue = DispatchQueue(label: "dev.lluissunol.iptv.airplay-relay")
    private let secret = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    private var listener: NWListener?

    // Touched on `queue` only.
    /// id -> what it stands for. A segment keeps its id across reloads (by
    /// file name) while its upstream URL follows the newest playlist: panels
    /// that re-token segments may refuse an older token.
    private var resources: [String: (url: URL, playlist: Bool)] = [:]
    private var ids: [String: String] = [:]
    private var resolvedURL: [String: URL] = [:]
    /// Responses shared by the TV and this device's own player, which asks
    /// too: one upstream download per segment. A second one would be a second
    /// connection to the panel, and a single-use token refused (403).
    private var cache: [String: (body: Data, type: String, at: Date)] = [:]
    private var cacheOrder: [String] = []
    private var waiting: [String: [(connection: NWConnection, headOnly: Bool)]] = [:]
    private var host = ""
    private var port: UInt16 = 0

    /// A playlist fetched this recently is served again (both players reload it).
    private static let playlistReuse: TimeInterval = 1.0
    /// Responses kept in memory (segments are a few MB each).
    private static let cached = 10

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    init(userAgent: String) {
        self.userAgent = userAgent
    }

    /// Starts listening on Wi-Fi and returns the URL the TV should play for
    /// [playlist], or nil when there is no Wi-Fi address (then AirPlay gets
    /// the provider URL as before).
    func start(playlist: URL) async -> URL? {
        guard let address = AirPlayRelay.wifiAddress() else {
            log.info("airplay relay: no wi-fi address")
            return nil
        }
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else { return nil }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }

        let ready: UInt16? = await withCheckedContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume(returning: listener.port?.rawValue)
                case .failed, .cancelled:
                    resumed = true
                    continuation.resume(returning: nil)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        guard let port = ready else {
            log.info("airplay relay: listener failed")
            stop()
            return nil
        }
        return queue.sync {
            self.host = address
            self.port = port
            log.info("airplay relay: serving on wi-fi port \(port)")
            return self.relayURL(for: playlist, playlist: true)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: Registry (on `queue`)

    /// The relay URL standing for [url]. [key] identifies it across reloads
    /// (a segment's file name); the newest URL seen for a key is the one
    /// downloaded.
    private func relayURL(for url: URL, playlist: Bool, key: String? = nil) -> URL? {
        let key = key ?? url.absoluteString
        let id: String
        if let known = ids[key] {
            id = known
            if !playlist { resources[id] = (url, false) }
        } else {
            id = String(ids.count)
            ids[key] = id
            resources[id] = (url, playlist)
        }
        let ext = playlist ? "m3u8" : (url.pathExtension.isEmpty ? "ts" : url.pathExtension)
        return URL(string: "http://\(host):\(port)/\(secret)/\(playlist ? "p" : "s")/\(id).\(ext)")
    }

    // MARK: HTTP

    private func accept(_ connection: NWConnection) {
        // Which device asks (this one, or the TV): the LAN address only.
        if case let .hostPort(host, _) = connection.endpoint {
            log.info("airplay relay: request from \(String(describing: host), privacy: .public)")
        }
        connection.start(queue: queue)
        receiveHead(connection, buffer: Data())
    }

    private func receiveHead(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, complete, error in
            guard let self else { return connection.cancel() }
            var head = buffer
            if let data { head.append(data) }
            if let end = head.range(of: Data("\r\n\r\n".utf8)) {
                self.handle(String(decoding: head[..<end.lowerBound], as: UTF8.self), connection: connection)
            } else if error != nil || complete || head.count > 64 * 1024 {
                connection.cancel()
            } else {
                self.receiveHead(connection, buffer: head)
            }
        }
    }

    private func handle(_ head: String, connection: NWConnection) {
        let parts = head.components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
        guard parts.count >= 2, parts[0] == "GET" || parts[0] == "HEAD" else {
            return send(connection, status: 405, type: "text/plain", body: Data())
        }
        let headOnly = parts[0] == "HEAD"
        // /<secret>/<p|s>/<id>.<ext>
        let path = parts[1].split(separator: "?").first.map(String.init) ?? ""
        let segments = path.split(separator: "/").map(String.init)
        guard segments.count == 3, segments[0] == secret,
              let id = segments[2].split(separator: ".").first.map(String.init),
              let resource = resources[id], (segments[1] == "p") == resource.playlist
        else { return send(connection, status: 404, type: "text/plain", body: Data()) }

        if let hit = cache[id], !resource.playlist || Date().timeIntervalSince(hit.at) < Self.playlistReuse {
            return send(connection, status: 200, type: hit.type, body: hit.body, headOnly: headOnly)
        }
        // Already on its way for the other player: wait for the same download.
        if waiting[id] != nil {
            waiting[id]?.append((connection, headOnly))
            return
        }
        waiting[id] = [(connection, headOnly)]
        if resource.playlist {
            fetchPlaylist(id: id, original: resource.url, url: resolvedURL[id] ?? resource.url, started: Date())
        } else {
            fetchSegment(id: id, url: resource.url, retried: false, started: Date())
        }
    }

    /// Answers everyone waiting for [id], and keeps a successful answer.
    private func finish(_ id: String, status: Int, type: String = "text/plain", body: Data = Data(), keep: Bool = false) {
        if keep {
            cache[id] = (body, type, Date())
            cacheOrder.removeAll { $0 == id }
            cacheOrder.append(id)
            while cacheOrder.count > Self.cached { cache[cacheOrder.removeFirst()] = nil }
        }
        for waiter in waiting.removeValue(forKey: id) ?? [] {
            send(waiter.connection, status: status, type: type, body: body, headOnly: waiter.headOnly)
        }
    }

    private func fetchPlaylist(id: String, original: URL, url: URL, started: Date) {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        AirPlayRelay.session.dataTask(with: request) { [weak self] data, response, _ in
            guard let self else { return }
            self.queue.async {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 502
                guard (200..<300).contains(status), let data, let finalURL = response?.url,
                      let text = HLSStabilizer.playlistText(data) else {
                    if url != original {
                        // The panel's session URL expired: start again from the playlist URL.
                        self.resolvedURL[id] = nil
                        return self.fetchPlaylist(id: id, original: original, url: original, started: started)
                    }
                    log.info("airplay relay: playlist \(id) failed (http \(status))")
                    return self.finish(id, status: status == 200 ? 502 : status)
                }
                self.resolvedURL[id] = finalURL
                // A fresh ledger: absolute URIs and custom-scheme variants, but
                // no first-seen URIs (stable relay ids take that role, and the
                // newest token is the one that works).
                var ledger = SegmentLedger()
                let absolute = HLSStabilizer.rewrite(text, base: finalURL, ledger: &ledger).text
                let body = Data(self.pointAtRelay(absolute, playlistId: id).utf8)
                log.info("airplay relay: playlist \(id) 200 \(body.count) B in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                self.finish(id, status: 200, type: "application/vnd.apple.mpegurl", body: body, keep: true)
            }
        }.resume()
    }

    private func fetchSegment(id: String, url: URL, retried: Bool, started: Date) {
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        AirPlayRelay.session.dataTask(with: request) { [weak self] data, response, _ in
            guard let self else { return }
            self.queue.async {
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 502
                guard (200..<300).contains(status), let data else {
                    // A reload may have brought a newer token meanwhile: one more try with it.
                    if !retried, let newer = self.resources[id]?.url, newer != url {
                        log.info("airplay relay: segment \(id) refused (http \(status)), retrying with the newer URI")
                        return self.fetchSegment(id: id, url: newer, retried: true, started: started)
                    }
                    log.info("airplay relay: segment \(id) failed (http \(status))")
                    return self.finish(id, status: status == 200 ? 502 : status)
                }
                // Panels label segments loosely (octet-stream, text/html) and
                // TV players are pickier than AVPlayer: the type follows the file.
                let type = AirPlayRelay.contentType(for: url, upstream: http?.value(forHTTPHeaderField: "Content-Type"))
                log.info("airplay relay: segment \(id) 200 \(data.count) B in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                self.finish(id, status: 200, type: type, body: data, keep: true)
            }
        }.resume()
    }

    /// Every URI of a playlist becomes a relay URL: playlists (on the
    /// stabilizer's custom scheme) by their URL, segments by their file name
    /// within this playlist when names identify them, else by their URL.
    private func pointAtRelay(_ text: String, playlistId: String) -> String {
        let lines = text.components(separatedBy: "\n")
        let segmentNames = lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }.map(SegmentLedger.name)
        let present = segmentNames.compactMap { $0 }
        let byName = present.count == segmentNames.count && Set(present).count == present.count

        func relay(_ value: String, segment: Bool) -> String? {
            guard let url = URL(string: value) else { return nil }
            if let original = HLSStabilizer.originalURL(url) {
                return relayURL(for: original, playlist: true)?.absoluteString
            }
            guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            let key = segment && byName ? SegmentLedger.name(value).map { "\(playlistId)/\($0)" } : nil
            return relayURL(for: url, playlist: false, key: key)?.absoluteString
        }
        return lines.map { line in
            if line.isEmpty { return line }
            if line.hasPrefix("#") {
                guard let start = line.range(of: "URI=\""),
                      let end = line[start.upperBound...].firstIndex(of: "\""),
                      let replaced = relay(String(line[start.upperBound..<end]), segment: false) else { return line }
                return line.replacingCharacters(in: start.upperBound..<end, with: replaced)
            }
            return relay(line, segment: true) ?? line
        }.joined(separator: "\n")
    }

    private func send(_ connection: NWConnection, status: Int, type: String, body: Data, headOnly: Bool = false) {
        let reason = HTTPURLResponse.localizedString(forStatusCode: status).capitalized
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(type)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-cache\r\n"
        head += "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        if !headOnly { out.append(body) }
        connection.send(content: out, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// The Content-Type a TV expects for a segment, key or init section.
    static func contentType(for url: URL, upstream: String?) -> String {
        switch url.pathExtension.lowercased() {
        case "ts": return "video/mp2t"
        case "m4s", "mp4", "m4v": return "video/mp4"
        case "aac": return "audio/aac"
        case "mp3": return "audio/mpeg"
        default:
            let type = upstream?.lowercased() ?? ""
            if type.hasPrefix("video/") || type.hasPrefix("audio/") { return type }
            return "application/octet-stream"
        }
    }

    // MARK: Network address

    /// The IPv4 address of the Wi-Fi interface (en0 on iPhone and iPad).
    static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }
}
