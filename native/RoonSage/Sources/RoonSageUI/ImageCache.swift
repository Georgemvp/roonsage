import SwiftUI
import CoreImage
import ImageIO
import RoonSageCore

// Decoded-image cache for album art. AsyncImage re-fetches and re-decodes on
// every scroll; this keeps decoded images in an NSCache (thread-safe) and dedupes
// concurrent loads of the same URL so a fast-scrolling library list stays smooth.
public actor ImageCache {
    public static let shared = ImageCache()

    private let cache = NSCache<NSURL, PlatformImage>()
    private var inFlight: [URL: Task<(image: PlatformImage, cost: Int)?, Never>] = [:]

    private static let sharedContext = CIContext(options: [.workingColorSpace: NSNull()])

    /// Dedicated session for artwork. The shared session parks each request for
    /// the 60 s default timeout, so one hung Core image response holds a grid tile
    /// for a minute — a full grid then reads as "art never loads". Bound the
    /// request, and don't wait for connectivity: an unreachable host should error
    /// immediately instead of hanging until the resource cap.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 45
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private init() {
        cache.countLimit = 400
        // Byte budget on top of the count limit: 400 un-downsampled bitmaps
        // could balloon to hundreds of MB (critical on iOS). Costs are the
        // decoded pixel-buffer size set in `image(for:)`.
        cache.totalCostLimit = 96 * 1024 * 1024
        // Bound the on-disk cache once per session, off the main thread.
        Task.detached(priority: .utility) { DiskImageCache.prune() }

        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak cache] _ in
            cache?.removeAllObjects()
        }
        #endif
    }

    /// Decode `data` downsampled to at most `maxPixel` on its longest side.
    /// `CGImageSourceCreateThumbnailAtIndex` decodes directly at the target
    /// size — it never materialises the full-resolution bitmap.
    private static func decodeDownsampled(_ data: Data, maxPixel: CGFloat) -> (image: PlatformImage, cost: Int)? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts as CFDictionary) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        let cost = cg.width * cg.height * 4
        #if os(macOS)
        return (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), cost)
        #else
        return (UIImage(cgImage: cg), cost)
        #endif
    }

    /// Target decode size derived from the Roon image URL's `width` query
    /// (`imageURL(forKey:size:)` requests width = 2 × point size). Falls back
    /// to 600px; capped so a malformed URL can't force a huge decode.
    private static func maxPixelSize(for url: URL) -> CGFloat {
        let w = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "width" }?.value.flatMap(Double.init) ?? 600
        return CGFloat(min(max(w, 64), 1600))
    }

    /// URLs that recently failed to load, with the failure time. A broken tile is
    /// not retried for `failureRetryInterval` — without this every scroll re-hits
    /// the Core's image server for the same URL, and a busy Core makes the whole
    /// grid crawl.
    private var failures: [URL: Date] = [:]
    private static let failureRetryInterval: TimeInterval = 60
    private static let failureCacheLimit = 256

    /// Return a decoded image for `url`, loading + caching it if needed.
    /// Lookup order: in-memory NSCache → on-disk cache → Roon Core HTTP.
    /// Concurrent calls for the same URL share one load.
    public func image(for url: URL) async -> PlatformImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        if let failed = failures[url], Date().timeIntervalSince(failed) < Self.failureRetryInterval { return nil }
        if let existing = inFlight[url] { return await existing.value?.image }

        // Detached so the disk read + network fetch run off this actor's
        // executor — otherwise they'd serialise every image load.
        let task = Task.detached(priority: .userInitiated) { () -> (image: PlatformImage, cost: Int)? in
            let maxPixel = Self.maxPixelSize(for: url)
            if let data = DiskImageCache.data(for: url),
               let decoded = Self.decodeDownsampled(data, maxPixel: maxPixel) {
                return decoded
            }
            // `data(from:)` succeeds for HTTP error statuses too; only a 2xx with
            // decodable image bytes counts as a hit, everything else is a failure.
            guard let (data, resp) = try? await Self.session.data(from: url),
                  let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let decoded = Self.decodeDownsampled(data, maxPixel: maxPixel) else { return nil }
            DiskImageCache.store(data, for: url)
            return decoded
        }
        inFlight[url] = task
        let result = await task.value
        inFlight[url] = nil
        if let result {
            cache.setObject(result.image, forKey: url as NSURL, cost: result.cost)
            failures[url] = nil
        } else {
            let now = Date()
            failures[url] = now
            // Bound the map: expired entries are dropped here, and if it still
            // exceeds the cap the oldest failure goes — browsing a long list of
            // broken tiles must not accumulate for the life of the process.
            failures = failures.filter { now.timeIntervalSince($0.value) < Self.failureRetryInterval }
            if failures.count > Self.failureCacheLimit,
               let oldest = failures.min(by: { $0.value < $1.value })?.key {
                failures.removeValue(forKey: oldest)
            }
        }
        return result?.image
    }

    /// Bounded — grew without limit for the life of the process.
    private var colorCache: [URL: Color] = [:]
    private let colorCacheLimit = 256

    /// Purge in-memory caches (called on memory warning or low resources).
    public func clearMemoryCache() {
        cache.removeAllObjects()
        colorCache.removeAll(keepingCapacity: false)
        failures.removeAll(keepingCapacity: false)
    }

    /// Average ("dominant") colour of the art at `url`, for a tinted backdrop.
    /// Cached per URL; returns nil if the image can't be loaded/analysed.
    public func dominantColor(for url: URL) async -> Color? {
        if let cached = colorCache[url] { return cached }
        guard let image = await image(for: url), let ci = image.ciImageForAnalysis else { return nil }
        let params: [String: Any] = [kCIInputImageKey: ci,
                                     kCIInputExtentKey: CIVector(cgRect: ci.extent)]
        guard let output = CIFilter(name: "CIAreaAverage", parameters: params)?.outputImage else { return nil }
        var bitmap = [UInt8](repeating: 0, count: 4)
        Self.sharedContext.render(output, toBitmap: &bitmap, rowBytes: 4,
                                  bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                  format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let color = Color(.sRGB,
                          red: Double(bitmap[0]) / 255, green: Double(bitmap[1]) / 255,
                          blue: Double(bitmap[2]) / 255, opacity: 1)
        if colorCache.count >= colorCacheLimit { colorCache.removeAll(keepingCapacity: true) }
        colorCache[url] = color
        return color
    }
}

extension PlatformImage {
    /// A `CIImage` for analysis, regardless of platform bitmap type.
    var ciImageForAnalysis: CIImage? {
        #if os(macOS)
        guard let data = tiffRepresentation, let rep = NSBitmapImageRep(data: data) else { return nil }
        return CIImage(bitmapImageRep: rep)
        #else
        guard let cg = cgImage else { return nil }
        return CIImage(cgImage: cg)
        #endif
    }
}

/// Album-art view backed by `ImageCache` (memory cache + in-flight dedupe), with
/// a music-note placeholder. Drop-in replacement for the old AsyncImage version.
public struct CachedArtImage<Placeholder: View>: View {
    private let url: URL?
    private let placeholder: Placeholder
    @State private var image: PlatformImage?

    public init(url: URL?, @ViewBuilder placeholder: () -> Placeholder) {
        self.url = url
        self.placeholder = placeholder()
    }

    public var body: some View {
        Group {
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                placeholder
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            image = await ImageCache.shared.image(for: url)
        }
    }
}
