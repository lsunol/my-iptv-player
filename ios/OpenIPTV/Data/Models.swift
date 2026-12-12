import Foundation

enum SourceType: String, Codable, CaseIterable, Hashable {
    case live = "LIVE"
    case movie = "MOVIE"
    case series = "SERIES"
    case other = "OTHER"
}

/// Quality tokens providers append to channel and catalogue names.
private let qualityToken = Rx("(4K|UHD|FHD|HD|SD|HEVC|HDR|H\\.265|H265)", [.caseInsensitive])

/// The quality badge text of a name, or nil when the name carries none.
func qualityTagOf(_ name: String) -> String? {
    qualityToken.firstMatch(name)?.first??.uppercased()
}

struct Channel: Identifiable, Hashable {
    let id: String
    let name: String
    let url: String
    let group: String?
    let logoUrl: String?
    let tvgId: String?
    let sourceType: SourceType
    let searchKey: String
    let qualityTag: String?
    let favoriteKey: String

    static func == (lhs: Channel, rhs: Channel) -> Bool { lhs.id == rhs.id && lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct GroupCount: Hashable {
    let name: String
    let count: Int
}

/// The group filter value for channels the provider sent without a
/// `group-title`. A control-character prefix cannot collide with a real group.
let ungroupedGroup = "\u{1}nogroup"

/// The label of a group filter value (the "no group" sentinel becomes UI text).
func groupLabel(_ group: String) -> String {
    group == ungroupedGroup ? L("ios_group_none") : group
}

struct Playlist {
    let channels: [Channel]
    /// Groups by size, for the group picker.
    let groups: [GroupCount]
    let warnings: [UiText]
    let bytes: Int64
    let counts: [SourceType: Int]
    let groupsByType: [SourceType: [GroupCount]]
    /// Groups in the provider's own order, for the folder view.
    let folders: [GroupCount]
    let foldersByType: [SourceType: [GroupCount]]
    let ungroupedByType: [SourceType: Int]
    /// The guide named by the M3U header (`url-tvg`), when there is one.
    /// In memory only: it is read again from the cached file on startup.
    var epgUrl: String? = nil

    func count(_ type: SourceType) -> Int { counts[type] ?? 0 }

    func groupsFor(_ type: SourceType?) -> [GroupCount] {
        guard let type else { return groups }
        return groupsByType[type] ?? []
    }

    /// Folders of a tab in provider order, with a trailing "no group" folder
    /// when some of its channels carry no `group-title`.
    func foldersFor(_ type: SourceType?) -> [GroupCount] {
        let named = type.map { foldersByType[$0] ?? [] } ?? folders
        let ungrouped = type.map { ungroupedByType[$0] ?? 0 } ?? ungroupedByType.values.reduce(0, +)
        return ungrouped > 0 ? named + [GroupCount(name: ungroupedGroup, count: ungrouped)] : named
    }
}

// MARK: - Playlist configuration

enum PlaylistKind: String, Codable {
    /// A ready-made M3U/M3U8 (or Xtream `get.php`) URL pasted by the user.
    case url = "URL"
    /// Xtream credentials: server + username + password.
    case xtream = "XTREAM"
}

/// One configured playlist. Credential fields are persisted on-device only
/// (app-private, excluded from backups) and must never be logged or shown:
/// use `displayHost` for anything user-visible.
struct PlaylistConfig: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var kind: PlaylistKind
    var url: String?
    var server: String?
    var username: String?
    var password: String?
    /// Epoch milliseconds of the last successful load (same unit as Android).
    var lastLoadedAt: Int64?

    /// The URL actually fetched for this list, or nil when the config is incomplete.
    var effectiveUrl: String? {
        switch kind {
        case .url: return url?.nonBlank
        case .xtream: return buildXtreamUrl(server: server, username: username, password: password)
        }
    }

    /// Host (and port) only, with userinfo stripped. Safe to render/log.
    var displayHost: String? {
        let raw = (kind == .url ? url : server)?.trimmed ?? ""
        if raw.isEmpty { return nil }
        var rest = raw
        if let range = rest.range(of: "://") { rest = String(rest[range.upperBound...]) }
        if let slash = rest.firstIndex(of: "/") { rest = String(rest[..<slash]) }
        if let at = rest.lastIndex(of: "@") { rest = String(rest[rest.index(after: at)...]) }
        return rest.nonBlank
    }

    var lastLoadedDate: Date? {
        lastLoadedAt.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
    }

    static func newId() -> String { UUID().uuidString.lowercased() }

    // Tolerant decoding: one bad field must never hide every list.
    enum CodingKeys: String, CodingKey {
        case id, name, kind, url, server, username, password, lastLoadedAt
    }

    init(
        id: String, name: String, kind: PlaylistKind,
        url: String? = nil, server: String? = nil, username: String? = nil,
        password: String? = nil, lastLoadedAt: Int64? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.url = url
        self.server = server
        self.username = username
        self.password = password
        self.lastLoadedAt = lastLoadedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func string(_ key: CodingKeys) -> String? {
            (try? c.decodeIfPresent(String.self, forKey: key))?.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let id = string(.id) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "list without id")
        }
        self.id = id
        name = string(.name) ?? id
        kind = string(.kind).flatMap(PlaylistKind.init(rawValue:)) ?? .url
        url = string(.url)
        server = string(.server)
        username = string(.username)
        password = string(.password)
        let stamp = (try? c.decodeIfPresent(Int64.self, forKey: .lastLoadedAt)) ?? nil
        lastLoadedAt = (stamp ?? 0) > 0 ? stamp : nil
    }
}

/// `<server>/get.php?username=U&password=P&type=m3u_plus&output=m3u8`
///
/// The scheme is kept when typed, otherwise `http://` is added; only the
/// username and password are percent-encoded; `output=m3u8` asks for HLS.
func buildXtreamUrl(server: String?, username: String?, password: String?) -> String? {
    guard let base = xtreamBaseUrl(server) else { return nil }
    let user = encodeCredential(username ?? "")
    let pass = encodeCredential(password ?? "")
    return "\(base)/get.php?username=\(user)&password=\(pass)&type=m3u_plus&output=m3u8"
}

/// `<server>/player_api.php?username=U&password=P&action=<action>`. [action]
/// may carry extra validated parameters (numeric ids), never raw user input.
func buildXtreamApiUrl(server: String?, username: String?, password: String?, action: String) -> String? {
    guard let base = xtreamBaseUrl(server) else { return nil }
    let user = encodeCredential(username ?? "")
    let pass = encodeCredential(password ?? "")
    return "\(base)/player_api.php?username=\(user)&password=\(pass)&action=\(action)"
}

/// Fallback playback URL `<server>/<type>/<user>/<pass>/<id>.m3u8`. Always HLS:
/// a `container_extension` URL (`.mkv`, `.avi`) is never produced.
func buildXtreamStreamUrl(server: String?, username: String?, password: String?, type: String, streamId: String) -> String? {
    guard let base = xtreamBaseUrl(server) else { return nil }
    let user = encodeCredential(username ?? "")
    let pass = encodeCredential(password ?? "")
    return "\(base)/\(type)/\(user)/\(pass)/\(streamId).m3u8"
}

/// `server` normalized to `scheme://host[:port][/path]` without a trailing slash.
func xtreamBaseUrl(_ server: String?) -> String? {
    let raw = server?.trimmed ?? ""
    if raw.isEmpty { return nil }
    let lower = raw.lowercased()
    let withScheme = (lower.hasPrefix("http://") || lower.hasPrefix("https://")) ? raw : "http://\(raw)"
    var base = withScheme
    while base.hasSuffix("/") { base.removeLast() }
    guard let schemeEnd = base.range(of: "://") else { return nil }
    let afterScheme = base[schemeEnd.upperBound...]
    let host = afterScheme.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
    return host.trimmingCharacters(in: .whitespaces).isEmpty ? nil : base
}

/// True when the server field was filled with a full `get.php` URL by mistake.
func looksLikeFullXtreamUrl(_ server: String?) -> Bool {
    server?.range(of: "get.php", options: .caseInsensitive) != nil
}

/// RFC 3986 percent-encoding of a single query value (no `+` for spaces).
private func encodeCredential(_ value: String) -> String {
    let hex = Array("0123456789ABCDEF")
    var out = ""
    out.reserveCapacity(value.utf8.count)
    for byte in value.utf8 {
        let c = Character(UnicodeScalar(byte))
        let unreserved = (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x41 && byte <= 0x5A) ||
            (byte >= 0x30 && byte <= 0x39) || c == "-" || c == "." || c == "_" || c == "~"
        if unreserved {
            out.append(c)
        } else {
            out.append("%")
            out.append(hex[Int(byte >> 4)])
            out.append(hex[Int(byte & 0xF)])
        }
    }
    return out
}

// MARK: - Display names

/// Stored placeholders for entries the provider sent without a name. They are
/// data (the favourite key derives from them), mapped to localized text by the UI.
let unnamedChannel = "Canal sin nombre"
let unnamedTitle = "Sin nombre"
/// Not part of any key; a control-character prefix cannot collide with a title.
let unnamedSeries = "\u{1}series"

private let displayNamePrefix = Rx("^\\s*\\|[^|]*\\|\\s*")

/// The title as the user sees it: a provider `| ES | ` prefix removed.
func cleanDisplayName(_ name: String) -> String {
    let cleaned = displayNamePrefix.replace(name, with: "").trimmed
    return cleaned.isEmpty ? name.trimmed : cleaned
}

/// The localized label of a stored name (placeholders become UI text).
func displayName(_ name: String) -> String {
    switch name {
    case unnamedChannel: return L("unnamed_channel")
    case unnamedTitle: return L("unnamed_title")
    case unnamedSeries: return L("series_fallback")
    default: return cleanDisplayName(name)
    }
}

// MARK: - Search

/// "Fútbol" -> "futbol", "M+ LaLiga TV" -> "m laliga tv".
enum SearchNormalizer {
    static func key(_ input: String) -> String {
        let folded = input.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in folded.unicodeScalars {
            let v = scalar.value
            if (v >= 97 && v <= 122) || (v >= 48 && v <= 57) {
                if pendingSpace && !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.append(scalar)
            } else if v >= 65 && v <= 90 {
                // Defensive: folding already lowercased ASCII.
                if pendingSpace && !out.isEmpty { out.append(" ") }
                pendingSpace = false
                out.append(UnicodeScalar(v + 32)!)
            } else {
                pendingSpace = true
            }
        }
        return String(out)
    }

    static func query(_ input: String) -> String { key(input) }
}
