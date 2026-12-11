import Foundation

/// One successful load. `catalog` is only non-nil for Xtream lists whose four
/// `player_api.php` calls succeeded; `catalogWarning` describes a degradation.
struct LoadedPlaylist {
    let playlist: Playlist
    var catalog: VodCatalog?
    var catalogWarning: CatalogWarning?
}

struct LoadProgress: Equatable {
    var bytesRead: Int64 = 0
    var totalBytes: Int64 = -1
    var parsedEntries: Int = 0
}

/// Fetches and parses playlists; owns the URL session, the caches and the
/// lazy per-series / per-movie detail memo.
final class PlaylistRepository: @unchecked Sendable {
    static let userAgent = "OpenIPTV/1.0 (iOS)"
    static let accept = "application/x-mpegURL, application/vnd.apple.mpegurl, text/plain, */*"
    /// Disk / anti-endless-stream guard; real provider dumps reach ~35 MB.
    static let maxBytes: Int64 = 128 * 1024 * 1024

    let cache: PlaylistCache
    let xtreamCache: XtreamCache
    private let configuration: URLSessionConfiguration
    private let xtreamClient: XtreamClient
    private let lock = NSLock()
    private var matchers: [String: XtreamStreamMatcher] = [:]
    private var seriesInfoCache: [String: SeriesInfo] = [:]
    private var movieInfoCache: [String: MovieInfo] = [:]

    init(cache: PlaylistCache = PlaylistCache(), xtreamCache: XtreamCache = XtreamCache()) {
        self.cache = cache
        self.xtreamCache = xtreamCache
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 15 * 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        self.configuration = configuration
        xtreamClient = XtreamClient(session: URLSession(configuration: configuration))
    }

    /// Parses the cached file of [listId] (no network), or nil when there is none.
    func loadCached(_ config: PlaylistConfig, onProgress: @escaping (Int) -> Void) async throws -> Playlist? {
        guard let file = cache.read(config.id) else { return nil }
        let base = config.effectiveUrl ?? ""
        return try await Task.detached(priority: .userInitiated) {
            try PlaylistParser.parse(file: file, baseUrl: base, onProgress: onProgress)
        }.value
    }

    /// Downloads the playlist into a temp file (never into memory), parses it
    /// from disk and only then commits it as the list's cache entry: a failed
    /// or cancelled refresh never destroys the working cache.
    func load(_ config: PlaylistConfig, onProgress: @escaping (LoadProgress) -> Void) async throws -> LoadedPlaylist {
        guard let urlString = config.effectiveUrl?.trimmed,
              urlString.lowercased().hasPrefix("http://") || urlString.lowercased().hasPrefix("https://"),
              let url = URL(string: urlString), url.host != nil
        else { throw PlaylistError.invalidUrl }

        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.accept, forHTTPHeaderField: "Accept")

        let temp = cache.stageTempFile(for: config.id)
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: temp) } }

        let download = FileDownload(destination: temp, maxBytes: Self.maxBytes) { read, total in
            onProgress(LoadProgress(bytesRead: read, totalBytes: total, parsedEntries: 0))
        }
        let result = try await download.run(request, configuration: configuration)
        try Task.checkCancellation()
        if Charset.looksLikeHtml(temp) { throw PlaylistError.html }

        let size = result.bytes
        let playlist: Playlist = try await Task.detached(priority: .userInitiated) {
            do {
                return try PlaylistParser.parse(file: temp, baseUrl: result.finalUrl, contentType: result.contentType) { entries in
                    onProgress(LoadProgress(bytesRead: size, totalBytes: size, parsedEntries: entries))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as PlaylistError {
                throw error
            } catch {
                throw PlaylistError.malformed
            }
        }.value
        if playlist.channels.isEmpty { throw PlaylistError.empty }
        // Commit only while this load is still wanted.
        try Task.checkCancellation()
        committed = cache.commit(temp, listId: config.id)
        return LoadedPlaylist(playlist: playlist)
    }

    /// `load` plus, for Xtream lists, the `player_api.php` catalogue. The M3U
    /// stays the source of playback URLs; an API failure degrades to the flat
    /// list with a warning and never fails the load.
    func loadWithCatalog(_ config: PlaylistConfig, onProgress: @escaping (LoadProgress) -> Void) async throws -> LoadedPlaylist {
        var loaded = try await load(config, onProgress: onProgress)
        guard config.kind == .xtream else { return loaded }

        let channels = loaded.playlist.channels
        let matcher = await Task.detached { XtreamStreamMatcher(channels: channels) }.value
        lock.withLock { matchers[config.id] = matcher }

        do {
            let api = try await xtreamClient.fetchCatalog(config)
            let server = config.server
            let username = config.username
            let password = config.password
            let merged = await Task.detached { () -> VodCatalog in
                buildVodCatalog(api: api, matcher: matcher, fallbackUrl: { type, id in
                    buildXtreamStreamUrl(server: server, username: username, password: password, type: type, streamId: id)
                }, serverBase: server)
            }.value
            // Empty catalogues while the M3U clearly has VOD: the API did not work.
            if merged.movies.isEmpty, merged.series.isEmpty,
               loaded.playlist.count(.movie) > 0 || loaded.playlist.count(.series) > 0 {
                loaded.catalogWarning = .unavailable
            } else {
                loaded.catalog = merged
                loaded.catalogWarning = api.warnings.first
                xtreamCache.write(config.id, catalog: merged)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            loaded.catalogWarning = .unavailable
        }
        return loaded
    }

    /// Builds the matcher from a playlist parsed from disk, so lazily loaded
    /// series episodes still resolve to M3U URLs without a network request.
    func registerChannels(listId: String, channels: [Channel]) async {
        if lock.withLock({ matchers[listId] != nil }) { return }
        let matcher = await Task.detached { XtreamStreamMatcher(channels: channels) }.value
        lock.withLock { if matchers[listId] == nil { matchers[listId] = matcher } }
    }

    func seriesInfo(_ config: PlaylistConfig, seriesId: Int64, defaultName: String) async throws -> SeriesInfo {
        let key = "\(config.id):\(seriesId)"
        if let cached = lock.withLock({ seriesInfoCache[key] }) { return cached }
        let root = try await xtreamClient.fetchSeriesInfo(config, seriesId: seriesId)
        let matcher = lock.withLock { matchers[config.id] }
        let server = config.server, username = config.username, password = config.password
        let info = makeSeriesInfo(root, seriesId: seriesId, defaultName: defaultName, matcher: matcher, fallbackUrl: { type, id in
            buildXtreamStreamUrl(server: server, username: username, password: password, type: type, streamId: id)
        }, serverBase: server)
        lock.withLock {
            if seriesInfoCache.count >= 32 { seriesInfoCache.removeAll() }
            seriesInfoCache[key] = info
        }
        return info
    }

    func movieInfo(_ config: PlaylistConfig, vodId: Int64) async throws -> MovieInfo {
        let key = "\(config.id):\(vodId)"
        if let cached = lock.withLock({ movieInfoCache[key] }) { return cached }
        let root = try await xtreamClient.fetchVodInfo(config, vodId: vodId)
        let info = makeMovieInfo(root, serverBase: config.server)
        lock.withLock {
            if movieInfoCache.count >= 16 { movieInfoCache.removeAll() }
            movieInfoCache[key] = info
        }
        return info
    }

    /// Drops the in-memory matcher and detail memos of one list (URL edit/delete).
    func forget(_ listId: String) {
        lock.withLock {
            matchers[listId] = nil
            seriesInfoCache = seriesInfoCache.filter { !$0.key.hasPrefix("\(listId):") }
            movieInfoCache = movieInfoCache.filter { !$0.key.hasPrefix("\(listId):") }
        }
    }
}
