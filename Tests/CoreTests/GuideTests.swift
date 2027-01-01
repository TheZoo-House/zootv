import XCTest
@testable import ZooTVCore

final class GuideTests: XCTestCase {
    let base = URL(string: "https://example.test")!
    func testFavoritesPartitionPreservesPlaylistOrder() {
        let channels = ["a", "b", "c", "d"].map { Channel(id: $0, number: $0, name: $0, streamURL: base) }
        let guide = Guide(channels: channels, programmes: [])
        for (favorites, expected) in [(Set<String>(), ["a", "b", "c", "d"]),
                                      (["b", "d"], ["b", "d", "a", "c"]),
                                      (["a", "b", "c", "d"], ["a", "b", "c", "d"]),
                                      (["missing", "c"], ["c", "a", "b", "d"])] {
            XCTAssertEqual(guide.orderedChannels(favorites: favorites).map(\.id), expected)
        }
    }
    func testPostersCoverEveryCurrentProgrammeBeforeTheNextOnes() {
        let now = Date(timeIntervalSince1970: 10_000)
        let channels = ["a", "b", "c"].map { Channel(id: $0, number: $0, name: $0, streamURL: base) }
        func programme(_ channel: String, _ start: TimeInterval, _ poster: String?) -> Programme {
            Programme(channelID: channel, title: "", summary: "", start: now + start, end: now + start + 100,
                      artworkURL: poster.map { base.appending(path: $0) })
        }
        let guide = Guide(channels: channels, programmes: [
            programme("a", -150, "a-ended"), programme("a", -50, "a-now"), programme("a", 50, "a-next"), programme("a", 150, "a-later"),
            programme("b", -50, nil), programme("b", 50, "b-next"),
            programme("c", -50, "c-now")
        ])
        XCTAssertEqual(guide.posters(for: [channels[2], channels[0], channels[1]], at: now).map(\.lastPathComponent),
                       ["c-now", "a-now", "a-next", "b-next"])
    }
    func testPlaylistAttributesQuotedCommaAndOrdering() throws {
        let text = """
        #EXTM3U
        #EXTINF:-1 tvg-id="b" tvg-chno="10" tvg-name="Comedy, etc",Fallback
        https://example.test/b?streamMode=hls
        #EXTINF:-1 tvg-id="a" tvg-chno="2",Cinema
        /a
        """
        let channels = try PlaylistParser.parse(text, baseURL: base)
        XCTAssertEqual(channels.map(\.number), ["2", "10"])
        XCTAssertEqual(channels[1].name, "Comedy, etc")
        XCTAssertEqual(channels[0].streamURL.absoluteString, "https://example.test/a")
    }
    func testUnsafeURLsAreRejectedAndDuplicatesCollapsed() throws {
        let text = """
        #EXTM3U
        #EXTINF:-1 tvg-id="bad",Bad
        http://example.test/plaintext
        #EXTINF:-1 tvg-id="outside",Outside
        https://evil.test/movie
        #EXTINF:-1 tvg-id="ok",Good
        https://example.test/live
        #EXTINF:-1 tvg-id="ok",Duplicate
        https://example.test/live
        """
        XCTAssertEqual(try PlaylistParser.parse(text, baseURL: base).count, 1)
    }
    func testPlaylistMalformedAndEmpty() {
        XCTAssertThrowsError(try PlaylistParser.parse("garbage", baseURL: base))
        XCTAssertThrowsError(try PlaylistParser.parse("#EXTM3U", baseURL: base))
    }
    func testXMLTVUTCAndOffsetAgree() {
        XCTAssertEqual(XMLTVParser.date("20260926120000 -0400"), XMLTVParser.date("20260926160000 +0000"))
        XCTAssertEqual(XMLTVParser.date("20260926160000"), XMLTVParser.date("20260926160000 +0000"))
        XCTAssertNil(XMLTVParser.date("not a date"))
    }
    func testXMLTextEntitiesAndInvalidDurations() throws {
        let xml = """
        <tv><programme channel="a" start="20260926120000 +0000" stop="20260926130000 +0000"><title>Tom &amp; Jerry</title><desc>One &lt; two</desc></programme><programme channel="a" start="20260926130000 +0000" stop="20260926120000 +0000"><title>Invalid</title></programme></tv>
        """
        let p = try XMLTVParser.parse(Data(xml.utf8))
        XCTAssertEqual(p.count, 1); XCTAssertEqual(p[0].title, "Tom & Jerry"); XCTAssertEqual(p[0].summary, "One < two")
    }
    // Live Tunarr feed: one bare `&` inside an actor role attribute breaks the whole guide.
    let strayAmpersandXML = """
    <!DOCTYPE tv SYSTEM "xmltv.dtd"><?xmltv a & b?><tv><!-- Tom & Jerry --><programme channel="a" start="20260926120000 +0000" stop="20260926130000 +0000"><title>Tom & Jerry</title><sub-title><![CDATA[F & G]]></sub-title><desc>A &amp; B &lt; C &#38; D &#x26; E &amp</desc><credits><actor role="Deb (& Flo) (voice)">Someone</actor></credits></programme></tv>
    """
    func testXMLBareAmpersandsAreRepaired() throws {
        let p = try XMLTVParser.parse(Data(strayAmpersandXML.utf8))
        XCTAssertEqual(p.count, 1)
        XCTAssertEqual(p[0].title, "Tom & Jerry")
        XCTAssertEqual(p[0].summary, "A & B < C & D & E &amp")
    }
    func testRepairLeavesValidXMLAndSkipRegionsUntouched() {
        let valid = "<?pi & ?><tv><!-- a & b --><title>A &amp; &lt; &gt; &quot; &apos; &#38; &#x26;</title><![CDATA[c & d]]></tv>"
        XCTAssertNil(XMLTVParser.repairAmpersands(valid))
        let fixed = XMLTVParser.repairAmpersands(strayAmpersandXML) ?? ""
        for kept in ["<?xmltv a & b?>", "<!-- Tom & Jerry -->", "<![CDATA[F & G]]>", "&amp; B &lt; C &#38; D &#x26; E &amp;amp</desc>", #"role="Deb (&amp; Flo) (voice)""#, "Tom &amp; Jerry</title>"] {
            XCTAssertTrue(fixed.contains(kept), kept)
        }
        XCTAssertEqual(XMLTVParser.repairAmpersands("<tv>&#;&#xZZ;&"), "<tv>&amp;#;&amp;#xZZ;&amp;")
    }
    func testOversizedAfterRepairStillFails() {
        func feed(padding: Int) -> Data {
            Data(("<tv><programme channel=\"a\" start=\"20260926120000 +0000\" stop=\"20260926130000 +0000\"><title>" + String(repeating: "&", count: 500_000) + String(repeating: " ", count: padding) + "</title></programme></tv>").utf8)
        }
        XCTAssertEqual(try XMLTVParser.parse(feed(padding: 0)).count, 1)
        XCTAssertThrowsError(try XMLTVParser.parse(feed(padding: 7_400_000)))
    }
    func testGuideAssemblesAfterRepair() throws {
        let m3u = "#EXTM3U\n#EXTINF:-1 tvg-id=\"a\" tvg-chno=\"1\",Cartoons\nhttps://example.test/a\n"
        let guide = try GuideClient(baseURL: base).guide(playlist: Data(m3u.utf8), xml: Data(strayAmpersandXML.utf8))
        XCTAssertEqual(guide.channels.map(\.name), ["Cartoons"])
        XCTAssertEqual(guide.programmes.map(\.title), ["Tom & Jerry"])
    }
    func testTunarrStandardDTDIsNotResolved() throws {
        let xml = #"<!DOCTYPE tv SYSTEM "xmltv.dtd"><tv/>"#
        XCTAssertEqual(try XMLTVParser.parse(Data(xml.utf8)).count, 0)
    }
    func testXMLRejectsMalformedAndDTD() {
        for xml in ["<tv><programme></tv>", "<!DOCTYPE tv [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><tv/>", "<html/>", "<html><tv/></html>",
                    "<tv><programme>a & b</tv>", "<!DOCTYPE tv [<!ENTITY x 'y'>]><tv>a & b</tv>", "<tv><!-- a & b <title>c & d</title></tv>", "<tv/>&", "<tv>&#0;</tv>"] {
            XCTAssertThrowsError(try XMLTVParser.parse(Data(xml.utf8)), xml) { XCTAssertEqual($0 as? GuideError, .invalidXML) }
        }
        XCTAssertThrowsError(try XMLTVParser.parse(Data([0xFF, 0xFE, 0x3C, 0x74, 0x76, 0x2F, 0x3E])))
    }
    func testNowBoundaryAndClipping() {
        let channel = Channel(id: "a", number: "1", name: "Test", streamURL: base)
        let start = Date(timeIntervalSince1970: 0)
        let a = Programme(channelID: "a", title: "A", summary: "", start: start, end: start.addingTimeInterval(60))
        let b = Programme(channelID: "a", title: "B", summary: "", start: a.end, end: a.end.addingTimeInterval(60))
        let guide = Guide(channels: [channel], programmes: [b,a])
        XCTAssertEqual(guide.now(on: channel, at: a.end)?.title, "B")
        XCTAssertEqual(guide.visible(on: channel, from: a.end, to: b.end).count, 1)
    }
    func testPreviewResolvesFocusAgainstTheLatestSchedule() {
        let channel = Channel(id: "a", number: "1", name: "Cinema", streamURL: base)
        let start = Date(timeIntervalSince1970: 100)
        let first = Programme(channelID: "a", title: "First", summary: "", start: start, end: start.addingTimeInterval(60))
        let next = Programme(channelID: "a", title: "Next", summary: "", start: first.end, end: first.end.addingTimeInterval(60))
        let guide = Guide(channels: [channel], programmes: [first, next])
        XCTAssertEqual(guide.preview(on: channel, focusedID: nil, at: start), first)
        XCTAssertEqual(guide.preview(on: channel, focusedID: next.id, at: start), next)
        XCTAssertEqual(guide.preview(on: channel, focusedID: first.id, at: first.end), next)
        XCTAssertNil(guide.preview(on: channel, focusedID: nil, at: next.end))
        let updated = Programme(channelID: "a", title: "Revised", summary: "New", start: next.start, end: next.end)
        let refreshed = Guide(channels: [channel], programmes: [first, updated])
        XCTAssertEqual(refreshed.preview(on: channel, focusedID: next.id, at: start), updated)
        let removed = Guide(channels: [channel], programmes: [first])
        XCTAssertEqual(removed.preview(on: channel, focusedID: next.id, at: start), first)
    }
    func testUnknownChannelHasNoSchedule() {
        let channel = Channel(id: "missing", number: "1", name: "Test", streamURL: base)
        XCTAssertNil(Guide(channels: [channel], programmes: []).now(on: channel, at: Date()))
    }

    func testPlaylistUsesFallbackForBlankAttributes() throws {
        let text = """
        #EXTM3U
        #EXTINF:-1 tvg-id="one" tvg-chno="1" tvg-name="",Cinema
        /one
        #EXTINF:-1 tvg-id=" " channel-id="two" tvg-chno="2",News
        /two
        #EXTINF:-1 tvg-id="three" tvg-chno="3",Music
        /three
        """
        let channels = try PlaylistParser.parse(text, baseURL: base)
        XCTAssertEqual(channels.map(\.id), ["one", "two", "three"])
        XCTAssertEqual(channels.map(\.name), ["Cinema", "News", "Music"])
    }

    func testRepeatedListingsAndTranslationsDoNotDuplicateTheSlotOrText() throws {
        let slot = """
        <programme channel="a" start="20260926120000 +0000" stop="20260926130000 +0000">
          <title>News &amp; Weather</title><title lang="fr">Météo</title>
          <desc>Local forecast</desc><desc lang="fr">Prévisions</desc>
        </programme>
        """
        let playlist = Data("#EXTM3U\n#EXTINF:-1 tvg-id=\"a\",News\n/live".utf8)
        let guide = try GuideClient(baseURL: base).guide(playlist: playlist, xml: Data("<tv>\(slot)\(slot)</tv>".utf8))
        XCTAssertEqual(guide.programmes.map(\.title), ["News & Weather"])
        XCTAssertEqual(guide.programmes.map(\.summary), ["Local forecast"])
    }

    func testScheduleOutageDoesNotHideChannelsOrAcceptAnInvalidPlaylist() throws {
        let client = try GuideClient(baseURL: base)
        let playlist = Data("#EXTM3U\n#EXTINF:-1 tvg-id=\"a\",Cinema\n/live".utf8)
        for xml in [nil, Data("<tv><broken></tv>".utf8)] {
            let partial = try client.guide(playlist: playlist, xml: xml)
            XCTAssertEqual(partial.channels.map(\.streamURL), [base.appendingPathComponent("live")])
            XCTAssertTrue(partial.scheduleUnavailable)
            XCTAssertThrowsError(try client.guide(playlist: Data(), xml: xml))
        }
        XCTAssertFalse(try client.guide(playlist: playlist, xml: Data("<tv/>".utf8)).scheduleUnavailable)
    }

    func testRefreshKeepsOnlyCurrentChannelsAndRecoversFromFailures() {
        let a = Channel(id: "a", number: "1", name: "Cinema", streamURL: base)
        let b = Channel(id: "b", number: "2", name: "News", streamURL: base)
        let now = Date(timeIntervalSince1970: 100)
        let listings = [a,b].map { Programme(channelID: $0.id, title: $0.name, summary: "", start: now, end: now.addingTimeInterval(60)) }
        var state = GuideRefresh()
        state.record(.failure(URLError(.notConnectedToInternet)), at: now)
        XCTAssertNil(state.guide)
        XCTAssertNil(state.lastSuccess)
        XCTAssertTrue(state.warning?.contains("connection") == true)
        state.record(.success(Guide(channels: [a,b], programmes: listings)), at: now)
        state.record(.failure(GuideError.invalidPlaylist), at: now.addingTimeInterval(1))
        XCTAssertEqual(state.guide?.channels, [a,b])
        XCTAssertEqual(state.warning, GuideError.invalidPlaylist.localizedDescription)
        state.record(.success(Guide(channels: [b], programmes: [], scheduleUnavailable: true)), at: now.addingTimeInterval(2))
        XCTAssertEqual(state.guide?.programmes, [listings[1]])
        XCTAssertEqual(state.lastSuccess, now)
        XCTAssertTrue(state.warning?.contains("Schedule unavailable") == true)
        let recovery = now.addingTimeInterval(3)
        state.record(.success(Guide(channels: [b], programmes: [])), at: recovery)
        XCTAssertEqual(state.guide?.programmes, [])
        XCTAssertEqual(state.lastSuccess, recovery)
        XCTAssertNil(state.warning)
    }

    func testRulerTracksViewportAndStopsAtScheduleEnd() {
        let now = Date(timeIntervalSince1970: 0)
        func ticks(_ offset: CGFloat, end: Double = 864000, width: CGFloat = 360, scale: CGFloat = 0.1) -> [Double] {
            Guide.rulerTicks(now: now, end: now.addingTimeInterval(end), offset: offset,
                             width: width, inset: 20, pointsPerSecond: scale).map(\.timeIntervalSince1970)
        }
        XCTAssertEqual(ticks(0), [0, 1800, 3600])
        XCTAssertEqual(ticks(740), [5400, 7200, 9000, 10800, 12600])
        XCTAssertEqual(ticks(740, end: 9000), [5400, 7200])
        XCTAssertEqual(ticks(-15), [0, 1800, 3600])
        XCTAssertEqual(ticks(20, width: 720, scale: 0.2), [0, 1800, 3600, 5400])
        XCTAssertTrue(ticks(0, end: 0).isEmpty)
        XCTAssertTrue(ticks(0, end: -1).isEmpty)
    }

    func testInterleavedSchedulesKeepTheirOwnOrderGapsAndOverlaps() {
        let a = Channel(id: "a", number: "1", name: "Cinema", streamURL: base)
        let b = Channel(id: "b", number: "2", name: "News", streamURL: base)
        let start = Date(timeIntervalSince1970: 0)
        func listing(_ channel: Channel, _ offset: Double) -> Programme {
            Programme(channelID: channel.id, title: channel.name, summary: "",
                      start: start.addingTimeInterval(offset), end: start.addingTimeInterval(offset + 60))
        }
        let first = listing(a, 0), overlap = listing(a, 30), later = listing(a, 120), other = listing(b, 0)
        let guide = Guide(channels: [a,b], programmes: [later, overlap, other, first])
        XCTAssertEqual(guide.schedule(for: a), [first, overlap, later])
        XCTAssertEqual(guide.schedule(for: b), [other])
        XCTAssertEqual(guide.now(on: a, at: overlap.start), first)
        XCTAssertNil(guide.now(on: a, at: overlap.end))
    }

    func testNeighborFollowsGuideOrderAndWraps() {
        let channels = ["a", "b", "c"].map { Channel(id: $0, number: $0, name: $0, streamURL: base) }
        let order = Guide(channels: channels, programmes: []).orderedChannels(favorites: ["c"])
        XCTAssertEqual(order.neighbor(of: "a", step: 1)?.id, "b")
        XCTAssertEqual(order.neighbor(of: "a", step: -1)?.id, "c")
        XCTAssertEqual(order.neighbor(of: "c", step: -1)?.id, "b")
        XCTAssertEqual(order.neighbor(of: "b", step: 1)?.id, "c")
        XCTAssertEqual([channels[0]].neighbor(of: "a", step: 1), channels[0])
        XCTAssertNil(order.neighbor(of: "missing", step: 1))
        XCTAssertNil([Channel]().neighbor(of: "a", step: -1))
    }

    func testRemainingMinutesOnlyDuringLiveWindow() {
        let start = Date(timeIntervalSince1970: 0)
        let show = Programme(channelID: "a", title: "News", summary: "", start: start, end: start.addingTimeInterval(61))
        XCTAssertNil(show.minutesLeft(at: start.addingTimeInterval(-1)))
        XCTAssertEqual(show.minutesLeft(at: start), 2)
        XCTAssertEqual(show.minutesLeft(at: start.addingTimeInterval(1)), 1)
        XCTAssertNil(show.minutesLeft(at: show.end))
    }

    func testConcurrentFeedsKeepTimestampOffsetsLocalToEachListing() async throws {
        func feed(_ offset: String) -> Data {
            Data("""
            <tv>
              <programme channel="a" start="20260926120000 \(offset)" stop="20260926180000"><title>First</title></programme>
              <programme channel="a" start="20260926180000" stop="20260926210000 +0200"><title>Second</title></programme>
            </tv>
            """.utf8)
        }
        let east = feed("+0200"), west = feed("-0400")
        async let e = XMLTVParser.parse(east)
        async let w = XMLTVParser.parse(west)
        let (first, second) = try await (e, w)
        XCTAssertEqual(first.map { $0.end.timeIntervalSince($0.start) }, [28800, 3600])
        XCTAssertEqual(second.map { $0.end.timeIntervalSince($0.start) }, [7200, 3600])
    }
}
