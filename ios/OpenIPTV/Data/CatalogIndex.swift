import Foundation

/// The orders a catalogue tab can offer, in menu order.
enum CatalogSort: String, CaseIterable {
    case PROVIDER, RECENT, RELEASE, RATING, AZ

    static let reversedSuffix = ":REV"

    static func fromName(_ name: String?) -> CatalogSort? {
        guard var base = name else { return nil }
        if base.hasSuffix(reversedSuffix) { base.removeLast(reversedSuffix.count) }
        return CatalogSort(rawValue: base)
    }

    static func isReversedName(_ name: String?) -> Bool { name?.hasSuffix(reversedSuffix) == true }

    static func storedName(_ sort: CatalogSort, reversed: Bool) -> String {
        reversed && sort != .PROVIDER ? sort.rawValue + reversedSuffix : sort.rawValue
    }

    var label: String {
        switch self {
        case .PROVIDER: return L("sort_provider")
        case .RECENT: return L("sort_recent")
        case .RELEASE: return L("sort_release")
        case .RATING: return L("sort_rating")
        case .AZ: return L("sort_az")
        }
    }

    /// The direction text ("newest first", "Z to A", ...).
    func direction(reversed: Bool) -> String? {
        switch self {
        case .PROVIDER: return nil
        case .RECENT, .RELEASE: return L(reversed ? "sort_dir_oldest_first" : "sort_dir_newest_first")
        case .RATING: return L(reversed ? "sort_dir_worst_first" : "sort_dir_best_first")
        case .AZ: return L(reversed ? "sort_dir_z_to_a" : "sort_dir_a_to_z")
        }
    }
}

let minCoverage = 0.50
let minDistinct = 2
let maxDominantShare = 0.95
let maxGenreOptions = 40
let minRatingFilter = 7.0

struct GenreOption: Hashable {
    let key: String
    let label: GenreLabel
    let titles: Int
}

final class GenreFacet {
    let options: [GenreOption]
    let capped: Bool
    private let refKeys: [Set<String>]

    init(options: [GenreOption], capped: Bool, refKeys: [Set<String>]) {
        self.options = options
        self.capped = capped
        self.refKeys = refKeys
    }

    func refMatches(_ key: String) -> [Bool] { refKeys.map { $0.contains(key) } }
}

/// Everything derived for one tab (Movies or Series), built once off the main thread.
final class TabIndex {
    let size: Int
    let sorts: [CatalogSort]
    let sortsHidden: Bool
    let language: LanguageFacet?
    let genres: GenreFacet?
    let ratingFilter: Bool
    let filtersHidden: Bool
    let permutations: [CatalogSort: [Int]]
    let knownCounts: [CatalogSort: Int]

    var hasFilters: Bool { language != nil || genres != nil || ratingFilter }

    init(size: Int, sorts: [CatalogSort], sortsHidden: Bool, language: LanguageFacet?, genres: GenreFacet?,
         ratingFilter: Bool, filtersHidden: Bool, permutations: [CatalogSort: [Int]], knownCounts: [CatalogSort: Int]) {
        self.size = size
        self.sorts = sorts
        self.sortsHidden = sortsHidden
        self.language = language
        self.genres = genres
        self.ratingFilter = ratingFilter
        self.filtersHidden = filtersHidden
        self.permutations = permutations
        self.knownCounts = knownCounts
    }
}

final class CatalogIndex {
    let catalog: VodCatalog
    let movies: TabIndex
    let series: TabIndex

    init(catalog: VodCatalog) {
        self.catalog = catalog
        movies = buildTabIndex(entries: catalog.movies, categories: catalog.movieCategories,
                               genreTable: catalog.movieGenres, added: catalog.movies.map(\.added))
        series = buildTabIndex(entries: catalog.series, categories: catalog.seriesCategories,
                               genreTable: catalog.seriesGenres, added: nil)
    }

    var outdated: Bool { catalog.schemaVersion < catalogSchemaVersion }
}

func qualifies(known: Int, total: Int, buckets: [Int64: Int]) -> Bool {
    guard total > 0, known > 0 else { return false }
    if Double(known) / Double(total) < minCoverage { return false }
    if buckets.count < minDistinct { return false }
    let dominant = buckets.values.max() ?? 0
    return Double(dominant) / Double(known) < maxDominantShare
}

private func bucketStats(_ values: [Int64], bucket: (Int64) -> Int64) -> (Int, [Int64: Int]) {
    var known = 0
    var counts: [Int64: Int] = [:]
    for v in values where v > 0 {
        known += 1
        counts[bucket(v), default: 0] += 1
    }
    return (known, counts)
}

private func ratingValue(_ rating: Double) -> Int64 { Int64((rating * 10).rounded()) }

private func buildTabIndex<T: CatalogEntry>(entries: [T], categories: [VodCategory], genreTable: [String], added: [Int64]?) -> TabIndex {
    let n = entries.count
    var titlesPerCategory: [String: Int] = [:]
    for entry in entries { titlesPerCategory[entry.categoryId, default: 0] += 1 }

    let releases = entries.map { Int64($0.releaseKey) }
    let ratings = entries.map { ratingValue($0.rating) }
    var recentOk = false
    if let added {
        let (known, counts) = bucketStats(added) { $0 / 86_400 }
        recentOk = qualifies(known: known, total: n, buckets: counts)
    }
    let releaseOk: Bool = { let (k, c) = bucketStats(releases) { $0 / 10_000 }; return qualifies(known: k, total: n, buckets: c) }()
    let ratingOk: Bool = { let (k, c) = bucketStats(ratings) { $0 }; return qualifies(known: k, total: n, buckets: c) }()

    var sorts: [CatalogSort] = [.PROVIDER]
    var permutations: [CatalogSort: [Int]] = [:]
    var knownCounts: [CatalogSort: Int] = [:]
    if n >= 2 {
        if recentOk, let added {
            sorts.append(.RECENT)
            permutations[.RECENT] = descendingPermutation(added)
            knownCounts[.RECENT] = added.filter { $0 > 0 }.count
        }
        if releaseOk {
            sorts.append(.RELEASE)
            permutations[.RELEASE] = descendingPermutation(releases)
            knownCounts[.RELEASE] = releases.filter { $0 > 0 }.count
        }
        if ratingOk {
            sorts.append(.RATING)
            permutations[.RATING] = descendingPermutation(ratings)
            knownCounts[.RATING] = ratings.filter { $0 > 0 }.count
        }
        sorts.append(.AZ)
        let keys = entries.map { alphabeticalKey($0.name) }
        let groups = keys.map(alphabeticalGroup)
        permutations[.AZ] = Array(0..<n).sorted { a, b in
            if groups[a] != groups[b] { return groups[a] < groups[b] }
            if keys[a] != keys[b] { return keys[a] < keys[b] }
            return a < b
        }
        knownCounts[.AZ] = groups.filter { $0 < 2 }.count
    }
    let sortsHidden = n >= 2 && ((added != nil && !recentOk) || !releaseOk || !ratingOk)
    let ratingFilter = hasRatingFilter(entries)
    let language = detectLanguageFacet(categories: categories, titlesPerCategory: titlesPerCategory, totalTitles: n)
    let genres = buildGenreFacet(entries, genreTable)
    return TabIndex(
        size: n, sorts: sorts, sortsHidden: sortsHidden, language: language, genres: genres,
        ratingFilter: ratingFilter,
        filtersHidden: n >= 2 && (language == nil || genres == nil || !ratingFilter),
        permutations: permutations, knownCounts: knownCounts
    )
}

private func hasRatingFilter<T: CatalogEntry>(_ entries: [T]) -> Bool {
    var rated = 0
    var high = 0
    for entry in entries where entry.rating > 0 {
        rated += 1
        if entry.rating >= minRatingFilter { high += 1 }
    }
    return !entries.isEmpty && Double(rated) / Double(entries.count) >= minCoverage && high >= 1 && rated - high >= 1
}

/// Indices by value descending, unknown (<= 0) last, ties in provider order.
private func descendingPermutation(_ values: [Int64]) -> [Int] {
    Array(0..<values.count).sorted { a, b in
        let va = values[a], vb = values[b]
        let ka = va > 0, kb = vb > 0
        if ka != kb { return ka }
        if ka, va != vb { return va > vb }
        return a < b
    }
}

private let azSeparators = Rx("[^\\p{L}\\p{N}]+")

/// The A-Z key: accent/case-folded, punctuation collapsed, every script kept.
func alphabeticalKey(_ name: String) -> String {
    let folded = cleanDisplayName(name).folding(options: [.diacriticInsensitive], locale: nil).lowercased()
    return azSeparators.replace(folded, with: " ").trimmed
}

/// 0 = starts with a Latin letter or digit, 1 = another script, 2 = no letters.
private func alphabeticalGroup(_ key: String) -> Int {
    guard let first = key.unicodeScalars.first else { return 2 }
    let v = first.value
    return (v >= 97 && v <= 122) || (v >= 48 && v <= 57) ? 0 : 1
}

private func keyOf(_ label: GenreLabel) -> String {
    switch label {
    case .known(let genre): return "c:" + genre.rawValue
    case .other(let text): return "o:" + GenreNormalizer.foldKey(text)
    }
}

private func buildGenreFacet<T: CatalogEntry>(_ entries: [T], _ table: [String]) -> GenreFacet? {
    guard !table.isEmpty, !entries.isEmpty else { return nil }
    let labelsPerRef = table.map { GenreNormalizer.labels($0) }
    var titlesPerRef = [Int](repeating: 0, count: table.count)
    var withGenre = 0
    for entry in entries {
        let ref = entry.genreRef
        if ref >= 0, ref < table.count, !labelsPerRef[ref].isEmpty {
            titlesPerRef[ref] += 1
            withGenre += 1
        }
    }
    if Double(withGenre) / Double(entries.count) < minCoverage { return nil }

    var titlesByKey: [String: Int] = [:]
    var spellings: [String: [String: Int]] = [:]
    var knownLabels: [String: GenreLabel] = [:]
    var refKeys: [Set<String>] = []
    for ref in table.indices {
        var keys = Set<String>()
        for label in labelsPerRef[ref] {
            let key = keyOf(label)
            keys.insert(key)
            titlesByKey[key, default: 0] += titlesPerRef[ref]
            if case .other(let text) = label {
                spellings[key, default: [:]][text, default: 0] += titlesPerRef[ref]
            } else {
                knownLabels[key] = label
            }
        }
        refKeys.append(keys)
    }
    let options = titlesByKey.filter { $0.value > 0 }.map { key, titles -> GenreOption in
        let label = knownLabels[key] ?? .other(
            spellings[key]!.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.first!.key
        )
        return GenreOption(key: key, label: label, titles: titles)
    }.sorted { $0.titles != $1.titles ? $0.titles > $1.titles : $0.key < $1.key }
    guard options.count >= 2 else { return nil }
    return GenreFacet(options: Array(options.prefix(maxGenreOptions)), capped: options.count > maxGenreOptions, refKeys: refKeys)
}

/// Applies category, query and the sheet filters in the chosen sort order by
/// walking the precomputed permutation (no per-call sort). Pure.
func filterCatalog<T: CatalogEntry>(
    _ items: [T],
    index: TabIndex?,
    sort: CatalogSort,
    categoryId: String?,
    query: String,
    language: LanguageOption?,
    genreKey: String?,
    minRating7: Bool,
    reversed: Bool = false
) -> [T] {
    var order: [Int]?
    if sort != .PROVIDER, let index, index.size == items.count { order = index.permutations[sort] }
    let known = (order != nil && reversed) ? (index?.knownCounts[sort] ?? 0) : 0
    let byCategory = language != nil ? index?.language?.byCategory : nil
    let genreMatches = genreKey.flatMap { index?.genres?.refMatches($0) }
    let ratingOn = minRating7 && index?.ratingFilter == true

    var out: [T] = []
    for position in items.indices {
        let at = position < known ? known - 1 - position : position
        let item = items[order?[at] ?? position]
        if let categoryId, item.categoryId != categoryId { continue }
        if !query.isEmpty, !item.searchKey.contains(query) { continue }
        if let language, let byCategory, (byCategory[item.categoryId] ?? .other) != language { continue }
        if let genreMatches {
            let ref = item.genreRef
            if ref < 0 || ref >= genreMatches.count || !genreMatches[ref] { continue }
        }
        if ratingOn, item.rating < minRatingFilter { continue }
        out.append(item)
    }
    return out
}
