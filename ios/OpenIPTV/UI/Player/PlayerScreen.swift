import AVKit
import OSLog
import SwiftUI

private let log = Logger(subsystem: "dev.lluissunol.iptv", category: "player")

/// Orientation lock read by the app delegate. The player locks landscape in
/// fullscreen and portrait right after leaving it (like the Android app,
/// which restores portrait); leaving the player unlocks every orientation.
enum OrientationLock {
    static var mask: UIInterfaceOrientationMask = .allButUpsideDown

    static func set(_ mask: UIInterfaceOrientationMask, rotateTo target: UIInterfaceOrientationMask? = nil) {
        self.mask = mask
        guard UIDevice.current.userInterfaceIdiom == .phone,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        if let target {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { _ in }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : OrientationLock.mask
    }
}

struct PlayerScreen: View {
    let channel: Channel

    @Environment(AppModel.self) private var model
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var playback = PlayerModel()
    @State private var fullscreen = false
    /// Fullscreen buttons (exit, mute): hidden until a tap, then they fade.
    @State private var controlsVisible = false
    @State private var hideTask: Task<Void, Never>?

    /// On an iPhone, turning it sideways is fullscreen too.
    private var isFullscreen: Bool {
        fullscreen || (UIDevice.current.userInterfaceIdiom == .phone && verticalSizeClass == .compact)
    }

    /// iPhone/iPad app running on a Mac: the window keeps its toolbar in
    /// fullscreen (so Back stays reachable) and the app's exit button is
    /// always offered, since AVKit's own fullscreen button is not reliable there.
    private var onMac: Bool { ProcessInfo.processInfo.isiOSAppOnMac }

    var body: some View {
        // One layout for both modes: the video view keeps its identity and
        // only its frame changes. Swapping layouts rebuilt the player surface,
        // and a live channel stays black until its next keyframe.
        GeometryReader { geo in
            VStack(spacing: 0) {
                video
                    .frame(width: geo.size.width,
                           height: isFullscreen ? geo.size.height : min(geo.size.width * 9 / 16, geo.size.height * 0.62))
                if !isFullscreen { details }
            }
        }
        .ignoresSafeArea(edges: isFullscreen ? .all : [])
        .overlay(alignment: .topLeading) {
            // AVKit's own controls already carry exit and mute (the full-screen
            // button is routed to ours); only the VLC engine needs the app's.
            if isFullscreen, playback.engine == .vlc || onMac, controlsVisible || UIAccessibility.isVoiceOverRunning {
                fullscreenControls.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: controlsVisible)
        // A tap anywhere on the picture brings the buttons back for a moment.
        .simultaneousGesture(TapGesture().onEnded { if isFullscreen { showControls() } })
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(displayName(channel.name))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isFullscreen && !onMac ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(isFullscreen)
        .persistentSystemOverlays(isFullscreen ? .hidden : .automatic)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                muteButton
                Button { enterFullscreen() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .accessibilityLabel(L("fullscreen"))
                    .accessibilityIdentifier("player.fullscreen")
            }
        }
        .onAppear {
            model.noteWatched(channel)
            model.channelAnchor = channel.id
            playback.onMutedChange = { muted in
                if model.muted != muted { model.muted = muted }
            }
            playback.start(url: channel.url, title: displayName(channel.name),
                           isLive: channel.sourceType != .movie && channel.sourceType != .series,
                           muted: model.muted)
            #if DEBUG
            // Test hook: `-autoFullscreen YES` enters fullscreen after 6 s.
            if UserDefaults.standard.bool(forKey: "autoFullscreen") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    enterFullscreen()
                }
            }
            #endif
        }
        .onDisappear {
            hideTask?.cancel()
            playback.stop()
            OrientationLock.set(.allButUpsideDown)
        }
        .onChange(of: model.muted) { _, muted in playback.setMuted(muted) }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                // PiP only exists for AVPlayer: say which engine was playing.
                log.info("background while playing: engine=\(String(describing: playback.engine), privacy: .public)")
                playback.enterBackground()
            case .active:
                playback.enterForeground()
            default:
                break
            }
        }
        .task(id: "\(channel.id)@\(model.guide.clock.timeIntervalSince1970)") {
            await model.guide.load(for: channel)
        }
    }

    // MARK: Video

    private var video: some View {
        ZStack {
            Color.black
            switch playback.engine {
            case .native:
                VideoPlayerView(player: playback.player, onFullscreen: { isFullscreen ? exitFullscreen() : enterFullscreen() })
            case .vlc:
                if PlayerModel.vlcTapActive {
                    VLCPictureView(sink: PlayerModel.vlcPicture)
                } else {
                    VLCVideoView(view: playback.vlcView)
                }
                if playback.state == .playing {
                    VLCControls(playback: playback)
                }
            }
            switch playback.state {
            case .loading:
                busyIndicator
            case .playing where playback.isBuffering:
                busyIndicator
            case .failed(let message):
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle).foregroundStyle(Theme.error)
                    Text(message.resolved)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .frame(maxWidth: 460)
                    Button(L("retry")) { playback.retry() }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(Theme.onPrimary)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black.opacity(0.8))
            default:
                EmptyView()
            }
        }
        .overlay(alignment: .bottomLeading) {
            // While AirPlay plays, the TV's volume applies: no muted badge.
            if model.muted, !playback.isExternal {
                Label(L("player_muted"), systemImage: "speaker.slash.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(12)
                    .padding(.bottom, isFullscreen ? 56 : 44)
                    .allowsHitTesting(false)
            }
        }
    }

    private var busyIndicator: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large).tint(.white)
            if playback.isReconnecting {
                Text(L("ios_player_reconnecting"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.6), in: Capsule())
            }
        }
        .allowsHitTesting(false)
    }

    private var fullscreenControls: some View {
        HStack(spacing: 12) {
            Button {
                exitFullscreen()
            } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.55), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1))
            }
            .accessibilityLabel(L("exit_fullscreen"))
            .accessibilityIdentifier("player.exitFullscreen")
            muteButton
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.55), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.3), lineWidth: 1))
        }
        .padding(16)
    }

    private var muteButton: some View {
        Button {
            model.muted.toggle()
        } label: {
            Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        }
        .accessibilityLabel(model.muted ? L("unmute") : L("mute"))
    }

    // MARK: Details

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    ChannelLogo(name: channel.name, url: channel.logoUrl, size: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayName(channel.name)).font(.title3.weight(.semibold)).foregroundStyle(Theme.onSurface)
                        HStack(spacing: 6) {
                            if let tag = channel.qualityTag { Badge(text: tag, color: Theme.primary) }
                            if let group = channel.group {
                                Text(group).font(.footnote).foregroundStyle(Theme.onSurfaceVariant)
                            }
                        }
                    }
                    Spacer()
                    let favorite = model.isFavorite(channel.favoriteKey)
                    Button { model.toggleFavorite(channel.favoriteKey) } label: {
                        Image(systemName: favorite ? "star.fill" : "star")
                            .font(.title3)
                            .foregroundStyle(favorite ? .yellow : Theme.onSurfaceVariant)
                    }
                    .accessibilityLabel(favorite ? L("remove_favorite") : L("add_favorite"))
                }
                if let nowNext = model.guide.nowNext(for: channel) {
                    NowNextCard(nowNext: nowNext, clock: model.guide.clock)
                }
                if playback.isCompatibilityMode {
                    VStack(alignment: .leading, spacing: 6) {
                        Badge(text: L("ios_player_compat_badge"), color: Theme.primary)
                        Text(L("ios_player_compat_hint")).font(.footnote).foregroundStyle(Theme.onSurfaceVariant)
                    }
                } else {
                    // Picking a TV here while VLC plays a live channel moves
                    // it to AVPlayer, which sends the video over AirPlay.
                    HStack(spacing: 12) {
                        AirPlayButton()
                            .frame(width: 44, height: 44)
                            .background(Theme.surfaceHighest, in: Circle())
                        Text(L("ios_airplay_hint")).font(.footnote).foregroundStyle(Theme.onSurfaceVariant)
                    }
                }
            }
            .padding()
        }
        .background(Theme.background)
    }

    // MARK: Fullscreen

    private func showControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            controlsVisible = false
        }
    }

    private func enterFullscreen() {
        hideTask?.cancel()
        controlsVisible = false
        fullscreen = true
        OrientationLock.set(.landscape, rotateTo: .landscapeRight)
    }

    private func exitFullscreen() {
        hideTask?.cancel()
        controlsVisible = false
        fullscreen = false
        OrientationLock.set(.portrait, rotateTo: .portrait)
    }
}

/// What is on air and what comes next, under the channel title.
private struct NowNextCard: View {
    let nowNext: NowNext
    let clock: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let now = nowNext.now {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("ios_epg_on_now", EpgFormat.time(now.start), EpgFormat.time(now.end)))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.primary)
                    Text(now.title).font(.body.weight(.medium)).foregroundStyle(Theme.onSurface)
                    ProgressView(value: progress(now))
                        .tint(Theme.primary)
                }
            }
            if let next = nowNext.next {
                Text(L("ios_epg_next", EpgFormat.time(next.start), next.title))
                    .font(.footnote)
                    .foregroundStyle(Theme.onSurfaceVariant)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surfaceHighest.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(nowNext.accessibilityText)
    }

    private func progress(_ programme: EpgProgramme) -> Double {
        let total = programme.end.timeIntervalSince(programme.start)
        guard total > 0 else { return 0 }
        return min(1, max(0, clock.timeIntervalSince(programme.start) / total))
    }
}

/// AVKit's own controls: play/pause, scrubbing for VOD, AirPlay, volume.
///
/// AVKit's built-in full-screen button presents its own modal and fights the
/// app's fullscreen layout (the picture goes black until touched), so the
/// button is routed to the app's own fullscreen instead: `onFullscreen`.
/// The controller is the stock `AVPlayerViewController`: Apple does not
/// support subclassing it, and it is the one that hands the video to AirPlay.
struct VideoPlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    let onFullscreen: () -> Void

    func makeCoordinator() -> FullscreenButtonRouter { FullscreenButtonRouter() }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        // Picture in Picture (owner decision 2026-12-19): leaving the app while
        // a channel plays keeps it in a small floating window.
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.videoGravity = .resizeAspect
        controller.view.backgroundColor = .black
        context.coordinator.attach(to: controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
        context.coordinator.onFullscreen = onFullscreen
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: FullscreenButtonRouter) {
        coordinator.detach()
    }
}

/// Finds AVKit's full-screen button (its accessibility identifier is stable
/// across 16-26) inside the player's view and replaces its action with the
/// app's fullscreen. AVKit builds and rebuilds its controls lazily (and when
/// they fade back in), so the view is looked at again every 0.4 s.
final class FullscreenButtonRouter: NSObject, AVPlayerViewControllerDelegate {
    var onFullscreen: () -> Void = {}
    private weak var controller: AVPlayerViewController?
    private weak var routed: UIControl?
    private var poll: Timer?

    func attach(to controller: AVPlayerViewController) {
        self.controller = controller
        controller.delegate = self
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.route() }
    }

    // MARK: Picture in Picture

    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        log.info("pip: starting")
    }

    func playerViewController(_ playerViewController: AVPlayerViewController,
                              failedToStartPictureInPictureWithError error: Error) {
        let error = error as NSError
        log.info("pip: failed to start (\(error.domain, privacy: .public) \(error.code))")
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        log.info("pip: stopped")
    }

    /// Back from the floating window: the player screen is still there.
    func playerViewController(_ playerViewController: AVPlayerViewController,
                              restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }

    func detach() {
        poll?.invalidate()
        poll = nil
    }

    private func route() {
        guard let view = controller?.viewIfLoaded, view.window != nil,
              let button = Self.findButton(in: view), button !== routed else { return }
        routed = button
        button.removeTarget(nil, action: nil, for: .allEvents)
        button.addAction(UIAction { [weak self] _ in self?.onFullscreen() }, for: .touchUpInside)
    }

    private static func findButton(in view: UIView) -> UIControl? {
        if let control = view as? UIControl, control.accessibilityIdentifier == "Fullscreen Button" { return control }
        for sub in view.subviews { if let found = findButton(in: sub) { return found } }
        return nil
    }
}

/// Hosts the view VLC draws into. The view belongs to `PlayerModel`, so a
/// rebuilt container just adopts it again instead of creating a new surface.
struct VLCVideoView: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .black
        adopt(in: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        if view.superview !== container { adopt(in: container) }
    }

    private func adopt(in container: UIView) {
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(view)
    }
}

/// Minimal transport controls for the VLC engine (AVPlayer brings its own):
/// tap to show, play/pause, and a seek bar for movies and episodes.
struct VLCControls: View {
    let playback: PlayerModel
    @State private var visible = true
    @State private var scrubbing: Float?
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { visible ? hide() : show() }
            if visible {
                Button { playback.vlcTogglePause(); show() } label: {
                    Image(systemName: playback.vlcPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .accessibilityLabel(playback.vlcPaused ? L("play") : L("ios_pause"))
                if playback.vlcSeekable {
                    VStack {
                        Spacer()
                        HStack(spacing: 10) {
                            Text(playback.vlcElapsed).monospacedDigit()
                            Slider(value: Binding(
                                get: { scrubbing ?? playback.vlcPosition },
                                set: { scrubbing = $0 }
                            ), in: 0...1) { editing in
                                if !editing, let value = scrubbing {
                                    playback.vlcSeek(to: value)
                                    scrubbing = nil
                                }
                                show()
                            }
                            .tint(Theme.primary)
                            Text(playback.vlcRemaining).monospacedDigit()
                        }
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.5))
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: visible)
        .onAppear { show() }
        // Paused or finished: keep the play button on screen.
        .onChange(of: playback.vlcPaused) { _, paused in if paused { show() } }
        .onDisappear { hideTask?.cancel() }
    }

    private func show() {
        visible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, !playback.vlcPaused, scrubbing == nil else { return }
            visible = false
        }
    }

    private func hide() {
        hideTask?.cancel()
        visible = false
    }
}

/// The system AirPlay route picker.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.tintColor = UIColor(Theme.onSurface)
        view.activeTintColor = UIColor(Theme.primary)
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
