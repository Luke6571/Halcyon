import AVFoundation
import XCTest
import TestSupport

final class VideoFixturesTests: XCTestCase {
    func test_fixtureClip_hasDurationAndFrames() async throws {
        let url = try await VideoFixtures.solidClip(gray: 0.5, seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 2, accuracy: 0.1)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 1)
    }
}
