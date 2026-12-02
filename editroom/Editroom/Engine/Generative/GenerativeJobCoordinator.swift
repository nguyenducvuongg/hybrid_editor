import Darwin
import Foundation
import os
import SwiftUI

/// Execution lane isolating Apple Silicon M-series local compute from cloud streaming and Flow inbox monitoring.
enum GenerativeLane: String, Codable, CaseIterable, Sendable {
    case cloudAPI
    case localChipM
    case flowInbox
}

/// Deterministic project-relative folders under `<ProjectDir>/Generated Media/` (or `HybridStorage/Generated Media/` when untitled).
enum GenerativeMediaSubfolder: String, CaseIterable, Sendable {
    case google = "Google"
    case flow = "Flow"
    case audioVoiceovers = "Audio/Voiceovers"
    case audioBGM = "Audio/BGM"
    case audioSFX = "Audio/SFX"
    case comfyUI = "ComfyUI"
}

struct GovernorSnapshot: Equatable, Sendable {
    let thermalState: ProcessInfo.ThermalState
    let availableMemoryMB: UInt64
    let cloudLimit: Int
    let localLimit: Int
    let flowLimit: Int

    var thermalLabel: String {
        switch thermalState {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Warm"
        case .critical: "Hot (Throttled)"
        @unknown default: "Unknown"
        }
    }

    var statusBadge: String {
        "Chip M · \(thermalLabel) · \(availableMemoryMB)MB free · Cloud \(cloudLimit)x / Local \(localLimit)x"
    }
}

/// Hardware-aware Thermal & Unified Memory Governor optimized for Apple Silicon M-series macOS hardware.
enum AppleSiliconGovernor {
    nonisolated(unsafe) static var thermalOverrideForTests: ProcessInfo.ThermalState?
    nonisolated(unsafe) static var availableMemoryOverrideForTests: UInt64?

    static func currentThermalState() -> ProcessInfo.ThermalState {
        thermalOverrideForTests ?? ProcessInfo.processInfo.thermalState
    }

    static func availableMemoryBytes() -> UInt64 {
        if let override = availableMemoryOverrideForTests { return override }
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr: kern_return_t = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let pageSize = UInt64(vm_kernel_page_size)
            let availablePages = UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.purgeable_count)
            return availablePages * pageSize
        }
        return ProcessInfo.processInfo.physicalMemory / 2
    }

    static func maxConcurrency(for lane: GenerativeLane, playbackOrExportActive: Bool = false) -> Int {
        let thermal = currentThermalState()
        let memBytes = availableMemoryBytes()
        switch lane {
        case .cloudAPI:
            if thermal == .serious || thermal == .critical || memBytes < 1_500_000_000 {
                return 1
            }
            return 3
        case .localChipM:
            if thermal == .critical || playbackOrExportActive || memBytes < 1_000_000_000 {
                return 0
            }
            return 1
        case .flowInbox:
            return 2
        }
    }

    static func snapshot(playbackOrExportActive: Bool = false) -> GovernorSnapshot {
        let thermal = currentThermalState()
        let memMB = availableMemoryBytes() / (1024 * 1024)
        return GovernorSnapshot(
            thermalState: thermal,
            availableMemoryMB: memMB,
            cloudLimit: maxConcurrency(for: .cloudAPI, playbackOrExportActive: playbackOrExportActive),
            localLimit: maxConcurrency(for: .localChipM, playbackOrExportActive: playbackOrExportActive),
            flowLimit: maxConcurrency(for: .flowInbox, playbackOrExportActive: playbackOrExportActive)
        )
    }
}

enum GenerativeCoordinatorError: Error, LocalizedError, Equatable {
    case throttled(String)
    case cancelled
    case invalidDownload(String)

    var errorDescription: String? {
        switch self {
        case .throttled(let msg): return msg
        case .cancelled: return "Generative task cancelled."
        case .invalidDownload(let msg): return msg
        }
    }
}

/// Zero-copy APFS & streaming disk storage for generated audio/image/video media (`< 8 MB` RAM streaming).
enum GenerativeMediaStorage {
    nonisolated(unsafe) static var heldRootForTests: URL?

    static var heldRoot: URL {
        if let override = heldRootForTests {
            try? FileManager.default.createDirectory(at: override, withIntermediateDirectories: true)
            return override
        }
        return HybridStorage.subdir("Generated Media")
    }

    static func folder(for subfolder: GenerativeMediaSubfolder, projectFileURL: URL?) -> URL {
        let base = projectFileURL
            .map { $0.deletingLastPathComponent().appendingPathComponent("Generated Media", isDirectory: true) }
            ?? heldRoot
        let dir = base.appendingPathComponent(subfolder.rawValue, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func unusedURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let dir = url.deletingLastPathComponent()
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    static func safeFilenameStem(_ raw: String, fallback: String = "generated", maxBytes: Int = 90) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let truncated = HybridStorage.truncateUTF8(cleaned, maxBytes: maxBytes)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return truncated.isEmpty ? fallback : truncated
    }

    /// Clones a local file using APFS copy-on-write (`Darwin.clonefile`) when possible, falling back cleanly to `copyItem`.
    @discardableResult
    static func cloneOrCopyAPFS(from src: URL, to destDirectory: URL, preferredFilename: String? = nil) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: destDirectory, withIntermediateDirectories: true)
        let name = preferredFilename ?? src.lastPathComponent
        let target = unusedURL(destDirectory.appendingPathComponent(name))
        if Darwin.clonefile(src.path, target.path, 0) != 0 {
            try fm.copyItem(at: src, to: target)
        }
        let attrs = try fm.attributesOfItem(atPath: target.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            try? fm.removeItem(at: target)
            throw GenerativeCoordinatorError.invalidDownload("Copied file is empty: \(target.lastPathComponent)")
        }
        return target
    }

    /// Streams HTTP downloads straight to disk (`URLSession.download`) to keep Unified Memory overhead under 8 MB.
    static func downloadStreaming(
        request: URLRequest,
        to destDirectory: URL,
        filename: String,
        session: URLSession = .shared
    ) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: destDirectory, withIntermediateDirectories: true)
        let (tempURL, resp) = try await session.download(for: request)
        defer { try? fm.removeItem(at: tempURL) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            throw GenerativeCoordinatorError.invalidDownload("Download failed (HTTP \(code)).")
        }
        let target = unusedURL(destDirectory.appendingPathComponent(filename))
        try fm.moveItem(at: tempURL, to: target)
        let attrs = try fm.attributesOfItem(atPath: target.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else {
            try? fm.removeItem(at: target)
            throw GenerativeCoordinatorError.invalidDownload("Downloaded file is empty: \(filename)")
        }
        return target
    }

    static func appendProvenance(
        to folder: URL,
        filename: String,
        source: String,
        model: String,
        prompt: String,
        license: String?
    ) {
        let note = folder.appendingPathComponent("Sources.txt")
        let safePrompt = SecretRedactor.redact(prompt)
        let licenseLine = license.map { "  License: \($0)\n" } ?? ""
        let entry = """
        \(filename)
          Generated: \(ISO8601DateFormatter().string(from: Date()))
          Source: \(source)
          Model: \(model)
        \(licenseLine)  Prompt: \(safePrompt)


        """
        if let handle = try? FileHandle(forWritingTo: note) {
            handle.seekToEndOfFile()
            handle.write(Data(entry.utf8))
            try? handle.close()
        } else {
            try? entry.write(to: note, atomically: true, encoding: .utf8)
        }
    }
}

struct GenerativeJob: Identifiable, Equatable, Sendable {
    enum State: String, Equatable, Sendable {
        case queued
        case running
        case completed
        case failed
        case cancelled
    }

    let id: UUID
    var title: String
    var lane: GenerativeLane
    var subfolder: GenerativeMediaSubfolder
    var state: State
    var progress: Double
    var statusText: String
    var outputURL: URL?
    var importedAssetID: UUID?
    var errorMessage: String?
    var createdAt: Date

    var isFinished: Bool {
        state == .completed || state == .failed || state == .cancelled
    }
}

struct GenerativeArrivalToast: Identifiable, Equatable, Sendable {
    let id: UUID
    let headline: String
    let detail: String
    let assetID: UUID
    let fileURL: URL

    init(id: UUID = UUID(), headline: String, detail: String, assetID: UUID, fileURL: URL) {
        self.id = id
        self.headline = headline
        self.detail = detail
        self.assetID = assetID
        self.fileURL = fileURL
    }
}

/// MainActor observable state feeding toolbar Queue Pill and "Chèn tại Playhead" arrival toasts.
@MainActor
final class GenerativeQueueStore: ObservableObject {
    static let shared = GenerativeQueueStore()

    @Published private(set) var jobs: [GenerativeJob] = []
    @Published var activeToast: GenerativeArrivalToast?
    @Published var playbackOrExportActive: Bool = false

    private var cancelHandlers: [UUID: @Sendable () -> Void] = [:]

    var activeCount: Int {
        jobs.filter { $0.state == .queued || $0.state == .running }.count
    }

    func upsert(_ job: GenerativeJob, onCancel: (@Sendable () -> Void)? = nil) {
        if let onCancel { cancelHandlers[job.id] = onCancel }
        if job.isFinished { cancelHandlers[job.id] = nil }
        if let idx = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[idx] = job
        } else {
            jobs.insert(job, at: 0)
            if jobs.count > 24 { jobs.removeLast(jobs.count - 24) }
        }
    }

    func update(id: UUID, state: GenerativeJob.State? = nil, progress: Double? = nil, statusText: String? = nil,
                outputURL: URL? = nil, importedAssetID: UUID? = nil, errorMessage: String? = nil) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        var j = jobs[idx]
        if let state { j.state = state }
        if let progress { j.progress = min(1.0, max(0.0, progress)) }
        if let statusText { j.statusText = statusText }
        if let outputURL { j.outputURL = outputURL }
        if let importedAssetID { j.importedAssetID = importedAssetID }
        if let errorMessage { j.errorMessage = errorMessage }
        if j.isFinished { cancelHandlers[id] = nil }
        jobs[idx] = j
    }

    func cancel(id: UUID) {
        cancelHandlers[id]?()
        cancelHandlers[id] = nil
        update(id: id, state: .cancelled, statusText: "Cancelled")
    }

    func clearFinished() {
        jobs.removeAll { $0.isFinished }
    }

    func presentArrivalToast(headline: String, detail: String, assetID: UUID, fileURL: URL) {
        let toast = GenerativeArrivalToast(headline: headline, detail: detail, assetID: assetID, fileURL: fileURL)
        withAnimation(.easeOut(duration: 0.2)) {
            activeToast = toast
        }
        let toastID = toast.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            guard let self, self.activeToast?.id == toastID else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self.activeToast = nil
            }
        }
    }

    func dismissToast() {
        withAnimation(.easeOut(duration: 0.2)) {
            activeToast = nil
        }
    }
}

/// Off-MainActor 3-lane scheduler with Apple Silicon Thermal/Memory gating & concurrency telemetry (`I6`).
actor GenerativeJobCoordinator {
    static let shared = GenerativeJobCoordinator()

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private var activeCounts: [GenerativeLane: Int] = [:]
    private var peakCounts: [GenerativeLane: Int] = [:]
    private var waiters: [GenerativeLane: [Waiter]] = [:]
    private var cancelledIDs: Set<UUID> = []

    func activeCount(for lane: GenerativeLane) -> Int {
        activeCounts[lane, default: 0]
    }

    func peakCount(for lane: GenerativeLane) -> Int {
        peakCounts[lane, default: 0]
    }

    func resetTelemetryForTests() {
        peakCounts = [:]
    }

    func run<T: Sendable>(
        title: String,
        lane: GenerativeLane,
        subfolder: GenerativeMediaSubfolder,
        playbackOrExportActive: Bool? = nil,
        work: @escaping @Sendable (_ jobID: UUID, _ updateProgress: @escaping @Sendable (Double, String) -> Void) async throws -> T
    ) async throws -> T {
        let jobID = UUID()
        let isBusyPlayback: Bool
        if let playbackOrExportActive {
            isBusyPlayback = playbackOrExportActive
        } else {
            isBusyPlayback = await MainActor.run { GenerativeQueueStore.shared.playbackOrExportActive }
        }

        let initialJob = GenerativeJob(
            id: jobID,
            title: title,
            lane: lane,
            subfolder: subfolder,
            state: .queued,
            progress: 0.0,
            statusText: "Queued (\(lane.rawValue))…",
            outputURL: nil,
            importedAssetID: nil,
            errorMessage: nil,
            createdAt: Date()
        )
        await MainActor.run {
            GenerativeQueueStore.shared.upsert(initialJob) { [jobID] in
                Task { await GenerativeJobCoordinator.shared.markCancelled(jobID) }
            }
        }

        try await acquireSlot(jobID: jobID, lane: lane, playbackOrExportActive: isBusyPlayback)
        defer { releaseSlot(lane: lane) }

        guard !cancelledIDs.contains(jobID), !Task.isCancelled else {
            cancelledIDs.remove(jobID)
            await MainActor.run { GenerativeQueueStore.shared.update(id: jobID, state: .cancelled, statusText: "Cancelled") }
            throw GenerativeCoordinatorError.cancelled
        }

        await MainActor.run {
            GenerativeQueueStore.shared.update(id: jobID, state: .running, progress: 0.05, statusText: "Running on \(lane.rawValue)…")
        }

        let progressHandler: @Sendable (Double, String) -> Void = { pct, msg in
            Task { @MainActor in
                GenerativeQueueStore.shared.update(id: jobID, progress: pct, statusText: msg)
            }
        }

        do {
            let result = try await work(jobID, progressHandler)
            await MainActor.run {
                GenerativeQueueStore.shared.update(id: jobID, state: .completed, progress: 1.0, statusText: "Completed")
            }
            return result
        } catch is CancellationError {
            await MainActor.run {
                GenerativeQueueStore.shared.update(id: jobID, state: .cancelled, statusText: "Cancelled")
            }
            throw GenerativeCoordinatorError.cancelled
        } catch {
            let clean = SecretRedactor.redact(error.localizedDescription)
            await MainActor.run {
                GenerativeQueueStore.shared.update(id: jobID, state: .failed, statusText: "Failed", errorMessage: clean)
            }
            throw error
        }
    }

    func markCancelled(_ jobID: UUID) {
        cancelledIDs.insert(jobID)
        for lane in GenerativeLane.allCases {
            if let idx = waiters[lane]?.firstIndex(where: { $0.id == jobID }) {
                let waiter = waiters[lane]!.remove(at: idx)
                waiter.continuation.resume(throwing: GenerativeCoordinatorError.cancelled)
            }
        }
    }

    private func acquireSlot(jobID: UUID, lane: GenerativeLane, playbackOrExportActive: Bool) async throws {
        let limit = AppleSiliconGovernor.maxConcurrency(for: lane, playbackOrExportActive: playbackOrExportActive)
        if limit == 0 {
            let reason = playbackOrExportActive
                ? "Local Chip M generative task deferred while 4K Playback/Export is active."
                : "Local Chip M generative task throttled (Thermal=\(AppleSiliconGovernor.snapshot().thermalLabel), RAM=\(AppleSiliconGovernor.availableMemoryBytes() / (1024 * 1024))MB)."
            await MainActor.run {
                GenerativeQueueStore.shared.update(id: jobID, state: .failed, statusText: "Throttled", errorMessage: reason)
            }
            throw GenerativeCoordinatorError.throttled(reason)
        }

        while true {
            if cancelledIDs.contains(jobID) || Task.isCancelled {
                throw GenerativeCoordinatorError.cancelled
            }
            let currentLimit = max(1, AppleSiliconGovernor.maxConcurrency(for: lane, playbackOrExportActive: playbackOrExportActive))
            let active = activeCounts[lane, default: 0]
            if active < currentLimit {
                let next = active + 1
                activeCounts[lane] = next
                peakCounts[lane] = max(peakCounts[lane, default: 0], next)
                return
            }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    waiters[lane, default: []].append(Waiter(id: jobID, continuation: cont))
                }
            } onCancel: {
                Task { await GenerativeJobCoordinator.shared.markCancelled(jobID) }
            }
        }
    }

    private func releaseSlot(lane: GenerativeLane) {
        let next = max(0, activeCounts[lane, default: 0] - 1)
        activeCounts[lane] = next
        if var list = waiters[lane], !list.isEmpty {
            let waiter = list.removeFirst()
            waiters[lane] = list
            waiter.continuation.resume(returning: ())
        }
    }
}
