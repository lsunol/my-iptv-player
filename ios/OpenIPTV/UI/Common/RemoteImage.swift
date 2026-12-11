import ImageIO
import SwiftUI
import UIKit

/// Loads provider images (`tvg-logo`, posters) downsampled to the size they
/// are drawn at, with an in-memory cache and the shared URL cache on disk.
/// Failures are remembered for the session so a dead host is not retried on
/// every scroll.
actor ImagePipeline {
    static let shared = ImagePipeline()

    private let memory = NSCache<NSString, UIImage>()
    private var failed = Set<String>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession

    init() {
        memory.totalCostLimit = 64 * 1024 * 1024
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 200 * 1024 * 1024)
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 20
        configuration.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: configuration)
    }

    nonisolated func cached(_ url: String, maxPixel: Int) -> UIImage? {
        memory.object(forKey: "\(maxPixel)|\(url)" as NSString)
    }

    func image(_ url: String, maxPixel: Int) async -> UIImage? {
        let key = "\(maxPixel)|\(url)"
        if let image = memory.object(forKey: key as NSString) { return image }
        if failed.contains(url) { return nil }
        if let task = inFlight[key] { return await task.value }
        let session = self.session
        let task = Task<UIImage?, Never>.detached(priority: .utility) {
            guard let requestUrl = URL(string: url) else { return nil }
            var request = URLRequest(url: requestUrl)
            request.setValue(PlaylistRepository.userAgent, forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode)
            else { return nil }
            return ImagePipeline.downsample(data, maxPixel: maxPixel)
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            memory.setObject(image, forKey: key as NSString, cost: cost)
        } else if !Task.isCancelled {
            failed.insert(url)
        }
        return image
    }

    private static func downsample(_ data: Data, maxPixel: Int) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// A provider image with a placeholder while loading or when it fails.
struct RemoteImage<Placeholder: View>: View {
    let url: String?
    /// The longest side the image is drawn at, in points.
    let points: CGFloat
    var contentMode: ContentMode = .fit
    @ViewBuilder let placeholder: () -> Placeholder

    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?

    private var maxPixel: Int { Int(points * scale) }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = ImagePipeline.shared.cached(url, maxPixel: maxPixel) {
                image = hit
                return
            }
            image = nil
            image = await ImagePipeline.shared.image(url, maxPixel: maxPixel)
        }
    }
}

/// A channel logo from `tvg-logo`, or a generated initial.
struct ChannelLogo: View {
    let name: String
    let url: String?
    var size: CGFloat = 44

    var body: some View {
        RemoteImage(url: url, points: size) {
            InitialAvatar(name: name, size: size)
        }
        .frame(width: size, height: size)
        .background(Theme.surfaceHigh)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
    }
}

struct InitialAvatar: View {
    let name: String
    var size: CGFloat = 44

    var body: some View {
        let label = displayName(name)
        let initial = label.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "#"
        let color = Theme.avatarColors[Int(UInt32(bitPattern: label.javaHashCode) % UInt32(Theme.avatarColors.count))]
        ZStack {
            color
            Text(initial)
                .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
        }
    }
}
