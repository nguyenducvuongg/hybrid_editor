import Foundation
import SQLite3

enum AssetDatabaseError: LocalizedError, Sendable {
    case openFailed(String)
    case sqlFailed(String)

    var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "AssetDatabase open failed: \(msg)"
        case .sqlFailed(let msg): return "AssetDatabase SQLite error: \(msg)"
        }
    }
}

struct AssetSearchQuery: Sendable {
    var query: String = ""
    var kind: AssetKind? = nil
    var domain: AssetDomain? = nil
    var aspectRatio: String? = nil
    var projectId: UUID? = nil
    var limit: Int = 30
}

struct AssetRecord: Codable, Sendable, Identifiable, Equatable {
    var id: String { entry.id }
    let packId: String
    let packOrigin: AssetOrigin
    let packRootPath: String
    let projectId: UUID?
    let entry: AssetEntry
    let usageCount: Int
    let isFavorite: Bool
    let rankScore: Double?
}

/// Persistent SQLite3 WAL + FTS5 catalog backing `AssetRegistry` off `@MainActor` (`I6`).
actor AssetDatabase {
    let databaseURL: URL
    private var db: OpaquePointer?
    private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        let fm = FileManager.default
        try fm.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw AssetDatabaseError.openFailed(msg)
        }
        do {
            try Self.initializeSchema(on: opened)
        } catch {
            sqlite3_close(opened)
            throw error
        }
        self.db = opened
    }

    deinit {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    private static func initializeSchema(on db: OpaquePointer) throws {
        try execute("""
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA foreign_keys = ON;
        PRAGMA temp_store = MEMORY;

        CREATE TABLE IF NOT EXISTS asset_packs (
            pack_id         TEXT PRIMARY KEY,
            name            TEXT NOT NULL,
            version         TEXT NOT NULL,
            origin          TEXT NOT NULL,
            author          TEXT NOT NULL DEFAULT '',
            license         TEXT NOT NULL DEFAULT '',
            root_path       TEXT NOT NULL,
            installed_at    INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS assets (
            rowid           INTEGER PRIMARY KEY AUTOINCREMENT,
            asset_id        TEXT NOT NULL UNIQUE,
            pack_id         TEXT NOT NULL REFERENCES asset_packs(pack_id) ON DELETE CASCADE,
            project_id      TEXT,
            domain          TEXT NOT NULL,
            kind            TEXT NOT NULL,
            name            TEXT NOT NULL,
            name_folded     TEXT NOT NULL,
            summary         TEXT NOT NULL DEFAULT '',
            summary_folded  TEXT NOT NULL DEFAULT '',
            tags_text       TEXT NOT NULL DEFAULT '',
            tags_folded     TEXT NOT NULL DEFAULT '',
            relative_path   TEXT NOT NULL,
            preview_path    TEXT,
            sha256          TEXT NOT NULL,
            file_size_bytes INTEGER NOT NULL DEFAULT 0,
            duration_sec    REAL,
            bpm             REAL,
            aspect_ratio    TEXT,
            template_cat    TEXT,
            slot_count      INTEGER,
            metadata_json   TEXT NOT NULL DEFAULT '{}',
            usage_count     INTEGER NOT NULL DEFAULT 0,
            is_favorite     INTEGER NOT NULL DEFAULT 0,
            updated_at      INTEGER NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_assets_kind_project ON assets(kind, project_id);
        CREATE INDEX IF NOT EXISTS idx_assets_domain ON assets(domain);
        CREATE INDEX IF NOT EXISTS idx_assets_template_cat ON assets(template_cat) WHERE kind = 'template';
        CREATE INDEX IF NOT EXISTS idx_assets_favorite_usage ON assets(is_favorite DESC, usage_count DESC);

        CREATE VIRTUAL TABLE IF NOT EXISTS assets_fts USING fts5(
            name_folded,
            tags_folded,
            summary_folded,
            kind UNINDEXED,
            content='assets',
            content_rowid='rowid',
            tokenize='unicode61 remove_diacritics 2'
        );

        CREATE TRIGGER IF NOT EXISTS assets_ai AFTER INSERT ON assets BEGIN
            INSERT INTO assets_fts(rowid, name_folded, tags_folded, summary_folded, kind)
            VALUES (new.rowid, new.name_folded, new.tags_folded, new.summary_folded, new.kind);
        END;

        CREATE TRIGGER IF NOT EXISTS assets_ad AFTER DELETE ON assets BEGIN
            INSERT INTO assets_fts(assets_fts, rowid, name_folded, tags_folded, summary_folded, kind)
            VALUES ('delete', old.rowid, old.name_folded, old.tags_folded, old.summary_folded, old.kind);
        END;

        CREATE TRIGGER IF NOT EXISTS assets_au AFTER UPDATE ON assets BEGIN
            INSERT INTO assets_fts(assets_fts, rowid, name_folded, tags_folded, summary_folded, kind)
            VALUES ('delete', old.rowid, old.name_folded, old.tags_folded, old.summary_folded, old.kind);
            INSERT INTO assets_fts(rowid, name_folded, tags_folded, summary_folded, kind)
            VALUES (new.rowid, new.name_folded, new.tags_folded, new.summary_folded, new.kind);
        END;
        """, on: db)
    }

    func upsertPack(_ manifest: AssetManifest, rootPath: String, projectId: UUID? = nil) throws {
        try manifest.validate()
        let now = Int64(Date().timeIntervalSince1970)
        try execute("BEGIN IMMEDIATE;")
        do {
            // Preserve user favorite & usage stats across pack re-syncs
            let preservedStats = try existingStats(forPackId: manifest.id)

            let upsertPackSQL = """
            INSERT INTO asset_packs (pack_id, name, version, origin, author, license, root_path, installed_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(pack_id) DO UPDATE SET
                name = excluded.name,
                version = excluded.version,
                origin = excluded.origin,
                author = excluded.author,
                license = excluded.license,
                root_path = excluded.root_path,
                installed_at = excluded.installed_at;
            """
            let packStmt = try prepare(upsertPackSQL)
            defer { sqlite3_finalize(packStmt) }
            bindText(packStmt, index: 1, value: manifest.id)
            bindText(packStmt, index: 2, value: manifest.name)
            bindText(packStmt, index: 3, value: manifest.version)
            bindText(packStmt, index: 4, value: manifest.origin.rawValue)
            bindText(packStmt, index: 5, value: manifest.author)
            bindText(packStmt, index: 6, value: manifest.license)
            bindText(packStmt, index: 7, value: rootPath)
            sqlite3_bind_int64(packStmt, 8, now)
            try stepDone(packStmt)

            let delStmt = try prepare("DELETE FROM assets WHERE pack_id = ?;")
            defer { sqlite3_finalize(delStmt) }
            bindText(delStmt, index: 1, value: manifest.id)
            try stepDone(delStmt)

            let insertSQL = """
            INSERT INTO assets (
                asset_id, pack_id, project_id, domain, kind,
                name, name_folded, summary, summary_folded, tags_text, tags_folded,
                relative_path, preview_path, sha256, file_size_bytes,
                duration_sec, bpm, aspect_ratio, template_cat, slot_count,
                metadata_json, usage_count, is_favorite, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            let insStmt = try prepare(insertSQL)
            defer { sqlite3_finalize(insStmt) }

            let projectStr = projectId?.uuidString
            for entry in manifest.entries {
                sqlite3_reset(insStmt)
                sqlite3_clear_bindings(insStmt)

                let tagsText = entry.tags.joined(separator: " ")
                let metaData = try encoder.encode(entry.metadata)
                let metaJSON = String(data: metaData, encoding: .utf8) ?? "{}"
                let prior = preservedStats[entry.id] ?? (usage: 0, fav: 0)

                bindText(insStmt, index: 1, value: entry.id)
                bindText(insStmt, index: 2, value: manifest.id)
                bindOptionalText(insStmt, index: 3, value: projectStr)
                bindText(insStmt, index: 4, value: entry.kind.domain.rawValue)
                bindText(insStmt, index: 5, value: entry.kind.rawValue)
                bindText(insStmt, index: 6, value: entry.name)
                bindText(insStmt, index: 7, value: VietnameseTextNormalizer.fold(entry.name))
                bindText(insStmt, index: 8, value: entry.summary)
                bindText(insStmt, index: 9, value: VietnameseTextNormalizer.fold(entry.summary))
                bindText(insStmt, index: 10, value: tagsText)
                bindText(insStmt, index: 11, value: VietnameseTextNormalizer.fold(tagsText))
                bindText(insStmt, index: 12, value: entry.relativePath)
                bindOptionalText(insStmt, index: 13, value: entry.previewRelativePath)
                bindText(insStmt, index: 14, value: entry.sha256)
                sqlite3_bind_int64(insStmt, 15, entry.fileSizeBytes)
                bindOptionalDouble(insStmt, index: 16, value: entry.metadata.durationSec)
                bindOptionalDouble(insStmt, index: 17, value: entry.metadata.bpm)
                bindOptionalText(insStmt, index: 18, value: entry.metadata.aspectRatio)
                bindOptionalText(insStmt, index: 19, value: entry.metadata.templateSummary?.category.rawValue)
                if let slots = entry.metadata.templateSummary?.slotCount {
                    sqlite3_bind_int(insStmt, 20, Int32(slots))
                } else {
                    sqlite3_bind_null(insStmt, 20)
                }
                bindText(insStmt, index: 21, value: metaJSON)
                sqlite3_bind_int(insStmt, 22, Int32(prior.usage))
                sqlite3_bind_int(insStmt, 23, Int32(prior.fav))
                sqlite3_bind_int64(insStmt, 24, now)
                try stepDone(insStmt)
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    func removePack(packId: String) throws {
        let stmt = try prepare("DELETE FROM asset_packs WHERE pack_id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: packId)
        try stepDone(stmt)
    }

    /// Upserts a single generated asset entry cleanly (creating its owning pack row if needed) and updates FTS5.
    func upsertSingleAsset(
        _ entry: AssetEntry,
        packId: String,
        packName: String,
        origin: AssetOrigin,
        license: String,
        rootPath: String,
        projectId: UUID? = nil
    ) throws {
        let now = Int64(Date().timeIntervalSince1970)
        try execute("BEGIN IMMEDIATE;")
        do {
            let packSQL = """
            INSERT OR IGNORE INTO asset_packs (pack_id, name, version, origin, author, license, root_path, installed_at)
            VALUES (?, ?, '2.3.0', ?, 'Hybrid Editor', ?, ?, ?);
            """
            let packStmt = try prepare(packSQL)
            defer { sqlite3_finalize(packStmt) }
            bindText(packStmt, index: 1, value: packId)
            bindText(packStmt, index: 2, value: packName)
            bindText(packStmt, index: 3, value: origin.rawValue)
            bindText(packStmt, index: 4, value: license)
            bindText(packStmt, index: 5, value: rootPath)
            sqlite3_bind_int64(packStmt, 6, now)
            try stepDone(packStmt)

            let delStmt = try prepare("DELETE FROM assets WHERE asset_id = ?;")
            defer { sqlite3_finalize(delStmt) }
            bindText(delStmt, index: 1, value: entry.id)
            try stepDone(delStmt)

            let insSQL = """
            INSERT INTO assets (
                asset_id, pack_id, project_id, domain, kind,
                name, name_folded, summary, summary_folded, tags_text, tags_folded,
                relative_path, preview_path, sha256, file_size_bytes,
                duration_sec, bpm, aspect_ratio, template_cat, slot_count,
                metadata_json, usage_count, is_favorite, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?);
            """
            let insStmt = try prepare(insSQL)
            defer { sqlite3_finalize(insStmt) }
            let tagsText = entry.tags.joined(separator: " ")
            let metaData = try encoder.encode(entry.metadata)
            let metaJSON = String(data: metaData, encoding: .utf8) ?? "{}"

            bindText(insStmt, index: 1, value: entry.id)
            bindText(insStmt, index: 2, value: packId)
            bindOptionalText(insStmt, index: 3, value: projectId?.uuidString)
            bindText(insStmt, index: 4, value: entry.kind.domain.rawValue)
            bindText(insStmt, index: 5, value: entry.kind.rawValue)
            bindText(insStmt, index: 6, value: entry.name)
            bindText(insStmt, index: 7, value: VietnameseTextNormalizer.fold(entry.name))
            bindText(insStmt, index: 8, value: entry.summary)
            bindText(insStmt, index: 9, value: VietnameseTextNormalizer.fold(entry.summary))
            bindText(insStmt, index: 10, value: tagsText)
            bindText(insStmt, index: 11, value: VietnameseTextNormalizer.fold(tagsText))
            bindText(insStmt, index: 12, value: entry.relativePath)
            bindOptionalText(insStmt, index: 13, value: entry.previewRelativePath)
            bindText(insStmt, index: 14, value: entry.sha256)
            sqlite3_bind_int64(insStmt, 15, entry.fileSizeBytes)
            bindOptionalDouble(insStmt, index: 16, value: entry.metadata.durationSec)
            bindOptionalDouble(insStmt, index: 17, value: entry.metadata.bpm)
            bindOptionalText(insStmt, index: 18, value: entry.metadata.aspectRatio)
            bindOptionalText(insStmt, index: 19, value: entry.metadata.templateSummary?.category.rawValue)
            if let slots = entry.metadata.templateSummary?.slotCount {
                sqlite3_bind_int(insStmt, 20, Int32(slots))
            } else {
                sqlite3_bind_null(insStmt, 20)
            }
            bindText(insStmt, index: 21, value: metaJSON)
            sqlite3_bind_int64(insStmt, 22, now)
            try stepDone(insStmt)
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    func search(_ q: AssetSearchQuery) throws -> [AssetRecord] {
        let clampedLimit = max(1, min(200, q.limit))
        let ftsExpr = VietnameseTextNormalizer.safeFTSQuery(q.query)
        let kindVal = q.kind?.rawValue
        let domainVal = q.domain?.rawValue
        let aspectVal = q.aspectRatio?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyAspect = (aspectVal?.isEmpty == false) ? aspectVal : nil
        let projectVal = q.projectId?.uuidString

        let sql: String
        if ftsExpr != nil {
            sql = """
            SELECT
                a.asset_id, a.pack_id, p.origin, p.root_path, a.project_id,
                a.kind, a.name, a.summary, a.tags_text, a.relative_path,
                a.preview_path, a.sha256, a.file_size_bytes, a.metadata_json,
                a.usage_count, a.is_favorite,
                bm25(assets_fts, 4.0, 2.5, 1.0) AS rank_score
            FROM assets_fts
            JOIN assets a ON a.rowid = assets_fts.rowid
            JOIN asset_packs p ON p.pack_id = a.pack_id
            WHERE assets_fts MATCH ?
              AND (? IS NULL OR a.kind = ?)
              AND (? IS NULL OR a.domain = ?)
              AND (? IS NULL OR a.aspect_ratio = ?)
              AND (a.project_id IS NULL OR a.project_id = ?)
            ORDER BY a.is_favorite DESC, rank_score ASC, a.usage_count DESC
            LIMIT ?;
            """
        } else {
            sql = """
            SELECT
                a.asset_id, a.pack_id, p.origin, p.root_path, a.project_id,
                a.kind, a.name, a.summary, a.tags_text, a.relative_path,
                a.preview_path, a.sha256, a.file_size_bytes, a.metadata_json,
                a.usage_count, a.is_favorite,
                NULL AS rank_score
            FROM assets a
            JOIN asset_packs p ON p.pack_id = a.pack_id
            WHERE (? IS NULL OR a.kind = ?)
              AND (? IS NULL OR a.domain = ?)
              AND (? IS NULL OR a.aspect_ratio = ?)
              AND (a.project_id IS NULL OR a.project_id = ?)
            ORDER BY a.is_favorite DESC, a.usage_count DESC, a.updated_at DESC
            LIMIT ?;
            """
        }

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var idx: Int32 = 1
        if let ftsExpr {
            bindText(stmt, index: idx, value: ftsExpr); idx += 1
        }
        bindOptionalText(stmt, index: idx, value: kindVal); idx += 1
        bindOptionalText(stmt, index: idx, value: kindVal); idx += 1
        bindOptionalText(stmt, index: idx, value: domainVal); idx += 1
        bindOptionalText(stmt, index: idx, value: domainVal); idx += 1
        bindOptionalText(stmt, index: idx, value: nonEmptyAspect); idx += 1
        bindOptionalText(stmt, index: idx, value: nonEmptyAspect); idx += 1
        bindOptionalText(stmt, index: idx, value: projectVal); idx += 1
        sqlite3_bind_int(stmt, idx, Int32(clampedLimit))

        var out: [AssetRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let rec = decodeRow(stmt) { out.append(rec) }
        }
        return out
    }

    func fetch(assetId: String) throws -> AssetRecord? {
        let sql = """
        SELECT
            a.asset_id, a.pack_id, p.origin, p.root_path, a.project_id,
            a.kind, a.name, a.summary, a.tags_text, a.relative_path,
            a.preview_path, a.sha256, a.file_size_bytes, a.metadata_json,
            a.usage_count, a.is_favorite,
            NULL AS rank_score
        FROM assets a
        JOIN asset_packs p ON p.pack_id = a.pack_id
        WHERE a.asset_id = ?
        LIMIT 1;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: assetId)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeRow(stmt)
    }

    func incrementUsage(assetId: String) throws {
        let stmt = try prepare("UPDATE assets SET usage_count = usage_count + 1 WHERE asset_id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: assetId)
        try stepDone(stmt)
    }

    func setFavorite(assetId: String, favorite: Bool) throws {
        let stmt = try prepare("UPDATE assets SET is_favorite = ? WHERE asset_id = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, favorite ? 1 : 0)
        bindText(stmt, index: 2, value: assetId)
        try stepDone(stmt)
    }

    func stats() throws -> (packs: Int, assets: Int) {
        let packCount = try scalarCount("SELECT COUNT(*) FROM asset_packs;")
        let assetCount = try scalarCount("SELECT COUNT(*) FROM assets;")
        return (packCount, assetCount)
    }

    // MARK: - Private Helpers

    private func existingStats(forPackId packId: String) throws -> [String: (usage: Int, fav: Int)] {
        let stmt = try prepare("SELECT asset_id, usage_count, is_favorite FROM assets WHERE pack_id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: packId)
        var out: [String: (Int, Int)] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let aid = columnText(stmt, index: 0) ?? ""
            guard !aid.isEmpty else { continue }
            out[aid] = (Int(sqlite3_column_int(stmt, 1)), Int(sqlite3_column_int(stmt, 2)))
        }
        return out
    }

    private func scalarCount(_ sql: String) throws -> Int {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    private func decodeRow(_ stmt: OpaquePointer?) -> AssetRecord? {
        guard let assetId = columnText(stmt, index: 0),
              let packId = columnText(stmt, index: 1),
              let originRaw = columnText(stmt, index: 2),
              let origin = AssetOrigin(rawValue: originRaw),
              let rootPath = columnText(stmt, index: 3),
              let kindRaw = columnText(stmt, index: 5),
              let kind = AssetKind(rawValue: kindRaw),
              let name = columnText(stmt, index: 6),
              let relPath = columnText(stmt, index: 9),
              let sha256 = columnText(stmt, index: 11) else {
            return nil
        }
        let projectUUID = columnText(stmt, index: 4).flatMap(UUID.init(uuidString:))
        let summary = columnText(stmt, index: 7) ?? ""
        let tagsText = columnText(stmt, index: 8) ?? ""
        let tags = tagsText.split(separator: " ").map(String.init)
        let previewPath = columnText(stmt, index: 10)
        let fileSize = sqlite3_column_int64(stmt, 12)
        let metaJSON = columnText(stmt, index: 13) ?? "{}"
        let metadata = (try? decoder.decode(AssetTechnicalMetadata.self, from: Data(metaJSON.utf8)))
            ?? AssetTechnicalMetadata()
        let usage = Int(sqlite3_column_int(stmt, 14))
        let favorite = sqlite3_column_int(stmt, 15) != 0
        let rank: Double? = sqlite3_column_type(stmt, 16) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 16)

        let entry = AssetEntry(
            id: assetId,
            kind: kind,
            name: name,
            summary: summary,
            tags: tags,
            relativePath: relPath,
            previewRelativePath: previewPath,
            sha256: sha256,
            fileSizeBytes: fileSize,
            metadata: metadata
        )
        return AssetRecord(
            packId: packId,
            packOrigin: origin,
            packRootPath: rootPath,
            projectId: projectUUID,
            entry: entry,
            usageCount: usage,
            isFavorite: favorite,
            rankScore: rank
        )
    }

    private func execute(_ sql: String) throws {
        guard let db else { throw AssetDatabaseError.openFailed("Database handle is closed") }
        try Self.execute(sql, on: db)
    }

    private static func execute(_ sql: String, on db: OpaquePointer) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite exec error \(rc)"
            if let errMsg { sqlite3_free(errMsg) }
            throw AssetDatabaseError.sqlFailed(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        guard let db else { throw AssetDatabaseError.openFailed("Database handle is closed") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            throw AssetDatabaseError.sqlFailed("prepare failed: \(msg)")
        }
        return stmt
    }

    private func stepDone(_ stmt: OpaquePointer?) throws {
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "step error \(rc)"
            throw AssetDatabaseError.sqlFailed(msg)
        }
    }

    private func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalDouble(_ stmt: OpaquePointer?, index: Int32, value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer?, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cstr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cstr)
    }
}
