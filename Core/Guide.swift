import Foundation

public struct Channel: Identifiable, Hashable, Sendable {
    public let id: String
    public let number: String
    public let name: String
    public let streamURL: URL
    var displayName: String { number.isEmpty ? name : "\(number) · \(name)" }
    func shelfTitle(_ programme: Programme?) -> String {
        guard let programme, !programme.title.isEmpty else { return displayName }
        return number.isEmpty ? programme.title : "\(number) · \(programme.title)"
    }
    public init(id: String, number: String, name: String, streamURL: URL) {
        self.id = id; self.number = number; self.name = name; self.streamURL = streamURL
    }
}

extension Array where Element == Channel {
    func neighbor(of id: Channel.ID, step: Int) -> Channel? {
        guard let index = firstIndex(where: { $0.id == id }) else { return nil }
        return self[(index + step % count + count) % count]
    }
}

public struct Programme: Identifiable, Hashable, Sendable {
    public var id: String { "\(channelID)|\(start.timeIntervalSince1970)|\(end.timeIntervalSince1970)" }
    public let channelID: String
    public let title: String
    var displayTitle: String { title.isEmpty ? "Untitled program" : title }
    public let summary: String
    public let start: Date
    public let end: Date
    public let artworkURL: URL?
    public init(channelID: String, title: String, summary: String, start: Date, end: Date, artworkURL: URL? = nil) {
        self.channelID = channelID; self.title = title; self.summary = summary
        self.start = start; self.end = end; self.artworkURL = artworkURL
    }
    public func timingLabel(at date: Date) -> String {
        if date >= end { return "AIRED EARLIER" }
        return date < start ? "COMING UP" : "ON NOW"
    }
    func minutesLeft(at date: Date) -> Int? {
        guard isLive(at: date) else { return nil }
        return Int(ceil(end.timeIntervalSince(date) / 60))
    }
    public func isLive(at date: Date) -> Bool { start <= date && date < end }
}

public struct Guide: Sendable {
    public let channels: [Channel]
    public let programmes: [Programme]
    let scheduleUnavailable: Bool
    let lastEnd: Date?
    private let schedules: [String: [Programme]]
    public init(channels: [Channel], programmes: [Programme], scheduleUnavailable: Bool = false) {
        self.channels = channels
        self.scheduleUnavailable = scheduleUnavailable
        var seen = Set<Programme.ID>()
        self.programmes = programmes.filter { seen.insert($0.id).inserted }
        lastEnd = self.programmes.lazy.map(\.end).max()
        schedules = Dictionary(grouping: self.programmes, by: \.channelID)
            .mapValues { $0.sorted { $0.start < $1.start } }
    }
    public func orderedChannels(favorites: Set<String>) -> [Channel] {
        channels.filter { favorites.contains($0.id) } + channels.filter { !favorites.contains($0.id) }
    }
    public func schedule(for channel: Channel) -> [Programme] {
        schedules[channel.id] ?? []
    }
    public func now(on channel: Channel, at date: Date) -> Programme? {
        schedule(for: channel).first { $0.isLive(at: date) }
    }
    func listing(id: Programme.ID, on channelID: Channel.ID) -> Programme? {
        schedules[channelID]?.first { $0.id == id }
    }

    /// Every channel's current poster in row order, then the ones that replace them when those programmes end.
    func posters(for channels: [Channel], at date: Date) -> [URL] {
        let airing = channels.map { schedule(for: $0).filter { $0.end > date }.prefix(2).map(\.artworkURL) }
        return airing.compactMap { $0.first ?? nil } + airing.compactMap { $0.dropFirst().first ?? nil }
    }

    // A refreshed feed may replace or remove the focused programme without moving focus.
    func preview(on channel: Channel, focusedID: Programme.ID?, at date: Date) -> Programme? {
        if let focusedID, let match = listing(id: focusedID, on: channel.id), match.end > date {
            return match
        }
        return now(on: channel, at: date)
    }
    // Draw only the visible half hours plus one tick beyond each edge.
    static func rulerTicks(now: Date, end: Date, offset: CGFloat, width: CGFloat, inset: CGFloat,
                           pointsPerSecond: CGFloat) -> [Date] {
        guard end > now, width > 0, pointsPerSecond > 0 else { return [] }
        let step = 1800.0
        let origin = now.timeIntervalSince1970
        let left = origin + (offset - inset) / pointsPerSecond
        let right = left + width / pointsPerSecond
        let first = ceil(max(origin, left - step) / step) * step
        let limit = min(end.timeIntervalSince1970, (right + step).nextUp)
        return stride(from: first, to: limit, by: step).map(Date.init(timeIntervalSince1970:))
    }

    public func visible(on channel: Channel, from start: Date, to end: Date) -> [Programme] {
        schedule(for: channel).filter { $0.end > start && $0.start < end }
    }
}

public enum GuideError: LocalizedError {
    case invalidPlaylist, invalidXML, emptyChannels, invalidResponse, oversizedFeed, missingServer
    public var errorDescription: String? {
        switch self {
        case .invalidPlaylist: return "The channel list is not a valid M3U playlist."
        case .invalidXML: return "The program guide could not be read."
        case .emptyChannels: return "ZooTV has no available channels yet."
        case .invalidResponse: return "The ZooTV server did not return a successful response."
        case .oversizedFeed: return "The guide exceeds the supported feed size."
        case .missingServer: return "No TV server is configured for this build."
        }
    }
}

public enum ZooTVConfiguration {
    public static var server: URL? {
        serverURL(ProcessInfo.processInfo.environment["ZOOTV_SERVER_URL"]
                  ?? Bundle.main.object(forInfoDictionaryKey: "ZooTVServerURL") as? String)
    }

    public static func serverURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }
}
