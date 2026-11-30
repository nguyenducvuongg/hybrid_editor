import Foundation

/// Persists non-destructive macOS file references for project Media Pool assets (`I4`, `I5`).
/// Prefers `.withSecurityScope` bookmarks and automatically falls back to `.minimalBookmark`
/// in non-sandboxed DMG builds or isolated CLI test runs.
actor MediaBookmarkStore {
    struct ResolvedBookmark: Sendable, Equatable {
        let url: URL
        let isSecurityScoped: Bool
        let isStale: Bool
    }

    let storageURL: URL
    private var records: [MediaBookmarkRecord] = []
    private var loaded = false

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    init(vaultRoot: URL) {
        self.storageURL = vaultRoot.appendingPathComponent("media_bookmarks.json")
    }

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard FileManager.default.fileExists(atPath: storageURL.path),
              let data = try? Data(contentsOf: storageURL),
              let decoded = try? decoder.decode([MediaBookmarkRecord].self, from: data) else {
            records = []
            return
        }
        records = decoded
    }

    private func persist() throws {
        let data = try encoder.encode(records)
        try HybridStorage.writeAtomicVerified(data, to: storageURL, posixPermissions: 0o600)
    }

    func register(url: URL, projectId: UUID, assetEntryId: String) throws -> MediaBookmarkRecord {
        ensureLoaded()
        let standardized = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: standardized.path) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: standardized.path])
        }
        let bookmarkData: Data
        do {
            bookmarkData = try standardized.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            bookmarkData = try standardized.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }

        let checksum = HybridStorage.derivedCacheStem(for: standardized)
        let record = MediaBookmarkRecord(
            projectId: projectId,
            assetEntryId: assetEntryId,
            originalPath: standardized.path,
            bookmarkData: bookmarkData,
            contentChecksum: checksum,
            updatedAt: Date()
        )
        records.removeAll { $0.projectId == projectId && $0.assetEntryId == assetEntryId }
        records.append(record)
        try persist()
        return record
    }

    func resolve(projectId: UUID, assetEntryId: String) throws -> ResolvedBookmark? {
        ensureLoaded()
        guard let idx = records.firstIndex(where: { $0.projectId == projectId && $0.assetEntryId == assetEntryId }) else {
            return nil
        }
        let rec = records[idx]
        var stale = false
        var scoped = true
        let resolvedURL: URL
        do {
            resolvedURL = try URL(
                resolvingBookmarkData: rec.bookmarkData,
                options: [.withSecurityScope, .withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
        } catch {
            scoped = false
            stale = false
            resolvedURL = try URL(
                resolvingBookmarkData: rec.bookmarkData,
                options: [.withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            )
        }

        if stale,
           let refreshed = try? resolvedURL.bookmarkData(
               options: scoped ? .withSecurityScope : .minimalBookmark,
               includingResourceValuesForKeys: nil,
               relativeTo: nil
           ) {
            records[idx] = MediaBookmarkRecord(
                id: rec.id,
                projectId: rec.projectId,
                assetEntryId: rec.assetEntryId,
                originalPath: resolvedURL.standardizedFileURL.path,
                bookmarkData: refreshed,
                contentChecksum: HybridStorage.derivedCacheStem(for: resolvedURL),
                updatedAt: Date()
            )
            try? persist()
        }

        return ResolvedBookmark(url: resolvedURL.standardizedFileURL, isSecurityScoped: scoped, isStale: stale)
    }

    func records(for projectId: UUID) -> [MediaBookmarkRecord] {
        ensureLoaded()
        return records.filter { $0.projectId == projectId }
    }

    func remove(projectId: UUID, assetEntryId: String) throws {
        ensureLoaded()
        let before = records.count
        records.removeAll { $0.projectId == projectId && $0.assetEntryId == assetEntryId }
        if records.count != before {
            try persist()
        }
    }
}
