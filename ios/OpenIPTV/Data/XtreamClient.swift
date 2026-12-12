import Foundation

/// A problem found while building the Xtream catalogue, or the fact that it
/// is missing. Typed, never text: the UI owns the wording.
enum CatalogWarning: Equatable {
    case emptyResponse
    case invalidJson
    case unexpectedFormat
    case skippedItems(Int)
    case unavailable

    var message: String {
        switch self {
        case .emptyResponse: return L("catalog_empty_response")
        case .invalidJson: return L("catalog_invalid_json")
        case .unexpectedFormat: return L("catalog_unexpected_format")
        case .skippedItems(let count): return L("catalog_skipped_items", count)
        case .unavailable: return L("catalog_unavailable")
        }
    }
}

struct CategoryDto {
    var categoryId = ""
    var categoryName = ""
}

struct VodStreamDto {
    var name = ""
    var streamId: Int64 = 0
    var streamIcon = ""
    var categoryId = ""
    var rating: Double = 0
    var rating5Based: String?
    var added: String?
    var releaseRaws: [String?] = []
    var genre: String?
}

struct SeriesDto {
    var name = ""
    var seriesId: Int64 = 0
    var cover = ""
    var plot = ""
    var categoryId = ""
    var rating: Double = 0
    var rating5Based: String?
    var releaseRaws: [String?] = []
    var genre: String?
    var episodeRunTime: String?
}

struct XtreamApiCatalog {
    let vodStreams: [VodStreamDto]
    let seriesList: [SeriesDto]
    let vodCategories: [CategoryDto]
    let seriesCategories: [CategoryDto]
    let warnings: [CatalogWarning]
}

/// Xtream `player_api.php` client. Fetches **metadata only**; playback URLs
/// always come from the parsed M3U. Responses are untrusted input: every
/// field is read tolerantly and request URLs (which embed the credentials)
/// are never logged.
final class XtreamClient: @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession) {
        self.session = session
    }

    func fetchCatalog(_ config: PlaylistConfig) async throws -> XtreamApiCatalog {
        guard config.kind == .xtream else { throw PlaylistError.unknown }
        var warnings: [CatalogWarning] = []
        let vod = decodeItemArray(try await get(config, "get_vod_streams"), &warnings).map(Self.vodStream)
        let series = decodeItemArray(try await get(config, "get_series"), &warnings).map(Self.series)
        let vodCategories = decodeItemArray(try await get(config, "get_vod_categories"), &warnings).map(Self.category)
        let seriesCategories = decodeItemArray(try await get(config, "get_series_categories"), &warnings).map(Self.category)
        return XtreamApiCatalog(vodStreams: vod, seriesList: series, vodCategories: vodCategories,
                                seriesCategories: seriesCategories, warnings: warnings)
    }

    func fetchSeriesInfo(_ config: PlaylistConfig, seriesId: Int64) async throws -> [String: Any] {
        let data = try await get(config, "get_series_info&series_id=\(seriesId)")
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              let object = root as? [String: Any] else { throw PlaylistError.malformed }
        return object
    }

    /// `get_vod_info`; `[]` and `null` (a deleted id on some forks) are the empty state.
    func fetchVodInfo(_ config: PlaylistConfig, vodId: Int64) async throws -> [String: Any]? {
        let data = try await get(config, "get_vod_info&vod_id=\(vodId)")
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            throw PlaylistError.malformed
        }
        if root is [Any] || root is NSNull { return nil }
        guard let object = root as? [String: Any] else { throw PlaylistError.malformed }
        return object
    }

    /// `get_short_epg` of one live stream: the raw JSON, see `ShortEpgParser`.
    func fetchShortEpg(_ config: PlaylistConfig, streamId: Int64) async throws -> Data {
        try await get(config, "get_short_epg&stream_id=\(streamId)&limit=4")
    }

    private func get(_ config: PlaylistConfig, _ action: String) async throws -> Data {
        guard let urlString = buildXtreamApiUrl(server: config.server, username: config.username,
                                                password: config.password, action: action),
              let url = URL(string: urlString) else { throw PlaylistError.invalidUrl }
        var request = URLRequest(url: url)
        request.setValue(PlaylistRepository.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json, */*", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw PlaylistError.unknown }
            guard (200...299).contains(http.statusCode) else { throw PlaylistError.http(http.statusCode) }
            if let type = http.value(forHTTPHeaderField: "Content-Type"), type.lowercased().contains("text/html") {
                throw PlaylistError.html
            }
            let head = String(decoding: data.prefix(32), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if head.hasPrefix("<!doctype") || head.hasPrefix("<html") { throw PlaylistError.html }
            return data
        } catch {
            throw PlaylistError.from(error)
        }
    }

    // MARK: Decoding

    /// Anything that is not a JSON array of objects degrades to an empty list
    /// plus a warning; a single bad element is skipped, never the catalogue.
    private func decodeItemArray(_ data: Data, _ warnings: inout [CatalogWarning]) -> [[String: Any]] {
        let text = data.drop(while: { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 })
        if text.isEmpty {
            warnings.append(.emptyResponse)
            return []
        }
        guard let root = try? JSONSerialization.jsonObject(with: Data(text), options: [.fragmentsAllowed]) else {
            warnings.append(.invalidJson)
            return []
        }
        guard let array = root as? [Any] else {
            warnings.append(.unexpectedFormat)
            return []
        }
        var skipped = 0
        var items: [[String: Any]] = []
        items.reserveCapacity(array.count)
        for element in array {
            if let object = element as? [String: Any] { items.append(object) } else { skipped += 1 }
        }
        if skipped > 0 { warnings.append(.skippedItems(skipped)) }
        return items
    }

    static func category(_ o: [String: Any]) -> CategoryDto {
        CategoryDto(categoryId: Flex.string(o["category_id"]), categoryName: Flex.string(o["category_name"]))
    }

    static func vodStream(_ o: [String: Any]) -> VodStreamDto {
        VodStreamDto(
            name: Flex.string(o["name"]),
            streamId: Flex.long(o["stream_id"]),
            streamIcon: Flex.string(o["stream_icon"]),
            categoryId: Flex.string(o["category_id"]),
            rating: Flex.double(o["rating"]),
            rating5Based: Flex.text(o["rating_5based"]),
            added: Flex.text(o["added"]),
            releaseRaws: ["releasedate", "release_date", "releaseDate", "year"].map { Flex.text(o[$0]) },
            genre: Flex.text(o["genre"])
        )
    }

    static func series(_ o: [String: Any]) -> SeriesDto {
        SeriesDto(
            name: Flex.string(o["name"]),
            seriesId: Flex.long(o["series_id"]),
            cover: Flex.string(o["cover"]),
            plot: Flex.string(o["plot"]),
            categoryId: Flex.string(o["category_id"]),
            rating: Flex.double(o["rating"]),
            rating5Based: Flex.text(o["rating_5based"]),
            releaseRaws: ["releaseDate", "release_date", "releasedate", "year"].map { Flex.text(o[$0]) },
            genre: Flex.text(o["genre"]),
            episodeRunTime: Flex.text(o["episode_run_time"])
        )
    }
}

/// The Xtream forks encode numbers as numbers, strings, or both. These
/// accept any JSON primitive and fall back to a default.
enum Flex {
    static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

    static func primitiveText(_ value: Any?) -> String? {
        switch value {
        case let s as String: return s
        case let n as NSNumber:
            if isBool(n) { return n.boolValue ? "true" : "false" }
            if CFNumberIsFloatType(n) {
                let d = n.doubleValue
                if d == d.rounded(), abs(d) < 1e15 { return String(format: "%.1f", d) }
                return n.stringValue
            }
            return n.stringValue
        default: return nil
        }
    }

    static func string(_ value: Any?) -> String { primitiveText(value) ?? "" }

    /// A text of any shape: a primitive gives its content, an array of
    /// primitives is joined with `/`, anything else (or blank) is nil.
    static func text(_ value: Any?) -> String? {
        var result: String?
        if let array = value as? [Any] {
            result = array.compactMap(primitiveText).filter { !$0.trimmed.isEmpty }.joined(separator: "/")
        } else {
            result = primitiveText(value)
        }
        guard let result, !result.trimmed.isEmpty else { return nil }
        return result
    }

    static func long(_ value: Any?) -> Int64 {
        switch value {
        case let n as NSNumber where !isBool(n): return n.int64Value
        case let s as String:
            let t = s.trimmed
            if let v = Int64(t) { return v }
            if let d = Double(t), d.isFinite, abs(d) < 9e18 { return Int64(d) }
            return 0
        default: return 0
        }
    }

    static func double(_ value: Any?) -> Double {
        var result: Double?
        switch value {
        case let n as NSNumber where !isBool(n): result = n.doubleValue
        case let s as String: result = Double(s.trimmed.replacingOccurrences(of: ",", with: "."))
        default: result = nil
        }
        guard let result, result.isFinite else { return 0 }
        return result
    }

    /// The `info` payload: an object, or a JSON-encoded string (a fork quirk).
    static func object(_ value: Any?) -> [String: Any]? {
        if let object = value as? [String: Any] { return object }
        if let string = value as? String, let data = string.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object
        }
        return nil
    }
}

// MARK: - Series and movie detail

private let maxCast = 8
private let innerWhitespace = Rx("\\s+")
private let titleSeparators: Set<Character> = ["-", "–", "—", ":", ".", "|"]
private let episodeCodeRx = Rx(
    "\\s*[-–—:.|]?\\s*(?:\\bS\\d{1,3}\\s*[-_.]?\\s*E\\d{1,4}\\b|\\b\\d{1,3}\\s*[xX]\\s*\\d{1,4}\\b)\\s*[-–—:.|]?\\s*",
    [.caseInsensitive]
)
private let whitespaceRun = Rx("\\s{2,}")

private func cleanLine(_ s: String) -> String { innerWhitespace.replace(s.trimmed, with: " ") }

private func trimSeparators(_ s: String) -> String {
    var chars = Substring(s)
    while let first = chars.first, first.isWhitespace || titleSeparators.contains(first) { chars.removeFirst() }
    while let last = chars.last, last.isWhitespace || titleSeparators.contains(last) { chars.removeLast() }
    return String(chars)
}

/// Reduces a provider title to the episode name alone (drops a leading series
/// name and the `S01E01` / `1x01` code). Empty results become "Episodio N".
func cleanEpisodeTitle(_ raw: String, seriesName: String?, episodeNum: Int) -> String {
    let fallback = "Episodio \(episodeNum)"
    var title = trimSeparators(episodeCodeRx.replace(raw.trimmed, with: " - "))
    if title.isEmpty { return fallback }
    let name = seriesName?.trimmed ?? ""
    if !name.isEmpty, title.count >= name.count,
       title.prefix(name.count).caseInsensitiveCompare(name) == .orderedSame {
        let rest = title.dropFirst(name.count).drop(while: \.isWhitespace)
        if rest.isEmpty {
            title = ""
        } else if let first = rest.first, titleSeparators.contains(first) {
            title = trimSeparators(String(rest))
        }
    }
    title = trimSeparators(whitespaceRun.replace(title, with: " "))
    return title.isEmpty ? fallback : title
}

private func uniqueEpisodeId(_ raw: String, _ used: inout Set<String>) -> String {
    if used.insert(raw).inserted { return raw }
    var suffix = 2
    while !used.insert("\(raw)#\(suffix)").inserted { suffix += 1 }
    return "\(raw)#\(suffix)"
}

/// Builds the lean `SeriesInfo` from a `get_series_info` answer. Episodes
/// resolve their URL from the M3U matcher with the `.m3u8` fallback; season
/// keys that normalise to the same number merge; ids are unique per season.
func makeSeriesInfo(
    _ root: [String: Any],
    seriesId: Int64,
    defaultName: String,
    matcher: XtreamStreamMatcher?,
    fallbackUrl: (String, String) -> String?,
    serverBase: String?,
    currentYear: Int = currentYearUtc()
) -> SeriesInfo {
    let info = Flex.object(root["info"])
    let name = Flex.text(info?["name"]) ?? defaultName.nonBlank ?? unnamedSeries

    var order: [Int] = []
    var bySeason: [Int: [Episode]] = [:]
    var usedIds: [Int: Set<String>] = [:]
    if let episodes = root["episodes"] as? [String: Any] {
        // JSON objects have no order once decoded: sort keys for determinism.
        let keys = episodes.keys.sorted {
            let a = Int(XtreamStreamMatcher.digitsOnly($0)) ?? Int.max
            let b = Int(XtreamStreamMatcher.digitsOnly($1)) ?? Int.max
            return a != b ? a < b : $0 < $1
        }
        for key in keys {
            guard let number = Int(XtreamStreamMatcher.digitsOnly(key)) ?? Int(key),
                  let array = episodes[key] as? [Any] else { continue }
            if bySeason[number] == nil { order.append(number); bySeason[number] = [] }
            var used = usedIds[number] ?? []
            for element in array {
                guard let o = element as? [String: Any] else { continue }
                let rawId = Flex.string(o["id"])
                let digits = XtreamStreamMatcher.digitsOnly(rawId)
                if digits.isEmpty { continue }
                let matched = matcher?.seriesEpisode(digits)
                guard let url = matched?.url ?? fallbackUrl("series", digits) else { continue }
                let episodeNum = Int(Flex.long(o["episode_num"]))
                let episodeInfo = Flex.object(o["info"])
                bySeason[number]?.append(Episode(
                    id: uniqueEpisodeId(rawId, &used),
                    season: number,
                    episodeNum: episodeNum,
                    title: cleanEpisodeTitle(Flex.string(o["title"]), seriesName: name, episodeNum: episodeNum),
                    playbackUrl: url,
                    favoriteKey: matched?.favoriteKey ?? urlFavoriteKey(url),
                    releaseKey: firstReleaseKey(
                        ["releaseDate", "release_date", "releasedate", "air_date"].map { Flex.text(episodeInfo?[$0]) },
                        currentYear: currentYear
                    )
                ))
            }
            usedIds[number] = used
        }
    }
    var seasons = order.compactMap { number -> Season? in
        guard let episodes = bySeason[number], !episodes.isEmpty else { return nil }
        return Season(number: number, episodes: episodes)
    }
    if seasons.isEmpty, let array = root["seasons"] as? [Any] {
        var seen = Set<Int>()
        for element in array {
            guard let o = element as? [String: Any], o["season"] != nil else { continue }
            let number = Int(Flex.long(o["season"]))
            if seen.insert(number).inserted { seasons.append(Season(number: number, episodes: [])) }
        }
    }
    var firstYear = 0
    var lastYear = 0
    for season in seasons {
        for episode in season.episodes {
            let year = releaseYear(episode.releaseKey)
            if year == 0 { continue }
            if firstYear == 0 || year < firstYear { firstYear = year }
            if year > lastYear { lastYear = year }
        }
    }
    return SeriesInfo(
        seriesId: seriesId,
        name: name,
        plot: Flex.text(info?["plot"]),
        posterUrl: normalizeArtworkUrl(Flex.text(info?["cover"]), serverBase: serverBase),
        seasons: seasons.sorted { $0.number < $1.number },
        firstYear: firstYear,
        lastYear: lastYear
    )
}

/// The displayable metadata of a movie from `get_vod_info`. Never used for playback.
func makeMovieInfo(_ root: [String: Any]?, serverBase: String?, currentYear: Int = currentYearUtc()) -> MovieInfo {
    let o = Flex.object(root?["info"])
    func text(_ key: String) -> String? { Flex.text(o?[key]) }
    var cast: [String] = []
    if let raw = text("cast") ?? text("actors") {
        for piece in raw.split(whereSeparator: { $0 == "," || $0 == "/" || $0 == "|" }) {
            let name = cleanLine(String(piece))
            if !name.isEmpty, !cast.contains(name) { cast.append(name) }
            if cast.count == maxCast { break }
        }
    }
    return MovieInfo(
        year: releaseYear(firstReleaseKey(["releasedate", "release_date", "releaseDate", "year"].map(text),
                                          currentYear: currentYear)),
        durationSec: parseDurationSeconds(text("duration_secs"), text("duration")),
        rating10: normalizeRating10(parseRatingText(text("rating")), text("rating_5based")),
        genres: GenreNormalizer.labels(text("genre")),
        director: text("director").map(cleanLine).flatMap { $0.isEmpty ? nil : $0 },
        cast: cast,
        plot: (text("plot") ?? text("description"))?.nonBlank,
        posterUrl: normalizeArtworkUrl(text("movie_image") ?? text("cover_big"), serverBase: serverBase)
    )
}
