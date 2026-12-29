import Foundation
import ImageIO

/// Posters are independent of guide refreshes. Keep only display-sized images in memory.
actor PosterLoader {
    static let shared = PosterLoader()
    private let cache = NSCache<NSURL, CGImage>()
    private let session: URLSession

    private init() {
        cache.countLimit = 50
        cache.totalCostLimit = 32 * 1024 * 1024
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

    func poster(_ url: URL, maxPixels: Int) async throws -> CGImage? {
        guard let server = ZooTVConfiguration.server, url.scheme == "https",
              url.host == server.host, url.port == server.port, url.user == nil, url.password == nil,
              url.path.hasSuffix("/artwork/poster") else { return nil }
        if let image = cache.object(forKey: url as NSURL) { return image }
        try await Task.sleep(for: .milliseconds(250))
        let (bytes, response) = try await session.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true else { return nil }
        let data = try await BoundedFeed.read(bytes, declaredLength: response.expectedContentLength)
        try Task.checkCancellation()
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
