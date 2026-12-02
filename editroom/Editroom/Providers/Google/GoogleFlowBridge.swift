import AppKit
import AVFoundation
import Darwin
import Foundation
import ImageIO

struct FlowLaunchPackage: Sendable, Equatable {
    let promptText: String
    let aspectRatio: String
    let exportedFrameURLs: [URL]
    let flowURL: URL
}

/// 1-click ToS-compliant Google Flow launcher: exports reference frames, copies prompt to Pasteboard, opens `flow.google` (`CP-3.4`).
enum GoogleFlowBridge {
    static let flowWebURL = URL(string: "https://flow.google")!

    @discardableResult
    static func prepareAndOpen(
        prompt: String,
        aspectRatio: String,
        frameURLs: [URL] = [],
        projectFileURL: URL?,
        openBrowser: Bool = true,
        copyToPasteboard: Bool = true
    ) throws -> FlowLaunchPackage {
        let flowRoot = GenerativeMediaStorage.folder(for: .flow, projectFileURL: projectFileURL)
        let promptFramesDir = flowRoot.appendingPathComponent("Prompts", isDirectory: true)
        try FileManager.default.createDirectory(at: promptFramesDir, withIntermediateDirectories: true)

        var exported: [URL] = []
        for frameURL in frameURLs where FileManager.default.fileExists(atPath: frameURL.path) {
            let copied = try GenerativeMediaStorage.cloneOrCopyAPFS(from: frameURL, to: promptFramesDir)
            exported.append(copied)
        }

        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedPrompt = trimmed.isEmpty
            ? "[Aspect \(aspectRatio)]"
            : "\(trimmed)\n[Aspect ratio: \(aspectRatio)]"

        if copyToPasteboard {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(formattedPrompt, forType: .string)
        }
        if openBrowser {
            NSWorkspace.shared.open(flowWebURL)
        }

        return FlowLaunchPackage(
            promptText: formattedPrompt,
            aspectRatio: aspectRatio,
            exportedFrameURLs: exported,
            flowURL: flowWebURL
        )
    }
}

/// Event-driven (`DispatchSource`, `O_EVTONLY`) Flow Inbox watcher using 0% idle CPU (`CP-3.4`).
@MainActor
final class FlowInboxWatcher: ObservableObject {
    static let shared = FlowInboxWatcher()

    @Published private(set) var isWatching: Bool = false
    @Published private(set) var watchedFolderPath: String = ""
    @Published private(set) var importedCount: Int = 0
    @Published private(set) var lastImportedFilename: String?
    @Published private(set) var lastError: String?

    var stabilityCheckDelayMs: UInt64 = 350

    private weak var attachedModel: EditorModel?
    private var directoryURL: URL?
    private var source: DispatchSourceFileSystemObject?
    private var debounceWork: DispatchWorkItem?
    private var processedPaths: Set<String> = []
    private var inFlightPaths: Set<String> = []
    private let watchQueue = DispatchQueue(label: "local.hybrideditvid.flowinbox", qos: .utility)

    nonisolated private static let ignoredExtensions: Set<String> = [
        "crdownload", "download", "part", "tmp", "partial", "opdownload", "ds_store",
    ]
    nonisolated private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic",
    ]
    nonisolated private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "mkv",
    ]
    nonisolated private static let audioExtensions: Set<String> = [
        "wav", "mp3", "m4a", "aac",
    ]

    private init() {}

    func attach(_ model: EditorModel) {
        attachedModel = model
    }

    func configureFolder(_ url: URL, importExisting: Bool = false) {
        let standardized = url.standardizedFileURL
        var prefs = AudioStudioPrefs.load()
        prefs.flowInboxPath = standardized.path
        prefs.flowInboxBookmark = Bookmark.make(standardized.path)
        prefs.save()
        startWatching(directory: standardized, importExisting: importExisting)
    }

    func startIfConfigured() {
        let prefs = AudioStudioPrefs.load()
        if let resolved = Bookmark.resolve(prefs.flowInboxBookmark) {
            startWatching(directory: URL(fileURLWithPath: resolved))
            return
        }
        let raw = prefs.flowInboxPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: raw, isDirectory: &isDir), isDir.boolValue {
            startWatching(directory: URL(fileURLWithPath: raw))
        }
    }

    func startWatching(directory: URL, importExisting: Bool = false) {
        stop()

        let dir = directory.standardizedFileURL
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let fd = Darwin.open(dir.path, O_EVTONLY)
        guard fd >= 0 else {
            lastError = "Cannot watch Flow Inbox at \(dir.lastPathComponent)."
            isWatching = false
            return
        }

        processedPaths.removeAll()
        inFlightPaths.removeAll()
        if !importExisting, let existing = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for item in existing where Self.isSupportedMediaURL(item) {
                processedPaths.insert(item.standardizedFileURL.path)
            }
        }

        let ds = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .extend],
            queue: watchQueue
        )
        ds.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedScan()
            }
        }
        ds.setCancelHandler {
            Darwin.close(fd)
        }
        ds.resume()

        self.source = ds
        self.directoryURL = dir
        self.watchedFolderPath = dir.path
        self.isWatching = true
        self.lastError = nil

        if importExisting {
            scanDirectory()
        }
    }

    func stop() {
        debounceWork?.cancel()
        debounceWork = nil
        source?.cancel()
        source = nil
        directoryURL = nil
        isWatching = false
    }

    private func scheduleDebouncedScan() {
        debounceWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.scanDirectory()
            }
        }
        debounceWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(45), execute: item)
    }

    func scanDirectory() {
        guard isWatching, let dir = directoryURL else { return }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for url in items {
            let path = url.standardizedFileURL.path
            guard Self.isSupportedMediaURL(url),
                  !processedPaths.contains(path),
                  !inFlightPaths.contains(path) else {
                continue
            }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { continue }
            inFlightPaths.insert(path)
            Task { [weak self] in
                await self?.processArrivedFile(url)
            }
        }
    }

    private func processArrivedFile(_ srcURL: URL) async {
        let srcPath = srcURL.standardizedFileURL.path
        let delayNs = max(20, stabilityCheckDelayMs) * 1_000_000
        let projectFileURL = attachedModel?.fileURL

        defer {
            inFlightPaths.remove(srcPath)
        }

        do {
            guard try await Self.waitForStableReadableMedia(srcURL, delayNs: delayNs) else {
                return
            }

            let kind = Self.assetKind(for: srcURL)
            let ext = srcURL.pathExtension.lowercased()

            let importedURL: URL = try await GenerativeJobCoordinator.shared.run(
                title: "Flow Inbox · \(srcURL.lastPathComponent)",
                lane: .flowInbox,
                subfolder: .flow
            ) { _, updateProgress in
                updateProgress(0.25, "Đang APFS-clone từ Flow Inbox…")
                let flowDir = GenerativeMediaStorage.folder(for: .flow, projectFileURL: projectFileURL)
                let cloned = try GenerativeMediaStorage.cloneOrCopyAPFS(from: srcURL, to: flowDir)
                GenerativeMediaStorage.appendProvenance(
                    to: flowDir,
                    filename: cloned.lastPathComponent,
                    source: "Google Flow Inbox",
                    model: "Google Flow (Veo / Imagen)",
                    prompt: "Imported from Flow Inbox watch folder (\(ext))",
                    license: "Google Flow Terms"
                )
                _ = try? await AssetRegistry.current().registerGeneratedAsset(
                    fileURL: cloned,
                    kind: kind,
                    name: cloned.deletingPathExtension().lastPathComponent,
                    summary: "Imported automatically from Google Flow Inbox",
                    tags: ["google-flow", "flow-inbox", ext],
                    license: "Google Flow Terms",
                    projectId: nil
                )
                updateProgress(0.90, "Đang đưa vào Media Pool…")
                return cloned
            }

            processedPaths.insert(srcPath)
            guard let model = attachedModel else { return }

            let placeholder = model.beginGenerativePlaceholder()
            let assets: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles([importedURL], offerMatch: false) { cont.resume(returning: $0) }
            }
            model.finishGenerativePlaceholder(placeholder)

            importedCount += 1
            lastImportedFilename = importedURL.lastPathComponent
            lastError = nil

            if let asset = assets.first {
                GenerativeQueueStore.shared.presentArrivalToast(
                    headline: "Đã nhận media mới từ Google Flow",
                    detail: importedURL.lastPathComponent,
                    assetID: asset.id,
                    fileURL: importedURL
                )
            }
        } catch {
            lastError = SecretRedactor.redact(error.localizedDescription)
        }
    }

    // MARK: - Helpers

    static func isSupportedMediaURL(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard !name.hasPrefix("."), !name.hasPrefix("~$") else { return false }
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty, !ignoredExtensions.contains(ext) else { return false }
        return imageExtensions.contains(ext) || videoExtensions.contains(ext) || audioExtensions.contains(ext)
    }

    private static func assetKind(for url: URL) -> AssetKind {
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .mediaImage }
        if audioExtensions.contains(ext) { return .mediaAudio }
        return .mediaVideo
    }

    private nonisolated static func waitForStableReadableMedia(_ url: URL, delayNs: UInt64) async throws -> Bool {
        let fm = FileManager.default
        var previousSize: Int64 = -1
        var stableMatch = false

        for _ in 0..<8 {
            guard fm.fileExists(atPath: url.path) else { return false }
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            try await Task.sleep(nanoseconds: delayNs)
            guard fm.fileExists(atPath: url.path) else { return false }
            let attrs2 = try fm.attributesOfItem(atPath: url.path)
            let size2 = (attrs2[.size] as? NSNumber)?.int64Value ?? 0
            if size > 0 && size == size2 && (previousSize < 0 || size == previousSize) {
                stableMatch = true
                break
            }
            previousSize = size2
        }
        guard stableMatch else { return false }

        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) {
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 {
                return true
            }
            return false
        }

        for attempt in 0..<2 {
            let asset = AVURLAsset(url: url)
            if let tracks = try? await asset.load(.tracks), !tracks.isEmpty {
                return true
            }
            if attempt == 0 {
                try await Task.sleep(nanoseconds: delayNs)
            }
        }
        return false
    }
}
