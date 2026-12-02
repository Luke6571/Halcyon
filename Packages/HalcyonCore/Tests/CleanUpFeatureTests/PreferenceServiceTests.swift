import XCTest
import CleanUpFeature
import HalcyonStore
import PreferenceKit
import TestSupport

/// A usable feature snapshot: removes lean on the first dimension, keeps away from it.
func preferenceVector(remove: Bool, _ i: Int) -> [Float] {
    var v = [Float](repeating: 0, count: PreferenceFeatures.dimension)
    v[0] = remove ? 1 : -1
    v[1 + i % 20] = 0.1
    return v
}

func preferenceSnapshot(remove: Bool, _ i: Int) -> FeatureSnapshot {
    FeatureSnapshot(version: PreferenceFeatures.mobileCLIPVersion, values: preferenceVector(remove: remove, i))
}

/// Writes `count` keep and `count` remove `train` labels.
func recordTrainLabels(_ cache: AnalysisCache, count: Int = 20) throws {
    for i in 0..<count {
        try cache.recordLabel(assetID: "tk\(i)", isRemove: false, source: "train", features: preferenceSnapshot(remove: false, i))
        try cache.recordLabel(assetID: "tr\(i)", isRemove: true, source: "train", features: preferenceSnapshot(remove: true, i))
    }
}

@MainActor
final class PreferenceServiceTests: XCTestCase {
    func test_retrainNow_publishesSnapshotAndIncrementsGeneration() async throws {
        let cache = try AnalysisCache(path: ":memory:")
        let service = PreferenceService(cache: cache)
        XCTAssertNil(service.snapshot)
        XCTAssertEqual(service.generation, 0)
        await service.retrainNow()
        XCTAssertEqual(service.generation, 1)
        XCTAssertEqual(service.snapshot?.generation, 1)
        XCTAssertFalse(service.status.suggestionsActive)
        try recordTrainLabels(cache)
        await service.retrainNow()
        XCTAssertEqual(service.generation, 2)
        XCTAssertTrue(service.status.suggestionsActive)
        XCTAssertEqual(service.status.trainKeep, 20)
        XCTAssertEqual(service.status.trainRemove, 20)
    }

    func test_service_retrainsAfterDebounce() async throws {
        let cache = try AnalysisCache(path: ":memory:")
        let service = PreferenceService(cache: cache, debounce: .milliseconds(50))
        service.start()
        try recordTrainLabels(cache)
        try await withTimeout(2) {
            while await !service.status.suggestionsActive {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        XCTAssertNotNil(service.snapshot)
        XCTAssertGreaterThanOrEqual(service.generation, 1)
    }

    func test_start_trainsOnceAtLaunch() async throws {
        let cache = try AnalysisCache(path: ":memory:")
        try recordTrainLabels(cache)
        let service = PreferenceService(cache: cache, debounce: .seconds(60))
        service.start()
        try await withTimeout(2) {
            while await service.snapshot == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        XCTAssertTrue(service.status.suggestionsActive)
    }
}
