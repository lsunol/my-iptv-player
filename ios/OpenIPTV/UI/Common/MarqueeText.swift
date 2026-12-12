import SwiftUI

/// One line of text that scrolls sideways when it does not fit, like a TV
/// ticker: it waits, scrolls one full length, and starts again seamlessly
/// (two copies follow each other). Text that fits, and Reduce Motion, keep
/// it still and truncated. The offset is a pure function of the clock, so
/// rows that are recycled or re-laid out never inherit a stale animation,
/// and only rows whose text overflows redraw while they are on screen.
struct MarqueeText: View {
    let text: String
    var font: Font = .caption
    var color: Color = Theme.onSurfaceVariant
    /// What VoiceOver reads, when it should differ from the visible text.
    var accessibilityText: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0
    @State private var startedAt = Date()

    private let gap: CGFloat = 40
    /// Points per second.
    private let speed: CGFloat = 32
    /// Still time at the start of every lap, in seconds.
    private let pause: Double = 1.5

    private var scrolls: Bool { !reduceMotion && boxWidth > 0 && textWidth > boxWidth + 1 }

    var body: some View {
        label
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
            .overlay(alignment: .leading) {
                if scrolls {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                        HStack(spacing: gap) { label; label }
                            .fixedSize()
                            .offset(x: offset(at: context.date))
                            .frame(width: boxWidth, alignment: .leading)
                            .clipped()
                            .mask(fade)
                    }
                } else {
                    label.lineLimit(1).truncationMode(.tail)
                }
            }
            .background(alignment: .leading) {
                // Natural width of the whole text, measured off screen.
                label.fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            }
            .onChange(of: text) { startedAt = Date() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText ?? text)
    }

    private func offset(at date: Date) -> CGFloat {
        let lap = Double(textWidth + gap)
        let period = pause + lap / Double(speed)
        let t = date.timeIntervalSince(startedAt).truncatingRemainder(dividingBy: period)
        return t < pause ? 0 : -CGFloat((t - pause) * Double(speed))
    }

    private var label: some View {
        Text(text).font(font).foregroundStyle(color)
    }

    /// Soft edges while scrolling so the text does not end in a hard cut.
    private var fade: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 8)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 16)
        }
    }
}
