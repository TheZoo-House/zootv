import XCTest
import AVFoundation
@testable import ZooTV

final class PlaybackLifecycleTests: XCTestCase {
    @MainActor private func makeModel() -> PlaybackModel {
        // A missing local file exercises the real player lifecycle without starting a live stream.
        let channel = Channel(id: "test", number: "1", name: "Test",
                              streamURL: URL(fileURLWithPath: "/zootv-test-missing.m3u8"))
        let model = PlaybackModel(channel: channel)
        model.tune(channel)
        return model
    }

    @MainActor func testTemporaryInactivityKeepsPlayerItemAndPicture() {
        let model = makeModel()
        defer { model.stop() }
        let item = model.player.currentItem
        let session = model.session.id
        model.hasPicture = true

        model.scenePhaseChanged(.inactive)
        XCTAssertTrue(model.player.currentItem === item, "An overlay must not remove the stream")
        XCTAssertEqual(model.session.id, session)
        XCTAssertTrue(model.hasPicture, "An overlay must not blank the picture")

        model.scenePhaseChanged(.active)
        XCTAssertTrue(model.player.currentItem === item, "Dismissing an overlay must not re-tune")
        XCTAssertEqual(model.session.id, session)
        XCTAssertTrue(model.hasPicture)
    }

    @MainActor func testTemporaryInactivityPreservesViewerPause() {
        let model = makeModel()
        defer { model.stop() }
        model.togglePause()
        let item = model.player.currentItem
        let session = model.session.id

        model.scenePhaseChanged(.inactive)
        model.scenePhaseChanged(.active)

        XCTAssertTrue(model.player.currentItem === item)
        XCTAssertEqual(model.session.id, session)
        XCTAssertEqual(model.session.phase, .paused)
        XCTAssertEqual(model.player.rate, 0)
    }

    @MainActor func testBackgroundReleasesItemAndReturnRetunesOnce() {
        let model = makeModel()
        defer { model.stop() }
        let oldSession = model.session.id
        model.hasPicture = true

        model.scenePhaseChanged(.inactive)
        model.scenePhaseChanged(.background)
        XCTAssertNil(model.player.currentItem)
        XCTAssertEqual(model.session.phase, .stopped)
        XCTAssertNotEqual(model.session.id, oldSession)
        XCTAssertFalse(model.hasPicture)

        model.scenePhaseChanged(.inactive)
        XCTAssertNil(model.player.currentItem, "Returning through inactive must not start a stream")
        model.scenePhaseChanged(.active)
        XCTAssertNotNil(model.player.currentItem)
        XCTAssertEqual(model.session.phase, .waiting)
        let resumedSession = model.session.id
        model.scenePhaseChanged(.active)
        XCTAssertEqual(model.session.id, resumedSession)
    }

    @MainActor func testBackgroundPauseReleasesItemUntilExplicitResume() {
        let model = makeModel()
        defer { model.stop() }
        model.togglePause()
        model.scenePhaseChanged(.background)
        model.scenePhaseChanged(.active)
        XCTAssertNil(model.player.currentItem)
        XCTAssertTrue(model.needsResume)
        model.togglePause()
        XCTAssertNotNil(model.player.currentItem)
        XCTAssertEqual(model.session.phase, .waiting)
    }

    @MainActor func testTemporaryInactivityPreservesPlaybackError() {
        let model = makeModel()
        defer { model.stop() }
        model.stop()
        model.error = "Playback failed"
        let session = model.session.id

        model.scenePhaseChanged(.inactive)
        model.scenePhaseChanged(.active)

        XCTAssertNil(model.player.currentItem)
        XCTAssertEqual(model.session.id, session)
        XCTAssertEqual(model.error, "Playback failed")
    }

    @MainActor func testWatchPausedOrUpdatedChannelReturnsToLiveWithoutRestartingHealthyStream() throws {
        let model = makeModel()
        defer { model.stop() }
        let original = model.channel
        let initial = model.session.id
        model.watch(original)
        XCTAssertEqual(model.session.id, initial)
        model.togglePause()
        model.watch(original)
        XCTAssertNotEqual(model.session.id, initial)
        XCTAssertEqual(model.session.phase, .waiting)
        let resumed = model.session.id
        model.channel = Channel(id: original.id, number: "1", name: "New", streamURL: original.streamURL.appendingPathExtension("new"))
        model.watch(model.channel)
        XCTAssertNotEqual(model.session.id, resumed)
        let asset = try XCTUnwrap(model.player.currentItem?.asset as? AVURLAsset)
        XCTAssertEqual(asset.url, model.channel.streamURL)
    }

    @MainActor func testTerminalNotificationsOnlyRecoverTheCurrentItem() throws {
        // Local silence keeps the item valid without an external stream or a competing missing-file failure.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 80000))
        silence.frameLength = silence.frameCapacity
        let samples = try XCTUnwrap(silence.floatChannelData?.pointee)
        samples.update(repeating: 0, count: Int(silence.frameLength))
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: silence)
        let channel = Channel(id: "test", number: "1", name: "Test", streamURL: url)
        let model = PlaybackModel(channel: channel)
        defer { model.stop() }
        model.tune(channel)
        let stale = try XCTUnwrap(model.player.currentItem)
        model.tune(channel)
        let current = try XCTUnwrap(model.player.currentItem)
        let changed = expectation(description: "A terminal notification replaces the active item")
        let observation = model.player.observe(\.currentItem, options: [.new]) { player, _ in
            if player.currentItem != nil { changed.fulfill() }
        }
        defer { observation.invalidate() }
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: stale)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: current)
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: current)
        wait(for: [changed], timeout: 2)
        XCTAssertNotNil(model.player.currentItem)
        XCTAssertFalse(model.player.currentItem === current)
        XCTAssertNil(model.error)
    }
}
