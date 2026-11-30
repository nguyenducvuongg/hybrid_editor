import Foundation

/// Serializes and registers extracted `StyleProfile` bundles (`Vault/styles/<id>/`).
enum StylePackBundle: Sendable {
    struct SavedBundle: Sendable, Equatable {
        let bundleDir: URL
        let manifest: AssetManifest
        let finalProfile: StyleProfile
        let markdown: String
    }

    static func renderMarkdown(for profile: StyleProfile) -> String {
        let lines = [
            "# Style: \(profile.name)",
            "",
            "- **Reference:** `\(profile.sourceMetadata.referenceFilename)` (\(String(format: "%.1fs", profile.sourceMetadata.durationSec)), \(profile.sourceMetadata.width)x\(profile.sourceMetadata.height) @ \(String(format: "%.0f", profile.sourceMetadata.fps))fps)",
            "- **Target Aspect Ratio:** `\(profile.color.targetAspectRatio)` · Face framing target: `\(Int((profile.color.faceFramingRatio * 100).rounded()))%`",
            "",
            "## Pacing & Rhythm",
            "- Hook (`0...\(String(format: "%.1fs", profile.pacing.hookDurationSec))`): ASL `\(String(format: "%.2fs", profile.pacing.hookASLSec))`",
            "- Body ASL: `\(String(format: "%.2fs", profile.pacing.bodyASLSec))`",
            "- Outro ASL: `\(String(format: "%.2fs", profile.pacing.outroASLSec))`",
            "- Beat alignment ratio: `\(Int((profile.pacing.beatAlignmentRatio * 100).rounded()))%`",
            "- Punch-in zoom ratio: `\(String(format: "%.2fx", profile.pacing.punchInZoomRatio))`",
            "",
            "## Audio & Mix",
            "- Silence cut threshold: `\(profile.audio.silenceThresholdMs) ms` (crossfade `\(profile.audio.microCrossfadeMs) ms`)",
            "- Target loudness: `\(String(format: "%.1f", profile.audio.targetLUFS)) LUFS`",
            "- BGM ducking delta: `\(String(format: "%.1f", profile.audio.bgmDuckingDeltaDB)) dB`",
            "- SFX density: `\(String(format: "%.1f", profile.audio.sfxDensityPerMinute))/min`",
            "",
            "## Color & Captions",
            "- LUT asset: `\(profile.color.lutAssetId ?? "none")` (EV `\(String(format: "%+.2f", profile.color.exposureOffsetEV))`, Contrast `\(String(format: "%.2f", profile.color.contrast))`, Saturation `\(String(format: "%.2f", profile.color.saturation))`)",
            "- Captions: `\(profile.captions.enabled ? profile.captions.mode.rawValue : "off")` @ Y `\(String(format: "%.2f", profile.captions.normalizedYPosition))`, max `\(profile.captions.maxWordsPerLine)` words/line",
            "",
            "## B-Roll Guidelines",
            "- Coverage target: `\(Int((profile.brollRules.coverageRatio * 100).rounded()))%`, avg insert `\(String(format: "%.1fs", profile.brollRules.avgInsertDurationSec))`",
        ] + profile.brollRules.semanticGuidelines.map { "- \($0)" }
        return lines.joined(separator: "\n") + "\n"
    }

    static func save(
        profile: StyleProfile,
        cubeText: String,
        styleMarkdown: String? = nil,
        vaultRoot: URL
    ) throws -> SavedBundle {
        let slugBase = VietnameseTextNormalizer.fold(profile.name)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let slug = slugBase.isEmpty ? "style" : String(slugBase.prefix(32))
        let shortId = String(profile.id.uuidString.prefix(8)).lowercased()
        let folderName = "\(slug)-\(shortId)"
        let packId = "style-\(folderName)"

        let bundleDir = vaultRoot
            .appendingPathComponent("styles", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)

        var finalProfile = profile
        let lutEntryId = "\(packId):lut"
        let styleEntryId = "\(packId):style"
        finalProfile.color.lutAssetId = lutEntryId
        try finalProfile.validate()

        let markdown = styleMarkdown ?? renderMarkdown(for: finalProfile)

        let cubeURL = bundleDir.appendingPathComponent("grade.cube")
        let styleURL = bundleDir.appendingPathComponent("style.json")
        let mdURL = bundleDir.appendingPathComponent("STYLE.md")
        let manifestURL = bundleDir.appendingPathComponent("manifest.json")

        let cubeData = Data(cubeText.utf8)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let styleData = try encoder.encode(finalProfile)
        let mdData = Data(markdown.utf8)

        try HybridStorage.writeAtomicVerified(cubeData, to: cubeURL)
        try HybridStorage.writeAtomicVerified(styleData, to: styleURL)
        try HybridStorage.writeAtomicVerified(mdData, to: mdURL)

        let styleSHA = try ResourcePackInstaller.sha256Hex(of: styleURL)
        let cubeSHA = try ResourcePackInstaller.sha256Hex(of: cubeURL)

        let summary = "Hook \(String(format: "%.1fs", finalProfile.pacing.hookASLSec)) / Body \(String(format: "%.1fs", finalProfile.pacing.bodyASLSec)) · \(finalProfile.color.targetAspectRatio)"
        let manifest = AssetManifest(
            id: packId,
            name: finalProfile.name,
            version: "1.0.0",
            minAppVersion: "2.1.0",
            author: "Hybrid StyleAnalyzer",
            license: "User-Extracted",
            summary: summary,
            origin: .extracted,
            entries: [
                AssetEntry(
                    id: styleEntryId,
                    kind: .styleProfile,
                    name: finalProfile.name,
                    summary: summary,
                    tags: ["style", "extracted", finalProfile.color.targetAspectRatio],
                    relativePath: "style.json",
                    sha256: styleSHA,
                    fileSizeBytes: Int64(styleData.count),
                    metadata: AssetTechnicalMetadata(
                        durationSec: finalProfile.sourceMetadata.durationSec,
                        aspectRatio: finalProfile.color.targetAspectRatio,
                        resolution: PixelSize(width: finalProfile.sourceMetadata.width, height: finalProfile.sourceMetadata.height)
                    )
                ),
                AssetEntry(
                    id: lutEntryId,
                    kind: .lut,
                    name: "\(finalProfile.name) LUT",
                    summary: "17x17x17 Rec.709 LUT extracted by Hybrid StyleAnalyzer",
                    tags: ["lut", "color", "extracted", finalProfile.name],
                    relativePath: "grade.cube",
                    sha256: cubeSHA,
                    fileSizeBytes: Int64(cubeData.count)
                ),
            ]
        )
        try manifest.validate()
        let manifestData = try encoder.encode(manifest)
        try HybridStorage.writeAtomicVerified(manifestData, to: manifestURL)

        return SavedBundle(
            bundleDir: bundleDir.standardizedFileURL,
            manifest: manifest,
            finalProfile: finalProfile,
            markdown: markdown
        )
    }
}
