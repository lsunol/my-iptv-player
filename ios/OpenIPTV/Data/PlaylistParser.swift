import Foundation

/// Streaming M3U/M3U8 parser. It never regexes the whole document and keeps
/// only the channel model, not the raw multi-megabyte text: the file entry
/// point reads it line by line through a 64 KB buffer, so peak memory is the
/// channel list itself, whatever the playlist's byte size.
enum PlaylistParser {

    /// Parses an in-memory document (tests and small inputs).
    static func parse(
        text: String,
        baseUrl: String? = nil,
        bytes: Int64 = 0,
        onProgress: (Int) -> Void = { _ in }
    ) -> Playlist {
        let builder = Builder(baseUrl: baseUrl)
        var first = true
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            builder.consume(String(line), isFirst: first, onProgress: onProgress)
            first = false
        }
        return builder.finish(bytes: bytes, onProgress: onProgress)
    }

    /// Parses a file with the charset policy of the Android app: BOM, then a
    /// declared `Content-Type` charset, then a strict UTF-8 probe of the first
    /// 256 KB. If a malformed UTF-8 line shows up beyond the probe window the
    /// whole file is parsed again as Latin-1 instead of emitting U+FFFD.
    static func parse(
        file: URL,
        baseUrl: String?,
        contentType: String? = nil,
        onProgress: (Int) -> Void = { _ in }
    ) throws -> Playlist {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        let encoding = Charset.decide(file: file, contentType: contentType)
        if encoding == .utf16 || encoding == .utf16LittleEndian || encoding == .utf16BigEndian {
            // Rare enough that reading it whole is acceptable; byte-level line
            // splitting would cut UTF-16 code units in half.
            let data = try Data(contentsOf: file)
            guard let text = String(data: data, encoding: encoding) else { throw PlaylistError.malformed }
            return parse(text: text, baseUrl: baseUrl, bytes: bytes, onProgress: onProgress)
        }
        do {
            return try parseLines(file: file, encoding: encoding, strict: encoding == .utf8,
                                  baseUrl: baseUrl, bytes: bytes, onProgress: onProgress)
        } catch is Charset.DecodeFailure {
            return try parseLines(file: file, encoding: .isoLatin1, strict: false,
                                  baseUrl: baseUrl, bytes: bytes, onProgress: onProgress)
        }
    }

    private static func parseLines(
        file: URL,
        encoding: String.Encoding,
        strict: Bool,
        baseUrl: String?,
        bytes: Int64,
        onProgress: (Int) -> Void
    ) throws -> Playlist {
        let builder = Builder(baseUrl: baseUrl)
        let reader = try LineReader(url: file)
        defer { reader.close() }
        var first = true
        while let raw = try reader.nextLine() {
            if builder.lineNumber % 1000 == 0 { try Task.checkCancellation() }
            let line: String
            if let decoded = String(bytes: raw, encoding: encoding) {
                line = decoded
            } else if strict {
                throw Charset.DecodeFailure()
            } else {
                line = String(decoding: raw, as: UTF8.self)
            }
            builder.consume(line, isFirst: first, onProgress: onProgress)
            first = false
        }
        return builder.finish(bytes: bytes, onProgress: onProgress)
    }

    // MARK: - Classification

    private static let movieGroup = Rx("(vod|pel[ií]cula|movie|cine|film)", [.caseInsensitive])
    private static let seriesGroup = Rx("(serie|novela|anime|docuserie)", [.caseInsensitive])
    private static let liveGroup = Rx("(tv|live|en vivo|directo|canal|deporte|futbol|fútbol|noticia|infantil|música|musica)", [.caseInsensitive])

    static func classify(url: String, group: String?) -> SourceType {
        let path = urlPath(url).lowercased()
        if path.contains("/live/") { return .live }
        if path.contains("/movie/") { return .movie }
        if path.contains("/series/") { return .series }
        return classifyGroup(group)
    }

    static func classifyGroup(_ group: String?) -> SourceType {
        guard let group else { return .other }
        if movieGroup.contains(group) { return .movie }
        if seriesGroup.contains(group) { return .series }
        if liveGroup.contains(group) { return .live }
        return .other
    }

    /// The path of an absolute URL without parsing it (tolerates spaces and
    /// other characters `URL` rejects): from the first `/` after the host up
    /// to `?` or `#`.
    static func urlPath(_ url: String) -> String {
        guard let scheme = url.range(of: "://") else { return url }
        let rest = url[scheme.upperBound...]
        guard let slash = rest.firstIndex(of: "/") else { return "" }
        var path = rest[slash...]
        if let end = path.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = path[..<end] }
        return String(path)
    }

    // MARK: - Builder

    private struct Pending {
        var name: String
        var group: String?
        var logo: String?
        var tvgId: String?
        var tvgName: String?
    }

    final class Builder {
        let baseUrl: String?
        private(set) var lineNumber = 0
        private var channels: [Channel] = []
        private var warnings: [UiText] = []
        private var epgUrl: String?
        private var groupCounts: [String: Int] = [:]
        private var groupCountsByType: [SourceType: [String: Int]] = [:]
        /// Groups in first-appearance order: providers list them by country
        /// (`ES - …`, then `EN - …`), which the folder view keeps.
        private var groupOrder: [String] = []
        private var groupOrderByType: [SourceType: [String]] = [:]
        private var ungroupedByType: [SourceType: Int] = [:]
        private var counts: [SourceType: Int] = [:]
        private var groupTypeCache: [String: SourceType] = [:]
        private var pending: Pending?
        private var index = 0

        init(baseUrl: String?) {
            self.baseUrl = baseUrl
            channels.reserveCapacity(4096)
        }

        func consume(_ rawLine: String, isFirst: Bool, onProgress: (Int) -> Void) {
            lineNumber += 1
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if isFirst, line.hasPrefix("\u{FEFF}") { line.removeFirst() }
            if line.hasSuffix("\r") { line.removeLast() }
            defer { if lineNumber % 1000 == 0 { onProgress(channels.count) } }
            if line.isEmpty { return }

            if line.hasPrefix("#EXTM3U") {
                let attrs = PlaylistParser.parseAttributes(String(line.dropFirst(7)))
                // Some providers list several guides separated by commas: the first one.
                epgUrl = (attrs["url-tvg"] ?? attrs["x-tvg-url"])?
                    .split(separator: ",").first.map { $0.trimmed }
                    .flatMap { $0.lowercased().hasPrefix("http") ? $0 : nil }
                return
            }
            if line.hasPrefix("#EXTINF:") {
                let (head, displayName) = PlaylistParser.splitExtInf(String(line.dropFirst(8)))
                let attrs = PlaylistParser.parseAttributes(head)
                let fallback = attrs["tvg-name"] ?? attrs["tvg-id"] ?? unnamedChannel
                let name = (displayName.trimmed.isEmpty ? fallback : displayName).trimmed
                pending = Pending(
                    name: name,
                    group: (attrs["group-title"] ?? attrs["group"])?.nonBlankKeep,
                    logo: attrs["tvg-logo"]?.nonBlankKeep,
                    tvgId: attrs["tvg-id"]?.nonBlankKeep,
                    tvgName: attrs["tvg-name"]?.nonBlankKeep
                )
                return
            }
            if line.hasPrefix("#EXTGRP:") {
                let group = String(line.dropFirst(8)).trimmed
                if !group.isEmpty, pending != nil { pending?.group = group }
                return
            }
            if line.hasPrefix("#") { return }

            defer { pending = nil }
            guard let entry = pending else {
                addWarning(UiText("warning_url_without_extinf", .int(lineNumber)))
                return
            }
            guard let resolved = PlaylistParser.resolveUrl(line, baseUrl: baseUrl) else {
                addWarning(UiText("warning_invalid_url", .int(lineNumber)))
                return
            }
            let type = classify(resolved, group: entry.group)
            let channel = Channel(
                id: "\(resolved.javaHashHex)-\(entry.name.javaHashHex)-\(index)",
                name: entry.name,
                url: resolved,
                group: entry.group,
                logoUrl: entry.logo,
                tvgId: entry.tvgId,
                sourceType: type,
                searchKey: SearchNormalizer.key("\(entry.name) \(entry.tvgName ?? "") \(entry.group ?? "")"),
                qualityTag: qualityTagOf(entry.name),
                favoriteKey: PlaylistParser.favoriteKey(tvgId: entry.tvgId, url: resolved)
            )
            channels.append(channel)
            counts[type, default: 0] += 1
            if let group = entry.group {
                if groupCounts[group] == nil { groupOrder.append(group) }
                if groupCountsByType[type]?[group] == nil { groupOrderByType[type, default: []].append(group) }
                groupCounts[group, default: 0] += 1
                groupCountsByType[type, default: [:]][group, default: 0] += 1
            } else {
                ungroupedByType[type, default: 0] += 1
            }
            index += 1
        }

        /// Path classification first, then the (cached) group heuristics.
        private func classify(_ url: String, group: String?) -> SourceType {
            let path = PlaylistParser.urlPath(url).lowercased()
            if path.contains("/live/") { return .live }
            if path.contains("/movie/") { return .movie }
            if path.contains("/series/") { return .series }
            guard let group else { return .other }
            if let cached = groupTypeCache[group] { return cached }
            let type = PlaylistParser.classifyGroup(group)
            groupTypeCache[group] = type
            return type
        }

        private func addWarning(_ text: UiText) {
            if warnings.count < 20 { warnings.append(text) }
        }

        func finish(bytes: Int64, onProgress: (Int) -> Void) -> Playlist {
            onProgress(channels.count)
            func sorted(_ map: [String: Int]) -> [GroupCount] {
                map.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                    .map { GroupCount(name: $0.key, count: $0.value) }
            }
            func ordered(_ order: [String], _ map: [String: Int]) -> [GroupCount] {
                order.map { GroupCount(name: $0, count: map[$0] ?? 0) }
            }
            return Playlist(
                channels: channels,
                groups: sorted(groupCounts),
                warnings: warnings,
                bytes: bytes,
                counts: counts,
                groupsByType: groupCountsByType.mapValues(sorted),
                folders: ordered(groupOrder, groupCounts),
                foldersByType: groupOrderByType.reduce(into: [:]) { result, item in
                    result[item.key] = ordered(item.value, groupCountsByType[item.key] ?? [:])
                },
                ungroupedByType: ungroupedByType,
                epgUrl: epgUrl
            )
        }
    }

    // MARK: - Line helpers

    /// Splits `-1 tvg-id="x",Name` at the first comma outside quotes.
    static func splitExtInf(_ input: String) -> (String, String) {
        var inQuotes = false
        var index = input.startIndex
        while index < input.endIndex {
            let c = input[index]
            if c == "\"" {
                inQuotes.toggle()
            } else if c == ",", !inQuotes {
                return (String(input[..<index]), String(input[input.index(after: index)...]))
            }
            index = input.index(after: index)
        }
        return (input, "")
    }

    /// `key="value"` and `key=value` attributes; keys are lowercased. A quoted
    /// value always wins over an unquoted one with the same key.
    static func parseAttributes(_ input: String) -> [String: String] {
        let bytes = Array(input.utf8)
        var quoted: [String: String] = [:]
        var unquoted: [String: String] = [:]
        func isKey(_ b: UInt8) -> Bool {
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F || b == 0x2D
        }
        func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 }
        var i = 0
        let n = bytes.count
        while i < n {
            guard isKey(bytes[i]) else { i += 1; continue }
            let keyStart = i
            while i < n, isKey(bytes[i]) { i += 1 }
            let keyEnd = i
            var j = i
            while j < n, isSpace(bytes[j]) { j += 1 }
            guard j < n, bytes[j] == 0x3D else { continue } // '='
            j += 1
            while j < n, isSpace(bytes[j]) { j += 1 }
            let key = String(decoding: bytes[keyStart..<keyEnd], as: UTF8.self).lowercased()
            if j < n, bytes[j] == 0x22 { // '"'
                let valueStart = j + 1
                var k = valueStart
                while k < n, bytes[k] != 0x22 { k += 1 }
                guard k < n else { i = j + 1; continue }
                quoted[key] = String(decoding: bytes[valueStart..<k], as: UTF8.self)
                i = k + 1
            } else {
                let valueStart = j
                var k = j
                while k < n, bytes[k] != 0x22, !isSpace(bytes[k]) { k += 1 }
                if k > valueStart {
                    unquoted[key] = String(decoding: bytes[valueStart..<k], as: UTF8.self)
                }
                i = max(k, keyEnd + 1)
            }
        }
        for (key, value) in unquoted where quoted[key] == nil {
            quoted[key] = value
        }
        return quoted
    }

    static func resolveUrl(_ raw: String, baseUrl: String?) -> String? {
        let lower = raw.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return raw }
        guard let baseUrl, !baseUrl.trimmed.isEmpty, let base = URL(string: baseUrl),
              let resolved = URL(string: raw, relativeTo: base)?.absoluteString
        else { return nil }
        let resolvedLower = resolved.lowercased()
        return (resolvedLower.hasPrefix("http://") || resolvedLower.hasPrefix("https://")) ? resolved : nil
    }

    static func favoriteKey(tvgId: String?, url: String) -> String {
        let id = tvgId?.trimmed.lowercased() ?? ""
        return id.isEmpty ? "url:\(url.javaHashHex)" : "tvg:\(id)"
    }
}

/// The same URL-hash favourite key the parser builds for a channel without
/// `tvg-id`, so an unmatched catalogue item and a later-matched channel agree.
func urlFavoriteKey(_ url: String) -> String { "url:\(url.javaHashHex)" }

extension String {
    /// The value itself when not blank (kept untrimmed, like Kotlin's
    /// `takeIf { it.isNotBlank() }`), else nil.
    fileprivate var nonBlankKeep: String? {
        trimmingCharacters(in: .whitespaces).isEmpty ? nil : self
    }
}

// MARK: - Reading

/// Reads a file line by line through a fixed buffer. Handles `\n`, `\r\n` and
/// `\r`, and lines that span buffer boundaries.
final class LineReader {
    private let handle: FileHandle
    private var buffer = [UInt8]()
    private var position = 0
    private var eof = false
    private let chunkSize = 64 * 1024

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        buffer.reserveCapacity(chunkSize * 2)
    }

    func close() { try? handle.close() }

    /// The next line without its terminator, or nil at the end of the file.
    func nextLine() throws -> ArraySlice<UInt8>? {
        while true {
            var i = position
            while i < buffer.count {
                let b = buffer[i]
                if b == 0x0A || b == 0x0D {
                    // A `\r` at the very end of the buffer may be the first half
                    // of `\r\n`: read more before deciding.
                    if b == 0x0D, i + 1 == buffer.count, !eof { break }
                    let line = buffer[position..<i]
                    var next = i + 1
                    if b == 0x0D, next < buffer.count, buffer[next] == 0x0A { next += 1 }
                    position = next
                    return line
                }
                i += 1
            }
            if eof {
                if position < buffer.count {
                    let line = buffer[position..<buffer.count]
                    position = buffer.count
                    return line
                }
                return nil
            }
            // Compact and refill.
            if position > 0 {
                buffer.removeSubrange(0..<position)
                position = 0
            }
            let data = try handle.read(upToCount: chunkSize) ?? Data()
            if data.isEmpty {
                eof = true
            } else {
                buffer.append(contentsOf: data)
            }
        }
    }
}

enum Charset {
    struct DecodeFailure: Error {}

    static let probeBytes = 256 * 1024

    /// BOM > declared Content-Type charset > strict UTF-8 probe.
    static func decide(file: URL, contentType: String?) -> String.Encoding {
        let head = readPrefix(file, count: 4)
        if head.count >= 2, head[0] == 0xFF, head[1] == 0xFE { return .utf16LittleEndian }
        if head.count >= 2, head[0] == 0xFE, head[1] == 0xFF { return .utf16BigEndian }
        if head.count >= 3, head[0] == 0xEF, head[1] == 0xBB, head[2] == 0xBF { return .utf8 }
        if let declared = declaredCharset(contentType) {
            return declared
        }
        return isUtf8Prefix(file) ? .utf8 : .isoLatin1
    }

    static func declaredCharset(_ contentType: String?) -> String.Encoding? {
        guard let contentType, let range = contentType.range(of: "charset=", options: .caseInsensitive) else {
            return nil
        }
        var value = String(contentType[range.upperBound...])
        if let semicolon = value.firstIndex(of: ";") { value = String(value[..<semicolon]) }
        value = value.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).lowercased()
        if value.isEmpty { return nil }
        let cf = CFStringConvertIANACharSetNameToEncoding(value as CFString)
        if cf == kCFStringEncodingInvalidId { return .utf8 }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    /// Strictly decodes the first 256 KB. A multi-byte character cut at the
    /// window edge (up to 3 trailing bytes) is tolerated.
    static func isUtf8Prefix(_ file: URL) -> Bool {
        let prefix = readPrefix(file, count: probeBytes)
        if String(bytes: prefix, encoding: .utf8) != nil { return true }
        guard prefix.count == probeBytes else { return false }
        for cut in 1...3 where String(bytes: prefix.dropLast(cut), encoding: .utf8) != nil {
            return true
        }
        return false
    }

    static func readPrefix(_ file: URL, count: Int) -> [UInt8] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        return [UInt8]((try? handle.read(upToCount: count)) ?? Data())
    }

    /// A 200 HTML page is not a playlist: sniff the start of the file.
    static func looksLikeHtml(_ file: URL) -> Bool {
        var head = readPrefix(file, count: 256)
        if head.starts(with: [0xEF, 0xBB, 0xBF]) { head.removeFirst(3) }
        let text = String(decoding: head, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(64)
            .lowercased()
        return text.hasPrefix("<!doctype") || text.hasPrefix("<html")
    }
}
