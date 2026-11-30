import SwiftUI

/// 5-slider Controlled Style Clone popover/sheet (`0%...100%`) driving `StyleClonePlanner` & live `StyleDiffOverlayLayer`.
struct StyleIntensityPopover: View {
    @ObservedObject var model: EditorModel
    let styleAssetId: String
    let styleName: String
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var themes = ThemeStore.shared

    @State private var pacingPct: Double = 100
    @State private var colorPct: Double = 100
    @State private var captionsPct: Double = 100
    @State private var audioPct: Double = 100
    @State private var brollPct: Double = 100

    @State private var previewing = false
    @State private var applying = false
    @State private var approvedIds: Set<String> = []
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    var intensity: StyleCloneIntensity {
        StyleCloneIntensity(
            pacing: pacingPct / 100.0,
            color: colorPct / 100.0,
            captions: captionsPct / 100.0,
            audio: audioPct / 100.0,
            broll: brollPct / 100.0
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clone Style: \(styleName)")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text("Tune intensity sliders, inspect timeline diff overlay, then apply in 1 Undo step.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textDim)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textDim)
            }

            VStack(spacing: 7) {
                sliderRow("Pacing", value: $pacingPct, tint: Color(hex: 0xF59E0B))
                sliderRow("Color / LUT", value: $colorPct, tint: Color(hex: 0xA855F7))
                sliderRow("Captions", value: $captionsPct, tint: Color(hex: 0x06B6D4))
                sliderRow("Audio / Ducking", value: $audioPct, tint: Color(hex: 0x3B82F6))
                sliderRow("B-Roll Density", value: $brollPct, tint: Color(hex: 0x10B981))
            }
            .padding(9)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.stroke))

            if let plan = model.activeStyleDiffPlan, !plan.regions.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("PROPOSED REGIONS (\(approvedIds.count)/\(plan.regions.count))")
                        .font(Theme.label())
                        .kerning(1.1)
                        .foregroundStyle(Theme.textFaint)
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(plan.regions) { region in
                                HStack(spacing: 6) {
                                    Toggle(
                                        isOn: Binding(
                                            get: { approvedIds.contains(region.id) },
                                            set: { on in
                                                if on { approvedIds.insert(region.id) } else { approvedIds.remove(region.id) }
                                                syncRegionApproval()
                                            }
                                        )
                                    ) {
                                        Text("\(region.kind.displayLabel) · \(region.summary)")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(Theme.text)
                                            .lineLimit(1)
                                    }
                                    .toggleStyle(.checkbox)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 150)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.bg))
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0xE5735C))
            } else if let statusBanner {
                Text(statusBanner)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: 0x39B54A))
            }

            HStack(spacing: 8) {
                if model.activeStyleDiffPlan != nil {
                    PillButton(title: "Clear Overlay", prominent: false) {
                        model.activeStyleDiffPlan = nil
                        approvedIds = []
                    }
                }
                Spacer()
                PillButton(title: previewing ? "Planning…" : "Preview Diff", prominent: false) {
                    runPreview()
                }
                .disabled(previewing || applying)

                PillButton(title: applying ? "Applying…" : "Apply Selected", prominent: true) {
                    runApply()
                }
                .disabled(applying)
            }
        }
        .padding(14)
        .frame(minWidth: 340, idealWidth: 410, maxWidth: 460)
        .background(Theme.panel)
        .id(themes.look)
    }

    private func sliderRow(_ title: String, value: Binding<Double>, tint: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.text)
                .frame(width: 102, alignment: .leading)
            Slider(value: value, in: 0...100, step: 5)
                .controlSize(.small)
            Text("\(Int(value.wrappedValue.rounded()))%")
                .font(Theme.mono(10.5))
                .foregroundStyle(Theme.textDim)
                .frame(width: 36, alignment: .trailing)
        }
    }

    private func syncRegionApproval() {
        guard var plan = model.activeStyleDiffPlan else { return }
        for i in plan.regions.indices {
            plan.regions[i].approved = approvedIds.contains(plan.regions[i].id)
        }
        model.activeStyleDiffPlan = plan
    }

    private func runPreview() {
        previewing = true
        errorMessage = nil
        statusBanner = nil
        let targetIntensity = intensity
        let projectSnapshot = model.project
        let rev = model.revision
        Task {
            do {
                let reg = try AssetRegistry.current()
                let plan = try await StyleClonePlanner.plan(
                    styleId: styleAssetId,
                    project: projectSnapshot,
                    revision: rev,
                    intensity: targetIntensity,
                    registry: reg
                )
                await MainActor.run {
                    previewing = false
                    model.activeStyleDiffPlan = plan
                    approvedIds = Set(plan.regions.map(\.id))
                    statusBanner = "Planned \(plan.regions.count) diff regions on timeline."
                }
            } catch {
                await MainActor.run {
                    previewing = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func runApply() {
        applying = true
        errorMessage = nil
        statusBanner = nil
        let targetIntensity = intensity
        let existingPlan = model.activeStyleDiffPlan
        let chosenIds = existingPlan == nil ? nil : approvedIds
        Task {
            do {
                let planToApply: StyleClonePlan
                if let existingPlan {
                    planToApply = existingPlan
                } else {
                    let reg = try AssetRegistry.current()
                    planToApply = try await StyleClonePlanner.plan(
                        styleId: styleAssetId,
                        project: model.project,
                        revision: model.revision,
                        intensity: targetIntensity,
                        registry: reg
                    )
                }
                let result = try await StyleClonePlanner.apply(
                    plan: planToApply,
                    approvedRegionIds: chosenIds,
                    to: model
                )
                await MainActor.run {
                    applying = false
                    approvedIds = []
                    statusBanner = "Applied \(result.appliedRegionIds.count) regions (1 Undo step). Preserved \(result.preservedLockedClipIds.count) locked clips."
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
