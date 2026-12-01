import GRDB

enum Schema {
    static func migrator() -> DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.create(table: "analysis") { t in
                t.primaryKey("assetID", .text)
                t.column("modificationDate", .double)
                t.column("dHash", .integer).notNull()  // Int64 bit pattern of the UInt64 hash
                t.column("featurePrint", .blob).notNull()
                t.column("featurePrintElementCount", .integer).notNull()
                t.column("featurePrintRevision", .integer).notNull()
                t.column("sha256", .blob)
            }
            try db.create(table: "labels") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("assetID", .text).notNull()
                t.column("label", .text).notNull()
                t.column("source", .text).notNull()
                t.column("createdAt", .double).notNull()
            }
        }
        m.registerMigration("v2") { db in
            try db.create(table: "kept") { t in
                t.primaryKey("assetID", .text)
                t.column("modificationDate", .double)
                t.column("createdAt", .double)
            }
        }
        m.registerMigration("v3") { db in
            try db.create(table: "quality") { t in
                t.primaryKey("assetID", .text)
                t.column("modificationDate", .double)
                t.column("revision", .integer).notNull()
                t.column("sharpness", .double).notNull()
                t.column("meanLuma", .double).notNull()
                t.column("darkFraction", .double).notNull()
                t.column("brightFraction", .double).notNull()
                t.column("aesthetics", .double)
                t.column("isUtility", .boolean)
                t.column("faceCount", .integer).notNull()
                t.column("faceQuality", .double)
                t.column("eyesClosedCount", .integer).notNull()
                t.column("createdAt", .double)
            }
        }
        m.registerMigration("v4") { db in
            try db.create(table: "embedding") { t in
                t.primaryKey("assetID", .text)
                t.column("modificationDate", .double)
                t.column("embedderID", .text).notNull()
                t.column("vector", .blob).notNull()
                t.column("createdAt", .double).notNull()
            }
            try db.create(table: "labelFeatures") { t in
                t.column("labelID", .integer).primaryKey().references("labels", onDelete: .cascade)
                t.column("featureVersion", .integer).notNull()
                t.column("vector", .blob).notNull()
            }
            try db.create(table: "pairLabels") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("winnerID", .text).notNull()
                t.column("loserID", .text).notNull()
                t.column("source", .text).notNull()
                t.column("createdAt", .double).notNull()
                t.column("featureVersion", .integer).notNull()
                t.column("winnerVector", .blob).notNull()
                t.column("loserVector", .blob).notNull()
                t.uniqueKey(["winnerID", "loserID"])
            }
            try db.create(table: "marked") { t in
                t.primaryKey("assetID", .text)
                t.column("createdAt", .double).notNull()
            }
        }
        m.registerMigration("v5") { db in
            // The "latest label per asset" subquery otherwise scans `labels` once per row.
            try db.execute(sql: "CREATE INDEX labels_asset_created ON labels(assetID, createdAt, id)")
        }
        m.registerMigration("v6") { db in
            try db.create(table: "videoAnalysis") { t in
                t.primaryKey("assetID", .text)
                t.column("modificationDate", .double)
                t.column("revision", .integer).notNull()
                t.column("signals", .blob).notNull()  // JSON of VideoKit.VideoSignals
                t.column("createdAt", .double).notNull()
            }
        }
        return m
    }
}
