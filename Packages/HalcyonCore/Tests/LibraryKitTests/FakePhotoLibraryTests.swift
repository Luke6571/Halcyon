@preconcurrency import AVFoundation
import CryptoKit
import XCTest
import LibraryKit
import LibraryKitTesting
import TestSupport

final class FakePhotoLibraryTests: XCTestCase {
    private func date(_ month: Int, _ day: Int) -> Date {
        var c = DateComponents()
        c.year = 2024; c.month = month; c.day = day
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: c)!
    }

    private func asset(_ id: String, _ d: Date) -> AssetInfo {
        AssetInfo(id: id, creationDate: d, modificationDate: d, mediaType: .image,
                  pixelWidth: 100, pixelHeight: 100, fileSize: 10,
                  isFavorite: false, isScreenshot: false, isInUserAlbum: false, hasAdjustments: false)
    }

    func test_assetsInRange_filtersHalfOpenAndSorts() async throws {
        let lib = FakePhotoLibrary(assets: [
            asset("c", date(2, 1)), asset("b", date(1, 15)), asset("a", date(1, 1)),
        ])
        let range = DateRange(start: date(1, 1), end: date(2, 1))
        let result = try await lib.assets(in: range, mediaTypes: [.image])
        XCTAssertEqual(result.map(\.id), ["a", "b"])
    }

    func test_delete_ignoresMissingIds() async throws {
        let lib = FakePhotoLibrary(assets: [asset("a", date(1, 1))])
        let deleted = try await lib.delete(ids: ["a", "zzz"])
        XCTAssertEqual(deleted, ["a"])
        let range = DateRange(start: date(1, 1), end: date(2, 1))
        let remaining = try await lib.assets(in: range, mediaTypes: [.image])
        XCTAssertTrue(remaining.isEmpty)
    }

    func test_delete_cancel_throwsUserCancelled() async throws {
        let lib = FakePhotoLibrary(assets: [asset("a", date(1, 1))], deleteBehavior: .cancel)
        do {
            _ = try await lib.delete(ids: ["a"])
            XCTFail("expected throw")
        } catch let e as LibraryError {
            guard case .userCancelled = e else { return XCTFail("wrong error \(e)") }
        }
    }

    func test_originalSHA256_hashesStoredData_andCountsRequests() async throws {
        let bytes = Data((0..<1000).map { UInt8($0 % 251) })
        let lib = FakePhotoLibrary(assets: [asset("a", date(1, 1))], originals: ["a": bytes])
        let sha = try await lib.originalSHA256(for: "a")
        XCTAssertEqual(sha, Data(SHA256.hash(data: bytes)))
        let requests = await lib.originalRequests
        XCTAssertEqual(requests, ["a": 1])
        do {
            _ = try await lib.originalSHA256(for: "missing")
            XCTFail("expected throw")
        } catch LibraryError.unavailable(let id) {
            XCTAssertEqual(id, "missing")
        }
    }

    func test_assetsInRange_throwsNotAuthorized_unlessFullAccess() async throws {
        for status in [AuthStatus.limited, .denied, .notDetermined] {
            let lib = FakePhotoLibrary(assets: [asset("a", date(1, 1))], authStatus: status)
            do {
                _ = try await lib.assets(in: DateRange(start: date(1, 1), end: date(2, 1)), mediaTypes: [.image])
                XCTFail("expected notAuthorized for \(status)")
            } catch LibraryError.notAuthorized {
            }
        }
    }

    func test_fake_lowQualityVideo_respectsNetwork() async throws {
        let url = try await VideoFixtures.solidClip(gray: 0.4, seconds: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let lib = FakePhotoLibrary(videos: ["v": url], iCloudOnlyVideos: ["v"])
        let offline = try await lib.lowQualityVideo(for: "v", allowNetwork: false, timeout: 5)
        XCTAssertNil(offline)
        let online = try await lib.lowQualityVideo(for: "v", allowNetwork: true, timeout: 5)
        XCTAssertNotNil(online)
        let missing = try await lib.lowQualityVideo(for: "x", allowNetwork: true, timeout: 5)
        XCTAssertNil(missing)
        let n = await lib.videoRequests["v"]
        XCTAssertEqual(n, 2)
    }

    func test_fake_playerItem() async throws {
        let url = try await VideoFixtures.solidClip(gray: 0.4, seconds: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let lib = FakePhotoLibrary(videos: ["v": url])
        let item = try await lib.playerItem(for: "v")
        XCTAssertNotNil(item.asset as? AVURLAsset)
        do { _ = try await lib.playerItem(for: "x"); XCTFail("expected throw") } catch {}
    }

    func test_assetInfo_defaultsKeepPhotoCallSites() {
        let a = asset("a", date(1, 1))
        XCTAssertNil(a.duration)
        XCTAssertFalse(a.isScreenRecording)
        let v = AssetInfo(id: "v", creationDate: nil, modificationDate: nil, mediaType: .video,
                          pixelWidth: 1, pixelHeight: 1, fileSize: nil, isFavorite: false,
                          isScreenshot: false, isInUserAlbum: false, hasAdjustments: false,
                          duration: 3.5, isScreenRecording: true)
        XCTAssertEqual(v.duration, 3.5)
        XCTAssertTrue(v.isScreenRecording)
    }
}
