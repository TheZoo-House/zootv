import Foundation
import ImageIO

/// Posters are independent of guide refreshes. Keep only display-sized images in memory.
actor PosterLoader {
    static let shared = PosterLoader()
    // NSCache is thread-safe, and only this actor writes to it.
    private nonisolated(unsafe) let cache = NSCache<NSURL, CGImage>()
    private let session: URLSession
    private var loading: [URL: Task<CGImage?, Never>] = [:]

    private init() {
        cache.totalCostLimit = 64 * 1024 * 1024
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    // A feed icon must never turn into a request to start playback, even via a redirect.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// Needs no await, so a loaded poster is drawn in the same frame as its listing.
    nonisolated func cached(_ url: URL) -> CGImage? { cache.object(forKey: url as NSURL) }

    func poster(_ url: URL, maxPixels: Int) async throws -> CGImage? {
        // Passing over a listing must not fetch its poster, so wait for focus to rest.
        if cached(url) == nil, loading[url] == nil { try await Task.sleep(for: .milliseconds(250)) }
        return await load(url, maxPixels: maxPixels)
    }

    // ponytail: the cache holds about 130 posters, so 100 is the most worth preloading. Raise both for a lineup over 50 channels.
    func preload(_ urls: [URL], maxPixels: Int) async {
        await withTaskGroup(of: Void.self) { group in
            for (index, url) in urls.prefix(100).enumerated() {
                if index >= 6 { await group.next() }
                group.addTask { _ = await self.load(url, maxPixels: maxPixels) }
            }
        }
    }

    /// The preload and a focused listing share one download.
    private func load(_ url: URL, maxPixels: Int) async -> CGImage? {
        if let image = cached(url) { return image }
        if let task = loading[url] { return await task.value }
        let task = Task { try? await fetch(url, maxPixels: maxPixels) }
        loading[url] = task
        defer { loading[url] = nil }
        return await task.value
    }

    private func fetch(_ url: URL, maxPixels: Int) async throws -> CGImage? {
        guard let server = ZooTVConfiguration.server, url.scheme == "https",
              url.host == server.host, url.port == server.port, url.user == nil, url.password == nil,
              url.path.hasSuffix("/artwork/poster") else { return nil }
        let (bytes, response) = try await session.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true else { return nil }
        let data = try await BoundedFeed.read(bytes, declaredLength: response.expectedContentLength)
        guard let image = Self.thumbnail(data, maxPixels: maxPixels) else { return nil }
        cache.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
        return image
    }

    static func thumbnail(_ data: Data, maxPixels: Int) -> CGImage? {
        guard maxPixels > 0,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ] as CFDictionary)
    }
}
