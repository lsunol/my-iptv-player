import Foundation

/// What a catalogue row exposes to sorting and filtering (movies and series).
protocol CatalogEntry {
    var name: String { get }
    var categoryId: String { get }
    var searchKey: String { get }
    /// Normalised 0-10 rating; 0.0 means unknown.
    var rating: Double { get }
    /// Index into the catalogue's raw genre table; -1 means unknown.
    var genreRef: Int { get }
    /// `yyyymmdd` / `yyyy0000`; 0 means unknown.
    var releaseKey: Int { get }
}

struct VodCategory: Codable, Hashable, Identifiable {
    let id: String
    let name: String
}

/// A movie ready for the poster grid. `playbackUrl` is always an M3U URL
/// (matched from the playlist, or the provider's `.m3u8` pattern).
struct VodItem: Codable, Hashable, Identifiable, CatalogEntry {
    let streamId: Int64
    let name: String
    let posterUrl: String?
    let categoryId: String
    let rating: Double
    let searchKey: String
    let favoriteKey: String
    let playbackUrl: String
    var qualityTag: String? = nil
    var added: Int64 = 0
    var releaseKey: Int = 0
    var genreRef: Int = -1

    var id: Int64 { streamId }

    func toChannel() -> Channel {
        Channel(
            id: "movie:\(streamId)", name: name, url: playbackUrl, group: nil, logoUrl: posterUrl,
            tvgId: nil, sourceType: .movie, searchKey: searchKey, qualityTag: qualityTag, favoriteKey: favoriteKey
        )
    }
}

/// A series (its episodes are loaded lazily via `get_series_info`).
struct SeriesCard: Codable, Hashable, Identifiable, CatalogEntry {
    let seriesId: Int64
    let name: String
    let posterUrl: String?
    let plot: String?
    let categoryId: String
    let rating: Double
    let searchKey: String
    /// Stable key independent of the M3U: `series:<series_id>`.
    let favoriteKey: String
    var qualityTag: String? = nil
    var releaseKey: Int = 0
    var runtimeMin: Int = 0
    var genreRef: Int = -1

    var id: Int64 { seriesId }
}

struct Season: Hashable {
    let number: Int
    let episodes: [Episode]
}

struct Episode: Hashable, Identifiable {
    /// Unique inside its season (a repeated provider id gets `#2`, `#3`...).
    let id: String
    let season: Int
    let episodeNum: Int
    let title: String
    let playbackUrl: String
    let favoriteKey: String
    var releaseKey: Int = 0

    func toChannel(seriesName: String) -> Channel {
        Channel(
            id: "episode:\(season):\(episodeNum):\(id)", name: title, url: playbackUrl, group: seriesName,
            logoUrl: nil, tvgId: nil, sourceType: .series,
            searchKey: SearchNormalizer.key("\(seriesName) \(title)"), qualityTag: nil, favoriteKey: favoriteKey
        )
    }
}

struct SeriesInfo {
    let seriesId: Int64
    let name: String
    let plot: String?
    let posterUrl: String?
    let seasons: [Season]
    var firstYear: Int = 0
    var lastYear: Int = 0

    var episodeCount: Int { seasons.reduce(0) { $0 + $1.episodes.count } }
}

/// The merged, cacheable catalogue of one Xtream list.
struct VodCatalog: Codable {
    var movies: [VodItem]
    var series: [SeriesCard]
    var movieCategories: [VodCategory]
    var seriesCategories: [VodCategory]
    var schemaVersion: Int = 0
    var movieGenres: [String] = []
    var seriesGenres: [String] = []
}

struct MovieInfo {
    let year: Int
    let durationSec: Int
    let rating10: Double
    let genres: [GenreLabel]
    let director: String?
    let cast: [String]
    let plot: String?
    let posterUrl: String?

    var isEmpty: Bool {
        year == 0 && durationSec == 0 && rating10 <= 0 && genres.isEmpty && director == nil && cast.isEmpty && plot == nil
    }
}

func seriesFavoriteKey(_ seriesId: Int64) -> String { "series:\(seriesId)" }

/// Decodes a cached catalogue; a corrupt or foreign file degrades to nil.
func decodeVodCatalog(_ data: Data) -> VodCatalog? {
    guard var catalog = try? JSONDecoder().decode(VodCatalog.self, from: data) else { return nil }
    if catalog.schemaVersion < catalogSchemaVersion {
        catalog.movies = catalog.movies.map { item in
            var copy = item
            copy = VodItem(streamId: item.streamId, name: item.name, posterUrl: item.posterUrl, categoryId: item.categoryId,
                           rating: normalizeRating10(item.rating, nil), searchKey: item.searchKey,
                           favoriteKey: item.favoriteKey, playbackUrl: item.playbackUrl, qualityTag: item.qualityTag,
                           added: item.added, releaseKey: item.releaseKey, genreRef: item.genreRef)
            return copy
        }
    }
    return catalog
}

// MARK: - Catalogue merge

/// Assigns each distinct *set of genres* a table index.
private final class GenreTable {
    private var byRaw: [String: Int] = [:]
    private var bySignature: [String: Int] = [:]
    private(set) var entries: [String] = []
    private static let spaces = Rx("\\s+")

    func refOf(_ raw: String?) -> Int {
        guard let raw else { return -1 }
        let clean = GenreTable.spaces.replace(raw.trimmed, with: " ")
        if clean.isEmpty || clean.count > 200 { return -1 }
        if let ref = byRaw[clean] { return ref }
        let labels = GenreNormalizer.labels(clean)
        if labels.isEmpty { return -1 }
        let signature = labels.map { label -> String in
            switch label {
            case .known(let genre): return "c:" + genre.rawValue
            case .other(let text): return "o:" + GenreNormalizer.foldKey(text)
            }
        }.sorted().joined(separator: "|")
        let ref: Int
        if let existing = bySignature[signature] {
            ref = existing
        } else {
            if entries.count >= 20_000 { return -1 }
            entries.append(clean)
            ref = entries.count - 1
            bySignature[signature] = ref
        }
        byRaw[clean] = ref
        return ref
    }
}

/// Merges the decoded API metadata with the M3U-derived stream URLs.
func buildVodCatalog(
    api: XtreamApiCatalog,
    matcher: XtreamStreamMatcher,
    fallbackUrl: (String, String) -> String?,
    serverBase: String?,
    nowEpochSec: Int64 = Int64(Date().timeIntervalSince1970)
) -> VodCatalog {
    let currentYear = currentYearUtc(nowEpochSec)
    let movieGenres = GenreTable()
    let seriesGenres = GenreTable()
    let dayFirst = detectDayFirst(api.vodStreams.lazy.map { $0.added })

    var movies: [VodItem] = []
    movies.reserveCapacity(api.vodStreams.count)
    var seenMovies = Set<Int64>()
    for dto in api.vodStreams {
        guard dto.streamId > 0, seenMovies.insert(dto.streamId).inserted else { continue }
        let name = dto.name.nonBlank ?? unnamedTitle
        let matched = matcher.movie(dto.streamId)
        guard let url = matched?.url ?? fallbackUrl("movie", String(dto.streamId)) else { continue }
        movies.append(VodItem(
            streamId: dto.streamId,
            name: name,
            posterUrl: normalizeArtworkUrl(dto.streamIcon, serverBase: serverBase),
            categoryId: dto.categoryId,
            rating: normalizeRating10(dto.rating, dto.rating5Based),
            searchKey: SearchNormalizer.key(name),
            favoriteKey: matched?.favoriteKey ?? urlFavoriteKey(url),
            playbackUrl: url,
            qualityTag: matched?.qualityTag ?? qualityTagOf(name),
            added: parseEpochSeconds(dto.added, nowEpochSec: nowEpochSec, dayFirst: dayFirst),
            releaseKey: firstReleaseKey(dto.releaseRaws, currentYear: currentYear),
            genreRef: movieGenres.refOf(dto.genre)
        ))
    }

    var series: [SeriesCard] = []
    series.reserveCapacity(api.seriesList.count)
    var seenSeries = Set<Int64>()
    for dto in api.seriesList {
        guard dto.seriesId > 0, seenSeries.insert(dto.seriesId).inserted else { continue }
        let name = dto.name.nonBlank ?? unnamedTitle
        series.append(SeriesCard(
            seriesId: dto.seriesId,
            name: name,
            posterUrl: normalizeArtworkUrl(dto.cover, serverBase: serverBase),
            plot: dto.plot.nonBlank,
            categoryId: dto.categoryId,
            rating: normalizeRating10(dto.rating, dto.rating5Based),
            searchKey: SearchNormalizer.key(name),
            favoriteKey: seriesFavoriteKey(dto.seriesId),
            qualityTag: qualityTagOf(name),
            releaseKey: firstReleaseKey(dto.releaseRaws, currentYear: currentYear),
            runtimeMin: parseRuntimeMinutes(dto.episodeRunTime),
            genreRef: seriesGenres.refOf(dto.genre)
        ))
    }

    func categories(_ dtos: [CategoryDto]) -> [VodCategory] {
        var seen = Set<String>()
        var out: [VodCategory] = []
        for dto in dtos {
            guard let name = dto.categoryName.nonBlank else { continue }
            let id = dto.categoryId.isEmpty ? name : dto.categoryId
            if seen.insert(id).inserted { out.append(VodCategory(id: id, name: name)) }
        }
        return out
    }

    return VodCatalog(
        movies: movies,
        series: series,
        movieCategories: categories(api.vodCategories),
        seriesCategories: categories(api.seriesCategories),
        schemaVersion: catalogSchemaVersion,
        movieGenres: movieGenres.entries,
        seriesGenres: seriesGenres.entries
    )
}

// MARK: - Stream id matcher

/// Indexes the `/movie/` and `/series/` entries of the parsed M3U by their
/// Xtream stream id, so catalogue items resolve their playback URL to the
/// exact URL the provider's own M3U hands out.
final class XtreamStreamMatcher: @unchecked Sendable {
    private var moviesById: [String: Channel] = [:]
    private var episodesById: [String: Channel] = [:]

    init(channels: [Channel]) {
        for channel in channels {
            guard let (type, id) = XtreamStreamMatcher.extractStreamId(channel.url) else { continue }
            if type == "movie" {
                if moviesById[id] == nil { moviesById[id] = channel }
            } else if episodesById[id] == nil {
                episodesById[id] = channel
            }
        }
    }

    func movie(_ streamId: Int64) -> Channel? { moviesById[String(streamId)] }
    func seriesEpisode(_ idDigits: String) -> Channel? { episodesById[idDigits] }

    /// `(type, id)` from `http://host/movie/USER/PASS/123.m3u8`.
    static func extractStreamId(_ url: String) -> (String, String)? {
        let segments = PlaylistParser.urlPath(url).split(separator: "/").map(String.init)
        guard let index = segments.firstIndex(where: {
            $0.caseInsensitiveCompare("movie") == .orderedSame || $0.caseInsensitiveCompare("series") == .orderedSame
        }), index + 3 < segments.count else { return nil }
        let raw = segments[index + 3].split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let id = digitsOnly(raw)
        if id.isEmpty { return nil }
        let type = segments[index].caseInsensitiveCompare("movie") == .orderedSame ? "movie" : "series"
        return (type, id)
    }

    static func digitsOnly(_ raw: String) -> String { String(raw.filter(\.isASCIIDigit)) }
}

// MARK: - Artwork

private let phpSerializedRx = Rx("^s:\\d+:\"?(.*?)\"?;?$", [.dotMatchesLineSeparators])

/// Normalizes an Xtream artwork value into a fetchable URL, or nil: plain
/// absolute URLs, PHP-serialized `s:<n>:/path`, root-relative and
/// protocol-relative paths. Junk becomes nil so the UI shows its placeholder.
func normalizeArtworkUrl(_ raw: String?, serverBase: String?) -> String? {
    var value = raw?.trimmed ?? ""
    if value.isEmpty { return nil }
    if let g = phpSerializedRx.matchEntire(value) { value = (g[1] ?? "").trimmed }
    if value.isEmpty { return nil }
    let lower = value.lowercased()
    if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return value }
    if value.hasPrefix("//") { return "http:" + value }
    if value.hasPrefix("/") {
        guard let base = xtreamBaseUrl(serverBase), let baseUrl = URL(string: base + "/") else { return nil }
        return URL(string: value, relativeTo: baseUrl)?.absoluteString
    }
    return nil
}
