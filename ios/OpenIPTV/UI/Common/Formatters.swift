import Foundation

enum Formatters {
    private static let integer: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter
    }()

    private static let oneDecimal: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        return formatter
    }()

    static func number(_ value: Int) -> String {
        integer.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func bytes(_ value: Int64) -> String {
        if value >= 1_000_000 {
            return L("size_mb", oneDecimal.string(from: NSNumber(value: Double(value) / 1_000_000)) ?? "")
        }
        return L("size_kb", oneDecimal.string(from: NSNumber(value: Double(value) / 1_000)) ?? "")
    }

    /// `7.0` reads `7`, `7.45` reads `7.5` with the locale's separator.
    static func rating(_ value: Double) -> String {
        let tenths = Int((value * 10).rounded())
        if tenths % 10 == 0 { return String(tenths / 10) }
        return oneDecimal.string(from: NSNumber(value: Double(tenths) / 10)) ?? String(value)
    }

    static func duration(_ seconds: Int) -> String {
        let minutes = (seconds + 30) / 60
        let hours = minutes / 60
        return hours > 0 ? L("duration_hours_minutes", hours, minutes % 60) : L("duration_minutes", minutes)
    }

    /// "today · 18:33", "yesterday · 09:10" or a short date and time.
    static func updated(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return L("updated_when_today", time) }
        if calendar.isDateInYesterday(date) { return L("updated_when_yesterday", time) }
        let day = date.formatted(.dateTime.day().month(.abbreviated))
        return "\(day) · \(time)"
    }

    static func shortDay(epochSeconds: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(epochSeconds)).formatted(date: .abbreviated, time: .omitted)
    }

    static func loading(_ phase: LoadPhase) -> String {
        switch phase {
        case .idle: return ""
        case .openingCache: return L("loading_cache")
        case .downloading(let progress):
            let entries = number(progress.parsedEntries)
            if progress.totalBytes > 0 {
                return L("loading_download_progress", bytes(progress.bytesRead), bytes(progress.totalBytes), entries)
            }
            return L("loading_download_progress_unknown", bytes(progress.bytesRead), entries)
        }
    }

    static func fraction(_ phase: LoadPhase) -> Double? {
        if case .downloading(let progress) = phase, progress.totalBytes > 0 {
            return min(1, Double(progress.bytesRead) / Double(progress.totalBytes))
        }
        return nil
    }
}
