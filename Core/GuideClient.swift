import Foundation

public struct GuideClient: Sendable {
    public let baseURL: URL
    public init(baseURL: URL? = ZooTVConfiguration.server) throws {
        guard let baseURL = ZooTVConfiguration.serverURL(baseURL?.absoluteString) else { throw GuideError.missingServer }
        self.baseURL = baseURL
    }
    public func load() async throws -> Guide {
        async let playlist = fetch("api/channels.m3u")
        async let xml = try? fetch("api/xmltv.xml")
        let (playlistData, xmlData) = try await (playlist, xml)
        try Task.checkCancellation()
        return try guide(playlist: playlistData, xml: xmlData)
    }
    func guide(playlist playlistData: Data, xml xmlData: Data?) throws -> Guide {
        guard let text = String(data: playlistData, encoding: .utf8) else { throw GuideError.invalidPlaylist }
        let channels = try PlaylistParser.parse(text, baseURL: baseURL)
        let ids = Set(channels.map(\.id))
        guard let xmlData, let programmes = try? XMLTVParser.parse(xmlData, baseURL: baseURL) else {
            return Guide(channels: channels, programmes: [], scheduleUnavailable: true)
        }
        return Guide(channels: channels, programmes: programmes.filter { ids.contains($0.channelID) })
    }
    private func fetch(_ path: String) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", http.url?.host == baseURL.host,
              http.url?.port == baseURL.port else { throw GuideError.invalidResponse }
        return try await BoundedFeed.read(bytes, declaredLength: response.expectedContentLength)
    }
}

/// Retain usable listings across outages, but never resurrect a removed channel.
struct GuideRefresh {
    private(set) var guide: Guide?
    private(set) var lastSuccess: Date?
    private(set) var warning: String?

    mutating func record(_ result: Result<Guide, Error>, at date: Date) {
        switch result {
        case .success(let loaded) where loaded.scheduleUnavailable:
            let ids = Set(loaded.channels.map(\.id))
            let cached = guide?.programmes.filter { ids.contains($0.channelID) && $0.end > date } ?? []
            guide = Guide(channels: loaded.channels, programmes: cached, scheduleUnavailable: true)
            warning = "Schedule unavailable. Live channels are still available."
        case .success(let loaded):
            guide = loaded
            lastSuccess = date
            warning = nil
        case .failure(let error as GuideError):
            warning = error.localizedDescription
        case .failure:
            warning = "Can’t reach the TV server. Check your connection."
        }
    }
}
