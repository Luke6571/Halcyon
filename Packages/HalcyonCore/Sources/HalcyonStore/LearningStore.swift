import AnalysisKit
import Foundation
import GRDB

public struct FeatureSnapshot: Sendable, Hashable {
    public let version: Int
    public let values: [Float]
    public init(version: Int, values: [Float]) { self.version = version; self.values = values }
}

public struct SingleSample: Sendable {
    public let labelID: Int64
    public let assetID: String
    public let isRemove: Bool
    public let source: String
    public let features: FeatureSnapshot
    public init(labelID: Int64, assetID: String, isRemove: Bool, source: String, features: FeatureSnapshot) {
        self.labelID = labelID; self.assetID = assetID; self.isRemove = isRemove
        self.source = source; self.features = features
    }
}

public struct PairSample: Sendable {
    public let winnerID: String
    public let loserID: String
    public let source: String
    public let winner: FeatureSnapshot
    public let loser: FeatureSnapshot
    public init(winnerID: String, loserID: String, source: String, winner: FeatureSnapshot, loser: FeatureSnapshot) {
        self.winnerID = winnerID; self.loserID = loserID; self.source = source
        self.winner = winner; self.loser = loser
    }
}

extension AnalysisCache {
    // MARK: Embeddings

    public func fetchEmbeddingAsync(assetID: String, modificationDate: Date?, embedderID: String) async throws -> [Float]? {
        try await dbQueue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM embedding WHERE assetID = ?", arguments: [assetID])
            else { return nil }
            let stored: Double? = row["modificationDate"]
            let id: String = row["embedderID"]
            guard stored == modificationDate?.timeIntervalSince1970, id == embedderID else { return nil }
            return EmbeddingMath.floats(fromFloat16: row["vector"])
        }
    }

    public func upsertEmbeddingAsync(assetID: String, modificationDate: Date?, embedderID: String,
                                     _ vector: [Float]) async throws {
        let blob = EmbeddingMath.float16Data(vector)
        try await dbQueue.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO embedding (assetID, modificationDate, embedderID, vector, createdAt)
                VALUES (?, ?, ?, ?, ?)
                """, arguments: [assetID, modificationDate?.timeIntervalSince1970, embedderID, blob,
                                 Date().timeIntervalSince1970])
        }
    }

    public func embeddedAssetIDsAsync(embedderID: String) async throws -> [String] {
        try await dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT assetID FROM embedding WHERE embedderID = ?", arguments: [embedderID])
        }
    }

    // MARK: Labels

    @discardableResult
    public func recordLabel(assetID: String, isRemove: Bool, source: String, features: FeatureSnapshot?) throws -> Int64 {
        let id = try dbQueue.write { db in try Self.insertLabel(db, assetID, isRemove, source, features) }
        changeContinuation.yield()
        return id
    }

    @discardableResult
    public func recordLabelAsync(assetID: String, isRemove: Bool, source: String, features: FeatureSnapshot?) async throws -> Int64 {
        let id = try await dbQueue.write { db in try Self.insertLabel(db, assetID, isRemove, source, features) }
        changeContinuation.yield()
        return id
    }

    private static func insertLabel(_ db: Database, _ assetID: String, _ isRemove: Bool, _ source: String,
                                    _ features: FeatureSnapshot?) throws -> Int64 {
        try db.execute(sql: "INSERT INTO labels (assetID, label, source, createdAt) VALUES (?, ?, ?, ?)",
                       arguments: [assetID, isRemove ? "remove" : "keep", source, Date().timeIntervalSince1970])
        let id = db.lastInsertedRowID
        if let f = features {
            try db.execute(sql: "INSERT INTO labelFeatures (labelID, featureVersion, vector) VALUES (?, ?, ?)",
                           arguments: [id, f.version, EmbeddingMath.float16Data(f.values)])
        }
        return id
    }

    public func deleteLabel(id: Int64) throws {
        try dbQueue.write { db in try db.execute(sql: "DELETE FROM labels WHERE id = ?", arguments: [id]) }
        changeContinuation.yield()
    }

    public func deleteLabelAsync(id: Int64) async throws {
        try await dbQueue.write { db in try db.execute(sql: "DELETE FROM labels WHERE id = ?", arguments: [id]) }
        changeContinuation.yield()
    }

    public func deleteLabels(assetID: String, source: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM labels WHERE assetID = ? AND source = ?", arguments: [assetID, source])
        }
        changeContinuation.yield()
    }

    private static let latestLabelSQL = """
        FROM labels l WHERE l.id = (
            SELECT id FROM labels WHERE assetID = l.assetID ORDER BY createdAt DESC, id DESC LIMIT 1)
        """

    public func trainingSinglesAsync() async throws -> [SingleSample] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT l.id, l.assetID, l.label, l.source, f.featureVersion, f.vector
                FROM labels l JOIN labelFeatures f ON f.labelID = l.id
                WHERE l.id = (
                    SELECT id FROM labels WHERE assetID = l.assetID ORDER BY createdAt DESC, id DESC LIMIT 1)
                ORDER BY l.id
                """)
            return rows.compactMap { row -> SingleSample? in
                guard let values = EmbeddingMath.floats(fromFloat16: row["vector"]) else { return nil }
                let label: String = row["label"]
                return SingleSample(labelID: row["id"], assetID: row["assetID"], isRemove: label == "remove",
                                    source: row["source"],
                                    features: FeatureSnapshot(version: row["featureVersion"], values: values))
            }
        }
    }

    public func latestLabelsAsync() async throws -> [String: Bool] {
        try await dbQueue.read { db in
            var out: [String: Bool] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT l.assetID, l.label \(Self.latestLabelSQL)") {
                let label: String = row["label"]
                out[row["assetID"]] = label == "remove"
            }
            return out
        }
    }

    public func labelledAssetIDsAsync(source: String) async throws -> Set<String> {
        try await dbQueue.read { db in
            Set(try String.fetchAll(db, sql: "SELECT DISTINCT assetID FROM labels WHERE source = ?", arguments: [source]))
        }
    }

    // MARK: Pairs

    public func recordPair(winnerID: String, loserID: String, source: String,
                           winner: FeatureSnapshot, loser: FeatureSnapshot) throws {
        try dbQueue.write { db in try Self.insertPair(db, winnerID, loserID, source, winner, loser) }
        changeContinuation.yield()
    }

    public func recordPairAsync(winnerID: String, loserID: String, source: String,
                                winner: FeatureSnapshot, loser: FeatureSnapshot) async throws {
        try await dbQueue.write { db in try Self.insertPair(db, winnerID, loserID, source, winner, loser) }
        changeContinuation.yield()
    }

    private static func insertPair(_ db: Database, _ winnerID: String, _ loserID: String, _ source: String,
                                   _ winner: FeatureSnapshot, _ loser: FeatureSnapshot) throws {
        try db.execute(sql: """
            INSERT OR IGNORE INTO pairLabels
            (winnerID, loserID, source, createdAt, featureVersion, winnerVector, loserVector)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, arguments: [winnerID, loserID, source, Date().timeIntervalSince1970, winner.version,
                             EmbeddingMath.float16Data(winner.values), EmbeddingMath.float16Data(loser.values)])
    }

    /// Removes one pair label (used by Train's undo).
    public func deletePair(winnerID: String, loserID: String, source: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "DELETE FROM pairLabels WHERE winnerID = ? AND loserID = ? AND source = ?",
                           arguments: [winnerID, loserID, source])
        }
        changeContinuation.yield()
    }

    public func deletePairAsync(winnerID: String, loserID: String, source: String) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM pairLabels WHERE winnerID = ? AND loserID = ? AND source = ?",
                           arguments: [winnerID, loserID, source])
        }
        changeContinuation.yield()
    }

    public func trainingPairsAsync() async throws -> [PairSample] {
        try await dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM pairLabels ORDER BY id").compactMap { row -> PairSample? in
                guard let w = EmbeddingMath.floats(fromFloat16: row["winnerVector"]),
                      let l = EmbeddingMath.floats(fromFloat16: row["loserVector"]) else { return nil }
                let v: Int = row["featureVersion"]
                return PairSample(winnerID: row["winnerID"], loserID: row["loserID"], source: row["source"],
                                  winner: FeatureSnapshot(version: v, values: w),
                                  loser: FeatureSnapshot(version: v, values: l))
            }
        }
    }

    public func pairKeysAsync() async throws -> Set<String> {
        try await dbQueue.read { db in
            Set(try Row.fetchAll(db, sql: "SELECT winnerID, loserID FROM pairLabels").map { row in
                let a: String = row["winnerID"], b: String = row["loserID"]
                return a < b ? "\(a)|\(b)" : "\(b)|\(a)"
            })
        }
    }

    // MARK: Marks

    public func mark(_ assetID: String) throws {
        try dbQueue.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO marked (assetID, createdAt) VALUES (?, ?)",
                           arguments: [assetID, Date().timeIntervalSince1970])
        }
        changeContinuation.yield()
    }

    public func unmark(_ assetID: String) throws {
        try dbQueue.write { db in try db.execute(sql: "DELETE FROM marked WHERE assetID = ?", arguments: [assetID]) }
        changeContinuation.yield()
    }

    public func markAsync(_ assetID: String) async throws {
        try await dbQueue.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO marked (assetID, createdAt) VALUES (?, ?)",
                           arguments: [assetID, Date().timeIntervalSince1970])
        }
        changeContinuation.yield()
    }

    public func unmarkAsync(_ assetID: String) async throws {
        try await dbQueue.write { db in try db.execute(sql: "DELETE FROM marked WHERE assetID = ?", arguments: [assetID]) }
        changeContinuation.yield()
    }

    public func markedIDs() throws -> [String] {
        try dbQueue.read { db in try String.fetchAll(db, sql: "SELECT assetID FROM marked ORDER BY createdAt, rowid") }
    }

    public func markedIDsAsync() async throws -> [String] {
        try await dbQueue.read { db in try String.fetchAll(db, sql: "SELECT assetID FROM marked ORDER BY createdAt, rowid") }
    }
}
