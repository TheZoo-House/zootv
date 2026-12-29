import Foundation

/// Run with the command in README.md. Check equivalence independently of machine speed.
@main struct GuideBenchmark {
    static func main() throws {
        for count in [10, 100] { measureLookups(count: count) }
        try measureTimestamps()
    }

    private static func measureLookups(count: Int) {
        let base = URL(string: "https://example.test")!
        let channels = (0..<count).map { Channel(id: "\($0)", number: "\($0)", name: "Test", streamURL: base) }
        let origin = Date(timeIntervalSince1970: 0)
        let programmes = (0..<60).reversed().flatMap { index in
            let start = origin.addingTimeInterval(Double(index * 1800))
            return channels.map {
                Programme(channelID: $0.id, title: "Show \(index)", summary: "", start: start, end: start.addingTimeInterval(1800))
            }
        }
        let guide = Guide(channels: channels, programmes: programmes)
        let end = origin.addingTimeInterval(7200)
        func original(_ channel: Channel) -> [Programme] {
            programmes.filter { $0.channelID == channel.id }.sorted { $0.start < $1.start }
                .filter { $0.start < end && $0.end > origin }
        }
        func indexed(_ channel: Channel) -> [Programme] {
            guide.visible(on: channel, from: origin, to: end)
        }
        for channel in channels { precondition(original(channel) == indexed(channel)) }
        func measure(_ lookup: (Channel) -> [Programme]) -> Duration {
            var total = 0
            let duration = ContinuousClock().measure {
                for _ in 0..<100 {
                    for channel in channels { total += lookup(channel).count }
                }
            }
            precondition(total == count * 4 * 100)
            return duration
        }
        print("\(count) channels × 60 shows, 100 passes. Filter/sort \(measure(original)), indexed \(measure(indexed))")
    }

    private static func measureTimestamps() throws {
        let start = "20260926120000 -0400", end = "20260926170000"
        let slot = "<programme channel=\"a\" start=\"\(start)\" stop=\"\(end)\"><title>Show</title></programme>"
        let xml = Data(("<tv>" + String(repeating: slot, count: 600) + "</tv>").utf8)
        var reference = [Date]()
        let fresh = ContinuousClock().measure {
            for _ in 0..<600 {
                reference.append(XMLTVParser.date(start)!)
                reference.append(XMLTVParser.date(end)!)
            }
        }
        var parsed = [Programme]()
        let reused = try ContinuousClock().measure { parsed = try XMLTVParser.parse(xml) }
        precondition(parsed.flatMap { [$0.start, $0.end] } == reference)
        print("1,200 timestamps. Fresh formatters \(fresh), XML parse including reused formatters \(reused)")
    }
}
