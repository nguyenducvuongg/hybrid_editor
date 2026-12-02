import Foundation

struct AssetDetail: Codable, Sendable, Equatable {
    let record: AssetRecord
    let resolvedFilePath: String?
    let templateDescriptor: TemplateDescriptor?
    let styleMarkdown: String?
}

private final class AssetRegistryPool: @unchecked Sendable {
    static let shared = AssetRegistryPool()
    private let lock = NSLock()
    private var registries: [String: AssetRegistry] = [:]

    func get(vaultRoot: URL) throws -> AssetRegistry {
        let key = vaultRoot.standardizedFileURL.path
        lock.lock()
        defer { lock.unlock() }
        if let existing = registries[key] { return existing }
        let created = try AssetRegistry(vaultRoot: vaultRoot)
        registries[key] = created
        return created
    }
}

/// Unified Digital Asset & Template Registry (`specs/012`) running off `@MainActor` (`I6`).
/// Combines built-in seeds, installed Resource Packs, Templates, StyleProfiles, and Tier B Plugins
/// inside a single SQLite3 WAL + FTS5 catalog (`I5`).
actor AssetRegistry {
    static func current() throws -> AssetRegistry {
        try AssetRegistryPool.shared.get(vaultRoot: HybridStorage.vaultRoot)
    }

    let vaultRoot: URL
    let database: AssetDatabase
    let bookmarks: MediaBookmarkStore
    private var synced = false

    private static let vaultSubdirs = [
        "packs", "templates", "styles", "assets", "skills", "models",
    ]

    init(vaultRoot: URL = HybridStorage.vaultRoot) throws {
        self.vaultRoot = vaultRoot.standardizedFileURL
        let fm = FileManager.default
        try fm.createDirectory(at: self.vaultRoot, withIntermediateDirectories: true)
        for sub in Self.vaultSubdirs {
            try fm.createDirectory(at: self.vaultRoot.appendingPathComponent(sub, isDirectory: true), withIntermediateDirectories: true)
        }
        self.database = try AssetDatabase(databaseURL: self.vaultRoot.appendingPathComponent("catalog.sqlite"))
        self.bookmarks = MediaBookmarkStore(vaultRoot: self.vaultRoot)
    }

    func syncIfNeeded() async throws {
        guard !synced else { return }
        try await syncAll()
    }

    func syncAll() async throws {
        try await database.upsertPack(BuiltInAssetSeeds.manifest, rootPath: "builtin")

        let fm = FileManager.default
        let decoder = JSONDecoder()

        for folderName in ["packs", "templates", "styles"] {
            let parent = vaultRoot.appendingPathComponent(folderName, isDirectory: true)
            guard let children = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
                continue
            }
            for child in children {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: child.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let manifestURL = child.appendingPathComponent("manifest.json")
                guard fm.fileExists(atPath: manifestURL.path),
                      let data = try? Data(contentsOf: manifestURL),
                      let manifest = try? decoder.decode(AssetManifest.self, from: data),
                      (try? manifest.validate()) != nil else {
                    continue
                }
                try? await database.upsertPack(manifest, rootPath: child.standardizedFileURL.path)
            }
        }

        // Index existing Tier B plugins (`PluginHost`) that lack a standalone AssetManifest
        let pluginsRoot = HybridStorage.subdir("Plugins")
        if let pluginDirs = try? fm.contentsOfDirectory(at: pluginsRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for dir in pluginDirs {
                let pluginManifestURL = dir.appendingPathComponent("plugin.json")
                guard fm.fileExists(atPath: pluginManifestURL.path),
                      let data = try? Data(contentsOf: pluginManifestURL),
                      let pm = try? decoder.decode(PluginManifest.self, from: data),
                      let synthesized = synthesizeManifest(for: pm, at: dir) else {
                    continue
                }
                try? await database.upsertPack(synthesized, rootPath: dir.standardizedFileURL.path)
            }
        }

        synced = true
    }

    func search(_ query: AssetSearchQuery) async throws -> [AssetRecord] {
        try await syncIfNeeded()
        return try await database.search(query)
    }

    func detail(assetId: String) async throws -> AssetDetail? {
        try await syncIfNeeded()
        guard let rec = try await database.fetch(assetId: assetId) else { return nil }

        let resolvedPath: String?
        if rec.packRootPath == "builtin" {
            resolvedPath = nil
        } else {
            let candidate = URL(fileURLWithPath: rec.packRootPath)
                .appendingPathComponent(rec.entry.relativePath)
                .standardizedFileURL.path
            resolvedPath = FileManager.default.fileExists(atPath: candidate) ? candidate : nil
        }

        var templateDesc: TemplateDescriptor? = nil
        if rec.entry.kind == .template {
            if let builtInTpl = BuiltInAssetSeeds.templates[assetId] {
                templateDesc = builtInTpl
            } else if let path = resolvedPath,
                      let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
                templateDesc = try? JSONDecoder().decode(TemplateDescriptor.self, from: data)
            }
        }

        var styleMD: String? = nil
        if rec.entry.kind == .styleProfile, rec.packRootPath != "builtin" {
            let mdURL = URL(fileURLWithPath: rec.packRootPath).appendingPathComponent("STYLE.md")
            if let text = try? String(contentsOf: mdURL, encoding: .utf8) {
                styleMD = text
            }
        }

        return AssetDetail(
            record: rec,
            resolvedFilePath: resolvedPath,
            templateDescriptor: templateDesc,
            styleMarkdown: styleMD
        )
    }

    @discardableResult
    func installPack(from sourceDir: URL) async throws -> AssetManifest {
        try await syncIfNeeded()
        let (manifest, installDir) = try ResourcePackInstaller.installPack(from: sourceDir, into: vaultRoot)
        try await database.upsertPack(manifest, rootPath: installDir.standardizedFileURL.path)
        return manifest
    }

    func uninstallPack(id: String) async throws {
        try await syncIfNeeded()
        try ResourcePackInstaller.uninstallPack(id: id, from: vaultRoot)
        try await database.removePack(packId: id)
    }

    func registerMediaBookmark(url: URL, projectId: UUID, assetEntryId: String) async throws -> MediaBookmarkRecord {
        try await bookmarks.register(url: url, projectId: projectId, assetEntryId: assetEntryId)
    }

    func resolveMediaBookmark(projectId: UUID, assetEntryId: String) async throws -> MediaBookmarkStore.ResolvedBookmark? {
        try await bookmarks.resolve(projectId: projectId, assetEntryId: assetEntryId)
    }

    func stats() async throws -> (packs: Int, assets: Int) {
        try await syncIfNeeded()
        return try await database.stats()
    }

    @discardableResult
    func registerGeneratedAsset(
        fileURL: URL,
        kind: AssetKind,
        name: String,
        summary: String,
        tags: [String],
        metadata: AssetTechnicalMetadata = AssetTechnicalMetadata(),
        license: String = "Generated",
        projectId: UUID? = nil
    ) async throws -> AssetEntry {
        try await syncIfNeeded()
        let standardized = fileURL.standardizedFileURL
        let sha = try ResourcePackInstaller.sha256Hex(of: standardized)
        let attrs = try FileManager.default.attributesOfItem(atPath: standardized.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let entry = AssetEntry(
            id: "generated:\(kind.rawValue)-\(HybridStorage.sha256Hex16(standardized.path))",
            kind: kind,
            name: name,
            summary: summary,
            tags: tags,
            relativePath: standardized.lastPathComponent,
            sha256: sha,
            fileSizeBytes: fileSize,
            metadata: metadata
        )
        try await database.upsertSingleAsset(
            entry,
            packId: "generated-media-local",
            packName: "Generated Media",
            origin: .extracted,
            license: license,
            rootPath: standardized.deletingLastPathComponent().path,
            projectId: projectId
        )
        return entry
    }

    private func synthesizeManifest(for pm: PluginManifest, at dir: URL) -> AssetManifest? {
        let fm = FileManager.default
        var entries: [AssetEntry] = []

        func addEntries(_ relPaths: [String]?, kind: AssetKind, tags: [String]) {
            for rel in relPaths ?? [] where AssetManifest.isSafeRelativePath(rel) {
                let fileURL = dir.appendingPathComponent(rel).standardizedFileURL
                guard fm.fileExists(atPath: fileURL.path),
                      let sha = try? ResourcePackInstaller.sha256Hex(of: fileURL) else { continue }
                let size = (try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                let label = fileURL.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "_", with: " ")
                    .capitalized
                let slug = rel.replacingOccurrences(of: "/", with: "-")
                entries.append(AssetEntry(
                    id: "plugin-\(pm.id):\(slug)",
                    kind: kind,
                    name: label,
                    summary: pm.description,
                    tags: tags + [pm.name],
                    relativePath: rel,
                    sha256: sha,
                    fileSizeBytes: size
                ))
            }
        }

        addEntries(pm.luts, kind: .lut, tags: ["lut", "plugin"])
        addEntries(pm.workflows, kind: .workflow, tags: ["workflow", "comfyui", "plugin"])
        guard !entries.isEmpty else { return nil }

        return AssetManifest(
            id: "plugin-\(pm.id)",
            name: pm.name,
            version: pm.version,
            minAppVersion: "2.0.0",
            author: pm.author ?? "Community",
            license: "MIT",
            summary: pm.description,
            origin: .communityPack,
            entries: entries
        )
    }
}
