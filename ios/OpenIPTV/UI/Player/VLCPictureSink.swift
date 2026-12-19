import AVKit
import SwiftUI

/// Shows what VLC decodes in an `AVSampleBufferDisplayLayer` and offers
/// Picture in Picture for it.
///
/// VLC draws with OpenGL ES, which iOS cannot put in a floating window, and
/// which stops in the background (the picture came back black). `VLCFrameTap`
/// hands each decoded picture here instead; this layer is what iOS can float.
/// One sink for the app run, like the shared VLC player it is fed by.
final class VLCPictureSink: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate, @unchecked Sendable {
    let layer = AVSampleBufferDisplayLayer()
    private let lock = NSLock()
    private var format: CMVideoFormatDescription?
    private var lastPicture = Date.distantPast

    /// How long since VLC delivered a picture (it stops when iOS drops the
    /// hardware decoder in the background).
    var secondsSinceLastPicture: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return Date().timeIntervalSince(lastPicture)
    }
    private var pip: AVPictureInPictureController?
    /// Automatic PiP only while VLC plays: an armed controller with nothing
    /// to show would take the place of AVPlayer's own PiP.
    private var automatic = false

    /// The player's pause state and toggle, for the floating window's button.
    var paused = false
    var setPlaying: (Bool) -> Void = { _ in }

    override init() {
        super.init()
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
    }

    var isPictureInPictureActive: Bool { pip?.isPictureInPictureActive ?? false }

    /// Called once the layer is on screen: iOS then starts Picture in Picture
    /// by itself when the app goes to the background while VLC plays.
    @MainActor
    func enablePictureInPicture() {
        guard pip == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.canStartPictureInPictureAutomaticallyFromInline = automatic
        pip = controller
    }

    /// On while VLC plays a channel, off for AVPlayer and when the player closes.
    @MainActor
    func setAutomaticPictureInPicture(_ on: Bool) {
        automatic = on
        pip?.canStartPictureInPictureAutomaticallyFromInline = on
    }

    /// One decoded picture, on VLC's video thread, at its display time.
    func enqueue(_ pixelBuffer: CVPixelBuffer) {
        lock.lock()
        defer { lock.unlock() }
        lastPicture = Date()
        if format.map({ !CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: pixelBuffer) }) ?? true {
            var created: CMVideoFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer,
                                                         formatDescriptionOut: &created)
            format = created
        }
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        // VLC already waited for the picture's time (and keeps the sound in sync).
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dictionary,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let renderer = layer.sampleBufferRenderer
        // After the background (or a failure) the layer shows nothing more
        // until it is flushed: the picture stayed black with sound going on.
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
        renderer.enqueue(sample)
    }

    /// A new channel: the last picture of the previous one goes away.
    func flush() {
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    // MARK: AVPictureInPictureSampleBufferPlaybackDelegate

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        DispatchQueue.main.async { self.setPlaying(playing) }
    }

    /// Live: no range to scrub, the floating window shows a live stream.
    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        paused
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

/// Hosts the sink's layer in the player screen.
struct VLCPictureView: UIViewRepresentable {
    let sink: VLCPictureSink

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.backgroundColor = .black
        view.adopt(sink)
        return view
    }

    func updateUIView(_ view: HostView, context: Context) {
        view.adopt(sink)
    }

    final class HostView: UIView {
        private weak var sink: VLCPictureSink?

        func adopt(_ sink: VLCPictureSink) {
            guard sink.layer.superlayer !== layer else { return }
            self.sink = sink
            sink.layer.removeFromSuperlayer()
            layer.addSublayer(sink.layer)
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sink?.layer.frame = bounds
            CATransaction.commit()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                sink?.enablePictureInPicture()
            } else if let sink, sink.layer.superlayer === layer {
                // The player screen closed: the layer leaves with it.
                sink.layer.removeFromSuperlayer()
            }
        }
    }
}
