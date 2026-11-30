import SwiftUI

/// Responsive SwiftUI sheet/panel for filling `TemplateDescriptor` slots and applying atomically via `TemplateInstantiator`.
struct TemplateBrowserView: View {
    @ObservedObject var model: EditorModel
    let templateAssetId: String
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var themes = ThemeStore.shared

    @State private var descriptor: TemplateDescriptor?
    @State private var slotAssetBindings: [String: UUID] = [:]
    @State private var slotTextBindings: [String: String] = [:]
    @State private var replaceExisting = false
    @State private var loading = true
    @State private var applying = false
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(descriptor?.name ?? "Apply Template")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    if let d = descriptor {
                        Text("\(d.aspectRatio) · \(Int(d.frameRate.rounded())) fps · \(d.slots.count) slots")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textDim)
                    }
                }
                Spacer()
                Button("Close") { dismiss() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textDim)
            }

            if loading {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Loading template descriptor…")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textDim)
                }
                .padding(.vertical, 12)
            } else if let d = descriptor {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(d.slots) { slot in
                            slotRow(slot)
                        }
                    }
                }
                .frame(maxHeight: 280)

                Toggle("Replace unlocked timeline clips before placing", isOn: $replaceExisting)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textDim)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: 0xE5735C))
                    .fixedSize(horizontal: false, vertical: true)
            } else if let statusBanner {
                Text(statusBanner)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: 0x39B54A))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                PillButton(title: applying ? "Applying…" : "Apply Template", prominent: true) {
                    applyTemplate()
                }
                .disabled(descriptor == nil || applying)
            }
        }
        .padding(14)
        .frame(minWidth: 340, idealWidth: 420, maxWidth: 480)
        .background(Theme.panel)
        .id(themes.look)
        .task { await loadDescriptor() }
    }

    @ViewBuilder
    private func slotRow(_ slot: TemplateSlot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(slot.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer()
                Text(slot.fitPolicy.rawValue)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.raised))
            }

            if slot.kind == .text {
                TextField(
                    slot.defaultText ?? "Enter title text…",
                    text: Binding(
                        get: { slotTextBindings[slot.id] ?? slot.defaultText ?? "" },
                        set: { slotTextBindings[slot.id] = $0 }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11.5))
            } else {
                let matchingKind: MediaKind = slot.kind == .audio ? .audio : (slot.kind == .image ? .image : .video)
                let candidates = model.project.assets.filter { $0.kind == matchingKind }
                if candidates.isEmpty {
                    Text("No matching \(matchingKind.rawValue) in Media library — import media first.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textFaint)
                } else {
                    Picker(
                        "Source",
                        selection: Binding<UUID?>(
                            get: { slotAssetBindings[slot.id] ?? candidates.first?.id },
                            set: { if let val = $0 { slotAssetBindings[slot.id] = val } }
                        )
                    ) {
                        ForEach(candidates) { asset in
                            Text(asset.name).tag(Optional(asset.id))
                        }
                    }
                    .labelsHidden()
                    .font(.system(size: 11.5))
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.stroke))
    }

    private func loadDescriptor() async {
        loading = true
        defer { loading = false }
        guard let reg = try? AssetRegistry.current(),
              let detail = try? await reg.detail(assetId: templateAssetId),
              let desc = detail.templateDescriptor else {
            errorMessage = "Could not load TemplateDescriptor for \(templateAssetId)."
            return
        }
        descriptor = desc
        for slot in desc.slots {
            if slot.kind == .text {
                slotTextBindings[slot.id] = slot.defaultText ?? ""
            } else {
                let matchingKind: MediaKind = slot.kind == .audio ? .audio : (slot.kind == .image ? .image : .video)
                if let first = model.project.assets.first(where: { $0.kind == matchingKind }) {
                    slotAssetBindings[slot.id] = first.id
                }
            }
        }
    }

    private func applyTemplate() {
        guard let d = descriptor else { return }
        applying = true
        errorMessage = nil
        statusBanner = nil
        let bindings: [TemplateSlotBinding] = d.slots.map { slot in
            TemplateSlotBinding(
                slotId: slot.id,
                assetId: slot.kind == .text ? nil : slotAssetBindings[slot.id],
                text: slot.kind == .text ? slotTextBindings[slot.id] : nil
            )
        }
        Task {
            do {
                let res = try await TemplateInstantiator.apply(
                    TemplateApplyRequest(
                        templateId: d.id,
                        bindings: bindings,
                        replaceExisting: replaceExisting,
                        checkRequiredAssets: true
                    ),
                    to: model
                )
                await MainActor.run {
                    applying = false
                    statusBanner = "Placed \(res.placedClipIds.count) clips (rev \(res.revision)). Press ⌘Z to undo."
                }
            } catch {
                await MainActor.run {
                    applying = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
