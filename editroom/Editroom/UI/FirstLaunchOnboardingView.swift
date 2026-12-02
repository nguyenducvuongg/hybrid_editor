import AppKit
import SwiftUI

/// Interactive 3-step Quick-Start wizard shown on first interactive launch (`CP-2.4`),
/// helping new users connect Antigravity 2.0 (or Quick Cut / API Key) and test connectivity in 30 seconds.
struct FirstLaunchOnboardingView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var connect = AgentConnect.shared
    @ObservedObject private var server = MCPServer.shared
    @ObservedObject private var themes = ThemeStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings

    enum Choice: String, CaseIterable, Identifiable {
        case antigravity
        case quickCut
        case otherAgents

        var id: String { rawValue }
    }

    @State private var step = 1
    @State private var choice: Choice = .antigravity
    @State private var geminiKey = (try? AppSecrets.shared.get(.geminiAPIKey)) ?? ""
    @State private var runningCheck = false
    @State private var result: AgentDiagnosticResult?
    @AppStorage("completedFirstLaunchOnboardingV221") private var completedOnboarding = false

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                if let icon = NSImage(named: "AppIcon") ?? NSApp?.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Chào mừng đến với Hybrid Editor")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("Thiết lập AI Agent & sẵn sàng dựng video trên Apple Silicon chỉ trong 3 bước")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textDim)
                }
                Spacer()
                stepPills
            }
            .padding(18)
            .background(Theme.bg)

            Hairline()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if step == 1 {
                        stepOneBody
                    } else if step == 2 {
                        stepTwoBody
                    } else {
                        stepThreeBody
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Hairline()

            // Footer controls
            HStack(spacing: 10) {
                Button("Để sau") {
                    completedOnboarding = true
                    dismiss()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textDim)

                Spacer()

                if step > 1 {
                    PillButton(title: "Quay lại", prominent: false) {
                        step -= 1
                    }
                }
                if step < 3 {
                    PillButton(title: step == 2 && choice == .quickCut ? "Hoàn tất thiết lập" : "Tiếp tục", prominent: true) {
                        if step == 1 && choice == .quickCut {
                            let prefs = ChatProviderPrefs.load()
                            prefs.save()
                            step = 3
                        } else {
                            step += 1
                        }
                    }
                } else {
                    PillButton(title: "Bắt đầu dựng ngay", prominent: true) {
                        completedOnboarding = true
                        dismiss()
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Theme.bg)
        }
        .frame(width: 560, height: 470)
        .background(Theme.panel)
        .preferredColorScheme(Theme.scheme)
        .id(themes.look)
        .onAppear { connect.refresh() }
    }

    private var stepPills: some View {
        HStack(spacing: 5) {
            ForEach(1...3, id: \.self) { n in
                Circle()
                    .fill(step == n ? Theme.accent : (step > n ? Color(hex: 0x39B54A) : Theme.stroke))
                    .frame(width: 8, height: 8)
            }
        }
    }

    private var stepOneBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Bước 1 · Chọn trợ lý AI chính của bạn")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("Bạn có thể đổi lại bất cứ lúc nào trong thanh Hybrid AI (⌘L) hoặc Settings > AI & Connections.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textDim)

            choiceCard(
                .antigravity,
                symbol: "sparkles",
                badge: "KHUYÊN DÙNG",
                title: "Antigravity 2.0 (Trợ lý chính qua MCP)",
                detail: "Điều khiển cắt ghép, chèn B-Roll, phụ đề tiếng Việt & Clone Style trực tiếp trên timeline."
            )
            choiceCard(
                .quickCut,
                symbol: "wand.and.stars",
                badge: "MIỄN PHÍ · OFFLINE",
                title: "Quick Cut On-Device (Không cần cài đặt)",
                detail: "Chạy ngay tức thì trên chip Apple Silicon mà không cần tài khoản hay API Key."
            )
            choiceCard(
                .otherAgents,
                symbol: "key.horizontal",
                badge: "API / MCP KHÁC",
                title: "Claude Desktop · ChatGPT Codex · Gemini API",
                detail: "Kết nối Claude / Codex qua MCP hoặc dùng Gemini API Key (`gemini-4-hydrogen`)."
            )
        }
    }

    private var stepTwoBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            if choice == .antigravity {
                Text("Bước 2 · Kết nối & Kiểm tra Antigravity 2.0")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.text)

                VStack(alignment: .leading, spacing: 8) {
                    statusLine("Local MCP Server", ok: server.running, note: server.running ? "Cổng \(MCPServer.formatPort(server.listeningPort ?? MCPServer.port))" : "Sẽ tự bật khi bấm Kết nối")
                    statusLine("Cấu hình ~/.gemini", ok: connect.antigravityConnected, note: connect.antigravityConnected ? "Đã đăng ký `editroom`" : "Chưa ghi cấu hình")
                    statusLine("Antigravity (`agy` CLI / IDE)", ok: connect.antigravityCLI != nil || connect.antigravityAppURL != nil, note: connect.antigravityCLI?.path ?? (connect.antigravityAppURL != nil ? "Tìm thấy ứng dụng Antigravity" : "Có thể dùng chế độ IDE hoặc tải miễn phí"))
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))

                HStack(spacing: 10) {
                    if runningCheck {
                        ProgressView().controlSize(.small)
                        Text("Đang kết nối & kiểm tra handshake MCP…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textDim)
                    } else {
                        PillButton(title: connect.antigravityConnected ? "Kết nối lại & Test ngay" : "Kết nối Antigravity ngay", prominent: true) {
                            runAntigravitySetupAndVerify()
                        }
                        if connect.antigravityAppURL == nil && connect.antigravityCLI == nil,
                           let dl = AgentApp.antigravity.download {
                            PillButton(title: "Tải Antigravity", prominent: false) {
                                NSWorkspace.shared.open(dl)
                            }
                        }
                    }
                }
            } else {
                Text("Bước 2 · Nhập Gemini API Key hoặc mở Cài đặt MCP")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.text)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Nếu bạn dùng Gemini API (`gemini-4-hydrogen`), dán khóa tại đây để kiểm tra ngay:")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textDim)
                    SecureField("AIza…", text: $geminiKey)
                        .textFieldStyle(.roundedBorder)
                    HStack(spacing: 8) {
                        if runningCheck {
                            ProgressView().controlSize(.small)
                        } else {
                            PillButton(title: "Lưu & Test Gemini", prominent: true) {
                                saveAndTestGemini()
                            }
                        }
                        PillButton(title: "Kết nối Claude / Codex / Ollama…", prominent: false) {
                            UserDefaults.standard.set("magic", forKey: "settingsTab")
                            UserDefaults.standard.set("agents", forKey: "aiConnectionsSubTab")
                            openSettings()
                        }
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
            }

            if let res = result {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: res.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(res.ok ? Color(hex: 0x39B54A) : Color(hex: 0xE5735C))
                        Text(res.headline)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(res.ok ? Color(hex: 0x39B54A) : Color(hex: 0xE5735C))
                    }
                    Text(res.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(res.checks) { item in
                        HStack(spacing: 6) {
                            Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(item.passed ? Color(hex: 0x39B54A) : Color(hex: 0xE5735C))
                            Text("\(item.title): \(item.detail)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.textDim)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill((res.ok ? Color(hex: 0x39B54A) : Color(hex: 0xE5735C)).opacity(0.1)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder((res.ok ? Color(hex: 0x39B54A) : Color(hex: 0xE5735C)).opacity(0.4)))
            }
        }
    }

    private var stepThreeBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Bước 3 · Sẵn sàng dựng video!")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text("Mọi thay đổi do AI Agent thực hiện đều nhóm thành 1 bước hoàn tác duy nhất (⌘Z).")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textDim)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    PillButton(title: "Import Video đầu tiên…", prominent: true) {
                        completedOnboarding = true
                        dismiss()
                        DispatchQueue.main.async {
                            model.showImportPanel()
                        }
                    }
                    PillButton(title: "Mở khung Hybrid AI (⌘L)", prominent: false) {
                        completedOnboarding = true
                        dismiss()
                        let w = NSApp.keyWindow?.frame.width ?? 1480
                        if !PanelLayout.shared.showAgentChat {
                            PanelLayout.shared.toggleAgentChat(windowWidth: w)
                        }
                    }
                }
                Text("Mẹo: Bạn có thể kéo thả trực tiếp video mẫu vào tab Styles ở bên trái để học nhịp cắt & LUT màu chỉ bằng 1 chạm.")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
        }
    }

    private func choiceCard(_ item: Choice, symbol: String, badge: String, title: String, detail: String) -> some View {
        let selected = choice == item
        return Button {
            choice = item
            result = nil
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(selected ? Theme.accent : Theme.textDim)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.raised))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text)
                        Text(badge)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(selected ? Theme.accent : Theme.textFaint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill((selected ? Theme.accent : Theme.textFaint).opacity(0.14)))
                    }
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.accent : Theme.textFaint)
            }
            .padding(11)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Theme.accent.opacity(0.08) : Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(selected ? Theme.accent.opacity(0.7) : Theme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func statusLine(_ label: String, ok: Bool, note: String) -> some View {
        HStack(spacing: 8) {
            Circle().fill(ok ? Color(hex: 0x39B54A) : Color(hex: 0xE5A93B)).frame(width: 7, height: 7)
            Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.text)
            Spacer()
            Text(note).font(.system(size: 11)).foregroundStyle(Theme.textDim).lineLimit(1)
        }
    }

    private func runAntigravitySetupAndVerify() {
        runningCheck = true
        result = nil
        var prefs = ChatProviderPrefs.load()
        prefs.selectedProvider = .antigravity
        prefs.save()
        Task {
            let res = await AgentDiagnosticsService.connectAndVerifyAntigravity()
            result = res
            runningCheck = false
        }
    }

    private func saveAndTestGemini() {
        runningCheck = true
        result = nil
        let trimmed = geminiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            try? AppSecrets.shared.set(trimmed, for: .geminiAPIKey)
        }
        var prefs = ChatProviderPrefs.load()
        prefs.selectedProvider = .geminiAPI
        prefs.save()
        Task {
            let res = await AgentDiagnosticsService.testAPIProvider(.geminiAPI, prefs: prefs, apiKey: trimmed)
            result = res
            runningCheck = false
        }
    }
}
