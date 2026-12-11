import Foundation

// MARK: - Localization

/// Resolves a key of `Localizable.xcstrings`. Keys are the Android resource
/// names (the catalogue is generated from `strings.xml`, see
/// `ios/scripts/gen_strings.py`), so both apps say the same thing.
func L(_ key: String, _ args: CVarArg...) -> String {
    let format = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    if args.isEmpty { return format }
    return String(format: format, locale: Locale.current, arguments: args)
}

/// One argument of a not-yet-resolved user-facing text.
enum UiArg: Hashable {
    case int(Int)
    case string(String)

    var cVarArg: CVarArg {
        switch self {
        case .int(let value): return value
        case .string(let value): return value
        }
    }
}

/// User-facing text that is not resolved yet: a catalogue key plus arguments.
/// The data and player layers return this, never literal text, exactly like
/// the Android `UiText`. Arguments must never carry a URL or a credential.
struct UiText: Hashable {
    let key: String
    let args: [UiArg]

    init(_ key: String, _ args: UiArg...) {
        self.key = key
        self.args = args
    }

    var resolved: String {
        let format = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
        if args.isEmpty { return format }
        return String(format: format, locale: Locale.current, arguments: args.map(\.cVarArg))
    }
}

// MARK: - Regex helper

/// Thin, precompiled `NSRegularExpression` wrapper. ICU syntax matches the
/// Java patterns of the Android app (`\p{M}`, look-behind, ...).
struct Rx {
    let re: NSRegularExpression

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        // Patterns are compile-time constants: a failure is a programming error.
        re = try! NSRegularExpression(pattern: pattern, options: options)
    }

    /// The groups of the first match (index 0 = whole match), nil when none.
    func firstMatch(_ text: String) -> [String?]? {
        let ns = text as NSString
        guard let match = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return (0..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : ns.substring(with: range)
        }
    }

    /// The groups when the WHOLE text matches (Kotlin's `matchEntire`).
    func matchEntire(_ text: String) -> [String?]? {
        let ns = text as NSString
        guard let match = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.range.location == 0, match.range.length == ns.length
        else { return nil }
        return (0..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : ns.substring(with: range)
        }
    }

    func contains(_ text: String) -> Bool {
        re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    func replace(_ text: String, with template: String) -> String {
        re.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: template
        )
    }
}

// MARK: - Java compatibility

extension String {
    /// `java.lang.String.hashCode()`: the favourite and row keys of the Android
    /// app are built from it, so a key computed here equals the Android one.
    var javaHashCode: Int32 {
        var hash: Int32 = 0
        for unit in utf16 {
            hash = 31 &* hash &+ Int32(unit)
        }
        return hash
    }

    /// `Integer.toHexString(hashCode())`.
    var javaHashHex: String {
        String(UInt32(bitPattern: javaHashCode), radix: 16)
    }
}

extension StringProtocol {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    /// nil when the string is empty after trimming.
    var nonBlank: String? {
        let value = trimmed
        return value.isEmpty ? nil : value
    }
}

// MARK: - URL redaction

/// Host (and port) only: never a path, query or userinfo. Xtream URLs embed the
/// credentials in the path and query, so this is the only form that may reach a
/// log or an error message (AGENTS.md, "Security and privacy rules").
func redactUrl(_ url: String) -> String {
    guard let components = URLComponents(string: url), let host = components.host else {
        return "<url>"
    }
    if let port = components.port { return "\(host):\(port)" }
    return host
}
