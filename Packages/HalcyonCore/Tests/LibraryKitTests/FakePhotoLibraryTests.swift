import CryptoKit
import XCTest
import LibraryKit
import LibraryKitTesting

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
}
