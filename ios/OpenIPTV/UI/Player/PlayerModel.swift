import AVFoundation
import AVKit
import MobileVLCKit
import Observation
import OSLog
import UIKit

/// Player log: engine, attempt, state and reason only. Never the URL.
private let log = Logger(subsystem: "dev.lluissunol.iptv", category: "player")

/// Which engine plays the current attempt. AVPlayer is preferred (hardware
/// HLS, native AirPlay, battery); VLC is the compatibility fallback for what
/// AVPlayer cannot decode: raw MPEG-TS, MKV/AVI, HEVC or MPEG-2 inside TS,
/// MP2 audio, and anything AVPlayer refuses.
enum PlaybackEngine: Equatable {
    case native
    case vlc
}

struct PlaybackAttempt: Equatable {
    let engine: PlaybackEngine
    let url: String
}

/// Owns the playback of one channel for the player screen. It survives
/// rotation (the screen's `@State` keeps it) and is stopped and released when
/// the screen goes away. Logs never carry the stream URL.
///
/// - Start-up: tries each `PlaybackAttempt` in order; any failure before the
///   first frame moves to the next one (AVPlayer, then VLC).
/// - Cuts: once a stream has played, a failure, an unexpected end of a live
///   stream, or a picture frozen for `stallLimit` seconds reconnects the same
///   source (backoff 1/2/4/6 s, up to 4 in a row; `healthyPlayback` seconds
///   of good playback after a reconnect refill them),
///   resuming VOD where it was. AVPlayer waiting for data gets the longer
///   `bufferingLimit`: it often recovers by itself, and reconnecting drops
///   the buffer it was filling.
@MainActor
@Observable
final class PlayerModel {
    enum State: Equatable {
        case idle
        case loading
        case playing
        case failed(UiText)
    }

    static let openTimeout: TimeInterval = 25
    /// VLC that has not received a single byte by then will not: the
    /// provider does not serve that format (raw TS is often disabled).
    static let vlcNoDataTimeout: TimeInterval = 8
    static let stallLimit: TimeInterval = 15
    /// AVPlayer waiting for data (`waitingToPlayAtSpecifiedRate`): it refills
    /// its own buffer, so it gets longer before a reconnect tears it down.
    static let bufferingLimit: TimeInterval = 30
    /// On AirPlay the TV plays: this device's clock only moves once the TV
    /// has started, which through the relay takes longer than `stallLimit`.
    static let tvStallLimit: TimeInterval = 90
    static let reconnectDelays: [UInt64] = [1, 2, 4, 6]
    /// A TV refused (401/403) while AirPlay sends: panels that allow one
    /// connection per account still count the phone's for a few seconds.
    static let tvRefusedDelays: [UInt64] = [3, 6, 10, 15]
    /// A reconnect that then plays this long worked: the budget refills.
    /// Providers that drop the stream on a fixed period (a token expiring
    /// every ~40 s) would otherwise exhaust it while every reconnect works.
    static let healthyPlayback: TimeInterval = 20

    let player = AVPlayer()
    /// VLC draws into this view. It outlives engine switches and layout
    /// changes, so going fullscreen never rebuilds the video surface.
    let vlcView: UIView = {
        let view = UIView()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        return view
    }()

    private(set) var state: State = .idle
    private(set) var engine: PlaybackEngine = .native
    private(set) var isExternal = false
    /// Played, then stalled: the picture is waiting for data.
    private(set) var isBuffering = false
    /// The stream dropped and the same source is being reopened.
    private(set) var isReconnecting = false
    private(set) var vlcPaused = false
    private(set) var vlcSeekable = false
    private(set) var vlcPosition: Float = 0
    private(set) var vlcElapsed = ""
    private(set) var vlcRemaining = ""
    /// VLC plays because AVPlayer could not (not because it was chosen first
    /// for a live channel): the screen shows the compatibility notice.
    private(set) var isCompatibilityMode = false
    var onMutedChange: ((Bool) -> Void)?

    @ObservationIgnored private var vlc: VLCMediaPlayer?
    /// VLC's video track while the app is in the background (switched off then).
    @ObservationIgnored private var vlcVideoTrackInBackground: Int32?
    @ObservationIgnored private let vlcEvents = VLCEvents()
    @ObservationIgnored private var attempts: [PlaybackAttempt] = []
    @ObservationIgnored private var attemptIndex = 0
    @ObservationIgnored private var title = ""
    @ObservationIgnored private var isLive = true
    @ObservationIgnored private var muted = false
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var errors: [UiText] = []
    /// Bumped on every (re)start so callbacks from an old item are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var reachedPlaying = false
    /// The attempt that last reached playing for this channel: when a
    /// fallback engine cannot open the stream, playback goes back to it.
    @ObservationIgnored private var playedIndex: Int?
    /// The no-video check runs once per attempt.
    @ObservationIgnored private var videoChecked = false
    @ObservationIgnored private var playingSince: Date?
    @ObservationIgnored private var reconnects = 0
    @ObservationIgnored private var resumeAt: Double?
    @ObservationIgnored private var attemptStarted = Date()
    @ObservationIgnored private var lastProgress = Date()
    @ObservationIgnored private var lastTime: Double = -1
    @ObservationIgnored private var vlcLengthMs: Double = 0
    @ObservationIgnored private var vlcFinished = false
    /// Decoded + displayed frames and played audio buffers: changes while
    /// VLC really plays, whatever its clock says.
    @ObservationIgnored private var vlcActivity = -1
    /// Own playback clock: VLC's time when it reports one, extrapolated by
    /// wall time otherwise (VLCKit's cached time can stay stale).
    @ObservationIgnored private var vlcClockBaseMs: Double = 0
    @ObservationIgnored private var vlcClockStart: Date?
    @ObservationIgnored private var vlcReportedMs: Double = -1
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    /// Serves the current live HLS item's playlists (see `HLSStabilizer`).
    /// The resource loader holds its delegate weakly: this keeps it alive.
    @ObservationIgnored private var stabilizer: HLSStabilizer?
    /// Serves the channel to the AirPlay TV from this device (see `AirPlayRelay`).
    @ObservationIgnored private var relay: AirPlayRelay?
    /// The provider playlist the relay serves, and the URL the TV gets for it:
    /// a reconnect of the same stream reuses both, so the TV keeps its address.
    @ObservationIgnored private var relayed: (playlist: URL, served: URL)?
    /// Provider host of the current channel: key for `ProviderQuirks` only,
    /// never logged.
    @ObservationIgnored private var host = ""
    /// The channel's URL: key for `ProviderQuirks.nativeNoVideo` only, in
    /// memory, never logged.
    @ObservationIgnored private var channelURL = ""

    init() {
        player.allowsExternalPlayback = true
        player.automaticallyWaitsToMinimizeStalling = true
        observations.append(player.observe(\.isMuted, options: [.new]) { [weak self] player, _ in
            let muted = player.isMuted
            Task { @MainActor in
                guard let self, self.engine == .native, self.muted != muted else { return }
                self.muted = muted
                self.onMutedChange?(muted)
            }
        })
        observations.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in
                guard let self, self.engine == .native, self.player.currentItem != nil else { return }
                if status == .playing { self.markPlaying() }
                self.isBuffering = self.reachedPlaying && status == .waitingToPlayAtSpecifiedRate
            }
        })
        observations.append(player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] player, _ in
            let active = player.isExternalPlaybackActive
            Task { @MainActor in self?.externalPlaybackChanged(active) }
        })
        // Picking an AirPlay TV while VLC plays moves the channel to
        // AVPlayer, which sends the video itself to the TV.
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.routeChanged() }
        }
        vlcEvents.onState = { [weak self] in self?.vlcStateChanged() }
        vlcEvents.onTime = { [weak self] in self?.vlcTimeChanged() }
    }

    // MARK: Public API

    func start(url: String, title: String, isLive: Bool, muted: Bool) {
        // An active playback session is what lets iOS offer Picture in Picture.
        // Off the main thread: activating can block the UI.
        DispatchQueue.global(qos: .userInitiated).async {
            try? AVAudioSession.sharedInstance().setActive(true)
        }
        self.title = title
        self.isLive = isLive
        self.muted = muted
        host = URL(string: url)?.host?.lowercased() ?? ""
        attempts = PlayerModel.reordered(PlayerModel.attempts(for: url),
                                         skipRawTS: ProviderQuirks.noRawTS.contains(host),
                                         avPlayerBreaksHLS: ProviderQuirks.avPlayerBreaksHLS.contains(host),
                                         vlcNoData: ProviderQuirks.vlcNoData.contains(host))
        channelURL = url
        // A channel whose video AVPlayer could not show starts on VLC.
        var vlcFirst = ProviderQuirks.nativeNoVideo.contains(url)
        #if DEBUG
        // Test hook: `-forceVLC YES` plays every channel on VLC first.
        if UserDefaults.standard.bool(forKey: "forceVLC") { vlcFirst = true }
        #endif
        if vlcFirst, attempts.contains(where: { $0.engine == .vlc }) {
            attempts = attempts.filter { $0.engine == .vlc } + attempts.filter { $0.engine == .native }
        }
        // Already on AirPlay: only AVPlayer can send the video to the TV.
        if sendsToTV, let native = attempts.firstIndex(where: { $0.engine == .native }), native > 0 {
            attempts.insert(attempts.remove(at: native), at: 0)
        }
        attemptIndex = 0
        playedIndex = nil
        errors = []
        reconnects = 0
        resumeAt = nil
        player.isMuted = muted
        startWatchdog()
        begin(reconnecting: false)
    }

    func retry() {
        attemptIndex = 0
        playedIndex = nil
        errors = []
        reconnects = 0
        startWatchdog()
        begin(reconnecting: false)
    }

    /// Stops and releases the stream (back, or leaving the screen).
    func stop() {
        watchdog?.cancel()
        watchdog = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        generation += 1
        teardownEngines()
        dropRelay()
        PlayerModel.vlcPicture.setAutomaticPictureInPicture(false)
        reachedPlaying = false
        isBuffering = false
        isReconnecting = false
        state = .idle
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Leaving the app with VLC playing. With its pictures on our own layer
    /// iOS floats them in Picture in Picture; nothing to do then. Otherwise
    /// (PiP off in Settings, or VLC drawing itself, which stops in the
    /// background and retries in a loop) the video track goes off and the
    /// channel goes on as sound; coming back reopens it.
    func enterBackground() {
        guard engine == .vlc, vlc != nil else { return }
        let delay: Double = PlayerModel.vlcTapActive ? 1.5 : 0
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.engine == .vlc, let vlc = self.vlc,
                  UIApplication.shared.applicationState == .background,
                  !PlayerModel.vlcPicture.isPictureInPictureActive,
                  vlc.currentVideoTrackIndex != -1 else { return }
            self.vlcVideoTrackInBackground = vlc.currentVideoTrackIndex
            vlc.currentVideoTrackIndex = -1
            log.info("background without picture in picture: vlc video off, sound on")
        }
    }

    /// Back in the app. VLC's video was off (no PiP): it reopens, since its
    /// video output does not come back by itself. Or PiP showed it: iOS may
    /// have dropped the hardware decoder meanwhile (-12903), and pictures stop
    /// with the sound going on; no new picture within a moment reopens too.
    /// Movies and episodes go on from where they were.
    func enterForeground() {
        guard engine == .vlc, state != .idle else {
            vlcVideoTrackInBackground = nil
            return
        }
        if vlcVideoTrackInBackground != nil {
            vlcVideoTrackInBackground = nil
            reopenVLC(reason: "video was off")
            return
        }
        guard PlayerModel.vlcTapActive else { return }
        let generation = self.generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.generation == generation, self.engine == .vlc, self.state == .playing,
                  !self.vlcPaused, PlayerModel.vlcPicture.secondsSinceLastPicture > 1.2 else { return }
            self.reopenVLC(reason: "no picture after coming back")
        }
    }

    private func reopenVLC(reason: String) {
        log.info("foreground: reopening vlc (\(reason, privacy: .public))")
        if !isLive, let position = currentPosition(), position > 1 { resumeAt = position }
        reconnects = 0
        playingSince = nil
        begin(reconnecting: true)
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
        if player.isMuted != muted { player.isMuted = muted }
        if let audio = vlc?.audio, audio.isMuted != muted { audio.isMuted = muted }
    }

    func vlcTogglePause() {
        guard let vlc, engine == .vlc else { return }
        if vlc.isPlaying {
            vlc.pause()
            vlcPaused = true
            PlayerModel.vlcPicture.paused = true
            stopVLCClock()
        } else {
            // After the end of a file, libvlc's play starts it again.
            if vlcFinished {
                vlcFinished = false
                vlcClockBaseMs = 0
                vlcReportedMs = -1
            }
            vlc.play()
            vlcPaused = false
            PlayerModel.vlcPicture.paused = false
        }
        lastProgress = Date()
    }

    func vlcSeek(to position: Float) {
        guard let vlc, engine == .vlc, vlc.isSeekable else { return }
        vlc.position = max(0, min(position, 0.999))
        vlcPosition = position
        vlcFinished = false
        vlcClockBaseMs = Double(position) * vlcLengthMs
        vlcClockStart = vlcPaused ? nil : Date()
        lastProgress = Date()
    }

    // MARK: Attempts

    private func begin(reconnecting: Bool) {
        generation += 1
        teardownEngines()
        guard attemptIndex < attempts.count, let url = URL(string: attempts[attemptIndex].url) else {
            fail()
            return
        }
        let attempt = attempts[attemptIndex]
        engine = attempt.engine
        PlayerModel.vlcPicture.setAutomaticPictureInPicture(attempt.engine == .vlc && PlayerModel.vlcTapActive)
        isCompatibilityMode = attempt.engine == .vlc && attempts[..<attemptIndex].contains { $0.engine == .native }
        log.info("attempt \(self.attemptIndex + 1)/\(self.attempts.count) engine=\(String(describing: attempt.engine), privacy: .public) reconnect=\(reconnecting)")
        state = .loading
        isReconnecting = reconnecting
        isBuffering = false
        reachedPlaying = false
        videoChecked = false
        attemptStarted = Date()
        lastProgress = Date()
        lastTime = -1
        switch attempt.engine {
        case .native: startNative(url)
        case .vlc: startVLC(url)
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    /// Stops whatever is playing without changing the visible state.
    private func teardownEngines() {
        itemObservation = nil
        itemObservers.forEach { NotificationCenter.default.removeObserver($0) }
        itemObservers = []
        if player.currentItem != nil {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
        releaseVLC()
        vlcVideoTrackInBackground = nil
        vlcPaused = false
        vlcFinished = false
        vlcLengthMs = 0
        vlcActivity = -1
        vlcClockBaseMs = 0
        vlcClockStart = nil
        vlcReportedMs = -1
        vlcSeekable = false
        vlcPosition = 0
        vlcElapsed = ""
        vlcRemaining = ""
    }

    private func markPlaying() {
        isReconnecting = false
        lastProgress = Date()
        guard state != .playing else { return }
        if case .failed = state { return }
        state = .playing
        reachedPlaying = true
        playedIndex = attemptIndex
        playingSince = Date()
    }

    /// Failed before the first frame: next attempt, or give up.
    private func attemptFailed(_ message: UiText, switchNow: Bool = false) {
        if isReconnecting || reachedPlaying {
            connectionLost(message, switchNow: switchNow)
            return
        }
        log.info("attempt failed: \(message.key, privacy: .public)")
        // The live raw TS that never played is skipped for this provider
        // for the rest of the session: no more waits on every channel.
        if attempts.count > 1, PlayerModel.isRawTS(attempts[attemptIndex]) {
            ProviderQuirks.noRawTS.insert(host)
            log.info("raw TS unavailable from this provider: HLS from now on")
        }
        errors.append(message)
        if attemptIndex + 1 < attempts.count {
            attemptIndex += 1
            begin(reconnecting: false)
        } else if let played = playedIndex, played != attemptIndex,
                  reconnects < PlayerModel.reconnectDelays.count {
            // The fallback could not open what another engine was playing a
            // moment ago: go back to that engine instead of failing.
            log.info("fallback failed: back to the engine that played")
            attemptIndex = played
            reconnects += 1
            begin(reconnecting: true)
        } else {
            fail()
        }
    }

    /// Played, then dropped: reopen the same source after a short pause.
    private func connectionLost(_ message: UiText?, switchNow: Bool = false) {
        if let since = playingSince, Date().timeIntervalSince(since) > PlayerModel.healthyPlayback { reconnects = 0 }
        // AVPlayer failed the item after it had played. The first failure
        // reconnects AVPlayer, which reloads the playlist: live playlists from
        // providers often break once ("Media Entry URL not match previous
        // playlist"). A second failure, or a codec AVPlayer cannot decode
        // (`switchNow`), moves the same URL to the next engine. A refusal
        // (401/403: token expired, or the account's connection limit) never
        // does: the other engine asks the same server with the same account,
        // and one more connection is what a one-device account refuses.
        let refused = message?.key == "player_err_auth"
        if refused { log.info("provider refused the stream mid-play: reconnecting the same engine") }
        // Nor does a provider VLC gets no data from: leaving AVPlayer there
        // only turns a cut into a dead channel.
        let vlcWorks = !ProviderQuirks.vlcNoData.contains(host)
        if let message, !refused, vlcWorks, engine == .native, attemptIndex + 1 < attempts.count, switchNow || reconnects > 0 {
            log.info("native item failed after playing: next engine")
            errors.append(message)
            attemptIndex += 1
            reconnects = 0
            playingSince = nil
            begin(reconnecting: false)
            return
        }
        let delays = refused && sendsToTV ? PlayerModel.tvRefusedDelays : PlayerModel.reconnectDelays
        guard reconnects < delays.count else {
            errors = [message ?? UiText("player_err_no_connection")]
            fail()
            return
        }
        if !isLive, let position = currentPosition(), position > 1 { resumeAt = position }
        let delay = delays[reconnects]
        log.info("connection lost (\(message?.key ?? "stall/end", privacy: .public)), reconnect \(self.reconnects + 1) in \(delay)s")
        reconnects += 1
        playingSince = nil
        generation += 1
        teardownEngines()
        reachedPlaying = false
        state = .loading
        isReconnecting = true
        isBuffering = false
        attemptStarted = Date()
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard !Task.isCancelled, let self, self.state == .loading else { return }
            self.begin(reconnecting: true)
        }
    }

    private func fail() {
        generation += 1
        teardownEngines()
        reachedPlaying = false
        isBuffering = false
        isReconnecting = false
        var message = PlaybackErrors.final(errors)
        // The TV's own player downloads the stream on AirPlay. A 403 there is
        // usually the account's connection limit (another device still holds
        // it), sometimes a provider that blocks TV players. Screen mirroring
        // keeps the download on the phone, so the message offers it too.
        if message.key == "player_err_auth", sendsToTV { message = UiText("ios_player_err_tv_refused") }
        state = .failed(message)
        log.info("failed: \(message.key, privacy: .public)")
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func currentPosition() -> Double? {
        switch engine {
        case .native:
            let seconds = player.currentTime().seconds
            return seconds.isFinite ? seconds : nil
        case .vlc:
            return vlcClockMs(Date()) / 1000
        }
    }

    // MARK: AirPlay

    private func dropRelay() {
        relay?.stop()
        relay = nil
        relayed = nil
    }

    nonisolated static var airPlayActive: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }

    /// The video goes to a TV. AVPlayer's own flag is the reliable one: with
    /// AirPlay video the audio route does not always list an AirPlay output.
    private var sendsToTV: Bool {
        #if DEBUG
        // Test hook: `-forceAirPlayRelay YES` plays through the relay without a TV.
        if UserDefaults.standard.bool(forKey: "forceAirPlayRelay") { return true }
        #endif
        return isExternal || PlayerModel.airPlayActive
    }

    /// AirPlay took the video of an HLS stream that is not on the relay yet:
    /// the same stream restarts through `AirPlayRelay`, so the TV downloads it
    /// from this device (it cannot open the stabilizer's custom scheme, and
    /// providers may refuse the TV's own requests). Back on the phone nothing
    /// restarts: the relay keeps working here too, and the next reconnect
    /// uses the stabilizer again.
    private func externalPlaybackChanged(_ active: Bool) {
        isExternal = active
        guard active, engine == .native, relay == nil, state != .idle,
              attemptIndex < attempts.count,
              URL(string: attempts[attemptIndex].url)?.pathExtension.lowercased() == "m3u8" else { return }
        log.info("airplay: moving the stream to the relay")
        if !isLive, let position = currentPosition(), position > 1 { resumeAt = position }
        reconnects = 0
        playingSince = nil
        begin(reconnecting: false)
    }

    private func routeChanged() {
        guard engine == .vlc, state != .idle, PlayerModel.airPlayActive,
              let native = attempts.indices.first(where: { attempts[$0].engine == .native }) else { return }
        log.info("airplay route: moving to the native engine")
        if !isLive, let position = currentPosition(), position > 1 { resumeAt = position }
        attemptIndex = native
        reconnects = 0
        playingSince = nil
        begin(reconnecting: false)
    }

    // MARK: Watchdog

    /// Catches what neither engine reports: an open that never finishes and
    /// a picture that stops moving without an error.
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        let now = Date()
        switch state {
        case .loading:
            // Reconnect delays (max 6 s) are far below the open timeout.
            let waited = now.timeIntervalSince(attemptStarted)
            if engine == .vlc, waited > PlayerModel.vlcNoDataTimeout, let media = vlc?.media,
               media.statistics.readBytes == 0 {
                log.info("vlc received no data in \(Int(waited))s (state \(VLCMediaPlayerStateToString(self.vlc?.state ?? .stopped), privacy: .public))")
                // Raw TS refused is `noRawTS` (attemptFailed); only VLC on
                // HLS getting nothing means VLC is useless here.
                if attempts.contains(where: { $0.engine == .native }), !PlayerModel.isRawTS(attempts[attemptIndex]) {
                    ProviderQuirks.vlcNoData.insert(host)
                    log.info("vlc gets no data from this provider: AVPlayer first, VLC last")
                }
                attemptFailed(UiText("player_err_timeout"))
            } else if waited > PlayerModel.openTimeout {
                attemptFailed(UiText("player_err_timeout"))
            }
        case .playing:
            // AVPlayer can keep playing the audio of a stream whose video it
            // cannot decode (HEVC variants): no error, just a black picture.
            // Where no other engine can open the stream, sound alone beats a
            // dead channel: AVPlayer stays.
            if engine == .native, !videoChecked, let since = playingSince, now.timeIntervalSince(since) > 5 {
                videoChecked = true
                if nativeVideoMissing(), moveToVLCForVideo("native plays without video") { return }
            }
            switch engine {
            case .native:
                let time = player.currentTime().seconds
                if player.timeControlStatus == .paused || player.rate == 0 {
                    lastProgress = now
                } else if time.isFinite, time != lastTime {
                    lastTime = time
                    lastProgress = now
                }
            case .vlc:
                refreshVLC(now: now)
                if vlcPaused { lastProgress = now }
                isBuffering = !vlcPaused && now.timeIntervalSince(lastProgress) > 2.5
            }
            // AVPlayer still refilling its buffer gets the longer limit; a
            // picture frozen while AVPlayer says it plays keeps the short one.
            let waitingForData = engine == .native && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            let limit = isExternal ? PlayerModel.tvStallLimit
                : waitingForData ? PlayerModel.bufferingLimit : PlayerModel.stallLimit
            if now.timeIntervalSince(lastProgress) > limit {
                log.info("stall after \(Int(limit))s (waiting for data: \(waitingForData, privacy: .public))")
                connectionLost(nil)
            }
        default:
            break
        }
    }

    // MARK: AVPlayer

    /// AVPlayer shows no video for this channel: the next VLC attempt takes
    /// it, and the channel starts on VLC for the rest of the session. Tried
    /// even where VLC failed before (`vlcNoData`): the alternative is sound
    /// alone. False, and AVPlayer stays, when no VLC attempt is left.
    @discardableResult
    private func moveToVLCForVideo(_ reason: String) -> Bool {
        ProviderQuirks.nativeNoVideo.insert(channelURL)
        guard let next = attempts.indices.first(where: { $0 > attemptIndex && attempts[$0].engine == .vlc }) else {
            log.info("\(reason, privacy: .public): no VLC attempt left, staying on AVPlayer")
            return false
        }
        log.info("\(reason, privacy: .public): moving to VLC")
        errors.append(UiText("player_err_codec"))
        attemptIndex = next
        reconnects = 0
        playingSince = nil
        begin(reconnecting: false)
        return true
    }

    /// The stabilizer read the first segment's streams: TS video AVPlayer
    /// cannot show (HEVC, MPEG-2) moves to VLC before the user sees a black
    /// picture with sound.
    private func nativeStreamTypes(_ types: [UInt8], generation: Int) {
        guard generation == self.generation, engine == .native,
              types.contains(where: HLSStabilizer.videoAVPlayerCannotShow.contains) else { return }
        moveToVLCForVideo("ts video AVPlayer cannot show")
    }

    /// True when the item has video tracks but AVPlayer is not showing them:
    /// every video track is disabled (it cannot decode it), or the picture
    /// size is still zero. No video tracks at all means an audio-only channel.
    private func nativeVideoMissing() -> Bool {
        guard let item = player.currentItem else { return false }
        let video = item.tracks.filter { $0.assetTrack?.mediaType == .video }
        if video.isEmpty { return false }
        return !video.contains { $0.isEnabled } || item.presentationSize == .zero
    }

    /// AVPlayer rejects live playlists whose segment URLs change between
    /// reloads (-12312, panels that tokenize every segment); Android's player
    /// and VLC accept them. For this provider VLC goes first from now on, and
    /// the current channel moves to it at once instead of cutting again.
    private func nativeFailed(_ item: AVPlayerItem, error: NSError? = nil) {
        let mismatch = PlaybackErrors.isPlaylistMismatch(item, error: error)
        if mismatch {
            ProviderQuirks.avPlayerBreaksHLS.insert(host)
            log.info("provider HLS breaks AVPlayer: VLC first from now on")
        }
        attemptFailed(PlaybackErrors.message(for: item, error: error), switchNow: mismatch)
    }

    /// AVPlayer's own agent, sent on the playlists the stabilizer fetches for
    /// it: the panel sees one client, as it does for the segments.
    private static let coreMediaUserAgent: String = {
        let os = UIDevice.current.systemVersion.replacingOccurrences(of: ".", with: "_")
        return "AppleCoreMedia/1.0.0 (\(UIDevice.current.model); U; CPU OS \(os) like Mac OS X)"
    }()

    private func startNative(_ url: URL) {
        stabilizer = nil
        let isHLS = url.pathExtension.lowercased() == "m3u8"
        // AirPlay: the TV would download the stream itself, and providers may
        // refuse it (403). The relay serves it from this device instead.
        if isHLS, sendsToTV {
            if relay != nil, let relayed, relayed.playlist == url {
                playNative(AVURLAsset(url: relayed.served))
                return
            }
            dropRelay()
            let relay = AirPlayRelay(userAgent: PlayerModel.coreMediaUserAgent)
            self.relay = relay
            let generation = self.generation
            Task { @MainActor [weak self] in
                let served = await relay.start(playlist: url)
                guard let self, self.generation == generation else { return }
                if let served {
                    self.relayed = (url, served)
                } else {
                    self.dropRelay()
                }
                self.playNative(AVURLAsset(url: served ?? url))
            }
            return
        }
        dropRelay()
        // Live HLS on this device goes through the stabilizer (panels that
        // re-token every segment URI on each reload break AVPlayer every ~40 s).
        var asset = AVURLAsset(url: url)
        if isLive, isHLS {
            let stabilizer = HLSStabilizer(userAgent: PlayerModel.coreMediaUserAgent)
            let generation = self.generation
            stabilizer.onStreamTypes = { [weak self] types in
                Task { @MainActor in self?.nativeStreamTypes(types, generation: generation) }
            }
            if let stabilized = stabilizer.asset(for: url) {
                asset = stabilized
                self.stabilizer = stabilizer
            }
        }
        playNative(asset)
    }

    private func playNative(_ asset: AVURLAsset) {
        let item = AVPlayerItem(asset: asset)
        // Keep the distance to the live edge after a stall instead of jumping
        // to the edge: no skipped content, and the buffer absorbs hiccups.
        item.automaticallyPreservesTimeOffsetFromLive = true
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = isLive
        // 0 lets AVFoundation size the buffer (a fixed small one stutters).
        item.preferredForwardBufferDuration = 0
        let titleItem = AVMutableMetadataItem()
        titleItem.identifier = .commonIdentifierTitle
        titleItem.value = title as NSString
        titleItem.extendedLanguageTag = "und"
        item.externalMetadata = [titleItem]

        let generation = self.generation
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                switch status {
                case .failed:
                    log.info("item failed: \(PlaybackErrors.diagnostic(for: item), privacy: .public)")
                    self.nativeFailed(item)
                case .readyToPlay:
                    if let resume = self.resumeAt {
                        self.resumeAt = nil
                        item.seek(to: CMTime(seconds: resume, preferredTimescale: 600), completionHandler: nil)
                    }
                default:
                    break
                }
            }
        }
        let center = NotificationCenter.default
        itemObservers.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
            // The error travels in the notification; item.error stays nil.
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                log.info("item failed to play to end: \(PlaybackErrors.diagnostic(for: item, error: error), privacy: .public)")
                self.nativeFailed(item, error: error)
            }
        })
        itemObservers.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                // A stream without a length never ends: the provider closed
                // it. A file with a length simply finished.
                if item.duration.isIndefinite { self.connectionLost(nil) }
            }
        })
        player.replaceCurrentItem(with: item)
        player.isMuted = muted
        player.play()
    }

    // MARK: VLC

    private func startVLC(_ url: URL) {
        dropRelay()
        let vlc = self.vlc ?? makeVLC()
        let media = VLCMedia(url: url)
        // A larger network cache rides out provider hiccups (live gets more:
        // a few seconds of delay is invisible, a cut is not); VLC's HTTP
        // module reconnects by itself when a raw TS connection drops.
        media.addOption(":network-caching=\(isLive ? 6000 : 3000)")
        media.addOption(":http-reconnect")
        // Panels answer known player agents only, down to the version
        // (measured 2026-12-11 on a real panel: AppleCoreMedia and
        // `VLC/3.0.21` -> 200; `VLC/3.0.24`, the library's own, an app name,
        // ffmpeg or none -> 403). VLC sends what AVPlayer sends from this
        // device, so the panel sees one client. A media option, because
        // `setHumanReadableName` always appends ` LibVLC/<version>`.
        media.addOption(":http-user-agent=\(PlayerModel.coreMediaUserAgent)")
        vlc.media = media
        vlc.audio?.isMuted = muted
        PlayerModel.vlcPicture.flush()
        PlayerModel.vlcPicture.paused = false
        vlc.play()
    }

    /// Once per app run, before the first VLC player: VLC's network warnings
    /// in the player log.
    private static let vlcSetup: Void = {
        VLCLibrary.shared().loggers = [VLCNetworkLog()]
    }()

    /// One VLC player for the whole app run, stopped and reused, never freed.
    /// Freeing one (`libvlc_media_player_destroy`) joins libVLC's threads,
    /// and a video output still opening waits for the main thread; VLCKit's
    /// main-thread notifications hold the last reference, so the free lands
    /// on the main thread and both wait forever: the app froze (sampled
    /// 2026-12-11, `-[VLCMediaPlayer dealloc]` in `pthread_join` on main, the
    /// iOS vout in `performSelectorOnMainThread:waitUntilDone:`). `stop()` is
    /// asynchronous in this VLCKit (its own worker thread closes the input),
    /// so stopping on the main thread is safe.
    private static var sharedVLC: VLCMediaPlayer?

    /// Where VLC's pictures go (see `VLCPictureSink`): a layer iOS can float
    /// in Picture in Picture. Fed by `vlcTap`, installed once on `sharedVLC`.
    static let vlcPicture = VLCPictureSink()
    private static var vlcTap: VLCFrameTap?
    /// False when VLC's internal handle could not be reached: VLC draws in
    /// `vlcView` as before, without Picture in Picture.
    private(set) static var vlcTapActive = false

    /// Detaches this model from the shared VLC player and stops it.
    private func releaseVLC() {
        guard let vlc else { return }
        self.vlc = nil
        vlc.delegate = nil
        if vlc.media != nil {
            vlc.stop()
            vlc.media = nil
        }
    }

    private func makeVLC() -> VLCMediaPlayer {
        _ = PlayerModel.vlcSetup
        let vlc = PlayerModel.sharedVLC ?? VLCMediaPlayer()
        PlayerModel.sharedVLC = vlc
        vlc.delegate = vlcEvents
        let tap = PlayerModel.vlcTap ?? {
            let sink = PlayerModel.vlcPicture
            let tap = VLCFrameTap { pixelBuffer in sink.enqueue(pixelBuffer) }
            PlayerModel.vlcTap = tap
            return tap
        }()
        // Every time, and never with a drawable: assigning VLC's drawable
        // resets libVLC's video output to its OpenGL view, which undid the
        // tap on the second channel (black picture, "video output creation
        // failed").
        PlayerModel.vlcTapActive = tap.attach(toPlayer: vlc)
        if !PlayerModel.vlcTapActive { vlc.drawable = vlcView }
        log.info("vlc pictures: \(PlayerModel.vlcTapActive ? "own layer, picture in picture" : "vlc view", privacy: .public)")
        // The floating window's play/pause drives this player.
        PlayerModel.vlcPicture.setPlaying = { [weak self] playing in
            guard let self, self.engine == .vlc, self.vlcPaused == playing else { return }
            self.vlcTogglePause()
        }
        self.vlc = vlc
        return vlc
    }

    private func vlcStateChanged() {
        guard engine == .vlc, let vlc, vlc.media != nil else { return }
        log.debug("vlc state \(VLCMediaPlayerStateToString(vlc.state), privacy: .public)")
        switch vlc.state {
        case .playing:
            vlcPaused = false
            vlcFinished = false
            if vlcClockStart == nil { vlcClockStart = Date() }
            vlc.audio?.isMuted = muted
            markPlaying()
            vlcSeekable = vlc.isSeekable
            if let resume = resumeAt, vlcSeekable {
                resumeAt = nil
                vlc.time = VLCTime(number: NSNumber(value: resume * 1000))
                vlcClockBaseMs = resume * 1000
                vlcClockStart = Date()
            }
        case .paused:
            vlcPaused = true
            stopVLCClock()
        case .error:
            attemptFailed(UiText("ios_player_err_vlc"))
        case .ended, .stopped:
            guard reachedPlaying, !vlcFinished else { return }
            // A file with a length whose last known time was near its end
            // finished. Anything else (live TS has no length, a file cut in
            // the middle) is a dropped stream. The last known time is used
            // because VLC goes Ended -> Stopped at once and drops seekable.
            let clock = vlcClockMs(Date())
            stopVLCClock()
            if vlcLengthMs > 0, clock >= vlcLengthMs - 4000 {
                vlcFinished = true
                vlcPaused = true
                log.info("vlc finished the file")
            } else {
                log.info("vlc \(VLCMediaPlayerStateToString(vlc.state), privacy: .public) at \(Int(clock)) of \(Int(self.vlcLengthMs)) ms")
                connectionLost(nil)
            }
        default:
            break
        }
    }

    private func vlcTimeChanged() {
        refreshVLC(now: Date())
    }

    /// Reads VLC's clock. Called from its (sparse) time events and polled
    /// every second by the watchdog, so progress, the frozen-picture check
    /// and the seek bar never depend on how often VLCKit posts events.
    private func refreshVLC(now: Date) {
        guard engine == .vlc, let vlc, let media = vlc.media else { return }
        let stats = media.statistics
        let activity = Int(stats.decodedVideo) + Int(stats.decodedAudio)
            + Int(stats.displayedPictures) + Int(stats.playedAudioBuffers)
        if activity != vlcActivity {
            vlcActivity = activity
            lastProgress = now
            isBuffering = false
            if state == .loading, vlc.isPlaying { markPlaying() }
        }
        if let ms = vlc.time.value?.doubleValue, ms != vlcReportedMs {
            vlcReportedMs = ms
            vlcClockBaseMs = ms
            if vlcClockStart != nil { vlcClockStart = now }
        }
        if let length = media.length.value?.doubleValue, length > 0 { vlcLengthMs = length }
        let seekable = vlc.isSeekable || (vlcFinished && vlcLengthMs > 0)
        if vlcSeekable != seekable { vlcSeekable = seekable }
        guard seekable, vlcLengthMs > 0 else { return }
        let elapsed = min(vlcLengthMs, max(0, vlcClockMs(now)))
        vlcPosition = Float(elapsed / vlcLengthMs)
        let elapsedText = PlayerModel.clockText(elapsed)
        if elapsedText != vlcElapsed { vlcElapsed = elapsedText }
        let remainingText = "-" + PlayerModel.clockText(vlcLengthMs - elapsed)
        if remainingText != vlcRemaining { vlcRemaining = remainingText }
    }

    private func vlcClockMs(_ now: Date) -> Double {
        vlcClockBaseMs + (vlcClockStart.map { now.timeIntervalSince($0) * 1000 } ?? 0)
    }

    private func stopVLCClock() {
        vlcClockBaseMs = vlcClockMs(Date())
        vlcClockStart = nil
    }

    nonisolated static func clockText(_ ms: Double) -> String {
        let total = Int(max(0, ms) / 1000)
        let (h, m, sec) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    // MARK: Attempt order

    /// - Xtream live (`/live/`, `.m3u8` or `.ts`): HLS in AVPlayer first,
    ///   through `HLSStabilizer` (panels re-token every segment URI on each
    ///   reload, which alone AVPlayer rejects every ~40 s); also the engine
    ///   AirPlay needs. Then the raw MPEG-TS in VLC, then HLS in VLC.
    /// - Raw MPEG-TS from an Xtream VOD path: HLS (`.m3u8`, which panels serve
    ///   for the same id) in AVPlayer first, then the original in VLC.
    /// - Raw TS elsewhere and containers AVPlayer cannot open: VLC only.
    /// - Everything else: AVPlayer, then VLC with the same URL.
    /// Applies what this session learned about the provider: raw TS it does
    /// not serve is dropped, and when its HLS breaks AVPlayer, AVPlayer goes
    /// last (it is still kept for AirPlay).
    /// When VLC gets no data from the provider at all, AVPlayer goes first
    /// whatever else was learned: it is the only engine that plays there.
    nonisolated static func reordered(_ attempts: [PlaybackAttempt], skipRawTS: Bool, avPlayerBreaksHLS: Bool,
                                      vlcNoData: Bool = false) -> [PlaybackAttempt] {
        var result = attempts
        if skipRawTS, result.count > 1 { result.removeAll { isRawTS($0) } }
        if avPlayerBreaksHLS, !vlcNoData, result.count > 1,
           let native = result.firstIndex(where: { $0.engine == .native }) {
            result.append(result.remove(at: native))
        }
        if vlcNoData, result.contains(where: { $0.engine == .native }) {
            result = result.filter { $0.engine == .native } + result.filter { $0.engine != .native }
        }
        return result.isEmpty ? attempts : result
    }

    nonisolated static func isRawTS(_ attempt: PlaybackAttempt) -> Bool {
        let base = attempt.url.split(separator: "?", maxSplits: 1).first.map(String.init) ?? attempt.url
        return attempt.engine == .vlc && PlaylistParser.urlPath(base).lowercased().hasSuffix(".ts")
    }

    nonisolated static func attempts(for url: String) -> [PlaybackAttempt] {
        let parts = url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let base = String(parts[0])
        let query = parts.count > 1 ? "?" + parts[1] : ""
        let path = PlaylistParser.urlPath(base).lowercased()
        let ext = (path as NSString).pathExtension
        let xtreamShaped = ["/live/", "/movie/", "/series/"].contains { path.contains($0) }
        if path.contains("/live/"), ext == "ts" || ext == "m3u8" {
            let stem = String(base.dropLast(ext.count + 1))
            let ts = stem + ".ts" + query, hls = stem + ".m3u8" + query
            return [PlaybackAttempt(engine: .native, url: hls),
                    PlaybackAttempt(engine: .vlc, url: ts),
                    PlaybackAttempt(engine: .vlc, url: hls)]
        }
        if ext == "ts" {
            guard xtreamShaped else { return [PlaybackAttempt(engine: .vlc, url: url)] }
            return [PlaybackAttempt(engine: .native, url: String(base.dropLast(3)) + ".m3u8" + query),
                    PlaybackAttempt(engine: .vlc, url: url)]
        }
        if ["mkv", "avi", "wmv", "flv", "webm", "mpg", "mpeg", "divx", "ogv", "3gp", "rmvb"].contains(ext) {
            return [PlaybackAttempt(engine: .vlc, url: url)]
        }
        return [PlaybackAttempt(engine: .native, url: url), PlaybackAttempt(engine: .vlc, url: url)]
    }
}

/// What playback learned about each provider during this app session
/// (in memory only, keyed by host, never logged).
@MainActor
enum ProviderQuirks {
    /// Hosts whose live raw TS never played.
    static var noRawTS: Set<String> = []
    /// Hosts whose HLS AVPlayer rejects mid-stream (-12312).
    static var avPlayerBreaksHLS: Set<String> = []
    /// Hosts VLC never received a byte from.
    static var vlcNoData: Set<String> = []
    /// Channel URLs whose video AVPlayer cannot show (HEVC or MPEG-2 in TS).
    static var nativeNoVideo: Set<String> = []
}

/// VLC's network warnings and errors (and any error) into the player log,
/// redacted: why VLC got no data (HTTP status, refused connection) shows up
/// without the URL. VLC calls it on its own threads.
final class VLCNetworkLog: NSObject, VLCLogging, @unchecked Sendable {
    var level: VLCLogLevel = .warning

    func handleMessage(_ message: String, logLevel: VLCLogLevel, context: VLCLogContext?) {
        let module = context?.module ?? ""
        let network = ["http", "access", "tls", "adaptive", "tcp"].contains { module.contains($0) }
        guard logLevel == .error || network else { return }
        log.info("vlc \(module, privacy: .public): \(PlaybackErrors.redacted(message), privacy: .public)")
    }
}

/// VLCKit delegate bridge (VLCKit posts these on the main thread).
final class VLCEvents: NSObject, VLCMediaPlayerDelegate {
    var onState: (@MainActor () -> Void)?
    var onTime: (@MainActor () -> Void)?

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        let callback = onState
        Task { @MainActor in callback?() }
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        let callback = onTime
        Task { @MainActor in callback?() }
    }
}

/// Maps AVFoundation failures to actionable text. Never "unknown error".
enum PlaybackErrors {
    static let httpKeys: Set<String> = ["player_err_auth", "player_err_not_found", "player_err_server", "player_err_http_other"]
    static let networkKeys: Set<String> = ["player_err_timeout", "player_err_no_connection"]

    /// CoreMedia -12312: "Media Entry URL not match previous playlist". Only
    /// the failure itself counts (the last error-log event and the error):
    /// an earlier -12312 that AVPlayer recovered from does not, or a later
    /// HTTP 403 would be blamed on the playlist.
    static func isPlaylistMismatch(_ item: AVPlayerItem, error: NSError? = nil) -> Bool {
        if item.errorLog()?.events.last?.errorStatusCode == -12312 { return true }
        var current = error ?? item.error as NSError?
        var depth = 0
        while let nsError = current, depth < 6 {
            if nsError.code == -12312 { return true }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    /// Engine text for the log. It can echo the URL: every word that could be
    /// one (paths, queries, scheme, credentials) is dropped.
    nonisolated static func redacted(_ text: String) -> String {
        let words = text.split(separator: " ").filter { word in
            !word.contains("/") && !word.contains("?") && !word.contains("=") && !word.contains("@")
        }
        return String(words.joined(separator: " ").prefix(160))
    }

    /// The HTTP status behind a CoreMedia error code, when it carries one.
    static func httpStatus(coreMedia code: Int) -> Int? {
        switch code {
        case -12938: return 404
        case -12660: return 403
        case -12937: return 401
        default: return nil
        }
    }

    /// Domains and codes of an item's failure, for the log: never the URL.
    /// The last error-log event (its domain and code are not always HTTP)
    /// and the NSError chain. `error` is the one `failedToPlayToEnd` carries
    /// in its notification; `item.error` stays nil in that case.
    static func diagnostic(for item: AVPlayerItem, error: NSError? = nil) -> String {
        var parts: [String] = []
        if let event = item.errorLog()?.events.last, event.errorStatusCode != 0 {
            parts.append("log \(event.errorDomain) \(event.errorStatusCode)")
            if let comment = event.errorComment {
                let text = redacted(comment)
                if !text.isEmpty { parts.append("comment \"\(text)\"") }
            }
        }
        var current = error ?? item.error as NSError?
        var depth = 0
        while let nsError = current, depth < 6 {
            parts.append("\(nsError.domain) \(nsError.code)")
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return parts.isEmpty ? "no error" : parts.joined(separator: " <- ")
    }

    static func message(for item: AVPlayerItem, error itemError: NSError? = nil) -> UiText {
        if let event = item.errorLog()?.events.last {
            let status = event.errorStatusCode
            if (400...599).contains(status) { return http(status) }
            // Mid-stream, the HTTP answer arrives as a CoreMedia code in the
            // error log (e.g. -12660 "HTTP 403: Forbidden").
            if event.errorDomain == "CoreMediaErrorDomain", let http = httpStatus(coreMedia: status) {
                return self.http(http)
            }
        }
        let error = itemError ?? item.error as NSError?
        var current: NSError? = error
        var depth = 0
        while let nsError = current, depth < 6 {
            if nsError.domain == NSURLErrorDomain {
                switch nsError.code {
                case NSURLErrorTimedOut: return UiText("player_err_timeout")
                case NSURLErrorNotConnectedToInternet, NSURLErrorCannotConnectToHost, NSURLErrorCannotFindHost,
                     NSURLErrorNetworkConnectionLost, NSURLErrorDNSLookupFailed:
                    return UiText("player_err_no_connection")
                case NSURLErrorFileDoesNotExist, NSURLErrorResourceUnavailable: return UiText("player_err_not_found")
                case NSURLErrorUserAuthenticationRequired, NSURLErrorNoPermissionsToReadFile: return http(403)
                default: break
                }
            }
            if nsError.domain == "CoreMediaErrorDomain", let status = httpStatus(coreMedia: nsError.code) {
                return http(status)
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        if let error, error.domain == AVFoundationErrorDomain {
            switch error.code {
            case AVError.Code.decoderNotFound.rawValue, AVError.Code.decodeFailed.rawValue:
                return UiText("player_err_codec")
            case AVError.Code.fileFormatNotRecognized.rawValue, AVError.Code.failedToParse.rawValue:
                return UiText("player_err_no_video")
            default: break
            }
        }
        let code = error.map { "\($0.domain) \($0.code)" } ?? "AVPlayer"
        return UiText("player_err_generic", .string(code))
    }

    static func http(_ code: Int) -> UiText {
        switch code {
        case 401, 403: return UiText("player_err_auth", .int(code))
        case 404: return UiText("player_err_not_found")
        case 500...599: return UiText("player_err_server", .int(code))
        default: return UiText("player_err_http_other", .int(code))
        }
    }

    /// The message shown once every attempt failed: an HTTP answer is the
    /// most actionable (auth, 404), then a network one, then the last engine's.
    static func final(_ errors: [UiText]) -> UiText {
        if let http = errors.first(where: { httpKeys.contains($0.key) }) { return http }
        if let network = errors.first(where: { networkKeys.contains($0.key) }) { return network }
        return errors.last ?? UiText("ios_player_err_vlc")
    }
}
