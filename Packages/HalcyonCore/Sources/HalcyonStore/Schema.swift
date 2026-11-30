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
        return m
    }
}
