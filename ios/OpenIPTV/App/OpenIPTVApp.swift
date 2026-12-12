import AVFoundation
import SwiftUI

@main
struct OpenIPTVApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    init() {
        #if DEBUG
        UITestSeed.applyIfRequested()
        #endif
        // Video playback: plays with the silent switch on and keeps AirPlay
        // going when the screen locks.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Theme.primary)
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    /// The animated splash covers the first moments of a cold start.
    @State private var showSplash = true

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            Group {
                if model.lists.isEmpty {
                    WelcomeView()
                } else {
                    PlaylistScreen()
                }
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .player(let channel): PlayerScreen(channel: channel)
                case .series(let card): SeriesDetailView(card: card)
                case .favorites: FavoritesView()
                }
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .overlay {
            if showSplash {
                SplashView()
                    .transition(.opacity)
                    .task {
                        try? await Task.sleep(for: .seconds(UIAccessibility.isReduceMotionEnabled ? 0.6 : 1.9))
                        withAnimation(.easeInOut(duration: 0.45)) { showSplash = false }
                    }
            }
        }
        #if DEBUG
        // Simulator smoke test: `-autoplayIndex N` opens the Nth visible channel
        // once the list has loaded (no UI automation needed). Debug builds only.
        .onChange(of: model.visibleChannels.count) { _, count in
            let args = ProcessInfo.processInfo.arguments
            guard let flag = args.firstIndex(of: "-autoplayIndex"), flag + 1 < args.count,
                  let index = Int(args[flag + 1]), index < count, model.path.isEmpty else { return }
            model.path.append(.player(model.visibleChannels[index]))
        }
        #endif
    }
}

/// First launch: the app ships empty and says so.
struct WelcomeView: View {
    @State private var showForm = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image("LogoMark")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
            Text("Open IPTV").font(.largeTitle.weight(.bold))
            Text(L("tagline")).font(.title3).foregroundStyle(Theme.onSurfaceVariant)
            Text(L("ios_lists_empty"))
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.onSurfaceVariant)
                .frame(maxWidth: 420)
            Button {
                showForm = true
            } label: {
                Label(L("add_list"), systemImage: "plus")
                    .font(.headline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(Theme.onPrimary)
            Spacer()
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
        .sheet(isPresented: $showForm) {
            ListFormView(existing: nil)
        }
    }
}

#if DEBUG
/// UI tests start the app with `-uiTestList <url>`: that list becomes the only
/// one, so a test never depends on what the simulator stored before. Debug only.
enum UITestSeed {
    static func applyIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "-uiTestList"), flag + 1 < args.count else { return }
        let settings = SettingsStore()
        settings.saveLists([PlaylistConfig(id: "uitest", name: "UI test", kind: .url, url: args[flag + 1])])
        settings.activeListId = "uitest"
    }
}
#endif
