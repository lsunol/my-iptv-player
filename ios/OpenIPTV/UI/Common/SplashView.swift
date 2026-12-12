import SwiftUI

/// The animated welcome shown on a cold start, right after the system launch
/// screen (same background, so there is no flash): the mark springs in while
/// signal rings spread out from it, then the name fades in. Reduce Motion gets
/// the still mark and name.
struct SplashView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var markIn = false
    @State private var wave = false
    @State private var nameIn = false

    private let markSize: CGFloat = 132

    /// Glow and signal rings, centred on the mark (not on the whole stack).
    private var halo: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Theme.primary.opacity(0.28), .clear],
                                     center: .center, startRadius: 0, endRadius: 190))
                .frame(width: 380, height: 380)
                .scaleEffect(markIn ? 1 : 0.4)
                .opacity(markIn ? 1 : 0)
            if !reduceMotion {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .stroke(Theme.primary.opacity(0.55), lineWidth: 2)
                        .frame(width: markSize, height: markSize)
                        .scaleEffect(wave ? 3.2 : 0.8)
                        .opacity(wave ? 0 : 0.9)
                        .animation(.easeOut(duration: 1.5).delay(0.35 + Double(index) * 0.28), value: wave)
                }
            }
        }
        .allowsHitTesting(false)
    }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 22) {
                Image("LogoMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: markSize, height: markSize)
                    .scaleEffect(markIn ? 1 : 0.55)
                    .opacity(markIn ? 1 : 0)
                    .background { halo }
                Text("Open IPTV")
                    .font(.system(.title, design: .rounded).weight(.bold))
                    .tracking(nameIn ? 3 : 10)
                    .foregroundStyle(Theme.onSurface)
                    .opacity(nameIn ? 1 : 0)
            }
        }
        .accessibilityHidden(true)
        .onAppear {
            if reduceMotion {
                markIn = true
                nameIn = true
                return
            }
            withAnimation(.spring(response: 0.7, dampingFraction: 0.62)) { markIn = true }
            wave = true
            withAnimation(.easeOut(duration: 0.8).delay(0.5)) { nameIn = true }
        }
    }
}
