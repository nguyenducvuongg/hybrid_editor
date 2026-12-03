import AppKit
import AVFoundation
import Foundation
import Network
import SwiftUI

private final class V221MockOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func acquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return false }
        done = true
        return true
    }
}

/// Minimal HTTP/1.1 loopback test server handling JSON-RPC MCP (`initialize`, `tools/list`) and mock Gemini API checks.
private final class V221MockHTTPServer: @unchecked Sendable {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "local.hybrid.v221.mock")
    private(set) var port: UInt16 = 0
    let validGeminiKey = "AIzaMockValidKey221"

    func start() async throws {
        let l = try NWListener(using: .tcp, on: .any)
        l.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let gate = V221MockOnce()
            l.stateUpdateHandler = { [weak self] st in
                switch st {
                case .ready:
                    guard gate.acquire() else { return }
                    self?.port = l.port?.rawValue ?? 0
                    cont.resume()
                case .failed(let err):
                    guard gate.acquire() else { return }
                    cont.resume(throwing: err)
                default:
                    break
                }
            }
            l.start(queue: queue)
        }
        listener = l
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buf: Data())
    }

    private func receive(_ conn: NWConnection, buf: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, err in
            guard let self else { return conn.cancel() }
            var acc = buf
            if let data { acc.append(data) }
            switch HTTPRequest.parse(acc) {
            case .valid(let req):
                self.respond(conn, req)
            case .invalid:
                conn.cancel()
            case .incomplete:
                if complete || err != nil || acc.count > 1 << 20 {
                    conn.cancel()
                } else {
                    self.receive(conn, buf: acc)
                }
            }
        }
    }

    private func respond(_ conn: NWConnection, _ req: HTTPRequest) {
        func send(_ status: String, obj: [String: Any], extraHeaders: [String: String] = [:]) {
            let body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
            var head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
            for (k, v) in extraHeaders { head += "\(k): \(v)\r\n" }
            head += "\r\n"
            conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
        }

        if req.path == "/mcp", req.method == "POST",
           let json = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] {
            let id = json["id"] ?? 1
            let method = json["method"] as? String ?? ""
            if method == "initialize" {
                send("200 OK", obj: [
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "protocolVersion": "2025-06-18",
                        "capabilities": ["tools": ["listChanged": false]],
                        "serverInfo": ["name": "editroom", "title": "Hybrid Editor", "version": "2.2.1"],
                    ],
                ], extraHeaders: ["Mcp-Session-Id": "mock-v221-session"])
                return
            }
            if method == "tools/list" {
                send("200 OK", obj: [
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": [
                        "tools": [
                            ["name": "get_project", "description": "Get project"],
                            ["name": "list_media", "description": "List media"],
                            ["name": "begin_agent_turn", "description": "Begin transactional turn"],
                        ],
                    ],
                ])
                return
            }
        }

        if req.path.hasPrefix("/v1beta/models/"), req.method == "GET" {
            let key = req.headers["x-goog-api-key"] ?? ""
            if key == validGeminiKey {
                send("200 OK", obj: ["name": "models/gemini-4-hydrogen", "displayName": "Gemini 4 Hydrogen"])
            } else {
                send("401 Unauthorized", obj: ["error": ["code": 401, "message": "Invalid API key"]])
            }
            return
        }

        send("404 Not Found", obj: ["error": "Not Found"])
    }
}

/// Offline deterministic verification suite for `v2.2.1` (`CP-2.3` & `CP-2.4`):
/// `Hybrid Editor --stability-v221-test`
@MainActor
enum StabilityV221Test {
    nonisolated static func runIfRequested() {
        guard CommandLine.arguments.contains("--stability-v221-test") else { return }
        Task { @MainActor in
            let ok = await run()
            exit(ok ? 0 : 1)
        }
    }

    private static func log(_ msg: String) {
        FileHandle.standardOutput.write(Data("[stability-v221-test] \(msg)\n".utf8))
    }

    private static func fail(_ id: String, _ msg: String) -> Bool {
        FileHandle.standardError.write(Data("[stability-v221-test] FAIL [\(id)]: \(msg)\n".utf8))
        return false
    }

    static func run() async -> Bool {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hybrid_stability_v221_\(UUID().uuidString)", isDirectory: true)
        let dataDir = root.appendingPathComponent("AppData", isDirectory: true)
        let tempHome = root.appendingPathComponent("TempHome", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        } catch {
            return fail("SETUP", "mkdir failed: \(error.localizedDescription)")
        }

        let prevOverride = HybridStorage.overrideRootForTests
        let prevHome = AgentConnect.shared.home
        let prevCustomCLI = AgentConnect.shared.customAntigravityCLIPath
        let prevTab = UserDefaults.standard.string(forKey: "settingsTab")
        let prevSubTab = UserDefaults.standard.string(forKey: "aiConnectionsSubTab")
        let prevOnboarded = UserDefaults.standard.object(forKey: "completedFirstLaunchOnboardingV221")

        HybridStorage.overrideRootForTests = dataDir
        AgentConnect.shared.home = tempHome

        defer {
            HybridStorage.overrideRootForTests = prevOverride
            AgentConnect.shared.home = prevHome
            UserDefaults.standard.set(prevCustomCLI, forKey: "customAntigravityCLIPath")
            if let prevTab { UserDefaults.standard.set(prevTab, forKey: "settingsTab") } else { UserDefaults.standard.removeObject(forKey: "settingsTab") }
            if let prevSubTab { UserDefaults.standard.set(prevSubTab, forKey: "aiConnectionsSubTab") } else { UserDefaults.standard.removeObject(forKey: "aiConnectionsSubTab") }
            if let prevOnboarded { UserDefaults.standard.set(prevOnboarded, forKey: "completedFirstLaunchOnboardingV221") } else { UserDefaults.standard.removeObject(forKey: "completedFirstLaunchOnboardingV221") }
            AgentConnect.shared.refresh()
            try? FileManager.default.removeItem(at: root)
        }

        // =========================================================================
        // S1: Antigravity `agy` CLI flags (`--print=...`, `--disable-slash-commands`) & real tool names
        // =========================================================================
        do {
            let argsDefault = CLIProcessAgentProvider.buildCLIArguments(
                kind: .antigravity,
                promptPayload: "-trim silence carefully",
                modelId: "auto"
            )
            guard let outIdx = argsDefault.firstIndex(of: "--output-format"),
                  outIdx + 1 < argsDefault.count,
                  argsDefault[outIdx + 1] == "text",
                  argsDefault.contains("--disable-slash-commands"),
                  argsDefault.contains("--print-timeout"),
                  !argsDefault.contains("--print"),
                  !argsDefault.contains("--model"),
                  argsDefault.last == "--print=-trim silence carefully" else {
                return fail("S1", "Invalid Antigravity CLI args: \(argsDefault)")
            }

            let argsWithModel = CLIProcessAgentProvider.buildCLIArguments(
                kind: .antigravity,
                promptPayload: "Cut pauses",
                modelId: "gemini-4-hydrogen"
            )
            guard argsWithModel.contains("--model"), argsWithModel.contains("gemini-4-hydrogen") else {
                return fail("S1", "Missing explicit --model in Antigravity CLI args")
            }

            // Execute mock `agy` binary to verify actual runtime argv & MCP turn instructions end-to-end.
            let mockCLI = root.appendingPathComponent("mock-agy.sh")
            let argCapture = root.appendingPathComponent("captured_argv.txt")
            let script = """
            #!/bin/sh
            printf '%s\n' "$@" > "\(argCapture.path)"
            echo "MOCK_AGY_OK"
            """
            try script.write(to: mockCLI, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockCLI.path)

            let provider = CLIProcessAgentProvider(
                kind: .antigravity,
                mcpEndpoint: "http://127.0.0.1:47920/mcp",
                cliPathProvider: { mockCLI }
            )
            let req = AgentRequest(
                thread: ChatThread(projectKey: "s1", title: "S1", providerId: "antigravity", modelId: "auto"),
                userPrompt: "/aroll-rough-cut Cut filler words",
                systemPrompt: "Use MCP tools carefully.",
                tools: [],
                modelId: "auto"
            )
            let reply = try await provider.runTurn(req, toolExecutor: { _, _ in [] }, onEvent: { _ in })
            let captured = try String(contentsOf: argCapture, encoding: .utf8)
            guard reply == "MOCK_AGY_OK",
                  captured.contains("--disable-slash-commands"),
                  captured.contains("--print=Use MCP tools carefully."),
                  captured.contains("begin_agent_turn"),
                  captured.contains("commit_agent_turn"),
                  captured.contains("rollback_agent_turn"),
                  !captured.contains("begin_turn"),
                  !captured.contains("commit_turn") else {
                return fail("S1", "Captured agy argv mismatch:\n\(captured)")
            }
            log("PASS [S1] Antigravity `agy` CLI `--print=` flags, slash-command guard & `begin_agent_turn` prompt verified")
        } catch {
            return fail("S1", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // S2: MCPServer port formatting, negative/oversized Content-Length guard & dynamic version
        // =========================================================================
        do {
            let formatted = MCPServer.formatPort(54566)
            guard formatted == "54566", !formatted.contains("."), !formatted.contains(",") else {
                return fail("S2", "Unexpected formatted port: \(formatted)")
            }
            guard HTTPRequest.validateContentLength("-5") == nil,
                  HTTPRequest.validateContentLength("abc") == nil,
                  HTTPRequest.validateContentLength("999999999") == nil,
                  HTTPRequest.validateContentLength("128") == 128 else {
                return fail("S2", "HTTPRequest.validateContentLength failed negative/malformed check")
            }
            let negReq = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: -10\r\n\r\n{}".utf8)
            guard case .invalid = HTTPRequest.parse(negReq), HTTPRequest(negReq) == nil else {
                return fail("S2", "Negative Content-Length request was not rejected as .invalid")
            }
            let hello = MCPHandler.handshake(["jsonrpc": "2.0", "id": 1, "method": "initialize"])
            let info = (hello?["result"] as? [String: Any])?["serverInfo"] as? [String: Any]
            let expectedVer = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "2.3.0"
            let ver = info?["version"] as? String ?? ""
            guard !ver.isEmpty, ver == expectedVer else {
                return fail("S2", "Expected MCP serverInfo.version \(expectedVer), got '\(ver)'")
            }
            log("PASS [S2] MCPServer formatPort, Content-Length guard & serverInfo v\(ver) verified")
        }

        // =========================================================================
        // S3: AudioStream safe attach/silent-clock fallback & suspended-timer deinit safety
        // =========================================================================
        do {
            var stream: AudioStream? = AudioStream()
            stream?.load(nil, mix: nil, duration: 2.0, tracks: [UUID(): (track: kCMPersistentTrackID_Invalid, rate: 48_000)])
            stream?.start(at: 0, host: CMClockGetTime(CMClockGetHostTimeClock()))
            stream?.stop()
            try? await Task.sleep(nanoseconds: 50_000_000)
            stream = nil
            // Also verify deallocating an AudioStream that was never started (suspended timer) never traps.
            var idleStream: AudioStream? = AudioStream()
            _ = idleStream?.outputLatency
            idleStream = nil
            try? await Task.sleep(nanoseconds: 20_000_000)
            for _ in 0..<5 {
                var scrubber: AudioScrubber? = AudioScrubber()
                scrubber?.warmUp()
                scrubber?.play(at: 0)
                try? await Task.sleep(nanoseconds: 10_000_000)
                scrubber = nil
            }
            log("PASS [S3] AudioStream & AudioScrubber safe attach, silent-clock lifecycle & deinit verified")
        }

        // =========================================================================
        // S4: AgentConnect Antigravity `.before-editroom` backup, malformed JSON preservation & download URLs
        // =========================================================================
        do {
            let connect = AgentConnect.shared
            guard AgentApp.antigravity.download != nil, AgentApp.claudeCode.download != nil else {
                return fail("S4", "Download/install URLs missing for Antigravity or Claude Code")
            }

            try FileManager.default.createDirectory(at: connect.antigravityConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let preExisting: [String: Any] = [
                "mcpServers": [
                    "other-mcp": ["type": "stdio", "command": "/bin/echo"],
                ],
            ]
            let preData = try JSONSerialization.data(withJSONObject: preExisting, options: [.prettyPrinted])
            try preData.write(to: connect.antigravityConfigURL)

            try connect.connectAntigravity(endpointOverride: "http://127.0.0.1:47920/mcp")
            let backupURL = connect.antigravityConfigURL.deletingLastPathComponent().appendingPathComponent("mcp_config.json.before-editroom")
            guard FileManager.default.fileExists(atPath: backupURL.path),
                  connect.antigravityConfigMatches(endpoint: "http://127.0.0.1:47920/mcp") else {
                return fail("S4", "Missing .before-editroom backup or Antigravity config mismatch")
            }
            let updatedData = try Data(contentsOf: connect.antigravityConfigURL)
            let updatedJSON = try JSONSerialization.jsonObject(with: updatedData) as? [String: Any]
            guard (updatedJSON?["mcpServers"] as? [String: Any])?["other-mcp"] != nil else {
                return fail("S4", "connectAntigravity dropped pre-existing MCP server")
            }

            // Malformed JSON must throw and MUST NOT overwrite user's file.
            try FileManager.default.createDirectory(at: connect.antigravityV2ConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let badPayload = "{ broken json: "
            try badPayload.write(to: connect.antigravityV2ConfigURL, atomically: true, encoding: .utf8)
            var threwOnBadJSON = false
            do {
                try connect.connectAntigravity(endpointOverride: "http://127.0.0.1:47920/mcp")
            } catch {
                threwOnBadJSON = true
            }
            let retained = try String(contentsOf: connect.antigravityV2ConfigURL, encoding: .utf8)
            guard threwOnBadJSON, retained == badPayload else {
                return fail("S4", "connectAntigravity overwrote malformed JSON instead of preserving & failing safely")
            }
            // Restore valid V2 JSON for S5
            try FileManager.default.removeItem(at: connect.antigravityV2ConfigURL)
            log("PASS [S4] AgentConnect backup, non-destructive merge & malformed JSON preservation verified")
        } catch {
            return fail("S4", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // S5: AgentDiagnosticsService offline round-trip (MCP, Antigravity & Gemini API)
        // =========================================================================
        do {
            let server = V221MockHTTPServer()
            try await server.start()
            defer { server.stop() }

            let mockMCPEndpoint = "http://127.0.0.1:\(server.port)/mcp"
            let mockAgy = root.appendingPathComponent("mock-agy-ver.sh")
            try "#!/bin/sh\necho \"agy 2.0.0\"\n".write(to: mockAgy, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockAgy.path)
            AgentConnect.shared.customAntigravityCLIPath = mockAgy.path

            let mcpCheck = await AgentDiagnosticsService.testLocalMCP(endpoint: mockMCPEndpoint)
            guard mcpCheck.ok, mcpCheck.toolCount == 3, mcpCheck.checks.count == 2 else {
                return fail("S5", "testLocalMCP failed: \(mcpCheck)")
            }

            let agyCheck = await AgentDiagnosticsService.connectAndVerifyAntigravity(
                connect: AgentConnect.shared,
                server: .shared,
                endpointOverride: mockMCPEndpoint
            )
            guard agyCheck.ok,
                  agyCheck.headline.contains("thành công"),
                  agyCheck.checks.allSatisfy(\.passed) else {
                return fail("S5", "connectAndVerifyAntigravity failed: \(agyCheck)")
            }

            let mockGeminiBase = "http://127.0.0.1:\(server.port)/v1beta"
            let prefs = ChatProviderPrefs()
            let gemOK = await AgentDiagnosticsService.testAPIProvider(
                .geminiAPI,
                prefs: prefs,
                apiKey: server.validGeminiKey,
                baseURLOverride: mockGeminiBase
            )
            let gemFail = await AgentDiagnosticsService.testAPIProvider(
                .geminiAPI,
                prefs: prefs,
                apiKey: "AIzaWrongSecret999",
                baseURLOverride: mockGeminiBase
            )
            guard gemOK.ok, !gemFail.ok, !gemFail.detail.contains("AIzaWrongSecret999") else {
                return fail("S5", "Gemini API diagnostic test failed: ok=\(gemOK), fail=\(gemFail)")
            }
            log("PASS [S5] AgentDiagnosticsService MCP, Antigravity & Gemini API round-trip verified")
        } catch {
            return fail("S5", "error: \(error.localizedDescription)")
        }

        // =========================================================================
        // S6: Gemini 4 default + Option C Settings + FirstLaunchOnboarding UI smoke
        // =========================================================================
        do {
            let defaults = ChatProviderPrefs()
            guard defaults.geminiModel == "gemini-4-hydrogen" else {
                return fail("S6", "Expected default geminiModel gemini-4-hydrogen, got \(defaults.geminiModel)")
            }

            UserDefaults.standard.set("integrations", forKey: "settingsTab")
            let model = EditorModel()
            let views: [(String, NSView, CGSize)] = [
                ("SettingsView", NSHostingView(rootView: SettingsView(model: model)), CGSize(width: 780, height: 620)),
                ("AIConnectionsSettingsView", NSHostingView(rootView: AIConnectionsSettingsView()), CGSize(width: 600, height: 620)),
                ("IntegrationsSettingsView", NSHostingView(rootView: IntegrationsSettingsView()), CGSize(width: 600, height: 620)),
                ("FirstLaunchOnboardingView", NSHostingView(rootView: FirstLaunchOnboardingView(model: model)), CGSize(width: 560, height: 470)),
                ("AgentChatPanel", NSHostingView(rootView: AgentChatPanel(model: model)), CGSize(width: 340, height: 680)),
            ]
            for (_, view, size) in views {
                view.frame = NSRect(origin: .zero, size: size)
                view.layoutSubtreeIfNeeded()
            }
            log("PASS [S6] gemini-4-hydrogen default, Option C 3-sub-tab Settings & Onboarding UI smoke verified")
        }

        log("ALL 6 STABILITY & ONBOARDING V2.2.1 CHECKS PASSED")
        return true
    }
}
