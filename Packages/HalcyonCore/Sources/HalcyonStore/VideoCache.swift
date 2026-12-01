import Foundation
import GRDB

/// Opaque per-video blob storage (table `videoAnalysis`, migration v6). VideoKit layers the typed
/// `VideoSignals` API on top, so HalcyonStore needs no dependency on it.
extension AnalysisCache {
    /// Returns nil on a miss, a changed modification date or a different `revision`.
    public func fetchVideoBlobAsync(assetID: String, modificationDate: Date?, revision: Int) async throws -> Data? {
        try await dbQueue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM videoAnalysis WHERE assetID = ?", arguments: [assetID])
            else { return nil }
            let stored: Double? = row["modificationDate"]
            guard stored == modificationDate?.timeIntervalSince1970 else { return nil }
            let stored_revision: Int = row["revision"]
            guard stored_revision == revision else { return nil }
            return row["signals"]
        }
    }

    public func upsertVideoBlobAsync(assetID: String, modificationDate: Date?, revision: Int, _ blob: Data) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO videoAnalysis (assetID, modificationDate, revision, signals, createdAt)
                VALUES (?, ?, ?, ?, ?)
                """, arguments: [assetID, modificationDate?.timeIntervalSince1970, revision, blob,
                                 Date().timeIntervalSince1970])
        }
    }
}
