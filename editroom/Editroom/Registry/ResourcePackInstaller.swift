import CryptoKit
import Foundation

enum ResourcePackError: LocalizedError, Equatable, Sendable {
    case missingManifest(String)
    case missingAssetFile(assetId: String, relativePath: String)
    case pathEscape(assetId: String, relativePath: String)
    case checksumMismatch(assetId: String, expected: String, actual: String)
    case invalidManifest(String)

    var errorDescription: String? {
        switch self {
        case .missingManifest(let path):
            return "Missing manifest.json at '\(path)'."
        case .missingAssetFile(let assetId, let rel):
            return "Missing file '\(rel)' for AssetEntry '\(assetId)'."
        case .pathEscape(let assetId, let rel):
            return "Security violation: '\(rel)' for '\(assetId)' escapes pack directory."
        case .checksumMismatch(let assetId, let expected, let actual):
            return "SHA-256 mismatch for '\(assetId)': expected \(expected), got \(actual)."
        case .invalidManifest(let msg):
            return "Invalid Resource Pack manifest: \(msg)"
        }
    }
}

/// Validates SHA-256 integrity & canonical containment before atomically installing Tier B / Resource Packs.
enum ResourcePackInstaller: Sendable {
    static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 262_144
        while true {
            let chunk: Data = autoreleasepool {
                (try? handle.read(upToCount: chunkSize)) ?? Data()
            }
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func verifyPack(at sourceDir: URL) throws -> AssetManifest {
        let fm = FileManager.default
        let canonicalRootDir = sourceDir.standardizedFileURL.resolvingSymlinksInPath()
        let manifestURL = canonicalRootDir.appendingPathComponent("manifest.json")
        guard fm.fileExists(atPath: manifestURL.path) else {
            throw ResourcePackError.missingManifest(manifestURL.path)
        }

        let manifest: AssetManifest
        do {
            let data = try Data(contentsOf: manifestURL)
            manifest = try JSONDecoder().decode(AssetManifest.self, from: data)
            try manifest.validate()
        } catch let err as AssetValidationError {
            throw ResourcePackError.invalidManifest(err.localizedDescription)
        } catch let err as ResourcePackError {
            throw err
        } catch {
            throw ResourcePackError.invalidManifest(error.localizedDescription)
        }

        let rootPrefix = canonicalRootDir.path.hasSuffix("/") ? canonicalRootDir.path : canonicalRootDir.path + "/"
        for entry in manifest.entries {
            try verifyRelativeFile(
                entry.relativePath,
                assetId: entry.id,
                expectedSHA256: entry.sha256,
                origin: manifest.origin,
                rootDir: canonicalRootDir,
                rootPrefix: rootPrefix
            )
            if let previewRel = entry.previewRelativePath {
                try verifyRelativeFile(
                    previewRel,
                    assetId: entry.id,
                    expectedSHA256: nil,
                    origin: manifest.origin,
                    rootDir: canonicalRootDir,
                    rootPrefix: rootPrefix
                )
            }
        }
        return manifest
    }

    @discardableResult
    static func installPack(from sourceDir: URL, into vaultRoot: URL) throws -> (manifest: AssetManifest, installDir: URL) {
        let manifest = try verifyPack(at: sourceDir)
        guard AssetManifest.isSafeRelativePath(manifest.id) else {
            throw ResourcePackError.invalidManifest("Unsafe pack id '\(manifest.id)'.")
        }

        let fm = FileManager.default
        let packsDir = vaultRoot.appendingPathComponent("packs", isDirectory: true)
        try fm.createDirectory(at: packsDir, withIntermediateDirectories: true)

        let stagingDir = packsDir.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        let finalDir = packsDir.appendingPathComponent(manifest.id, isDirectory: true)
        defer { try? fm.removeItem(at: stagingDir) }

        try fm.copyItem(at: sourceDir.standardizedFileURL.resolvingSymlinksInPath(), to: stagingDir)
        if fm.fileExists(atPath: finalDir.path) {
            try fm.removeItem(at: finalDir)
        }
        try fm.moveItem(at: stagingDir, to: finalDir)
        return (manifest, finalDir)
    }

    static func uninstallPack(id: String, from vaultRoot: URL) throws {
        guard AssetManifest.isSafeRelativePath(id) else {
            throw ResourcePackError.invalidManifest("Unsafe pack id '\(id)'.")
        }
        let targetDir = vaultRoot
            .appendingPathComponent("packs", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
        if FileManager.default.fileExists(atPath: targetDir.path) {
            try FileManager.default.removeItem(at: targetDir)
        }
    }

    private static func verifyRelativeFile(
        _ relPath: String,
        assetId: String,
        expectedSHA256: String?,
        origin: AssetOrigin,
        rootDir: URL,
        rootPrefix: String
    ) throws {
        guard AssetManifest.isSafeRelativePath(relPath) else {
            throw ResourcePackError.pathEscape(assetId: assetId, relativePath: relPath)
        }
        let targetURL = rootDir.appendingPathComponent(relPath).standardizedFileURL.resolvingSymlinksInPath()
        guard targetURL.path.hasPrefix(rootPrefix) else {
            throw ResourcePackError.pathEscape(assetId: assetId, relativePath: relPath)
        }
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            throw ResourcePackError.missingAssetFile(assetId: assetId, relativePath: relPath)
        }
        if let expectedSHA256, !(origin == .builtIn && expectedSHA256 == "builtin") {
            let actual = try sha256Hex(of: targetURL)
            if actual != expectedSHA256.lowercased() {
                throw ResourcePackError.checksumMismatch(
                    assetId: assetId,
                    expected: expectedSHA256.lowercased(),
                    actual: actual
                )
            }
        }
    }
}
