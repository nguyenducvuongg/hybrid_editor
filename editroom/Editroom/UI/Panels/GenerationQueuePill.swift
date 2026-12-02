import AppKit
import SwiftUI

/// Compact toolbar pill summarizing background AI audio/media jobs & Apple Silicon thermal/memory status (`I6`).
struct GenerationQueuePill: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var queue = GenerativeQueueStore.shared
    @State private var open = false
    @State private var hovering = false

    private var activeJobs: [GenerativeJob] {
        queue.jobs.filter { $0.state == .queued || $0.state == .running }
    }

    var body: some View {
        if !queue.jobs.isEmpty {
            Button { open.toggle() } label: { label }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    GenerationQueuePopover(model: model, queue: queue)
                }
                .padding(.trailing, 6)
        }
    }

    private var label: some View {
        let active = activeJobs
        let snap = AppleSiliconGovernor.snapshot(playbackOrExportActive: queue.playbackOrExportActive)
        return HStack(spacing: 6) {
            if let current = active.first {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.55)
                    .frame(width: 12, height: 12)
                Text(current.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if active.count > 1 {
                    Text("+\(active.count - 1)")
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.textDim)
                }
            } else if queue.jobs.contains(where: { $0.state == .failed }) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: 0xE5A93B))
                Text("AI Tasks")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.text)
            } else {
                Image(systemName: "waveform.badge.checkmark")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: 0x3DDC97))
                Text("AI Ready")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.text)
            }
            if snap.thermalState == .serious || snap.thermalState == .critical {
                Image(systemName: "thermometer.high")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: 0xE5A93B))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(hovering ? Theme.hover : Theme.field))
        .overlay(Capsule().strokeBorder(Theme.stroke))
        .contentShape(Capsule())
        .help(snap.statusBadge)
    }
}

private struct GenerationQueuePopover: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var queue: GenerativeQueueStore

    var body: some View {
        let snap = AppleSiliconGovernor.snapshot(playbackOrExportActive: queue.playbackOrExportActive)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "cpu")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text(snap.statusBadge)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Hairline()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(queue.jobs.prefix(12)) { job in
                        HStack(spacing: 10) {
                            statusIcon(job.state)
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(job.title)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Text(job.errorMessage ?? job.statusText)
                                    .font(.system(size: 10))
                                    .foregroundStyle(job.state == .failed ? Color(hex: 0xFF7A6B) : Theme.textFaint)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 6)
                            if job.state == .queued || job.state == .running {
                                IconButton(symbol: "xmark", size: 20, help: "Cancel") {
                                    queue.cancel(id: job.id)
                                }
                            } else if let aid = job.importedAssetID, model.project.asset(aid) != nil {
                                Button("Chèn") {
                                    model.addAtPlayhead(.asset(aid))
                                }
                                .buttonStyle(.borderless)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                            } else if let url = job.outputURL {
                                IconButton(symbol: "magnifyingglass", size: 20, help: "Reveal in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        Hairline()
                    }
                }
            }
            .frame(maxHeight: 280)

            if queue.jobs.contains(where: \.isFinished) {
                Button("Clear Finished") { queue.clearFinished() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textDim)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .frame(width: 340)
        .background(Theme.panel)
        .preferredColorScheme(Theme.scheme)
    }

    @ViewBuilder
    private func statusIcon(_ state: GenerativeJob.State) -> some View {
        switch state {
        case .queued, .running:
            ProgressView().controlSize(.small).scaleEffect(0.6)
        case .completed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(hex: 0x3DDC97)).font(.system(size: 12))
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(hex: 0xFF7A6B)).font(.system(size: 12))
        case .cancelled:
            Image(systemName: "minus.circle.fill").foregroundStyle(Theme.textFaint).font(.system(size: 12))
        }
    }
}
