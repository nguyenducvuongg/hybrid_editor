import SwiftUI

/// Responsive 3-tab AI Audio Studio inside the Library pane (`CP-3.3`):
/// 1) Voiceover from Subtitles (`SubtitleVoiceoverEngine`),
/// 2) BGM (`ACE-Step 1.5 MIT` / Local Sidecar / Lyria 3.5),
/// 3) SFX (`Stable Audio Open 1.0` + `AssetRegistry` integration).
struct AudioStudioView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case voiceover = "Voiceover"
        case bgm = "BGM"
        case sfx = "SFX"
        var id: String { rawValue }
    }

    @ObservedObject var model: EditorModel
    @State private var tab: Tab = .voiceover
    @State private var prefs = AudioStudioPrefs.load()

    // Voiceover state
    @State private var syncMode: VoiceoverSyncMode = .strictSync
    @State private var subtitleText = ""
    @State private var voStyle = ""
    @State private var voAutoDuck = true

    // BGM state
    @State private var bgmPrompt = "Lo-fi Vietnamese chill beat, warm Rhodes keys, crisp groove"
    @State private var bgmLyrics = "[inst]"
    @State private var bgmBPM: Double = 108
    @State private var bgmDuration: Double = 30
    @State private var bgmAutoDuck = true
    @State private var bgmBeatSync = false

    // SFX state
    @State private var sfxPrompt = "Clean cinematic whoosh swish transition"
    @State private var sfxDuration: Double = 2.0
    @State private var sfxTag = "whoosh"

    @State private var isBusy = false
    @State private var statusBanner: (ok: Bool, text: String)?

    var body: some View {
        let gov = AppleSiliconGovernor.snapshot()
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("AI AUDIO STUDIO")
                    .font(Theme.label())
                    .kerning(1.2)
                    .foregroundStyle(Theme.textFaint)
                Spacer()
                Text(gov.thermalLabel)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(gov.localLimit == 0 ? Color(hex: 0xE5A93B) : Theme.textDim)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.raised))
            }

            HStack(spacing: 3) {
                ForEach(Tab.allCases) { item in
                    let selected = tab == item
                    Button { tab = item } label: {
                        Text(item.rawValue)
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                            .foregroundStyle(selected ? Theme.text : Theme.textDim)
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? Theme.raised : .clear))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(selected ? Theme.stroke : .clear))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.bg))

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch tab {
                    case .voiceover: voiceoverPane
                    case .bgm: bgmPane
                    case .sfx: sfxPane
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

    private var voiceoverPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nguồn sub: tự động lấy Caption/Transcript trên timeline hoặc dán .SRT/.VTT bên dưới.")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textDim)

            Picker("Đồng bộ", selection: $syncMode) {
                ForEach(VoiceoverSyncMode.allCases) { m in
                    Text(m.label).tag(m)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)

            Picker("TTS Engine", selection: $prefs.ttsBackend) {
                ForEach(VoiceoverTTSBackend.allCases) { b in
                    Text(b.label).tag(b)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .onChange(of: prefs.ttsBackend) { _, _ in prefs.save() }

            TextField("Giọng / Ngôn ngữ (vi-VN, Kore…)", text: $prefs.ttsVoice)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))
                .onChange(of: prefs.ttsVoice) { _, _ in prefs.save() }

            TextField("Style (tuỳ chọn cho Gemini 3.8 TTS)", text: $voStyle)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))

            TextEditor(text: $subtitleText)
                .font(.system(size: 10.5, design: .monospaced))
                .frame(height: 82)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.stroke))

            Toggle("Auto-Duck nhạc nền (-14 dB)", isOn: $voAutoDuck)
                .font(.system(size: 11))
                .toggleStyle(.checkbox)

            actionButton(title: isBusy ? "Đang tạo giọng đọc…" : "Tạo Voiceover (-16 LUFS)") {
                runVoiceover()
            }
        }
    }

    private var bgmPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ACE-Step 1.5 (giấy phép MIT, an toàn thương mại) hoặc Lyria 3.5 Cloud.")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textDim)

            Picker("BGM Backend", selection: $prefs.bgmBackend) {
                ForEach(BGMGenerationBackend.allCases) { b in
                    Text(b.label).tag(b)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .onChange(of: prefs.bgmBackend) { _, _ in prefs.save() }

            TextField("Mô tả nhạc nền (thể loại, cảm xúc, nhạc cụ)…", text: $bgmPrompt)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))

            TextField("Lời bài hát hoặc [inst]…", text: $bgmLyrics)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))

            HStack {
                Text("BPM: \(Int(bgmBPM))").font(.system(size: 11)).foregroundStyle(Theme.textDim)
                Slider(value: $bgmBPM, in: 60...200, step: 1)
            }
            HStack {
                Text("Độ dài: \(Int(bgmDuration))s").font(.system(size: 11)).foregroundStyle(Theme.textDim)
                Slider(value: $bgmDuration, in: 15...180, step: 5)
            }
            HStack(spacing: 10) {
                Toggle("Auto-Duck", isOn: $bgmAutoDuck).font(.system(size: 11)).toggleStyle(.checkbox)
                Toggle("Beat-Sync V1", isOn: $bgmBeatSync).font(.system(size: 11)).toggleStyle(.checkbox)
            }

            actionButton(title: isBusy ? "Đang tạo nhạc nền…" : "Tạo Nhạc nền & Chèn BGM") {
                runBGM()
            }
        }
    }

    private var sfxPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(StableAudioOpenProvider.communityLicenseNotice)
                .font(.system(size: 10))
                .foregroundStyle(Color(hex: 0xE5A93B))
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0xE5A93B).opacity(0.10)))

            Toggle("Tôi hiểu điều khoản Stability AI Community License", isOn: $prefs.stableAudioLicenseAccepted)
                .font(.system(size: 10.5))
                .toggleStyle(.checkbox)
                .onChange(of: prefs.stableAudioLicenseAccepted) { _, _ in prefs.save() }

            TextField("Mô tả hiệu ứng SFX (vd: crisp transition whoosh)…", text: $sfxPrompt)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))

            Picker("Tag Auto-SFX", selection: $sfxTag) {
                ForEach(["whoosh", "pop", "riser", "click", "ambience"], id: \.self) { t in
                    Text(t).tag(t)
                }
            }
            .pickerStyle(.segmented)

            HStack {
                Text(String(format: "Độ dài: %.1fs", sfxDuration)).font(.system(size: 11)).foregroundStyle(Theme.textDim)
                Slider(value: $sfxDuration, in: 1.0...20.0, step: 0.5)
            }

            actionButton(title: isBusy ? "Đang sinh SFX…" : "Sinh SFX & Lưu AssetRegistry") {
                runSFX()
            }
            .disabled(isBusy || !prefs.stableAudioLicenseAccepted)
        }
    }

    private func actionButton(title: String, action: @escaping () -> Void) -> some View {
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

    private func runVoiceover() {
        isBusy = true
        statusBanner = nil
        let cues: [VoiceoverCue]
        let rawSub = subtitleText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawSub.isEmpty {
            let parsed = SubtitleParser.parse(rawSub)
            cues = parsed.isEmpty ? [VoiceoverCue(start: model.playhead, end: model.playhead + 4.0, text: rawSub)] : parsed
        } else {
            cues = SubtitleVoiceoverEngine.extractCues(from: model.project, media: model.media)
        }
        guard !cues.isEmpty else {
            isBusy = false
            statusBanner = (false, "Chưa có phụ đề/transcript trên timeline hoặc khung nhập SRT.")
            return
        }
        let req = VoiceoverRequest(
            cues: cues,
            syncMode: syncMode,
            backend: prefs.ttsBackend,
            voice: prefs.ttsVoice,
            style: voStyle.isEmpty ? nil : voStyle,
            geminiModel: prefs.geminiTTSModel,
            geminiVoice: prefs.geminiTTSVoice,
            localTTSBaseURL: prefs.localTTSBaseURL,
            localTTSModel: prefs.localTTSModel,
            autoDuckBGM: voAutoDuck,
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
                let res = try await SubtitleVoiceoverEngine.shared.generate(request: req)
                let placed = try await SubtitleVoiceoverEngine.placeOnTimeline(result: res, into: model, autoDuckBGM: voAutoDuck)
                GenerativeQueueStore.shared.presentArrivalToast(
                    headline: "Voiceover sẵn sàng (\(String(format: "%.1f", res.measuredLUFS)) LUFS)",
                    detail: "Đã chèn lên \(placed.trackName) (⌘Z để hoàn tác).",
                    assetID: placed.asset.id,
                    fileURL: res.localURL
                )
                statusBanner = (true, "Đã tạo giọng đọc \(cues.count) câu · \(String(format: "%.1f", res.measuredLUFS)) LUFS tại \(placed.trackName).")
            } catch {
                statusBanner = (false, SecretRedactor.redact(error.localizedDescription))
            }
        }
    }

    private func runBGM() {
        isBusy = true
        statusBanner = nil
        let targetDur = bgmDuration > 0 ? bgmDuration : max(15.0, model.project.duration)
        let req = BGMGenerationRequest(
            prompt: bgmPrompt,
            lyrics: bgmLyrics,
            durationSec: targetDur,
            bpm: bgmBPM,
            backend: prefs.bgmBackend,
            autoDuck: bgmAutoDuck,
            beatSync: bgmBeatSync,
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
                let res = try await ACEStepAudioProvider.shared.generate(request: req)
                let imported: [MediaAsset] = await withCheckedContinuation { cont in
                    model.importFiles([res.localURL], offerMatch: false) { cont.resume(returning: $0) }
                }
                if let asset = imported.first {
                    GenerativeQueueStore.shared.presentArrivalToast(
                        headline: "Nhạc nền mới đã sẵn sàng",
                        detail: "\(res.license) · \(Int(res.bpm)) BPM",
                        assetID: asset.id,
                        fileURL: res.localURL
                    )
                }
                statusBanner = (true, "Đã lưu BGM tại \(res.localURL.lastPathComponent) (\(res.license)).")
            } catch {
                statusBanner = (false, SecretRedactor.redact(error.localizedDescription))
            }
        }
    }

    private func runSFX() {
        isBusy = true
        statusBanner = nil
        let req = SFXGenerationRequest(
            prompt: sfxPrompt,
            durationSec: sfxDuration,
            tags: [sfxTag],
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
                let res = try await StableAudioOpenProvider.shared.generate(request: req)
                let imported: [MediaAsset] = await withCheckedContinuation { cont in
                    model.importFiles([res.localURL], offerMatch: false) { cont.resume(returning: $0) }
                }
                if let asset = imported.first {
                    GenerativeQueueStore.shared.presentArrivalToast(
                        headline: "SFX mới đã sẵn sàng",
                        detail: "Tag: \(sfxTag) · đã lưu vào AssetRegistry",
                        assetID: asset.id,
                        fileURL: res.localURL
                    )
                }
                statusBanner = (true, "Đã lưu SFX \(res.localURL.lastPathComponent) vào AssetRegistry.")
            } catch {
                statusBanner = (false, SecretRedactor.redact(error.localizedDescription))
            }
        }
    }
}
