import AppKit
import SwiftUI

/// Responsive 5-domain Asset & Template Browser backed by SQLite3 FTS5 (`AssetRegistry`).
/// Supports drag-and-drop directly onto `TimelineCanvas` (`com.hybrid-editor.asset-id` / `"hybrid-asset:"`).
struct AssetLibraryBrowserView: View {
    enum DomainChip: String, CaseIterable, Identifiable {
        case all = "All"
        case lut = "LUTs"
        case template = "Templates"
        case fx = "FX"
        case sfx = "SFX"
        case style = "Styles"
        var id: String { rawValue }
    }

    @ObservedObject var model: EditorModel
    @ObservedObject private var themes = ThemeStore.shared

    @State private var query = ""
    @State private var chip: DomainChip = .all
    @State private var records: [AssetRecord] = []
    @State private var loading = false
    @State private var statusBanner: String?
    @State private var errorMessage: String?
    @State private var selectedTemplateAssetId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Search field
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
                TextField("Tìm LUT, SFX, Template…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text)
                    .onChange(of: query) { _, _ in reload() }
                if loading {
                    ProgressView().controlSize(.small).scaleEffect(0.6)
                } else if !query.isEmpty {
                    Button {
                        query = ""
                        reload()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textFaint)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.stroke))

            // Horizontal filter chips (zero clipping at 190pt width)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(DomainChip.allCases) { item in
                        let selected = chip == item
                        Button {
                            chip = item
                            reload()
                        } label: {
                            Text(item.rawValue)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(selected ? Theme.text : Theme.textDim)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(selected ? Theme.raised : Theme.field))
                                .overlay(Capsule().strokeBorder(selected ? Theme.accent.opacity(0.6) : Theme.stroke))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0xE5735C))
                    .lineLimit(2)
            } else if let statusBanner {
                Text(statusBanner)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0x39B54A))
                    .lineLimit(1)
            }

            if records.isEmpty && !loading {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No Matching Assets")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("Search in Vietnamese or English, or switch filter chips above.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.stroke))
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(records) { rec in
                            assetCard(rec)
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 12)
        .id(themes.look)
        .onAppear { reload() }
        .sheet(isPresented: Binding(
            get: { selectedTemplateAssetId != nil },
            set: { if !$0 { selectedTemplateAssetId = nil } }
        )) {
            if let tplId = selectedTemplateAssetId {
                TemplateBrowserView(model: model, templateAssetId: tplId)
            }
        }
    }

    private func assetCard(_ rec: AssetRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol(for: rec.entry.kind))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.raised))

                VStack(alignment: .leading, spacing: 2) {
                    Text(rec.entry.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                    Text(metaSubtitle(for: rec))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textFaint)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 6) {
                Text(rec.entry.kind.rawValue.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.textFaint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.bg))
                Spacer(minLength: 0)
                if canQuickApply(rec.entry.kind) {
                    PillButton(title: quickApplyTitle(rec.entry.kind), prominent: false) {
                        applyAsset(rec)
                    }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.stroke))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onDrag {
            let item = NSItemProvider(object: "hybrid-asset:\(rec.id)" as NSString)
            item.suggestedName = rec.entry.name
            return item
        }
    }

    private func reload() {
        loading = true
        let q = query
        let filterChip = chip
        Task {
            do {
                let reg = try AssetRegistry.current()
                let kindFilter: AssetKind?
                let domainFilter: AssetDomain?
                switch filterChip {
                case .all: kindFilter = nil; domainFilter = nil
                case .lut: kindFilter = .lut; domainFilter = nil
                case .template: kindFilter = .template; domainFilter = nil
                case .fx: kindFilter = nil; domainFilter = .effectAndElement
                case .sfx: kindFilter = .sfx; domainFilter = nil
                case .style: kindFilter = .styleProfile; domainFilter = nil
                }
                let hits = try await reg.search(AssetSearchQuery(
                    query: q,
                    kind: kindFilter,
                    domain: domainFilter,
                    limit: 60
                ))
                await MainActor.run {
                    self.records = hits
                    self.errorMessage = nil
                    self.loading = false
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.loading = false
                }
            }
        }
    }

    private func symbol(for kind: AssetKind) -> String {
        switch kind {
        case .lut: return "camera.filters"
        case .sfx, .bgm, .mediaAudio: return "waveform"
        case .transition: return "rectangle.lefthalf.inset.filled.arrow.left"
        case .filter: return "sparkles"
        case .element: return "captions.bubble"
        case .template: return "square.grid.2x2"
        case .styleProfile: return "wand.and.stars"
        case .workflow, .script, .skill: return "gearshape.2"
        case .icon, .overlay, .font: return "photo.on.rectangle"
        case .mediaVideo, .mediaImage: return "film"
        }
    }

    private func metaSubtitle(for rec: AssetRecord) -> String {
        var parts: [String] = []
        if let aspect = rec.entry.metadata.aspectRatio { parts.append(aspect) }
        if let dur = rec.entry.metadata.durationSec { parts.append(String(format: "%.1fs", dur)) }
        if parts.isEmpty {
            parts.append(rec.entry.summary)
        }
        return parts.joined(separator: " · ")
    }

    private func canQuickApply(_ kind: AssetKind) -> Bool {
        switch kind {
        case .lut, .transition, .filter, .element, .sfx, .bgm, .template: return true
        default: return false
        }
    }

    private func quickApplyTitle(_ kind: AssetKind) -> String {
        switch kind {
        case .sfx, .bgm: return "Add"
        case .template: return "Use…"
        default: return "Apply"
        }
    }

    private func applyAsset(_ rec: AssetRecord) {
        if rec.entry.kind == .template {
            selectedTemplateAssetId = rec.id
            return
        }
        statusBanner = nil
        errorMessage = nil
        Task {
            do {
                let reg = try AssetRegistry.current()
                guard let detail = try await reg.detail(assetId: rec.id) else { return }
                await MainActor.run {
                    switch rec.entry.kind {
                    case .lut:
                        let lookName = detail.resolvedFilePath ?? rec.entry.name
                        let selected = model.selection
                        guard !selected.isEmpty else {
                            errorMessage = "Select a visual clip first to apply LUT."
                            return
                        }
                        model.mutate { p in
                            for i in p.clips.indices where selected.contains(p.clips[i].id) && p.clips[i].kind != .audio && !p.isLocked(p.clips[i].trackID) {
                                var g = p.clips[i].grade ?? ColorGrade()
                                g.look = lookName
                                p.clips[i].grade = g
                            }
                        }
                        statusBanner = "Applied \(rec.entry.name)"
                    case .transition:
                        let kind = TransitionKind.fromAssetID(rec.id)
                        let dur = rec.entry.metadata.durationSec ?? 0.5
                        if let best = model.project.clips.first(where: { model.selection.contains($0.id) && $0.kind != .audio && model.project.previous(touching: $0) != nil }) {
                            model.setTransition(into: best.id, Transition(kind: kind, duration: dur))
                            statusBanner = "Applied \(rec.entry.name)"
                        } else {
                            model.addTransitionAtPlayhead()
                            statusBanner = "Applied transition near playhead"
                        }
                    case .filter:
                        let selected = model.selection
                        guard !selected.isEmpty else {
                            errorMessage = "Select a visual clip first to apply filter."
                            return
                        }
                        let fnName = rec.entry.metadata.metalFunctionName ?? "filter_cinematic_glow"
                        let intensity = rec.entry.metadata.defaultParameters?["intensity"] ?? 0.65
                        model.mutate { p in
                            for i in p.clips.indices where selected.contains(p.clips[i].id) && p.clips[i].kind != .audio && !p.isClipLocked(p.clips[i]) {
                                p.clips[i].filter = ClipFilter(id: rec.id, metalFunctionName: fnName, intensity: intensity)
                            }
                        }
                        statusBanner = "Applied \(rec.entry.name)"
                    case .element:
                        if rec.id.contains("callout") {
                            let dropTime = max(0, model.playhead)
                            let dur = rec.entry.metadata.durationSec ?? 2.0
                            let vTrack = model.project.freeTrack(.video, start: dropTime, duration: dur) ?? TrackToken.newVideo
                            let clip = KeywordCalloutBuilder.makeClip(assetId: rec.id, trackID: vTrack, start: dropTime, duration: dur)
                            model.insert([clip])
                        } else {
                            model.addAtPlayhead(.text)
                        }
                        statusBanner = "Added \(rec.entry.name) at playhead"
                    case .sfx, .bgm:
                        let resolvedURL: URL?
                        if let path = detail.resolvedFilePath {
                            resolvedURL = URL(fileURLWithPath: path)
                        } else if rec.entry.kind == .sfx, rec.packRootPath == "builtin" {
                            resolvedURL = try? ProceduralSFXSynthesizer.ensureFile(for: rec.id)
                        } else {
                            resolvedURL = nil
                        }
                        guard let url = resolvedURL else {
                            errorMessage = "Asset file not present locally."
                            return
                        }
                        let dropTime = max(0, model.playhead)
                        model.importFiles([url], offerMatch: false) { assets in
                            guard let a = assets.first, let aTrack = model.project.audioTracks.last?.id,
                                  let vTrack = model.project.videoTracks.first?.id else { return }
                            let clips = model.makeClips(.asset(a.id), at: dropTime, videoTrack: vTrack, audioTrack: aTrack)
                            model.insert(clips)
                            statusBanner = "Added \(rec.entry.name)"
                        }
                    default:
                        break
                    }
                }
            } catch {
                await MainActor.run { errorMessage = error.localizedDescription }
            }
        }
    }
}
