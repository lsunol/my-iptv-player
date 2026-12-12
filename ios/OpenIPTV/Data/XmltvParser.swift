import Foundation

/// Streaming reader for an XMLTV guide (the `url-tvg` of a plain M3U header).
///
/// `XMLParser` reads the file through an `InputStream` in chunks, so the
/// document never enters the heap. Only programmes of channels on screen
/// (matched by exact `tvg-id`) and inside a window from now are kept.
/// Compressed guides (`.xml.gz`) are refused: they are not supported yet.
final class XmltvParser: NSObject, XMLParserDelegate {
    /// Programmes starting later than this many seconds from now are dropped.
    static let window: TimeInterval = 12 * 3600
    /// Per channel: the programme on air plus the next few.
    static let perChannel = 8

    private let wanted: Set<String>
    private let now: Date
    private let formatWithZone: DateFormatter
    private let formatUtc: DateFormatter

    private var result: [String: [EpgProgramme]] = [:]
    // The programme being read (nil when it is not a channel we want).
    private var channel: String?
    private var start: Date?
    private var stop: Date?
    private var title: String?
    private var readingTitle = false
    private var titleText = ""

    private init(wanted: Set<String>, now: Date) {
        self.wanted = wanted
        self.now = now
        formatWithZone = Self.makeFormatter("yyyyMMddHHmmss Z")
        formatUtc = Self.makeFormatter("yyyyMMddHHmmss")
        formatUtc.timeZone = TimeZone(identifier: "UTC")
    }

    /// Reads [file] and returns the kept programmes by lowercased `tvg-id`.
    static func parse(file: URL, wanted: Set<String>, now: Date = Date()) throws -> [String: [EpgProgramme]] {
        let head = try FileHandle(forReadingFrom: file)
        let magic = try head.read(upToCount: 2) ?? Data()
        try head.close()
        if magic == Data([0x1f, 0x8b]) { throw PlaylistError.malformed }

        guard let stream = InputStream(url: file) else { throw PlaylistError.unknown }
        let parser = XMLParser(stream: stream)
        let delegate = XmltvParser(wanted: wanted, now: now)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            try Task.checkCancellation()
            throw PlaylistError.malformed
        }
        return delegate.result
    }

    /// The lookup key of a `tvg-id`: exact, but case and outer spaces do not count.
    static func key(_ tvgId: String) -> String { tvgId.trimmed.lowercased() }

    private static func makeFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = format
        return formatter
    }

    /// `20261212130000 +0100`, or without the offset (then UTC).
    private func time(_ raw: String?) -> Date? {
        guard let text = raw?.trimmed, text.count >= 14 else { return nil }
        return formatWithZone.date(from: text) ?? formatUtc.date(from: String(text.prefix(14)))
    }

    // MARK: XMLParserDelegate

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        // Checked per element: cancelling a refresh stops reading the file.
        if Task.isCancelled { parser.abortParsing(); return }
        switch elementName {
        case "programme":
            channel = attributeDict["channel"].map(Self.key).flatMap { wanted.contains($0) ? $0 : nil }
            start = time(attributeDict["start"])
            stop = time(attributeDict["stop"])
            title = nil
        case "title" where channel != nil && title == nil:
            readingTitle = true
            titleText = ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if readingTitle { titleText += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if readingTitle, let text = String(data: CDATABlock, encoding: .utf8) { titleText += text }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        switch elementName {
        case "title":
            if readingTitle {
                readingTitle = false
                title = titleText.trimmed.nonBlank
            }
        case "programme":
            defer { channel = nil }
            guard let channel, let start, let stop, let title, stop > start else { return }
            // Only what is still on air or coming up soon.
            guard stop > now, start < now.addingTimeInterval(Self.window) else { return }
            var list = result[channel, default: []]
            guard list.count < Self.perChannel else { return }
            list.append(EpgProgramme(title: title.replacingOccurrences(of: "\n", with: " "), start: start, end: stop))
            result[channel] = list
        default:
            break
        }
    }
}
