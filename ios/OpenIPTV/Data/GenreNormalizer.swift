import Foundation

/// Canonical genres; their labels live in the string catalogue (`genre_*`).
enum CanonicalGenre: String, CaseIterable, Codable {
    case ACTION, ADVENTURE, ANIMATION, COMEDY, CRIME, DOCUMENTARY, DRAMA, FAMILY, FANTASY,
         HISTORY, HORROR, MUSIC, MUSICAL, MYSTERY, ROMANCE, SCIFI, TV_MOVIE, THRILLER, WAR,
         POLITICS, WESTERN, KIDS, NEWS, REALITY, SOAP, TALK, BIOGRAPHY, SPORT, GAME_SHOW,
         FOOD, HOME_GARDEN, MINI_SERIES, SHORT, TRAVEL

    var label: String { L("genre_" + rawValue.lowercased()) }
}

/// One genre of a title: a unified genre, or a provider label passed through.
enum GenreLabel: Hashable {
    case known(CanonicalGenre)
    case other(String)

    var text: String {
        switch self {
        case .known(let genre): return genre.label
        case .other(let label): return label
        }
    }
}

/// Unifies the genres of English/Spanish panels. Port of `GenreNormalizer.kt`.
enum GenreNormalizer {
    private static let maxTokenChars = 30
    private static let splitRx = Rx("[/,|;]")
    private static let spacesRx = Rx("\\s+")
    private static let junk: Set<String> = ["n/a", "na", "null", "none", "-", "0", ""]
    private static let notAvailableRx = Rx("(?<![\\p{L}\\p{N}])n/a(?![\\p{L}\\p{N}])", [.caseInsensitive])

    /// Lookup form: lowercase, accent-free, `-`/`_` as space, single spaces.
    static func foldKey(_ token: String) -> String {
        let folded = token.folding(options: [.diacriticInsensitive], locale: nil).lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
        return spacesRx.replace(folded, with: " ").trimmed
    }

    static func tokens(_ raw: String?) -> [String] {
        guard let raw, !raw.trimmed.isEmpty else { return [] }
        let cleaned = notAvailableRx.replace(raw, with: " ")
        let parts = splitRx.replace(cleaned, with: "\u{0}").split(separator: "\u{0}", omittingEmptySubsequences: false)
        var out: [String] = []
        for part in parts {
            let token = spacesRx.replace(String(part).trimmed, with: " ")
            if token.isEmpty || token.count > maxTokenChars { continue }
            if junk.contains(token.lowercased()) { continue }
            if token.allSatisfy(\.isNumber) { continue }
            out.append(token)
        }
        return out
    }

    static func canonical(_ token: String) -> [CanonicalGenre] {
        let key = foldKey(token)
        if let hit = table[key] { return hit }
        guard key.contains("&") else { return [] }
        var out: [CanonicalGenre] = []
        for piece in key.split(separator: "&") {
            for genre in table[piece.trimmed] ?? [] where !out.contains(genre) { out.append(genre) }
        }
        return out
    }

    static func labels(_ raw: String?) -> [GenreLabel] {
        var out: [GenreLabel] = []
        var seenOthers = Set<String>()
        func add(_ label: GenreLabel) { if !out.contains(label) { out.append(label) } }
        func addOther(_ token: String) {
            if token.isEmpty || token.allSatisfy(\.isNumber) { return }
            if seenOthers.insert(foldKey(token)).inserted {
                add(.other(token.prefix(1).uppercased() + token.dropFirst()))
            }
        }
        for token in tokens(raw) {
            let known = canonical(token)
            if !known.isEmpty {
                known.forEach { add(.known($0)) }
                if token.contains("&"), table[foldKey(token)] == nil {
                    token.split(separator: "&").map { $0.trimmed }
                        .filter { $0.count >= 2 && table[foldKey($0)] == nil }
                        .forEach(addOther)
                }
            } else {
                addOther(token)
            }
        }
        return out
    }

    private static let table: [String: [CanonicalGenre]] = {
        var map: [String: [CanonicalGenre]] = [:]
        func add(_ genre: CanonicalGenre, _ keys: String...) { keys.forEach { map[$0] = [genre] } }
        func compound(_ a: CanonicalGenre, _ b: CanonicalGenre, _ keys: String...) { keys.forEach { map[$0] = [a, b] } }
        add(.ACTION, "action", "accion")
        add(.ADVENTURE, "adventure", "aventura", "aventuras")
        compound(.ACTION, .ADVENTURE, "action & adventure", "action and adventure", "accion y aventura")
        add(.ANIMATION, "animation", "animated", "animacion", "dibujos animados")
        add(.COMEDY, "comedy", "comedia")
        add(.CRIME, "crime", "crimen", "policiaco", "policiaca")
        add(.DOCUMENTARY, "documentary", "documental", "documentales", "docu")
        add(.DRAMA, "drama")
        add(.FAMILY, "family", "familia", "familiar")
        add(.FANTASY, "fantasy", "fantasia")
        add(.HISTORY, "history", "historical", "historia", "historico")
        add(.HORROR, "horror", "terror")
        add(.MUSIC, "music", "musica")
        add(.MUSICAL, "musical")
        add(.MYSTERY, "mystery", "misterio")
        add(.ROMANCE, "romance", "romantic", "romantica", "romantico")
        add(.SCIFI, "science fiction", "sci fi", "scifi", "ciencia ficcion")
        compound(.SCIFI, .FANTASY, "sci fi & fantasy", "science fiction & fantasy", "ciencia ficcion y fantasia")
        add(.TV_MOVIE, "tv movie", "pelicula de tv", "pelicula de television", "telefilm")
        add(.THRILLER, "thriller", "suspense", "suspenso", "intriga")
        add(.WAR, "war", "belica", "belico", "guerra")
        add(.POLITICS, "politics", "politica")
        compound(.WAR, .POLITICS, "war & politics", "belica y politica", "guerra y politica")
        add(.WESTERN, "western", "oeste", "del oeste")
        add(.KIDS, "kids", "children", "infantil", "ninos")
        add(.NEWS, "news", "noticias")
        add(.REALITY, "reality", "reality show", "reality tv")
        add(.SOAP, "soap", "telenovela", "culebron")
        add(.TALK, "talk", "talk show", "entrevistas")
        add(.BIOGRAPHY, "biography", "biografia")
        add(.SPORT, "sport", "sports", "deporte", "deportes")
        add(.GAME_SHOW, "game show", "concurso")
        add(.FOOD, "food", "cocina", "gastronomia")
        add(.HOME_GARDEN, "home and garden", "home & garden", "hogar y jardin")
        add(.MINI_SERIES, "mini series", "miniseries", "miniserie")
        add(.SHORT, "short", "cortometraje", "corto")
        add(.TRAVEL, "travel", "viajes", "viaje")
        return map
    }()
}

// MARK: - Category languages

/// Language/region options derived from provider category prefixes
/// (`ESPAÑA - Acción`, `|ES| Drama`). A locale lookup table, not content.
enum LanguageOption: String, CaseIterable {
    case es, latino, en, fr, de, it, pt, pt_br, ca, gl, eu, ar, tr, nl, pl, ru, ro, hi, vo, other

    var label: String { self == .other ? L("other") : L("lang_" + rawValue) }
}

struct CategoryPrefix: Equatable {
    let token: String
    let stripped: String
}

struct LanguageFacet {
    let options: [LanguageOption]
    let byCategory: [String: LanguageOption]
    let strippedNames: [String: String]
}

private let bracketedRx = Rx("^\\s*(?:\\|([^|]{1,20})\\||\\[([^\\]]{1,20})]|\\(([^)]{1,20})\\))\\s*(.*)$", [.dotMatchesLineSeparators])
private let spacedSeparatorRx = Rx("^(.+?)\\s+[-–—|]\\s+(.+)$", [.dotMatchesLineSeparators])
private let colonRx = Rx("^([A-Za-z]{2,3}):\\s+(.+)$", [.dotMatchesLineSeparators])
private let pipeRx = Rx("^([^|\\s]{2,16})\\|\\s*(.+)$", [.dotMatchesLineSeparators])
private let tokenSpacesRx = Rx("\\s+")

private func normalizeToken(_ raw: String) -> String {
    let folded = raw.folding(options: [.diacriticInsensitive], locale: nil).uppercased()
    return tokenSpacesRx.replace(folded, with: " ").trimmed
}

func extractCategoryPrefix(_ name: String) -> CategoryPrefix? {
    let trimmed = name.trimmed
    var rawToken: String?
    var rest: String?
    if let g = bracketedRx.matchEntire(trimmed) {
        rawToken = [g[1], g[2], g[3]].compactMap { $0 }.first(where: { !$0.isEmpty }) ?? ""
        rest = g[4] ?? ""
    } else if let g = spacedSeparatorRx.matchEntire(trimmed) {
        rawToken = g[1]; rest = g[2]
    } else if let g = colonRx.matchEntire(trimmed) {
        rawToken = g[1]; rest = g[2]
    } else if let g = pipeRx.matchEntire(trimmed) {
        rawToken = g[1]; rest = g[2]
    }
    guard let rawToken, let rest else { return nil }
    let token = normalizeToken(rawToken)
    guard (2...16).contains(token.count), !token.contains(where: \.isNumber) else { return nil }
    let stripped = rest.trimmed
    if stripped.isEmpty { return nil }
    return CategoryPrefix(token: token, stripped: stripped)
}

private let languageTokens: [String: LanguageOption] = {
    var map: [String: LanguageOption] = [:]
    func add(_ option: LanguageOption, _ tokens: String...) { tokens.forEach { map[$0] = option } }
    add(.es, "ES", "ESP", "SPA", "SPAIN", "SPANISH", "ESPANA", "ESPANOL", "CASTELLANO", "CAST")
    add(.latino, "LAT", "LATAM", "LATINO", "LATINOAMERICA", "MX", "MEX", "MEXICO")
    add(.en, "EN", "ENG", "ENGLISH", "INGLES", "UK", "GB", "US", "USA")
    add(.fr, "FR", "FRA", "FRE", "FRANCE", "FRENCH", "FRANCAIS", "FRANCES")
    add(.de, "DE", "GER", "DEU", "GERMAN", "GERMANY", "DEUTSCH", "ALEMAN")
    add(.it, "IT", "ITA", "ITALY", "ITALIAN", "ITALIANO", "ITALIA")
    add(.pt, "PT", "POR", "PORTUGAL", "PORTUGUESE", "PORTUGUES")
    add(.pt_br, "BR", "BRA", "BRAZIL", "BRASIL")
    add(.ca, "CAT", "CATALA", "CATALAN")
    add(.gl, "GALEGO", "GALLEGO")
    add(.eu, "EUSKERA", "EUSKARA")
    add(.ar, "AR", "ARA", "ARAB", "ARABIC", "ARABE")
    add(.tr, "TR", "TUR", "TURK", "TURKEY", "TURKISH", "TURCO")
    add(.nl, "NL", "NLD", "DUTCH", "NEDERLANDS")
    add(.pl, "PL", "POL", "POLISH", "POLSKA")
    add(.ru, "RU", "RUS", "RUSSIAN")
    add(.ro, "RO", "ROM", "ROMANIA", "ROMANIAN")
    add(.hi, "HINDI", "INDIA")
    add(.vo, "VOSE", "VOS", "VO", "SUBTITULADO", "SUBTITULADA")
    return map
}()

func recognizeLanguage(_ token: String) -> LanguageOption? { languageTokens[token] }

/// Decides whether a tab offers the language filter (see the Kotlin original
/// for the three rules).
func detectLanguageFacet(categories: [VodCategory], titlesPerCategory: [String: Int], totalTitles: Int) -> LanguageFacet? {
    guard totalTitles > 0 else { return nil }
    var byCategory: [String: LanguageOption] = [:]
    var stripped: [String: String] = [:]
    for category in categories {
        let prefix = extractCategoryPrefix(category.name)
        byCategory[category.id] = prefix.flatMap { recognizeLanguage($0.token) } ?? .other
        stripped[category.id] = prefix?.stripped ?? category.name
    }
    var titlesByOption: [LanguageOption: Int] = [:]
    var categoriesByOption: [LanguageOption: Int] = [:]
    for (id, titles) in titlesPerCategory where titles > 0 {
        let option = byCategory[id] ?? .other
        titlesByOption[option, default: 0] += titles
        if byCategory[id] != nil { categoriesByOption[option, default: 0] += 1 }
    }
    let recognised = titlesByOption.filter { $0.key != .other }
    guard recognised.count >= 2 else { return nil }
    guard Double(recognised.values.reduce(0, +)) / Double(totalTitles) >= 0.5 else { return nil }
    guard recognised.keys.contains(where: { (categoriesByOption[$0] ?? 0) >= 2 }) else { return nil }
    let order = LanguageOption.allCases
    var options = recognised.sorted {
        $0.value != $1.value ? $0.value > $1.value : order.firstIndex(of: $0.key)! < order.firstIndex(of: $1.key)!
    }.map(\.key)
    if (titlesByOption[.other] ?? 0) > 0 { options.append(.other) }
    return LanguageFacet(options: options, byCategory: byCategory, strippedNames: stripped)
}
