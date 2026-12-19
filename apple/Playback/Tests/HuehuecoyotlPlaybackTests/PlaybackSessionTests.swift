import AVFoundation
import HuehuecoyotlPlayback
import XCTest

final class PlaybackSessionTests: XCTestCase {
    @MainActor
    func testReplacementPlaysAudioAndCloseClearsCurrentItem() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeAudioFixture(to: url)
        let source = try XCTUnwrap(MediaSource(fileURL: url))
        let missing = try XCTUnwrap(MediaSource(fileURL: url.appendingPathExtension("missing.wav")))

        let session = PlaybackSession()
        session.player.isMuted = true
        let advanced = expectation(description: "The replacement item advances in playback")
        let observer = session.player.addBoundaryTimeObserver(
            forTimes: [NSValue(time: CMTime(value: 1, timescale: 4))],
            queue: .main
        ) { advanced.fulfill() }
        defer { session.player.removeTimeObserver(observer) }

        session.open(missing)
        session.open(source)

        await fulfillment(of: [advanced], timeout: 8)
        XCTAssertEqual(session.state, .ready(source))
        XCTAssertGreaterThanOrEqual(session.player.currentTime().seconds, 0.25)

        session.close()
        XCTAssertEqual(session.state, .idle)
        XCTAssertNil(session.player.currentItem)
    }

    @MainActor
    func testOpeningAtSavedPositionSeeksBeforePlaying() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeAudioFixture(to: url)
        let source = try XCTUnwrap(MediaSource(fileURL: url))
        let session = PlaybackSession()
        session.player.isMuted = true
        let ready = expectation(description: "The item is ready at its saved position")
        let observation = session.$state.sink { state in
            guard state == .ready(source) else { return }
            XCTAssertEqual(session.player.currentTime().seconds, 1, accuracy: 0.05)
            ready.fulfill()
        }
        defer { observation.cancel() }

        session.open(source, startAt: 1)
        await fulfillment(of: [ready], timeout: 8)
        session.close()
    }

    @MainActor
    func testMissingMediaReportsFailureAndDetachesItem() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")
        let source = try XCTUnwrap(MediaSource(fileURL: url))
        let session = PlaybackSession()
        let failed = expectation(description: "The unreadable item reports failure")
        let observation = session.$state.sink { state in
            if case .failed(let failedSource, let message) = state {
                XCTAssertEqual(failedSource, source)
                XCTAssertFalse(message.isEmpty)
                failed.fulfill()
            }
        }
        defer { observation.cancel() }

        session.open(source)
        await fulfillment(of: [failed], timeout: 8)
        XCTAssertNil(session.player.currentItem)
    }

    private func writeAudioFixture(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200))
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<Int(buffer.frameLength) {
            channel[frame] = 0.1 * sin(2 * .pi * 440 * Float(frame) / 44_100)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
