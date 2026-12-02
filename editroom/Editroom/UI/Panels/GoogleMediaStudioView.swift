import AppKit
import SwiftUI

/// Container inside Library → Studio tab switching cleanly between AI Audio and Dual-Mode Google Media (`CP-3.3` + `CP-3.4`).
struct GenerativeStudioContainerView: View {
    enum Section: String, CaseIterable, Identifiable {
        case audio = "AI Audio"
        case googleMedia = "Google Media"
        var id: String { rawValue }
    }

    @ObservedObject var model: EditorModel
    @State private var section: Section = .audio

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(Section.allCases) { item in
                    let selected = section == item
                    Button { section = item } label: {
                        HStack(spacing: 4) {
                            Image(systemName: item == .audio ? "waveform" : "sparkles.tv")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(item.rawValue)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(selected ? Theme.text : Theme.textDim)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? Theme.raised : .clear))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(selected ? Theme.stroke : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.bg))
            .padding(.horizontal, 10)

            if section == .audio {
                AudioStudioView(model: model)
            } else {
                GoogleMediaStudioView(model: model)
            }
        }
    }
}

/// Dual-Mode Google Media Studio inside the Library pane (`CP-3.4`):
/// Mode 1: Gemini API (`Nano Banana 2.1` Images + `Omni 1.2 Flash` Video)
/// Mode 2: Google Flow Companion Bridge (`flow.google` 1-click launcher + 0%-CPU `DispatchSource` Flow Inbox)
struct GoogleMediaStudioView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case geminiAPI = "Gemini API"
        case googleFlow = "Google Flow"
        var id: String { rawValue }
    }

    enum MediaSubtab: String, CaseIterable, Identifiable {
        case image = "Image"
        case video = "Video"
        var id: String { rawValue }
    }

    @ObservedObject var model: EditorModel
    @ObservedObject private var flowWatcher = FlowInboxWatcher.shared

    @State private var mode: Mode = .geminiAPI
    @State private var mediaSubtab: MediaSubtab = .image

    // Gemini Image state
    @State private var imageModel: GoogleImageModel = .nanoBanana21
    @State private var imageAspect: String = "16:9"
    @State private var imageResolution: GoogleImageResolution = .r1K
    @State private var imagePrompt: String = "Cinematic studio product photography, warm rim light, crisp shadows"
    @State private var imageRefPaths: [String] = []

    // Gemini Video state (`Omni 1.2 Flash`)
    @State private var videoAspect: GoogleVideoAspectRatio = .landscape16x9
    @State private var videoResolution: GoogleVideoResolution = .p720
    @State private var videoDuration: Double = 6
    @State private var videoPrompt: String = "Smooth gimbal dolly shot with natural cinematic motion and crisp detail"
    @State private var firstFramePath: String = ""
    @State private var lastFramePath: String = ""
    @State private var extendVideoPath: String = ""

    // Google Flow Bridge state
    @State private var flowPrompt: String = "Slow atmospheric push-in through morning light, shallow depth of field"
    @State private var flowAspect: GoogleVideoAspectRatio = .landscape16x9
    @State private var flowFramePaths: [String] = []

    @State private var isBusy = false
    @State private var statusBanner: (ok: Bool, text: String)?

    var body: some View {
        let gov = AppleSiliconGovernor.snapshot()
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles.tv")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("GOOGLE MEDIA STUDIO")
                    .font(Theme.label())
                    .kerning(1.2)
                    .foregroundStyle(Theme.textFaint)
                Spacer()
                Text("Cloud \(gov.cloudLimit)x")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Theme.textDim)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.raised))
            }

            Picker("Mode", selection: $mode) {
                ForEach(Mode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if mode == .geminiAPI {
                        geminiAPIPane
                    } else {
                        googleFlowPane
                    }

                    if let statusBanner {
                        Text(statusBanner.text)
                            .font(.system(size: 11))
                            .foregroundStyle(statusBanner.ok ? Color(hex: 0x3DDC97) : Color(hex: 0xFF7A6B))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    // MARK: - Gemini API Pane

    private var geminiAPIPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Kind", selection: $mediaSubtab) {
                ForEach(MediaSubtab.allCases) { t in
                    Text(t.rawValue).tag(t)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            if mediaSubtab == .image {
                imageGeneratorForm
            } else {
                videoGeneratorForm
            }
        }
    }

    private var imageGeneratorForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Model", selection: $imageModel) {
                ForEach(GoogleImageModel.allCases) { m in
                    Text(m.label).tag(m)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)

            HStack(spacing: 6) {
                Picker("Aspect", selection: $imageAspect) {
                    ForEach(["16:9", "9:16", "1:1", "4:3", "3:4"], id: \.self) { r in
                        Text(r).tag(r)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                Picker("Size", selection: $imageResolution) {
                    ForEach(GoogleImageResolution.allCases) { s in
                        Text(s.rawValue).tag(s)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            HStack(spacing: 6) {
                compactActionButton("Capture Playhead Ref") { captureImageRefAtPlayhead() }
                if !imageRefPaths.isEmpty {
                    Button("Clear (\(imageRefPaths.count))") { imageRefPaths.removeAll() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textDim)
                }
            }

            TextEditor(text: $imagePrompt)
                .font(.system(size: 11))
                .frame(height: 68)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.stroke))

            primaryActionButton(isBusy ? "Đang tạo ảnh…" : "Tạo ảnh (Nano Banana 2.1)") {
                runImageGeneration()
            }
        }
    }

    private var videoGeneratorForm: some View {
        let previewReq = GoogleVideoRequest(
            prompt: videoPrompt,
            aspectRatio: videoAspect,
            resolution: videoResolution,
            durationSec: Int(videoDuration.rounded()),
            firstFramePath: firstFramePath.isEmpty ? nil : firstFramePath,
            lastFramePath: lastFramePath.isEmpty ? nil : lastFramePath,
            extendVideoPath: extendVideoPath.isEmpty ? nil : extendVideoPath
        )
        let capMax: Double = ((!firstFramePath.isEmpty && !lastFramePath.isEmpty) || !extendVideoPath.isEmpty) ? 10 : 15

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Picker("Res", selection: $videoResolution) {
                    ForEach(GoogleVideoResolution.allCases) { r in
                        Text(r.rawValue).tag(r)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)

                Picker("Aspect", selection: $videoAspect) {
                    ForEach(GoogleVideoAspectRatio.allCases) { a in
                        Text(a.rawValue).tag(a)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            Text("Ước tính: \(previewReq.estimatedCostSummary())")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.accent.opacity(0.12)))

            HStack {
                Text("Độ dài: \(Int(min(videoDuration, capMax).rounded()))s").font(.system(size: 11)).foregroundStyle(Theme.textDim)
                Slider(value: $videoDuration, in: 3...capMax, step: 1)
            }

            HStack(spacing: 6) {
                compactActionButton(firstFramePath.isEmpty ? "Lấy First Frame" : "First ✓") {
                    captureVideoFrame(isLast: false)
                }
                compactActionButton(lastFramePath.isEmpty ? "Lấy Last Frame" : "Last ✓") {
                    captureVideoFrame(isLast: true)
                }
                if !firstFramePath.isEmpty || !lastFramePath.isEmpty {
                    Button("Xoá") {
                        firstFramePath = ""
                        lastFramePath = ""
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textDim)
                }
            }

            TextEditor(text: $videoPrompt)
                .font(.system(size: 11))
                .frame(height: 68)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.stroke))

            Text("Lưu ý: Một số tác vụ video-to-video có thể bị giới hạn theo vùng EEA/UK/CH; khi cần có thể chuyển sang Google Flow.")
                .font(.system(size: 10))
                .foregroundStyle(Theme.textFaint)

            primaryActionButton(isBusy ? "Đang render video Omni…" : "Tạo Video (Omni 1.2 Flash)") {
                runVideoGeneration(maxDuration: Int(capMax))
            }
        }
    }

    // MARK: - Google Flow Companion Pane

    private var googleFlowPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Gửi prompt & keyframe ra Google Flow (trình duyệt chính chủ) và tự nhận file tải về qua Flow Inbox.")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textDim)

            Picker("Flow Aspect", selection: $flowAspect) {
                ForEach(GoogleVideoAspectRatio.allCases) { a in
                    Text(a.rawValue).tag(a)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            HStack(spacing: 6) {
                compactActionButton("Capture Playhead Keyframe") { captureFlowFrame() }
                if !flowFramePaths.isEmpty {
                    Button("Clear (\(flowFramePaths.count))") { flowFramePaths.removeAll() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textDim)
                }
            }

            TextEditor(text: $flowPrompt)
                .font(.system(size: 11))
                .frame(height: 70)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.stroke))

            primaryActionButton("Send to Google Flow ↗") {
                sendToFlow()
            }

            Divider().overlay(Theme.stroke)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(flowWatcher.isWatching ? Color(hex: 0x39B54A) : Theme.textFaint)
                        .frame(width: 7, height: 7)
                    Text(flowWatcher.isWatching ? "Flow Inbox · Đang theo dõi (0% CPU)" : "Flow Inbox · Chưa bật")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.text)
                }

                Text(flowWatcher.watchedFolderPath.isEmpty ? "Chưa chọn thư mục tải về của trình duyệt" : flowWatcher.watchedFolderPath)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Theme.textDim)
                    .lineLimit(2)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    compactActionButton("Chọn Flow Inbox…") { pickFlowInboxFolder() }
                    if flowWatcher.isWatching {
                        compactActionButton("Tạm dừng") { flowWatcher.stop() }
                    } else if !flowWatcher.watchedFolderPath.isEmpty {
                        compactActionButton("Bật theo dõi") { flowWatcher.startIfConfigured() }
                    }
                }

                if flowWatcher.importedCount > 0, let last = flowWatcher.lastImportedFilename {
                    Text("Đã tự nhận \(flowWatcher.importedCount) file · Gần nhất: \(last)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(hex: 0x3DDC97))
                }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.stroke))
        }
    }

    // MARK: - Buttons & Actions

    private func primaryActionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                if isBusy { ProgressView().controlSize(.small).scaleEffect(0.7) }
                Text(title).font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.accent))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    private func compactActionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.stroke))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    private func captureImageRefAtPlayhead() {
        guard imageRefPaths.count < 14 else {
            statusBanner = (false, "Tối đa 14 ảnh tham chiếu.")
            return
        }
        Task {
            do {
                let dir = GenerativeMediaStorage.folder(for: .google, projectFileURL: model.fileURL)
                    .appendingPathComponent("Refs", isDirectory: true)
                let png = try await GoogleMediaProvider.extractKeyframePNG(
                    project: model.project,
                    media: model.media,
                    at: model.playhead,
                    outputDirectory: dir,
                    filenameStem: "ref_playhead"
                )
                imageRefPaths.append(png.path)
                statusBanner = (true, "Đã chụp frame tham chiếu tại \(String(format: "%.2f", model.playhead))s.")
            } catch {
                statusBanner = (false, SecretRedactor.redact(error.localizedDescription))
            }
        }
    }

    private func captureVideoFrame(isLast: Bool) {
        Task {
            do {
                let dir = GenerativeMediaStorage.folder(for: .google, projectFileURL: model.fileURL)
                    .appendingPathComponent("Refs", isDirectory: true)
                let png = try await GoogleMediaProvider.extractKeyframePNG(
                    project: model.project,
                    media: model.media,
                    at: model.playhead,
                    outputDirectory: dir,
                    filenameStem: isLast ? "last_frame" : "first_frame"
                )
                if isLast {
                    lastFramePath = png.path
                } else {
                    firstFramePath = png.path
                }
                statusBanner = (true, "Đã gắn \(isLast ? "Last" : "First") Frame tại \(String(format: "%.2f", model.playhead))s.")
            } catch {
                statusBanner = (false, SecretRedactor.redact(error.localizedDescription))
            }
        }
    }

    private func captureFlowFrame() {
        Task {
            do {
                let dir = GenerativeMediaStorage.folder(for: .flow, projectFileURL: model.fileURL)
                    .appendingPathComponent("Prompts", isDirectory: true)
                let png = try await GoogleMediaProvider.extractKeyframePNG(
                    project: model.project,
                    media: model.media,
                    at: model.playhead,
                    outputDirectory: dir,
                    filenameStem: "flow_keyframe"
                )
                flowFramePaths.append(png.path)
                statusBanner = (true, "Đã trích xuất keyframe cho Google Flow.")
            } catch {
                statusBanner = (false, SecretRedactor.redact(error.localizedDescription))
            }
        }
    }

    private func sendToFlow() {
        do {
            let pkg = try GoogleFlowBridge.prepareAndOpen(
                prompt: flowPrompt,
                aspectRatio: flowAspect.rawValue,
                frameURLs: flowFramePaths.map { URL(fileURLWithPath: $0) },
                projectFileURL: model.fileURL
            )
            let frameNote = pkg.exportedFrameURLs.isEmpty ? "" : " + \(pkg.exportedFrameURLs.count) frame(s)"
            statusBanner = (true, "Đã copy prompt\(frameNote) & mở flow.google.")
        } catch {
            statusBanner = (false, SecretRedactor.redact(error.localizedDescription))
        }
    }

    private func pickFlowInboxFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        flowWatcher.attach(model)
        flowWatcher.configureFolder(url)
        statusBanner = (true, "Flow Inbox đang theo dõi \(url.lastPathComponent).")
    }

    private func runImageGeneration() {
        isBusy = true
        statusBanner = nil
        let req = GoogleImageRequest(
            prompt: imagePrompt,
            model: imageModel,
            aspectRatio: imageAspect,
            resolution: imageResolution,
            referenceImagePaths: imageRefPaths,
            projectFileURL: model.fileURL,
            projectID: nil
        )
        Task {
            let placeholder = model.beginGenerativePlaceholder()
            defer {
                model.finishGenerativePlaceholder(placeholder)
                isBusy = false
            }
            do {
                let res = try await GoogleMediaProvider.shared.generateImage(request: req)
                let imported: [MediaAsset] = await withCheckedContinuation { cont in
                    model.importFiles([res.localURL], offerMatch: false) { cont.resume(returning: $0) }
                }
                if let asset = imported.first {
                    GenerativeQueueStore.shared.presentArrivalToast(
                        headline: "Ảnh Google Media đã sẵn sàng",
                        detail: "\(res.model) · \(res.width)×\(res.height)",
                        assetID: asset.id,
                        fileURL: res.localURL
                    )
                }
                statusBanner = (true, "Đã lưu & import ảnh \(res.localURL.lastPathComponent).")
            } catch {
                statusBanner = (false, SecretRedactor.redact(error.localizedDescription))
            }
        }
    }

    private func runVideoGeneration(maxDuration: Int) {
        isBusy = true
        statusBanner = nil
        let clampedDur = max(3, min(maxDuration, Int(videoDuration.rounded())))
        let req = GoogleVideoRequest(
            prompt: videoPrompt,
            aspectRatio: videoAspect,
            resolution: videoResolution,
            durationSec: clampedDur,
            firstFramePath: firstFramePath.isEmpty ? nil : firstFramePath,
            lastFramePath: lastFramePath.isEmpty ? nil : lastFramePath,
            extendVideoPath: extendVideoPath.isEmpty ? nil : extendVideoPath,
            projectFileURL: model.fileURL,
            projectID: nil
        )
        Task {
            let placeholder = model.beginGenerativePlaceholder()
            defer {
                model.finishGenerativePlaceholder(placeholder)
                isBusy = false
            }
            do {
                let res = try await GoogleMediaProvider.shared.generateVideo(request: req)
                let imported: [MediaAsset] = await withCheckedContinuation { cont in
                    model.importFiles([res.localURL], offerMatch: false) { cont.resume(returning: $0) }
                }
                if let asset = imported.first {
                    GenerativeQueueStore.shared.presentArrivalToast(
                        headline: "Video Omni 1.2 Flash đã sẵn sàng",
                        detail: "\(res.resolution) · \(res.durationSec)s",
                        assetID: asset.id,
                        fileURL: res.localURL
                    )
                }
                statusBanner = (true, "Đã tải & import video \(res.localURL.lastPathComponent).")
            } catch {
                statusBanner = (false, SecretRedactor.redact(error.localizedDescription))
            }
        }
    }
}
