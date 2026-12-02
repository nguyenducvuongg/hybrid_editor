import Foundation
import Network

extension Notification.Name {
    static let hybridShowOnboarding = Notification.Name("hybridShowOnboarding")
    static let hybridAgentConnectedSuccess = Notification.Name("hybridAgentConnectedSuccess")
}

struct DiagnosticCheckItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let passed: Bool
    let detail: String
}

struct AgentDiagnosticResult: Equatable, Sendable {
    let ok: Bool
    let headline: String
    let detail: String
    let latencyMs: Int?
    let toolCount: Int?
    let checks: [DiagnosticCheckItem]
    let remediation: String?
}

/// Shared end-to-end connection & verification service for Antigravity, MCP clients, API models, and local engines (`CP-2.4`).
enum AgentDiagnosticsService {
    private static func jsonRPCRequest(url: URL, payload: [String: Any], sessionId: String? = nil) -> URLRequest? {
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 4.0)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let sessionId { req.setValue(sessionId, forHTTPHeaderField: "Mcp-Session-Id") }
        req.httpBody = body
        return req
    }

    /// Performs a real `initialize` + `tools/list` JSON-RPC round-trip against the local HTTP MCP server.
    static func testLocalMCP(endpoint: String? = nil) async -> AgentDiagnosticResult {
        let target = await MainActor.run { endpoint ?? MCPServer.shared.localEndpoint ?? MCPServer.endpoint }
        guard let url = URL(string: target) else {
            return AgentDiagnosticResult(
                ok: false,
                headline: "URL MCP không hợp lệ",
                detail: "Địa chỉ \(target) không đúng định dạng.",
                latencyMs: nil,
                toolCount: nil,
                checks: [DiagnosticCheckItem(id: "url", title: "MCP URL", passed: false, detail: target)],
                remediation: "Bật lại Local MCP Server trong Settings > AI & Connections."
            )
        }

        let started = Date()
        var checks: [DiagnosticCheckItem] = []

        let initPayload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "protocolVersion": "2025-06-18",
                "capabilities": [String: Any](),
                "clientInfo": ["name": "hybrid-diagnostics", "version": "2.2.1"],
            ],
        ]
        guard let initReq = jsonRPCRequest(url: url, payload: initPayload) else {
            return AgentDiagnosticResult(ok: false, headline: "Lỗi tạo gói initialize", detail: "", latencyMs: nil, toolCount: nil, checks: [], remediation: nil)
        }

        do {
            let (initData, initResp) = try await URLSession.shared.data(for: initReq)
            let httpResp = initResp as? HTTPURLResponse
            let code = httpResp?.statusCode ?? -1
            guard (200..<300).contains(code),
                  let initJSON = try? JSONSerialization.jsonObject(with: initData) as? [String: Any],
                  let initResult = initJSON["result"] as? [String: Any] else {
                checks.append(DiagnosticCheckItem(id: "init", title: "MCP Handshake (initialize)", passed: false, detail: "HTTP \(code) từ \(target)"))
                return AgentDiagnosticResult(
                    ok: false,
                    headline: "MCP Server chưa phản hồi",
                    detail: "Nhận mã HTTP \(code) tại \(target).",
                    latencyMs: nil,
                    toolCount: nil,
                    checks: checks,
                    remediation: "Hãy bật công tắc 'Let AI apps edit in Hybrid Editor' trong Settings > AI & Connections."
                )
            }
            let serverInfo = initResult["serverInfo"] as? [String: Any]
            let ver = (serverInfo?["version"] as? String) ?? "unknown"
            let sessionId = httpResp?.value(forHTTPHeaderField: "Mcp-Session-Id")
            checks.append(DiagnosticCheckItem(id: "init", title: "MCP Handshake (initialize)", passed: true, detail: "Hybrid Editor v\(ver)"))

            let listPayload: [String: Any] = ["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": [String: Any]()]
            guard let listReq = jsonRPCRequest(url: url, payload: listPayload, sessionId: sessionId) else {
                return AgentDiagnosticResult(ok: false, headline: "Lỗi tạo gói tools/list", detail: "", latencyMs: nil, toolCount: nil, checks: checks, remediation: nil)
            }
            let (listData, listResp) = try await URLSession.shared.data(for: listReq)
            let listCode = (listResp as? HTTPURLResponse)?.statusCode ?? -1
            let ms = max(1, Int((Date().timeIntervalSince(started) * 1000.0).rounded()))

            guard (200..<300).contains(listCode),
                  let listJSON = try? JSONSerialization.jsonObject(with: listData) as? [String: Any],
                  let listResult = listJSON["result"] as? [String: Any],
                  let tools = listResult["tools"] as? [[String: Any]], !tools.isEmpty else {
                checks.append(DiagnosticCheckItem(id: "tools", title: "Danh sách công cụ (tools/list)", passed: false, detail: "HTTP \(listCode) — không lấy được tools"))
                return AgentDiagnosticResult(
                    ok: false,
                    headline: "Không lấy được danh sách MCP tools",
                    detail: "Server trả HTTP \(listCode).",
                    latencyMs: ms,
                    toolCount: 0,
                    checks: checks,
                    remediation: "Thử tắt rồi bật lại Local MCP Server."
                )
            }

            checks.append(DiagnosticCheckItem(id: "tools", title: "Danh sách công cụ (tools/list)", passed: true, detail: "\(tools.count) công cụ · \(ms)ms"))
            return AgentDiagnosticResult(
                ok: true,
                headline: "MCP hoạt động · \(tools.count) công cụ · \(ms)ms",
                detail: "Local MCP v\(ver) sẵn sàng tại \(target).",
                latencyMs: ms,
                toolCount: tools.count,
                checks: checks,
                remediation: nil
            )
        } catch {
            let msg = SecretRedactor.redact(error.localizedDescription)
            checks.append(DiagnosticCheckItem(id: "init", title: "MCP Handshake (initialize)", passed: false, detail: msg))
            return AgentDiagnosticResult(
                ok: false,
                headline: "Không kết nối được Local MCP",
                detail: msg,
                latencyMs: nil,
                toolCount: nil,
                checks: checks,
                remediation: "Kiểm tra công tắc MCP trong Settings > AI & Connections > Agents & MCP."
            )
        }
    }

    /// Connects Antigravity safely (creating backups) and verifies full round-trip connectivity.
    @MainActor
    static func connectAndVerifyAntigravity(
        connect: AgentConnect? = nil,
        server: MCPServer? = nil,
        endpointOverride: String? = nil
    ) async -> AgentDiagnosticResult {
        let connect = connect ?? .shared
        let server = server ?? .shared
        if !server.enabled {
            server.enabled = true
        }
        if !server.running, endpointOverride == nil {
            server.start()
            for _ in 0..<15 {
                if server.running { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }

        do {
            try connect.connectAntigravity(endpointOverride: endpointOverride)
        } catch {
            let msg = (error as? AgentConnect.ConnectError)?.message ?? SecretRedactor.redact(error.localizedDescription)
            return AgentDiagnosticResult(
                ok: false,
                headline: "Không thể ghi cấu hình Antigravity",
                detail: msg,
                latencyMs: nil,
                toolCount: nil,
                checks: [DiagnosticCheckItem(id: "config", title: "Cấu hình JSON Antigravity", passed: false, detail: msg)],
                remediation: "Kiểm tra quyền ghi hoặc sửa lỗi cú pháp JSON trong ~/.gemini/antigravity/mcp_config.json."
            )
        }

        connect.refresh()
        let verified = await testAntigravity(connect: connect, server: server, endpointOverride: endpointOverride)
        if verified.ok {
            NotificationCenter.default.post(
                name: .hybridAgentConnectedSuccess,
                object: verified.detail,
                userInfo: ["headline": verified.headline, "detail": verified.detail]
            )
        }
        return verified
    }

    /// Verifies MCP server + Antigravity JSON configs + `agy` CLI availability.
    @MainActor
    static func testAntigravity(
        connect: AgentConnect? = nil,
        server: MCPServer? = nil,
        endpointOverride: String? = nil
    ) async -> AgentDiagnosticResult {
        let connect = connect ?? .shared
        let server = server ?? .shared
        let configTarget = endpointOverride ?? (server.isPrimaryPort ? (server.localEndpoint ?? MCPServer.endpoint) : MCPServer.endpoint)
        let probeTarget = endpointOverride ?? server.localEndpoint ?? MCPServer.endpoint
        let mcpRes = await testLocalMCP(endpoint: probeTarget)

        var checks = mcpRes.checks
        let configOK = connect.antigravityConfigMatches(endpoint: configTarget)
        checks.append(DiagnosticCheckItem(
            id: "config",
            title: "Cấu hình ~/.gemini MCP JSON",
            passed: configOK,
            detail: configOK
                ? "Khớp endpoint \(configTarget)"
                : "Chưa cấu hình hoặc sai URL trong ~/.gemini/config & ~/.gemini/antigravity"
        ))

        let cliURL = connect.antigravityCLI
        let cliCheck = await verifyBinaryRunnable(cliURL, name: "Antigravity CLI (`agy`)", optionalForIDE: true)
        checks.append(cliCheck)

        let allOK = mcpRes.ok && configOK && cliCheck.passed
        if allOK {
            let tools = mcpRes.toolCount ?? 0
            let ms = mcpRes.latencyMs ?? 1
            let secNote = (server.isSecondaryInstance && endpointOverride == nil)
                ? " (Lưu ý: đang mở bản thứ 2 ở cổng phụ \(MCPServer.formatPort(server.listeningPort ?? MCPServer.port)))"
                : ""
            return AgentDiagnosticResult(
                ok: true,
                headline: "Đã kết nối Antigravity thành công!",
                detail: "MCP sẵn sàng (\(tools) công cụ · \(ms)ms). Dùng ngay trong khung Hybrid AI (⌘L) hoặc tải lại MCP trên Antigravity IDE.\(secNote)",
                latencyMs: ms,
                toolCount: tools,
                checks: checks,
                remediation: nil
            )
        }

        let remediation: String
        if !mcpRes.ok {
            remediation = "Bật Local MCP Server trong Settings > AI & Connections > Agents & MCP."
        } else if !configOK {
            remediation = "Bấm 'Kết nối Antigravity' để ghi cấu hình chuẩn vào ~/.gemini/."
        } else {
            remediation = cliCheck.detail
        }

        return AgentDiagnosticResult(
            ok: false,
            headline: "Kiểm tra Antigravity chưa đạt",
            detail: remediation,
            latencyMs: mcpRes.latencyMs,
            toolCount: mcpRes.toolCount,
            checks: checks,
            remediation: remediation
        )
    }

    @MainActor
    static func testAgent(
        _ app: AgentApp,
        connect: AgentConnect? = nil,
        server: MCPServer? = nil
    ) async -> AgentDiagnosticResult {
        let connect = connect ?? .shared
        let server = server ?? .shared
        switch app {
        case .antigravity:
            return await testAntigravity(connect: connect, server: server)

        case .claude:
            if connect.claudeAppOff {
                return AgentDiagnosticResult(
                    ok: false,
                    headline: "Claude Desktop đang tạm ngắt",
                    detail: "Bạn đã chọn Ngắt kết nối Claude trong Hybrid Editor.",
                    latencyMs: nil,
                    toolCount: nil,
                    checks: [DiagnosticCheckItem(id: "claude", title: "Trạng thái kết nối", passed: false, detail: "Disconnected")],
                    remediation: "Bấm 'Connect' ở dòng Claude để cho phép kết nối lại."
                )
            }
            let installed = connect.claudeExtensionInstalled
            if let launcher = connect.claudeLauncherURL {
                let stdio = await testStdioLauncher(launcher, label: "Claude Desktop (.mcpb)")
                return stdio
            }
            let mcp = await testLocalMCP()
            let checks = [DiagnosticCheckItem(id: "ext", title: "Claude Extension / Config", passed: installed, detail: installed ? "Đã cài đặt" : "Chưa cài đặt")] + mcp.checks
            return AgentDiagnosticResult(
                ok: installed && mcp.ok,
                headline: installed && mcp.ok ? "Đã kết nối Claude Desktop thành công!" : "Claude Desktop chưa sẵn sàng",
                detail: installed ? mcp.detail : "Bấm Connect và nhấn Install khi hộp thoại Claude hiện lên.",
                latencyMs: mcp.latencyMs,
                toolCount: mcp.toolCount,
                checks: checks,
                remediation: installed ? nil : "Bấm Connect rồi chọn Install trong ứng dụng Claude."
            )

        case .chatgpt:
            let connected = connect.codexConnected
            let launcher = connect.codexLauncherURL
            if connected, FileManager.default.isExecutableFile(atPath: launcher.path) {
                return await testStdioLauncher(launcher, label: "ChatGPT Codex (~/.codex/config.toml)")
            }
            return AgentDiagnosticResult(
                ok: false,
                headline: "ChatGPT Codex chưa được kết nối",
                detail: "Chưa tìm thấy mục [mcp_servers.editroom] trong ~/.codex/config.toml.",
                latencyMs: nil,
                toolCount: nil,
                checks: [DiagnosticCheckItem(id: "codex", title: "~/.codex/config.toml", passed: connected, detail: connected ? "Có cấu hình" : "Chưa có")],
                remediation: "Bấm 'Connect' ở dòng ChatGPT rồi khởi động lại phiên Codex."
            )

        case .claudeCode:
            let hasCLI = connect.claudeCLI != nil
            let configured = connect.claudeCodeConnected
            let mcp = await testLocalMCP()
            let checks = [
                DiagnosticCheckItem(id: "cli", title: "Claude Code CLI (`claude`)", passed: hasCLI, detail: hasCLI ? (connect.claudeCLI?.path ?? "OK") : "Không tìm thấy lệnh `claude`"),
                DiagnosticCheckItem(id: "cfg", title: "~/.claude.json", passed: configured, detail: configured ? "Đã đăng ký `editroom`" : "Chưa chạy `claude mcp add`"),
            ] + mcp.checks
            let ok = hasCLI && configured && mcp.ok
            return AgentDiagnosticResult(
                ok: ok,
                headline: ok ? "Đã kết nối Claude Code thành công!" : "Claude Code chưa sẵn sàng",
                detail: ok ? "Sẵn sàng chỉnh sửa (\(mcp.toolCount ?? 0) công cụ · \(mcp.latencyMs ?? 0)ms)." : "Bấm Connect hoặc copy lệnh `claude mcp add` vào Terminal.",
                latencyMs: mcp.latencyMs,
                toolCount: mcp.toolCount,
                checks: checks,
                remediation: ok ? nil : "Chạy lệnh: claude mcp add --scope user --transport http editroom \(MCPServer.endpoint)"
            )
        }
    }

    /// Runs the `--mcp` stdio launcher briefly with `initialize` + `tools/list` (never launches GUI window).
    static func testStdioLauncher(_ launcherURL: URL, label: String = "Stdio MCP") async -> AgentDiagnosticResult {
        guard FileManager.default.isExecutableFile(atPath: launcherURL.path) else {
            return AgentDiagnosticResult(
                ok: false,
                headline: "Thiếu tệp khởi chạy MCP",
                detail: "Không tìm thấy hoặc chưa cấp quyền thực thi: \(launcherURL.lastPathComponent)",
                latencyMs: nil,
                toolCount: nil,
                checks: [DiagnosticCheckItem(id: "launcher", title: label, passed: false, detail: launcherURL.path)],
                remediation: "Bấm Disconnect rồi Connect lại để tạo mới launcher."
            )
        }

        let started = Date()
        let (status, outText): (Int32, String) = await Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = launcherURL
            let inPipe = Pipe()
            let outPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = outPipe
            p.standardError = FileHandle.nullDevice

            let msgs = """
            {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"hybrid-diagnostics","version":"2.2.1"}}}
            {"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
            """
            let watchdog = DispatchWorkItem { p.terminate() }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5.0, execute: watchdog)

            do {
                try p.run()
                inPipe.fileHandleForWriting.write(Data((msgs + "\n").utf8))
                try? inPipe.fileHandleForWriting.close()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                watchdog.cancel()
                return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
            } catch {
                watchdog.cancel()
                return (-1, error.localizedDescription)
            }
        }.value

        let ms = max(1, Int((Date().timeIntervalSince(started) * 1000.0).rounded()))
        let lines = outText.split(separator: "\n").map(String.init)
        var toolCount = 0
        for line in lines {
            if let data = line.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let res = obj["result"] as? [String: Any],
               let tools = res["tools"] as? [[String: Any]] {
                toolCount = tools.count
            }
        }
        let ok = status == 0 && toolCount > 0
        let check = DiagnosticCheckItem(
            id: "stdio",
            title: label,
            passed: ok,
            detail: ok ? "Stdio handshake OK · \(toolCount) công cụ · \(ms)ms" : "Exit \(status) · không nhận được danh sách công cụ"
        )
        return AgentDiagnosticResult(
            ok: ok,
            headline: ok ? "Kết nối thành công (\(toolCount) công cụ · \(ms)ms)" : "Kiểm tra Stdio MCP thất bại",
            detail: check.detail,
            latencyMs: ms,
            toolCount: toolCount,
            checks: [check],
            remediation: ok ? nil : "Kiểm tra cấu hình hoặc chạy Connect lại."
        )
    }

    private static func verifyBinaryRunnable(_ url: URL?, name: String, optionalForIDE: Bool) async -> DiagnosticCheckItem {
        guard let url else {
            return DiagnosticCheckItem(
                id: "cli",
                title: name,
                passed: optionalForIDE,
                detail: optionalForIDE
                    ? "Kết nối qua Antigravity IDE MCP (chưa thấy `agy` CLI cục bộ; vẫn dùng tốt nếu đã mở IDE)."
                    : "Không tìm thấy tệp thực thi trên máy."
            )
        }
        let path = url.path
        let ok: Bool = await Task.detached(priority: .utility) {
            let p = Process()
            p.executableURL = url
            p.arguments = ["--version"]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            let wd = DispatchWorkItem { p.terminate() }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4.0, execute: wd)
            do {
                try p.run()
                p.waitUntilExit()
                wd.cancel()
                return p.terminationStatus == 0
            } catch {
                wd.cancel()
                return false
            }
        }.value

        return DiagnosticCheckItem(
            id: "cli",
            title: name,
            passed: ok || optionalForIDE,
            detail: ok ? "Sẵn sàng tại \(path)" : "Tìm thấy tại \(path) (chưa phản hồi `--version`, hãy thử kiểm tra trong Terminal)"
        )
    }

    /// Tests cloud/local model API providers (Gemini, OpenAI-Compatible, Ollama) with 8s timeout.
    static func testAPIProvider(
        _ kind: AgentProviderKind,
        prefs: ChatProviderPrefs,
        apiKey: String? = nil,
        baseURLOverride: String? = nil
    ) async -> AgentDiagnosticResult {
        let started = Date()
        switch kind {
        case .geminiAPI:
            let rawKey = (apiKey ?? (try? AppSecrets.shared.get(.geminiAPIKey)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawKey.isEmpty else {
                return AgentDiagnosticResult(
                    ok: false,
                    headline: "Thiếu Gemini API Key",
                    detail: "Vui lòng dán khóa AIza… từ Google AI Studio trước khi kiểm tra.",
                    latencyMs: nil,
                    toolCount: nil,
                    checks: [],
                    remediation: "Lấy API key miễn phí/trả phí tại https://aistudio.google.com/apikey"
                )
            }
            let base = (baseURLOverride ?? "https://generativelanguage.googleapis.com/v1beta").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let modelId = prefs.geminiModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "gemini-4-hydrogen" : prefs.geminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: "\(base)/models/\(modelId)") else {
                return AgentDiagnosticResult(ok: false, headline: "Tên model Gemini không hợp lệ", detail: modelId, latencyMs: nil, toolCount: nil, checks: [], remediation: nil)
            }
            var req = URLRequest(url: url, timeoutInterval: 8.0)
            req.httpMethod = "GET"
            req.setValue(rawKey, forHTTPHeaderField: "x-goog-api-key")
            do {
                let (_, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                let ms = max(1, Int((Date().timeIntervalSince(started) * 1000.0).rounded()))
                if (200..<300).contains(code) {
                    return AgentDiagnosticResult(
                        ok: true,
                        headline: "Kết nối Gemini thành công (\(modelId) · \(ms)ms)",
                        detail: "API Key hợp lệ và model sẵn sàng.",
                        latencyMs: ms,
                        toolCount: nil,
                        checks: [DiagnosticCheckItem(id: "gemini", title: "Gemini API", passed: true, detail: "HTTP \(code) · \(ms)ms")],
                        remediation: nil
                    )
                }
                let hint = (code == 401 || code == 403) ? "Sai API Key hoặc chưa bật Gemini API." : (code == 404 ? "Không tìm thấy model '\(modelId)'." : "HTTP \(code)")
                return AgentDiagnosticResult(
                    ok: false,
                    headline: "Lỗi kết nối Gemini (HTTP \(code))",
                    detail: hint,
                    latencyMs: ms,
                    toolCount: nil,
                    checks: [DiagnosticCheckItem(id: "gemini", title: "Gemini API", passed: false, detail: hint)],
                    remediation: hint
                )
            } catch {
                return AgentDiagnosticResult(
                    ok: false,
                    headline: "Không thể kết nối Gemini API",
                    detail: SecretRedactor.redact(error.localizedDescription),
                    latencyMs: nil,
                    toolCount: nil,
                    checks: [],
                    remediation: "Kiểm tra kết nối mạng hoặc thử lại sau."
                )
            }

        case .openAICompatible, .ollama:
            let isOllama = (kind == .ollama)
            let rawBase = baseURLOverride ?? (isOllama ? prefs.ollamaBaseURL : prefs.openAIBaseURL)
            let base = rawBase.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let url = URL(string: "\(base)/models") else {
                return AgentDiagnosticResult(ok: false, headline: "Base URL không hợp lệ", detail: base, latencyMs: nil, toolCount: nil, checks: [], remediation: nil)
            }
            var req = URLRequest(url: url, timeoutInterval: 8.0)
            req.httpMethod = "GET"
            if !isOllama {
                let rawKey = (apiKey ?? (try? AppSecrets.shared.get(.openAIAPIKey)) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawKey.isEmpty else {
                    return AgentDiagnosticResult(
                        ok: false,
                        headline: "Thiếu API Key OpenAI-Compatible",
                        detail: "Vui lòng nhập API key trước khi kiểm tra.",
                        latencyMs: nil,
                        toolCount: nil,
                        checks: [],
                        remediation: nil
                    )
                }
                req.setValue("Bearer \(rawKey)", forHTTPHeaderField: "Authorization")
            }
            do {
                let (_, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                let ms = max(1, Int((Date().timeIntervalSince(started) * 1000.0).rounded()))
                if (200..<300).contains(code) {
                    let title = isOllama ? "Ollama" : "OpenAI-Compatible"
                    return AgentDiagnosticResult(
                        ok: true,
                        headline: "Kết nối \(title) thành công (\(ms)ms)",
                        detail: "Endpoint \(base) đang hoạt động.",
                        latencyMs: ms,
                        toolCount: nil,
                        checks: [DiagnosticCheckItem(id: kind.rawValue, title: title, passed: true, detail: "HTTP \(code) · \(ms)ms")],
                        remediation: nil
                    )
                }
                return AgentDiagnosticResult(
                    ok: false,
                    headline: "Lỗi kết nối HTTP \(code)",
                    detail: base,
                    latencyMs: ms,
                    toolCount: nil,
                    checks: [],
                    remediation: code == 401 ? "Kiểm tra lại API Key." : "Kiểm tra lại Base URL."
                )
            } catch {
                return AgentDiagnosticResult(
                    ok: false,
                    headline: isOllama ? "Ollama chưa phản hồi" : "Lỗi kết nối Endpoint",
                    detail: SecretRedactor.redact(error.localizedDescription),
                    latencyMs: nil,
                    toolCount: nil,
                    checks: [],
                    remediation: isOllama ? "Mở Terminal chạy: ollama serve" : "Kiểm tra lại Base URL và mạng."
                )
            }

        default:
            return AgentDiagnosticResult(ok: true, headline: "Sẵn sàng", detail: "", latencyMs: nil, toolCount: nil, checks: [], remediation: nil)
        }
    }

    static func testWhisper(prefs: SpeechPrefs) -> AgentDiagnosticResult {
        let fm = FileManager.default
        let bin = prefs.whisperBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "/opt/homebrew/bin/whisper-cli"
            : prefs.whisperBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let binOK = fm.isExecutableFile(atPath: bin)
        let model = prefs.whisperModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelOK = model.isEmpty ? true : fm.fileExists(atPath: model)
        let checks = [
            DiagnosticCheckItem(id: "bin", title: "whisper-cli", passed: binOK, detail: binOK ? bin : "Không tìm thấy tại \(bin)"),
            DiagnosticCheckItem(id: "model", title: "GGML Model", passed: modelOK, detail: model.isEmpty ? "Dùng mặc định" : (modelOK ? model : "Không tìm thấy tệp \(model)")),
        ]
        let ok = binOK && modelOK
        return AgentDiagnosticResult(
            ok: ok,
            headline: ok ? "Whisper Metal sẵn sàng" : "Whisper chưa sẵn sàng (sẽ dùng Apple Speech)",
            detail: ok ? "Sẽ ưu tiên nhận diện A-roll bằng Whisper Metal." : "Cài với `brew install whisper-cpp` hoặc dùng Apple Speech mặc định.",
            latencyMs: nil,
            toolCount: nil,
            checks: checks,
            remediation: nil
        )
    }
}
