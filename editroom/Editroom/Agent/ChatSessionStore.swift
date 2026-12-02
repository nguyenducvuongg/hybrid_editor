import Foundation
import os

private final class LockedToolEvents: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[ChatToolEvent]>(initialState: [])

    func append(_ event: ChatToolEvent) {
        lock.withLock { $0.append(event) }
    }

    func snapshot() -> [ChatToolEvent] {
        lock.withLock { $0 }
    }
}

enum ChatSessionError: Error, LocalizedError {
    case threadNotFound(UUID)
    case busy

    var errorDescription: String? {
        switch self {
        case .threadNotFound(let id):
            return "Chat thread \(id.uuidString) not found."
        case .busy:
            return "Another chat turn is already in progress."
        }
    }
}

/// Manages per-project `ChatThread` history and executes transactional `AgentTurn` rounds (`I1`, `I2`).
@MainActor
final class ChatSessionStore: ObservableObject {
    static let shared = ChatSessionStore()

    let baseDir: URL
    let skillRegistry: SkillRegistry
    let pluginHost: PluginHost

    @Published private(set) var threads: [ChatThread] = []
    @Published private(set) var isRunning = false
    @Published private(set) var liveStatus: String?
    @Published private(set) var streamingText: String = ""
    private var activeTurnTask: Task<String, Error>?

    init(baseDir: URL? = nil, skillRegistry: SkillRegistry? = nil, pluginHost: PluginHost? = nil) {
        self.baseDir = baseDir ?? HybridStorage.subdir("Chats")
        self.skillRegistry = skillRegistry ?? .shared
        self.pluginHost = pluginHost ?? .shared
    }

    /// Returns MCP tools safe for in-app chat (hiding manual session/turn lifecycle tools already owned by `ChatSessionStore`).
    static func inAppTools(pluginTools: [[String: Any]] = []) -> [[String: Any]] {
        let filtered = MCPTools.definitions.filter { def in
            guard let name = def["name"] as? String else { return false }
            return !MCPTools.hybridLifecycleTools.contains(name)
        }
        return filtered + pluginTools
    }

    func cancelActiveTurn() {
        activeTurnTask?.cancel()
    }

    private func fileURL(for projectKey: String) -> URL {
        baseDir.appendingPathComponent("\(HybridStorage.sha256Hex16(projectKey)).threads.json")
    }

    @discardableResult
    func loadThreads(for projectKey: String) -> [ChatThread] {
        let url = fileURL(for: projectKey)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: url),
           let parsed = try? decoder.decode([ChatThread].self, from: data) {
            threads = parsed.sorted { $0.updatedAt > $1.updatedAt }
        } else {
            threads = []
        }
        return threads
    }

    @discardableResult
    func createThread(for projectKey: String, title: String = "New Chat",
                      providerId: String = AgentProviderKind.antigravity.rawValue, modelId: String = "") -> ChatThread {
        if threads.isEmpty || threads.first?.projectKey != projectKey {
            _ = loadThreads(for: projectKey)
        }
        let thread = ChatThread(projectKey: projectKey, title: title, providerId: providerId, modelId: modelId)
        threads.insert(thread, at: 0)
        try? save(thread)
        return thread
    }

    func save(_ thread: ChatThread) throws {
        var list = threads.filter { $0.projectKey == thread.projectKey }
        list.removeAll { $0.id == thread.id }
        list.insert(thread, at: 0)
        list.sort { $0.updatedAt > $1.updatedAt }
        threads = list

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(list)
        try HybridStorage.writeAtomicVerified(data, to: fileURL(for: thread.projectKey))
    }

    func thread(id: UUID) -> ChatThread? {
        threads.first { $0.id == id }
    }

    private func makeStreamHandler(onEvent: ((AgentStreamEvent) -> Void)?) -> @Sendable (AgentStreamEvent) -> Void {
        let eventBox = UnsafeSendable(onEvent)
        return { [weak self] ev in
            let store = self
            Task { @MainActor in
                if let store {
                    switch ev {
                    case .status(let msg): store.liveStatus = msg
                    case .toolStarted(let name): store.liveStatus = "Running \(name)…"
                    case .toolFinished(let name, let ok): store.liveStatus = ok ? "Done \(name)" : "Failed \(name)"
                    case .textDelta(let delta): store.streamingText += delta
                    }
                }
                eventBox.value?(ev)
            }
        }
    }

    @discardableResult
    func send(
        prompt: String,
        explicitSkills: [String] = [],
        in threadId: UUID,
        model: EditorModel,
        provider: any AgentProvider,
        modelId: String = "",
        sessionId: String = "in-app-chat",
        onEvent: ((AgentStreamEvent) -> Void)? = nil
    ) async throws -> ChatMessage {
        guard !isRunning else { throw ChatSessionError.busy }
        guard var currentThread = threads.first(where: { $0.id == threadId }) else {
            throw ChatSessionError.threadNotFound(threadId)
        }

        isRunning = true
        streamingText = ""
        liveStatus = "Preparing turn…"
        defer {
            isRunning = false
            liveStatus = nil
            streamingText = ""
            activeTurnTask = nil
        }

        let detectedSlugs = SkillRegistry.extractSlashSlugs(from: prompt)
        var allSlugs = explicitSkills.map { $0.lowercased() }
        for slug in detectedSlugs where !allSlugs.contains(slug) {
            allSlugs.append(slug)
        }

        let skillPrompt = skillRegistry.composePromptSection(explicitSlugs: allSlugs)
        let baseSystem: String
        if provider.usesExternalMCP {
            baseSystem = """
            You are Hybrid Editor's editing assistant working inside a live project timeline.
            Edit the open Hybrid Editor timeline via its `editroom` MCP tools (`get_project`, `list_media`, etc.). \
            Never touch source code files on disk. Keep explanations concise.
            """
        } else {
            baseSystem = """
            You are Hybrid Editor's editing assistant working inside a live project timeline.
            An AgentTurn is already open for this message; edit directly and always inspect with get_project / list_media before mutating. Keep explanations concise.
            """
        }
        let fullSystemPrompt = skillPrompt.isEmpty ? baseSystem : "\(baseSystem)\n\n\(skillPrompt)"

        let turnSummary = String(prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        let replyText: String
        let eventStore = LockedToolEvents()
        let streamHandler = makeStreamHandler(onEvent: onEvent)
        var turnLink: ChatTurnLink?

        if provider.usesExternalMCP {
            if !MCPServer.shared.running {
                if !MCPServer.shared.enabled { MCPServer.shared.enabled = true }
                MCPServer.shared.start()
            }
            if provider.kind == .antigravity, MCPServer.shared.isPrimaryPort {
                try? AgentConnect.shared.connectAntigravity()
            }

            let revBefore = model.revision
            let clipsBefore = Set(model.project.clips.map(\.id))
            let requestSnapshot = AgentRequest(
                thread: currentThread,
                userPrompt: prompt,
                systemPrompt: fullSystemPrompt,
                tools: [],
                modelId: modelId.isEmpty ? currentThread.modelId : modelId
            )
            let turnTask = Task {
                try await provider.runTurn(
                    requestSnapshot,
                    toolExecutor: { _, _ in
                        throw MCPToolError("External CLI providers call Hybrid Editor MCP tools directly.")
                    },
                    onEvent: streamHandler
                )
            }
            activeTurnTask = turnTask
            replyText = try await turnTask.value

            if model.revision > revBefore {
                let clipsAfter = Set(model.project.clips.map(\.id))
                let changedIds = Array(clipsBefore.symmetricDifference(clipsAfter))
                if let top = model.topUndoTurn {
                    turnLink = ChatTurnLink(
                        turnId: top.turnId,
                        summary: turnSummary.isEmpty ? top.summary : turnSummary,
                        revisionAfterCommit: model.revision,
                        affectedClipIds: top.affectedClipIds.isEmpty ? changedIds : top.affectedClipIds,
                        reverted: false
                    )
                } else {
                    turnLink = ChatTurnLink(
                        turnId: "external-\(model.revision)",
                        summary: turnSummary.isEmpty ? "External CLI edit" : turnSummary,
                        revisionAfterCommit: model.revision,
                        affectedClipIds: changedIds,
                        reverted: false
                    )
                }
            }
        } else {
            let pid = ProcessInfo.processInfo.processIdentifier
            let (_, recovered) = try model.leaseManager.acquire(sessionId: sessionId, clientPid: pid, role: .liveAgent)
            if let rec = recovered, rec.uncommittedTurnId != nil {
                _ = model.rollbackAnyActiveAgentTurn()
            }

            let turnId = "chat-\(UUID().uuidString.prefix(12))"
            try model.beginAgentTurn(turnId: turnId, summary: turnSummary.isEmpty ? "Chat edit" : turnSummary, sessionId: sessionId)
            try? model.leaseManager.setActiveTurn(sessionId: sessionId, turnId: turnId)

            var turnCommitted = false
            defer {
                if !turnCommitted {
                    _ = try? model.rollbackAgentTurn(turnId: turnId)
                    try? model.leaseManager.setActiveTurn(sessionId: sessionId, turnId: nil)
                }
                try? model.leaseManager.release(sessionId: sessionId)
            }

            // Gather standard editing MCP tools + enabled & trusted Tier A plugin tools.
            var pluginTools: [[String: Any]] = []
            for plugin in pluginHost.plugins where plugin.enabled && plugin.trustedForExecution && plugin.manifest.mcp != nil {
                if let pTools = try? await pluginHost.listPluginTools(id: plugin.id) {
                    pluginTools.append(contentsOf: pTools)
                }
            }
            let tools = Self.inAppTools(pluginTools: pluginTools)

            let requestSnapshot = AgentRequest(
                thread: currentThread,
                userPrompt: prompt,
                systemPrompt: fullSystemPrompt,
                tools: tools,
                modelId: modelId.isEmpty ? currentThread.modelId : modelId
            )

            let turnTask = Task { [weak self, weak model] in
                try await provider.runTurn(
                    requestSnapshot,
                    toolExecutor: { [weak self, weak model] toolName, args in
                        guard let self, let model else {
                            throw MCPToolError("Editor session is no longer active.")
                        }
                        if toolName.hasPrefix("plugin.") {
                            let res = try await self.pluginHost.callNamespacedTool(toolName, arguments: args)
                            eventStore.append(ChatToolEvent(toolName: toolName, summary: "plugin", succeeded: true))
                            return res
                        }
                        do {
                            let out = try await MCPTools.call(
                                toolName,
                                args,
                                model: model,
                                client: nil,
                                draft: model.activeAgentTurn?.draft,
                                sessionId: sessionId,
                                isExternal: true
                            )
                            eventStore.append(ChatToolEvent(toolName: toolName, summary: "ok", succeeded: true))
                            return out
                        } catch {
                            eventStore.append(ChatToolEvent(
                                toolName: toolName,
                                summary: SecretRedactor.redact(error.localizedDescription),
                                succeeded: false
                            ))
                            throw error
                        }
                    },
                    onEvent: streamHandler
                )
            }
            activeTurnTask = turnTask
            replyText = try await turnTask.value

            let commit = try model.commitAgentTurn(turnId: turnId)
            turnCommitted = true
            try? model.leaseManager.setActiveTurn(sessionId: sessionId, turnId: nil)

            turnLink = commit.pushedUndoStep ? ChatTurnLink(
                turnId: commit.turnId,
                summary: commit.summary,
                revisionAfterCommit: commit.revision,
                affectedClipIds: commit.affectedClipIds,
                reverted: false
            ) : nil
        }

        let userMsg = ChatMessage(role: .user, text: prompt, skillSlugs: allSlugs)
        let assistantMsg = ChatMessage(
            role: .assistant,
            text: replyText,
            skillSlugs: allSlugs,
            toolEvents: eventStore.snapshot(),
            turnLink: turnLink
        )
        currentThread.providerId = provider.id
        if !modelId.isEmpty { currentThread.modelId = modelId }
        currentThread.messages.append(userMsg)
        currentThread.messages.append(assistantMsg)
        currentThread.updatedAt = Date()
        try save(currentThread)
        return assistantMsg
    }

    @discardableResult
    func revertTurn(messageId: UUID, in threadId: UUID, on model: EditorModel) -> Bool {
        guard let tIdx = threads.firstIndex(where: { $0.id == threadId }),
              let mIdx = threads[tIdx].messages.firstIndex(where: { $0.id == messageId }),
              let link = threads[tIdx].messages[mIdx].turnLink,
              !link.reverted,
              model.topUndoTurn?.turnId == link.turnId else {
            return false
        }
        model.undo()
        threads[tIdx].messages[mIdx].turnLink?.reverted = true
        threads[tIdx].updatedAt = Date()
        try? save(threads[tIdx])
        return true
    }
}
