import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Reference Style Extractor & StyleProfile Browser (`specs/012`).
/// Accepts drag-dropped MP4/MOV reference clips from Finder and runs `StyleAnalyzer` off `@MainActor` (`I6`).
struct StyleLibraryView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var themes = ThemeStore.shared

    @State private var styles: [AssetRecord] = []
    @State private var analyzing = false
    @State private var dropTargeted = false
    @State private var expandedStyleId: String?
    @State private var expandedMarkdown: String?
    @State private var statusBanner: String?
    @State private var errorMessage: String?
    @State private var cloningStyle: AssetRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Drop Zone + Picker Card (adapts cleanly to 190pt...440pt width)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: analyzing ? "waveform.and.magnifyingglass" : "wand.and.stars")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text(analyzing ? "Analyzing Style (Metal)…" : "Extract Video Style")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if analyzing {
                        ProgressView().controlSize(.small).scaleEffect(0.65)
                    }
                }
                Text("Drop an MP4/MOV reference clip here to extract pacing, LUT, audio & caption DNA on Apple Silicon.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)

                PillButton(title: analyzing ? "Extracting…" : "Choose Reference Video…", prominent: true) {
                    pickReferenceVideo()
                }
                .disabled(analyzing)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(dropTargeted ? Theme.accent.opacity(0.14) : Theme.field)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(dropTargeted ? Theme.accent : Theme.stroke, style: StrokeStyle(lineWidth: dropTargeted ? 1.5 : 1, dash: dropTargeted ? [4] : []))
            )
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                handleDrop(providers: providers)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0xE5735C))
                    .fixedSize(horizontal: false, vertical: true)
            } else if let statusBanner {
                Text(statusBanner)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0x39B54A))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if styles.isEmpty {
                Text("Extracted styles will appear here for one-click reuse & AI Agent reference.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(styles) { style in
                            styleCard(style)
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
        .id(themes.look)
        .onAppear { reloadStyles() }
        .sheet(item: $cloningStyle) { style in
            StyleIntensityPopover(model: model, styleAssetId: style.id, styleName: style.entry.name)
        }
    }

    private func styleCard(_ style: AssetRecord) -> some View {
        let isExpanded = expandedStyleId == style.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.raised))
                VStack(alignment: .leading, spacing: 2) {
                    Text(style.entry.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    Text(style.entry.summary)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textDim)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }

            if isExpanded, let md = expandedMarkdown {
                Text(md)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.textDim)
                    .textSelection(.enabled)
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.bg))
            }

            HStack(spacing: 6) {
                Spacer(minLength: 0)
                PillButton(title: "Clone Style…", prominent: true) {
                    cloningStyle = style
                }
                PillButton(title: isExpanded ? "Hide DNA" : "View DNA", prominent: false) {
                    toggleExpand(style.id)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.stroke))
    }

    private func pickReferenceVideo() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
        panel.prompt = "Extract Style"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        extract(from: url)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let first = providers.first else { return false }
        first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let direct = item as? URL {
                url = direct
            } else {
                url = nil
            }
            guard let url else { return }
            Task { @MainActor in
                extract(from: url)
            }
        }
        return true
    }

    private func extract(from url: URL) {
        analyzing = true
        errorMessage = nil
        statusBanner = nil
        Task {
            do {
                let output = try await StyleAnalyzer.shared.analyze(url: url)
                await MainActor.run {
                    analyzing = false
                    statusBanner = String(
                        format: "Extracted '%@' (%d cuts · %.2fs · %.0f MB RSS)",
                        output.profile.name,
                        output.cutTimestampsSec.count,
                        output.elapsedSec,
                        output.peakRSSMB
                    )
                    expandedStyleId = "\(output.manifest.id):style"
                    expandedMarkdown = output.styleMarkdown
                    reloadStyles()
                }
            } catch {
                await MainActor.run {
                    analyzing = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func toggleExpand(_ id: String) {
        if expandedStyleId == id {
            expandedStyleId = nil
            expandedMarkdown = nil
            return
        }
        expandedStyleId = id
        expandedMarkdown = nil
        Task {
            let md = try? await AssetRegistry.current().detail(assetId: id)?.styleMarkdown
            await MainActor.run {
                if expandedStyleId == id {
                    expandedMarkdown = md ?? "No STYLE.md found."
                }
            }
        }
    }

    private func reloadStyles() {
        Task {
            guard let reg = try? AssetRegistry.current(),
                  let hits = try? await reg.search(AssetSearchQuery(query: "", kind: .styleProfile, limit: 50)) else {
                return
            }
            await MainActor.run {
                self.styles = hits
            }
        }
    }
}
