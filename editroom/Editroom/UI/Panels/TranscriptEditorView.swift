import AppKit
import SwiftUI

/// Text-based A-roll script editor powered by native AppKit `NSTextView` (`CP-3.1`).
/// Supports Vietnamese selection, click-to-seek, active-word highlighting, and synced ripple-deletion.
struct TranscriptEditorView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var media: MediaStore
    @ObservedObject private var transcripts = Transcripts.shared

    @State private var selectedCharRange = NSRange(location: 0, length: 0)
    @State private var statusBanner: String?
    @State private var runningAction = false

    private var document: TranscriptDocument {
        TranscriptMap.build(project: model.project, media: media)
    }

    var body: some View {
        let doc = document
        let fillers = doc.fillerTokens()
        let selectedTokens = doc.tokens(inCharacterRange: selectedCharRange)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("SCRIPT EDITOR")
                    .font(Theme.label())
                    .kerning(1.2)
                    .foregroundStyle(Theme.textFaint)
                Spacer()
                if !fillers.isEmpty {
                    Text("\(fillers.count) từ thừa")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xF59F00))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color(hex: 0xF59F00).opacity(0.14)))
                }
            }
            .padding(.horizontal, 10)

            // Action toolbar
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button {
                        deleteSelection(from: doc)
                    } label: {
                        Label("Xóa đoạn chọn", systemImage: "scissors")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(doc.isEmpty || selectedTokens.isEmpty)

                    Button {
                        cutFillers(from: doc)
                    } label: {
                        Label("Cắt từ thừa", systemImage: "wand.and.rays")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(fillers.isEmpty)

                    Button {
                        runPunchIn()
                    } label: {
                        Label("Punch-In", systemImage: "viewfinder")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(runningAction || model.project.clips.isEmpty)

                    Button {
                        runAutoSFX()
                    } label: {
                        Label("Auto-SFX", systemImage: "waveform.badge.plus")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(runningAction || model.project.clips.isEmpty)
                }
                .padding(.horizontal, 10)
            }

            if let statusBanner {
                Text(statusBanner)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0x39B54A))
                    .lineLimit(2)
                    .padding(.horizontal, 10)
            }

            if doc.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Chưa có lời thoại A-Roll")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("Kéo video nói tiếng Việt/Anh lên track V1/A1. Khi có transcript (Whisper hoặc Speech), bạn có thể click để nhảy playhead và bôi đen chữ để ripple-delete clip.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textDim)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                TranscriptTextViewRepresentable(
                    document: doc,
                    playhead: model.playhead,
                    onSeek: { t in model.seek(to: t) },
                    onSelectionChange: { range in selectedCharRange = range },
                    onDeleteRange: { range in
                        let hit = doc.tokens(inCharacterRange: range)
                        let cuts = TranscriptDocument.mergedOutputRanges(from: hit)
                        let n = TranscriptMap.applyRippleDelete(outputRanges: cuts, model: model)
                        if n > 0 {
                            statusBanner = "Đã ripple-delete \(n) đoạn thoại (12ms micro-crossfade)."
                        }
                    }
                )
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.stroke))
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
        // Touch `transcripts.states` cleanly so transcript completion triggers refresh.
        .id(transcripts.states.count)
    }

    private func deleteSelection(from doc: TranscriptDocument) {
        let hit = doc.tokens(inCharacterRange: selectedCharRange)
        let ranges = TranscriptDocument.mergedOutputRanges(from: hit)
        let count = TranscriptMap.applyRippleDelete(outputRanges: ranges, model: model)
        if count > 0 {
            statusBanner = "Đã xóa \(hit.count) từ (\(count) đoạn) · đồng bộ A-Roll/B-Roll."
        }
    }

    private func cutFillers(from doc: TranscriptDocument) {
        let ranges = TranscriptDocument.mergedOutputRanges(from: doc.fillerTokens(), mergeGapSec: 0.08)
        let count = TranscriptMap.applyRippleDelete(outputRanges: ranges, model: model)
        if count > 0 {
            statusBanner = "Đã lọc \(count) đoạn từ thừa (⌘Z để hoàn tác)."
        }
    }

    private func runPunchIn() {
        runningAction = true
        Task { @MainActor in
            let res = await AutoPunchInEngine.apply(to: model)
            runningAction = false
            if res.appliedClipIDs.isEmpty {
                statusBanner = res.skippedLockedCount > 0
                    ? "Bỏ qua \(res.skippedLockedCount) clip đang khóa."
                    : "Chưa có clip A-roll >= 1.2s phù hợp để Punch-In."
            } else {
                statusBanner = "Đã áp dụng Auto Punch-In cho \(res.appliedClipIDs.count) clip (⌘Z để hoàn tác)."
            }
        }
    }

    private func runAutoSFX() {
        runningAction = true
        Task { @MainActor in
            let res = await AutoSFXEngine.apply(to: model)
            runningAction = false
            if res.placedCount > 0 {
                statusBanner = "Đã đặt \(res.placedCount) Auto-SFX khớp điểm cắt (< 50ms)."
            } else {
                statusBanner = "Chưa phát hiện thêm transition/callout mới để chèn SFX."
            }
        }
    }
}

/// AppKit `NSTextView` wrapper avoiding SwiftUI `TextEditor` performance overhead on long transcripts.
private struct TranscriptTextViewRepresentable: NSViewRepresentable {
    let document: TranscriptDocument
    let playhead: Double
    let onSeek: (Double) -> Void
    let onSelectionChange: (NSRange) -> Void
    let onDeleteRange: (NSRange) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        let tv = ScriptNSTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 8, height: 10)
        tv.textContainer?.widthTracksTextView = true
        tv.delegate = context.coordinator
        tv.onDeleteSelection = { range in
            context.coordinator.parent.onDeleteRange(range)
        }
        tv.onClickCharacterIndex = { charIdx in
            guard let tok = context.coordinator.parent.document.tokens.first(where: {
                charIdx >= $0.charRange.location && charIdx <= NSMaxRange($0.charRange)
            }) else { return }
            context.coordinator.parent.onSeek(tok.outputStart)
        }

        scroll.documentView = tv
        context.coordinator.render(into: tv)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? ScriptNSTextView else { return }
        context.coordinator.render(into: tv)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TranscriptTextViewRepresentable
        private var lastText = ""
        private var lastActiveTokenId: String?

        init(_ parent: TranscriptTextViewRepresentable) {
            self.parent = parent
        }

        func render(into tv: ScriptNSTextView) {
            let doc = parent.document
            let activeId = doc.token(atOutputTime: parent.playhead)?.id
            guard doc.fullText != lastText || activeId != lastActiveTokenId else { return }
            let preservedSelection = tv.selectedRange()
            lastText = doc.fullText
            lastActiveTokenId = activeId

            let attr = NSMutableAttributedString(string: doc.fullText, attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
                .foregroundColor: NSColor.labelColor,
            ])
            let fullLen = attr.length
            for tok in doc.tokens where NSMaxRange(tok.charRange) <= fullLen {
                if tok.isFiller {
                    attr.addAttributes([
                        .foregroundColor: NSColor.systemOrange,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                    ], range: tok.charRange)
                }
                if tok.id == activeId {
                    attr.addAttributes([
                        .backgroundColor: NSColor.controlAccentColor.withAlphaComponent(0.28),
                        .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                    ], range: tok.charRange)
                }
            }
            tv.textStorage?.setAttributedString(attr)
            if doc.fullText.utf16.count >= NSMaxRange(preservedSelection) {
                tv.setSelectedRange(preservedSelection)
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.onSelectionChange(tv.selectedRange())
        }
    }
}

private final class ScriptNSTextView: NSTextView {
    var onDeleteSelection: ((NSRange) -> Void)?
    var onClickCharacterIndex: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        // Backspace (51) or Forward Delete (117) triggers transactional ripple deletion.
        if event.keyCode == 51 || event.keyCode == 117 {
            let sel = selectedRange()
            if sel.length > 0 {
                onDeleteSelection?(sel)
                return
            }
        }
        super.keyDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        if selectedRange().length == 0 {
            let pt = convert(event.locationInWindow, from: nil)
            let idx = characterIndexForInsertion(at: pt)
            onClickCharacterIndex?(idx)
        }
    }
}
