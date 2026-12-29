import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import ZooTVCore

final class TopShelfTests: XCTestCase {
    let base = URL(string: "https://example.test")!
    func programme(icon: String?) throws -> Programme {
        let tag = icon.map { "<icon src=\"\($0)\"/>" } ?? ""
        let xml = "<tv><programme channel=\"a\" start=\"20260926120000 +0000\" stop=\"20260926130000 +0000\"><title>Show</title>\(tag)</programme></tv>"
        return try XCTUnwrap(XMLTVParser.parse(Data(xml.utf8), baseURL: base).first)
    }
    func testShelfTitlesHandleUnnumberedChannelsAndMissingTitles() throws {
        let channel = Channel(id: "a", number: "", name: "Cinema", streamURL: base)
        let entry = try programme(icon: nil)
        XCTAssertEqual(channel.shelfTitle(entry), "Show")
        let blank = Programme(channelID: "a", title: "", summary: "", start: entry.start, end: entry.end)
        XCTAssertEqual(channel.shelfTitle(blank), "Cinema")
        let numbered = Channel(id: "a", number: "5", name: "News", streamURL: base)
        XCTAssertEqual(numbered.shelfTitle(blank), "5 · News")
        XCTAssertEqual(numbered.shelfTitle(entry), "5 · Show")
    }
    func testLargePosterDownsamplesAtDisplayResolution() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1920, height: 2880, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let jpeg = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(jpeg, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(jpeg))
        let poster = try XCTUnwrap(PosterLoader.thumbnail(data as Data, maxPixels: 432))
        XCTAssertEqual(poster.width, 288)
        XCTAssertEqual(poster.height, 432)
        XCTAssertNil(PosterLoader.thumbnail(Data(), maxPixels: 432))
    }

    func testPosterIconParsed() throws {
        XCTAssertEqual(try programme(icon: "https://example.test/api/programs/1/artwork/poster").artworkURL?.absoluteString,
                       "https://example.test/api/programs/1/artwork/poster")
    }
    func testGenericTunarrIconRejected() throws {
        XCTAssertNil(try programme(icon: "https://example.test/images/tunarr.png").artworkURL)
    }
    func testOffHostOrInsecureIconRejected() throws {
        XCTAssertNil(try programme(icon: "http://example.test/api/programs/1/artwork/poster").artworkURL)
        XCTAssertNil(try programme(icon: "https://evil.test/api/programs/1/artwork/poster").artworkURL)
        XCTAssertNil(try programme(icon: "https://user:pw@example.test/api/programs/1/artwork/poster").artworkURL)
        XCTAssertNil(try programme(icon: "https://example.test:8443/api/programs/1/artwork/poster").artworkURL)
    }
    func testMissingIconIsNil() throws {
        XCTAssertNil(try programme(icon: nil).artworkURL)
    }
    func testDeepLinkRoundTrip() {
        XCTAssertEqual(DeepLink.channelID(from: DeepLink.play(channel: "C100.145.tunarr.com")), "C100.145.tunarr.com")
        XCTAssertEqual(DeepLink.channelID(from: URL(string: "zootv://play?channel=a%20b")!), "a b")
    }
    func testDeepLinkRejectsWrongSchemeHostOrMissingChannel() {
        for bad in ["https://play?channel=x", "zootv://guide?channel=x", "zootv://play", "zootv://play?channel="] {
            XCTAssertNil(DeepLink.channelID(from: URL(string: bad)!), bad)
        }
    }
}
