import Foundation

/// Tolerant parsing of the catalogue metadata an Xtream panel sends. Every
/// function is pure (the clock is a parameter) and degrades a bad value to
/// "unknown" (0) instead of throwing. Port of `CatalogValues.kt`.

/// Version of the persisted catalogue shape (see `VodCatalog.schemaVersion`).
let catalogSchemaVersion = 1

private let secondsPerDay: Int64 = 86_400
private let msThreshold: Int64 = 100_000_000_000
private let minEpochSeconds: Int64 = 100_000_000
private let futureSlackSeconds: Int64 = 2 * secondsPerDay
private let minYear = 1900

private let placeholders: Set<String> = ["", "0", "n/a", "na", "null", "none", "-", "undefined", "nan", "false"]

/// Trimmed text, or nil for a placeholder meaning "no value".
private func usable(_ raw: String?) -> String? {
    guard let text = raw?.trimmed else { return nil }
    if placeholders.contains(text.lowercased()) { return nil }
    if text.hasPrefix("0000-00-00") || text.hasPrefix("0000/00/00") { return nil }
    return text
}

private func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
    let q = a / b
    return (a % b != 0 && ((a < 0) != (b < 0))) ? q - 1 : q
}

func currentYearUtc(_ nowEpochSec: Int64 = Int64(Date().timeIntervalSince1970)) -> Int {
    civilFromDays(floorDiv(nowEpochSec, secondsPerDay)).0
}

/// Days since 1970-01-01 of a proleptic Gregorian date (Hinnant).
func daysFromCivil(_ y: Int, _ m: Int, _ d: Int) -> Int64 {
    let year = m <= 2 ? y - 1 : y
    let era = (year >= 0 ? year : year - 399) / 400
    let yoe = year - era * 400
    let mp = m > 2 ? m - 3 : m + 9
    let doy = (153 * mp + 2) / 5 + d - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return Int64(era) * 146_097 + Int64(doe) - 719_468
}

func civilFromDays(_ days: Int64) -> (Int, Int, Int) {
    let z = days + 719_468
    let era = floorDiv(z, 146_097)
    let doe = Int(z - era * 146_097)
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
    let y = Int64(yoe) + era * 400
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let d = doy - (153 * mp + 2) / 5 + 1
    let m = mp < 10 ? mp + 3 : mp - 9
    return (Int(m <= 2 ? y + 1 : y), m, d)
}

struct ParsedDate {
    let year: Int
    let month: Int
    let day: Int
    let secondsOfDay: Int
    var hasDay: Bool { (1...12).contains(month) && (1...31).contains(day) }
}

private let timePattern = "(?:[T ](\\d{1,2}):(\\d{2})(?::(\\d{2}))?(?:\\.\\d+)?\\s*(?:Z|[+-]\\d{2}:?\\d{2})?)?"
private let ymdRx = Rx("^(\\d{4})[-/.](\\d{1,2})[-/.](\\d{1,2})\(timePattern)$")
private let abyRx = Rx("^(\\d{1,2})[-/.](\\d{1,2})[-/.](\\d{4})\(timePattern)$")
private let yearOnlyRx = Rx("^\\d{4}$")
private let yearInTextRx = Rx("(?<!\\d)(19|20)\\d{2}(?!\\d)")

private func timeOfDay(_ h: String?, _ m: String?, _ s: String?) -> Int {
    guard let hh = h.flatMap({ Int($0) }) else { return 0 }
    let mm = m.flatMap { Int($0) } ?? 0
    let ss = s.flatMap { Int($0) } ?? 0
    return (0...23).contains(hh) && (0...59).contains(mm) && (0...60).contains(ss) ? hh * 3600 + mm * 60 + ss : 0
}

func parseDateText(_ text: String, dayFirst: Bool? = nil) -> ParsedDate? {
    if let g = ymdRx.matchEntire(text) {
        let y = Int(g[1]!)!, mo = Int(g[2]!)!, d = Int(g[3]!)!
        let sod = timeOfDay(g[4], g[5], g[6])
        return (1...12).contains(mo) && (1...31).contains(d)
            ? ParsedDate(year: y, month: mo, day: d, secondsOfDay: sod)
            : ParsedDate(year: y, month: 0, day: 0, secondsOfDay: 0)
    }
    if let g = abyRx.matchEntire(text) {
        let a = Int(g[1]!)!, b = Int(g[2]!)!, y = Int(g[3]!)!
        let sod = timeOfDay(g[4], g[5], g[6])
        if a > 12, (1...12).contains(b), a <= 31 { return ParsedDate(year: y, month: b, day: a, secondsOfDay: sod) }
        if b > 12, (1...12).contains(a), b <= 31 { return ParsedDate(year: y, month: a, day: b, secondsOfDay: sod) }
        if dayFirst == true, (1...12).contains(a), (1...12).contains(b) { return ParsedDate(year: y, month: b, day: a, secondsOfDay: sod) }
        if dayFirst == false, (1...12).contains(a), (1...12).contains(b) { return ParsedDate(year: y, month: a, day: b, secondsOfDay: sod) }
        return ParsedDate(year: y, month: 0, day: 0, secondsOfDay: 0)
    }
    if yearOnlyRx.contains(text) { return ParsedDate(year: Int(text)!, month: 0, day: 0, secondsOfDay: 0) }
    if let g = yearInTextRx.firstMatch(text), let whole = g[0], let year = Int(whole) {
        return ParsedDate(year: year, month: 0, day: 0, secondsOfDay: 0)
    }
    return nil
}

/// Digits of a numeric value (`"1700000000"`, `"1700000000.0"`), or nil.
private func integerText(_ text: String) -> String? {
    let parts = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
    let whole = parts.first.map(String.init) ?? ""
    let fraction = parts.count > 1 ? String(parts[1]) : ""
    guard !whole.isEmpty, whole.allSatisfy(\.isASCIIDigit), fraction.allSatisfy(\.isASCIIDigit) else { return nil }
    return whole
}

private let numericDateRx = Rx("^(\\d{1,2})[-/.](\\d{1,2})[-/.]\\d{4}")

/// Infers the order of `a/b/YYYY` dates once for a whole field.
func detectDayFirst<S: Sequence>(_ samples: S) -> Bool? where S.Element == String? {
    var dayFirst = false
    var monthFirst = false
    for raw in samples {
        guard let text = raw?.trimmed, let g = numericDateRx.firstMatch(text),
              let a = Int(g[1] ?? ""), let b = Int(g[2] ?? "") else { continue }
        if a > 12 && b <= 12 { dayFirst = true }
        if b > 12 && a <= 12 { monthFirst = true }
        if dayFirst && monthFirst { return nil }
    }
    return dayFirst ? true : (monthFirst ? false : nil)
}

/// An `added` value as epoch seconds; 0 means unknown.
func parseEpochSeconds(_ raw: String?, nowEpochSec: Int64, dayFirst: Bool? = nil) -> Int64 {
    guard let text = usable(raw) else { return 0 }
    let seconds: Int64
    if let digits = integerText(text) {
        if digits.count == 8 {
            let chars = Array(digits)
            let y = Int(String(chars[0..<4]))!, mo = Int(String(chars[4..<6]))!, d = Int(String(chars[6..<8]))!
            guard (minYear...2200).contains(y), (1...12).contains(mo), (1...31).contains(d) else { return 0 }
            seconds = daysFromCivil(y, mo, d) * secondsPerDay
        } else {
            guard let value = Int64(digits) else { return 0 }
            let s = value > msThreshold ? value / 1000 : value
            if s < minEpochSeconds { return 0 }
            seconds = s
        }
    } else {
        guard let date = parseDateText(text, dayFirst: dayFirst), date.hasDay, date.year >= 1970 else { return 0 }
        seconds = daysFromCivil(date.year, date.month, date.day) * secondsPerDay + Int64(date.secondsOfDay)
    }
    return seconds > nowEpochSec + futureSlackSeconds ? 0 : seconds
}

/// A release date as `yyyymmdd`, `yyyymm00` or `yyyy0000`; 0 means unknown.
func parseReleaseKey(_ raw: String?, currentYear: Int) -> Int {
    guard let text = usable(raw) else { return 0 }
    var key = 0
    if let digits = integerText(text) {
        if digits.count == 4 {
            key = Int(digits)! * 10_000
        } else if digits.count == 8 {
            let chars = Array(digits)
            let y = Int(String(chars[0..<4]))!, mo = Int(String(chars[4..<6]))!, d = Int(String(chars[6..<8]))!
            key = (1...12).contains(mo) && (1...31).contains(d) ? y * 10_000 + mo * 100 + d : y * 10_000
        } else {
            guard let value = Int64(digits) else { return 0 }
            let s = value > msThreshold ? value / 1000 : value
            if s < minEpochSeconds { return 0 }
            let (y, m, d) = civilFromDays(floorDiv(s, secondsPerDay))
            key = y * 10_000 + m * 100 + d
        }
    } else {
        guard let date = parseDateText(text) else { return 0 }
        key = date.hasDay ? date.year * 10_000 + date.month * 100 + date.day : date.year * 10_000
    }
    let year = key / 10_000
    return (minYear...(currentYear + 1)).contains(year) ? key : 0
}

func firstReleaseKey(_ raws: [String?], currentYear: Int) -> Int {
    for raw in raws {
        let key = parseReleaseKey(raw, currentYear: currentYear)
        if key != 0 { return key }
    }
    return 0
}

func releaseYear(_ key: Int) -> Int { key / 10_000 }

/// A rating written as text (`"7.4"`, `"7,4"`); 0.0 means unknown.
func parseRatingText(_ raw: String?) -> Double {
    guard let text = usable(raw), let value = Double(text.replacingOccurrences(of: ",", with: ".")),
          value.isFinite else { return 0 }
    return value
}

/// A 0-10 rating; 0.0 means unknown. `rating_5based` in (0, 5] wins; a
/// `rating` in (10, 100] is a percentage.
func normalizeRating10(_ rating: Double, _ rating5Based: String?) -> Double {
    let five = parseRatingText(rating5Based)
    if five > 0, five <= 5 { return five * 2 }
    if !rating.isFinite || rating <= 0 || rating > 100 { return 0 }
    return rating > 10 ? rating / 10 : rating
}

private let firstNumberRx = Rx("\\d+")

/// Episode runtime in minutes; values above 300 are seconds. 0 means unknown.
func parseRuntimeMinutes(_ raw: String?) -> Int {
    guard let text = usable(raw) else { return 0 }
    if text.contains(":") { return parseDurationSeconds(nil, text) / 60 }
    guard let match = firstNumberRx.firstMatch(text)?[0], let n = Int64(match) else { return 0 }
    let minutes = n > 300 ? n / 60 : n
    return (1...10_000).contains(minutes) ? Int(minutes) : 0
}

/// A movie duration in seconds from `duration_secs` or `duration`.
func parseDurationSeconds(_ durationSecs: String?, _ duration: String?) -> Int {
    if let text = usable(durationSecs), let digits = integerText(text), let value = Int64(digits), value > 0 {
        return Int(min(value, 1_000_000))
    }
    guard let text = usable(duration) else { return 0 }
    if text.contains(":") {
        var parts: [Int] = []
        for piece in text.split(separator: ":", omittingEmptySubsequences: false) {
            guard let value = Int(piece.trimmingCharacters(in: .whitespaces)) else { return 0 }
            parts.append(value)
        }
        let seconds: Int
        switch parts.count {
        case 3: seconds = parts[0] * 3600 + parts[1] * 60 + parts[2]
        case 2: seconds = parts[0] * 60 + parts[1]
        default: seconds = 0
        }
        return min(max(seconds, 0), 1_000_000)
    }
    guard let digits = integerText(text), let n = Int64(digits) else { return 0 }
    let seconds = n > 300 ? n : n * 60
    return Int(min(max(seconds, 0), 1_000_000))
}

extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
