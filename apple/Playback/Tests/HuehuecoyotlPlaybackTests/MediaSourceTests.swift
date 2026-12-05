import Foundation
import HuehuecoyotlPlayback
import XCTest

final class MediaSourceTests: XCTestCase {
    func testHTTPSAddressKeepsEscapedPathAndQuery() throws {
        let source = try XCTUnwrap(MediaSource(
            httpsAddress: "  https://media.example.com/a%20movie.m3u8?token=a%2Bb\n"
        ))
        XCTAssertEqual(
            source.url.absoluteString,
            "https://media.example.com/a%20movie.m3u8?token=a%2Bb"
        )
        XCTAssertEqual(source.title, "media.example.com")
    }

    func testRejectsUnsupportedAndMalformedAddresses() {
        let invalid = [
            "", "example.com/video", "https:///video", "http://example.com/video",
            "https://user:password@example.com/video", "https://example.com:65536/video",
            "file:///tmp/video.mp4"
        ]
        for address in invalid {
            XCTAssertNil(MediaSource(httpsAddress: address), address)
        }
    }

    func testFileTitleAndDirectoryRejection() throws {
        let file = URL(fileURLWithPath: "/tmp/Ein Film 🎞.mp4", isDirectory: false)
        let source = try XCTUnwrap(MediaSource(fileURL: file))
        XCTAssertEqual(source.title, "Ein Film 🎞.mp4")
        XCTAssertNil(MediaSource(fileURL: file.deletingLastPathComponent()))
        XCTAssertNil(MediaSource(fileURL: try XCTUnwrap(URL(string: "https://example.com/video"))))
    }
}
