import SwiftUI

/// The Android app's dark palette (`ui/theme/Theme.kt`).
enum Theme {
    static let primary = Color(hex: 0x5EEAD4)
    static let onPrimary = Color(hex: 0x042F2E)
    static let primaryContainer = Color(hex: 0x115E59)
    static let secondary = Color(hex: 0xA78BFA)
    static let tertiary = Color(hex: 0xF472B6)
    static let background = Color(hex: 0x070B12)
    static let surface = Color(hex: 0x0D1420)
    static let surfaceHigh = Color(hex: 0x16202F)
    static let surfaceHighest = Color(hex: 0x1E2A3B)
    static let onSurface = Color(hex: 0xF1F5F9)
    static let onSurfaceVariant = Color(hex: 0x94A3B8)
    static let outline = Color(hex: 0x334155)
    static let error = Color(hex: 0xF87171)
    static let errorContainer = Color(hex: 0x5B1A1A)
    static let onErrorContainer = Color(hex: 0xFECACA)

    /// Fallback avatar colours for channels without a logo.
    static let avatarColors: [Color] = [
        Color(hex: 0x115E59), Color(hex: 0x4C1D95), Color(hex: 0x831843),
        Color(hex: 0x1E3A8A), Color(hex: 0x7C2D12), Color(hex: 0x14532D)
    ]
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

/// A small rounded label (quality tag, kind badge).
struct Badge: View {
    let text: String
    var color: Color = Theme.onSurfaceVariant

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// A one-line notice above the content (warnings, degradations, hints).
struct NoticeBanner: View {
    let text: String
    var systemImage = "info.circle"
    var tint: Color = Theme.secondary
    var actionTitle: String?
    var action: (() -> Void)?
    var onClose: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage).foregroundStyle(tint)
            Text(text).font(.footnote).foregroundStyle(Theme.onSurface)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle, let action {
                Button(actionTitle, action: action).font(.footnote.weight(.semibold))
            }
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.footnote)
                }
                .foregroundStyle(Theme.onSurfaceVariant)
                .accessibilityLabel(L("tv_strip_close"))
            }
        }
        .padding(10)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// A selectable capsule in the controls row.
struct ChipLabel: View {
    let text: String
    var systemImage: String?
    var selected = false
    var trailingClose = false

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).font(.caption) }
            Text(text).lineLimit(1)
            if trailingClose { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .foregroundStyle(selected ? Theme.onPrimary : Theme.onSurface)
        .background(selected ? Theme.primary : Theme.surfaceHighest, in: Capsule())
    }
}
