import SwiftUI
import AppKit

struct ContentView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var layout = PanelLayout.shared
    @State private var dropTargeted = false
    /// While Magic works the editor is locked: nothing under the mouse reacts (hover, scrubbing).
    @ObservedObject private var magic = MagicState.shared
    private var locked: Bool { magic.stage != nil }
    @Environment(\.openSettings) private var openSettings
    /// A new theme rebuilds the editor's views, so every colour is read again.
    @ObservedObject private var themes = ThemeStore.shared
    @ObservedObject private var server = MCPServer.shared
    @AppStorage("completedFirstLaunchOnboardingV221") private var completedOnboarding = false
    @State private var showOnboarding = false
    @State private var connectionToast: (headline: String, detail: String)?
    @State private var shownHandshakeAt: Date?
    @ObservedObject private var genQueue = GenerativeQueueStore.shared

    var body: some View {
        GeometryReader { geo in
            let frame = geo.frame(in: .global)
            let widths = layout.resolvedWidths(for: geo.size.width)
            let editorWidth = max(320, geo.size.width - (layout.showAgentChat ? widths.chat + 1 : 0))
            let maxTimelineHeight = max(170, geo.size.height - 240)
            let resolvedTimelineHeight = min(layout.timelineHeight, maxTimelineHeight)

            if model.viewerOnly {
                PreviewView(model: model)
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            if layout.showLibrary {
                                LibraryView(model: model, media: model.media)
                                    .frame(width: widths.library)
                                    // `--library-width N` (testing): the Media panel that wide.
                                    .onAppear {
                                        let args = CommandLine.arguments
                                        if let k = args.firstIndex(of: "--library-width"), args.count > k + 1, let w = Double(args[k + 1]) {
                                            layout.libraryWidth = min(440, max(190, w))
                                        }
                                    }
                                    .background(MagicAnchor(key: "library"))
                                Splitter(vertical: true) { x in
                                    let maxLib = max(190, min(440, editorWidth - 380 - (layout.showInspector ? widths.inspector : 0)))
                                    layout.libraryWidth = min(maxLib, max(190, x - frame.minX))
                                }
                            }

                            PreviewView(model: model)
                                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)

                            if layout.showInspector {
                                Splitter(vertical: true) { x in
                                    let rightEdge = layout.showAgentChat ? (frame.maxX - widths.chat - 1) : frame.maxX
                                    let maxInsp = max(250, min(380, editorWidth - 380 - (layout.showLibrary ? widths.library : 0)))
                                    layout.inspectorWidth = min(maxInsp, max(250, rightEdge - x))
                                }
                                InspectorView(model: model)
                                    .frame(width: widths.inspector)
                                    .background(MagicAnchor(key: "inspector"))
                            }
                        }
                        .allowsHitTesting(!locked)

                        Splitter(vertical: false) { y in
                            layout.timelineHeight = min(max(200, geo.size.height - 240), max(170, frame.maxY - y))
                        }
                        TimelinePanel(model: model)
                            .frame(height: resolvedTimelineHeight)
                            .allowsHitTesting(!locked)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if layout.showAgentChat {
                        Splitter(vertical: true) { x in
                            let maxChat = max(300, min(520, geo.size.width - 520))
                            layout.agentChatWidth = min(maxChat, max(300, frame.maxX - x))
                        }
                        AgentChatPanel(model: model)
                            .frame(width: widths.chat)
                            .frame(maxHeight: .infinity)
                    }
                }
                .animation(.easeOut(duration: 0.16), value: layout.showLibrary)
                .animation(.easeOut(duration: 0.16), value: layout.showInspector)
                .animation(.easeOut(duration: 0.16), value: layout.showAgentChat)
                // A Media item being scrubbed when Magic starts lets the viewer go back.
                .onChange(of: locked) { _, now in if now { model.sourcePreview.clear() } }
                // A hairline under the title bar.
                .overlay(alignment: .top) { Hairline(solid: true) }
            }
        }
        .id(themes.look)
        .background(Theme.bg)
        // Files dropped anywhere the timeline or library doesn't handle them are imported.
        // It lights up the Media panel, where they go, rather than the whole window.
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            loadURLs(providers) { model.handleOpen($0) }
            return true
        }
        .onChange(of: dropTargeted) { _, on in model.importDropHover = on }
        // Files from other apps are caught here first, so they vanish into Media as they're dropped
        // (the drop above stays as a fallback).
        .overlay { WindowDropCatcher(model: model) }
        .preferredColorScheme(Theme.scheme)
        .sheet(isPresented: $model.showExport) {
            ExportSheet(model: model)
        }
        // "Manage AI Agents" (and `--show-agents`): Settings, on its Magic tab.
        .onChange(of: model.showAgents) { _, show in
            guard show else { return }
            // (`--settings-tab shortcuts|magic|updates`, testing: that tab instead.)
            let args = CommandLine.arguments
            let requested = args.firstIndex(of: "--settings-tab").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "magic"
            let tab = requested == "agents" ? "magic" : requested
            UserDefaults.standard.set(tab, forKey: "settingsTab")
            if requested == "agents" {
                UserDefaults.standard.set("agents", forKey: "aiConnectionsSubTab")
            }
            openSettings()
            model.showAgents = false
        }
        .sheet(isPresented: $showOnboarding) {
            FirstLaunchOnboardingView(model: model)
        }
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 8) {
                if let toast = connectionToast {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color(hex: 0x39B54A))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(toast.headline)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Text(toast.detail)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textDim)
                                .lineLimit(2)
                        }
                        Button { connectionToast = nil } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.textFaint)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    .frame(maxWidth: 340, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.panel))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color(hex: 0x39B54A).opacity(0.6)))
                    .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if let arrival = genQueue.activeToast {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(arrival.headline)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Text(arrival.detail)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textDim)
                                .lineLimit(2)
                            if model.project.asset(arrival.assetID) != nil {
                                PillButton(title: "Chèn tại Playhead", prominent: true) {
                                    model.addAtPlayhead(.asset(arrival.assetID))
                                    genQueue.dismissToast()
                                }
                            }
                        }
                        Button { genQueue.dismissToast() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.textFaint)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    .frame(maxWidth: 340, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.panel))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.accent.opacity(0.55)))
                    .shadow(color: .black.opacity(0.28), radius: 12, y: 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.top, 14)
            .padding(.trailing, 16)
        }
        .alert("Import", isPresented: Binding(get: { model.importError != nil }, set: { if !$0 { model.importError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.importError ?? "")
        }
        .onAppear {
            KeyCommands.install()
            AppDelegate.shared?.model = model
            let runningCLI = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
            if !runningCLI && !completedOnboarding {
                showOnboarding = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hybridShowOnboarding)) { _ in
            showOnboarding = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .hybridAgentConnectedSuccess)) { note in
            let headline = (note.userInfo?["headline"] as? String) ?? "Đã kết nối Antigravity thành công!"
            let detail = (note.userInfo?["detail"] as? String) ?? "Local MCP đã sẵn sàng."
            presentConnectionToast(headline: headline, detail: detail)
        }
        .onChange(of: server.lastVerifiedHandshake?.at) { _, at in
            guard let at, shownHandshakeAt != at,
                  let last = server.lastVerifiedHandshake,
                  last.clientName.lowercased().contains("antigravity") else { return }
            shownHandshakeAt = at
            presentConnectionToast(
                headline: "Đã kết nối \(last.clientName) thành công!",
                detail: "Ứng dụng \(last.clientName) đã bắt tay live qua Local MCP."
            )
        }
    }

    private func presentConnectionToast(headline: String, detail: String) {
        withAnimation(.easeOut(duration: 0.2)) {
            connectionToast = (headline, detail)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
            withAnimation(.easeOut(duration: 0.2)) {
                if connectionToast?.headline == headline {
                    connectionToast = nil
                }
            }
        }
    }
}

/// The window: the tab in front's editor under a title bar of tabs. A new tab in front builds the
/// editor again for its project; the title bar stays.
struct WindowRoot: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var themes = ThemeStore.shared
    @ObservedObject private var server = MCPServer.shared
    @AppStorage("completedFirstLaunchOnboardingV221") private var completedOnboarding = false
    @State private var showOnboarding = false
    @State private var connectionToast: (headline: String, detail: String)?
    @State private var shownHandshakeAt: Date?
    @ObservedObject private var genQueue = GenerativeQueueStore.shared
    @ObservedObject private var layout = PanelLayout.shared
    @State private var width: CGFloat = 1480

    var body: some View {
        let model = workspace.active
        ContentView(model: model)
            .id(ObjectIdentifier(model))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            // The title bar in the panel black, not macOS's lighter default.
            .toolbarBackground(Theme.panel, for: .windowToolbar)
            .toolbarBackground(.visible, for: .windowToolbar)
            .toolbar {
                // One item across the title bar from the traffic lights: tabs, workspace pane toggles, Hybrid AI, Export.
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 0) {
                        TabStrip(workspace: workspace)
                            .padding(.trailing, 10)
                        GenerationQueuePill(model: model)
                        ExportProgressPill(queue: model.exports)
                        HStack(spacing: 2) {
                            IconButton(symbol: "sidebar.left", active: layout.showLibrary, size: 26, help: "Toggle Library (⌘1)") {
                                layout.showLibrary.toggle()
                            }
                            IconButton(symbol: "sidebar.right", active: layout.showInspector, size: 26, help: "Toggle Inspector (⌘2)") {
                                layout.showInspector.toggle()
                            }
                        }
                        .padding(.trailing, 6)
                        AIAssistantToolbarButton(model: model, windowWidth: width)
                            .padding(.trailing, 8)
                        PillButton(title: "Export", prominent: true) { model.showExport = true }
                            .help("Export (\(ShortcutStore.shared.combos(.export).first?.display ?? "⌘E"))")
                    }
                    .frame(width: max(560, width - 96))
                    .id(themes.look)
                }
                .withoutGlass()
            }
    }
}

private struct AIAssistantToolbarButton: View {
    @ObservedObject var model: EditorModel
    var windowWidth: CGFloat = 1480
    @ObservedObject private var layout = PanelLayout.shared
    @ObservedObject private var chatStore = ChatSessionStore.shared
    @ObservedObject private var state = MagicState.shared
    @ObservedObject private var ai = MagicAgent.shared
    @ObservedObject private var connections = AgentConnect.shared
    @ObservedObject private var server = MCPServer.shared
    @State private var hovering = false

    private var working: Bool {
        chatStore.isRunning || ai.running || state.busy || state.stage != nil
    }

    private var liveActivityText: String? {
        if chatStore.isRunning { return chatStore.liveStatus ?? "Antigravity editing…" }
        if ai.running {
            if let stage = state.stage {
                if stage != "Editing", let doing = state.activity { return doing.prefix(1).uppercased() + doing.dropFirst() }
                return stage
            }
            return ai.status
        }
        return state.status ?? state.stage
    }

    private var antigravityReady: Bool {
        server.running && connections.antigravityConnected
    }

    var body: some View {
        HStack(spacing: 8) {
            if windowWidth >= 1180, let status = liveActivityText, !status.isEmpty {
                Text(status.count > 30 ? String(status.prefix(29)) + "…" : status)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textDim)
                    .lineLimit(1)
                    .fixedSize()
                    .transition(.opacity)
            }

            Button {
                if working && hovering {
                    if chatStore.isRunning { chatStore.cancelActiveTurn() }
                    MagicShow.stopAll()
                } else {
                    layout.toggleAgentChat(windowWidth: windowWidth)
                }
            } label: {
                HStack(spacing: 6) {
                    if working {
                        if hovering {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                        } else {
                            ProgressView().controlSize(.small).scaleEffect(0.55).frame(width: 12, height: 12)
                        }
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(layout.showAgentChat ? Theme.accent : Theme.text)
                    }
                    Text(working && hovering ? "Stop" : "Hybrid AI")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    if !working {
                        Circle()
                            .fill(antigravityReady ? Color(hex: 0x39B54A) : Color(hex: 0xE5A93B))
                            .frame(width: 6, height: 6)
                    }
                }
                .padding(.horizontal, 11)
                .frame(height: 26)
                .fixedSize()
                .background(Capsule().fill(Theme.ink.opacity(layout.showAgentChat ? 0.16 : hovering ? 0.12 : 0.08)))
                .overlay(Capsule().strokeBorder(layout.showAgentChat ? Theme.accent.opacity(0.6) : Theme.ink.opacity(0.06)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .background(MagicAnchor(key: "magicButton"))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onAppear { connections.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                connections.refresh()
            }
            .help(working ? "Hover to stop active AI task, or click to toggle Hybrid AI (⌘L)"
                  : "Hybrid AI & Antigravity 2.0 Studio (⌘L)")
            .popover(item: $ai.note, arrowEdge: .bottom) { note in
                MagicNoteView(note: note, model: model) { ai.note = nil }
                    .presentationBackground(Theme.panel)
            }
        }
        .fixedSize()
    }
}

/// Bare-key shortcuts (space, V, C, arrows…) that should work anywhere except while typing.
@MainActor
enum KeyCommands {
    private static var installed = false
    /// The editor window, where the bare-key shortcuts work.
    private static weak var editor: NSWindow?

    static func install() {
        guard !installed else { return }
        installed = true
        // Hand the Dock the icon directly rather than relying on its cache of this bundle path.
        if let icon = NSImage(named: "AppIcon") { NSApp.applicationIconImage = icon }
        DispatchQueue.main.async {
            for window in NSApp.windows where window.canBecomeMain {
                window.backgroundColor = Theme.NS.panel
                window.titlebarAppearsTransparent = true
            }
            ThemeStore.shared.apply()
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let eventBox = UnsafeSendable<NSEvent?>(event)
            return MainActor.assumeIsolated {
                guard let ev = eventBox.value else { return eventBox }
                return handle(ev, Workspace.shared.active) ? UnsafeSendable<NSEvent?>(nil) : eventBox
            }.value
        }
    }

    private static func handle(_ e: NSEvent, _ model: EditorModel) -> Bool {
        guard let window = NSApp.keyWindow else { return false }
        let keys = ShortcutStore.shared
        // Settings is recording a shortcut: the key is for it.
        if keys.recording != nil { return false }
        // While the magic show runs, keys are handled by the show (any key skips to the end).
        if MagicShow.isRunning { return false }
        let combo = KeyCombo(event: e)
        if let responder = window.firstResponder, responder is NSText {
            // Plain keys that are also menu shortcuts (S, R, K, ⌫…) would be taken by the menu before the
            // text field sees them, so hand them straight to the window to be typed.
            if let combo, keys.isTypedMenuKey(combo) {
                window.sendEvent(e)
                return true
            }
            return false
        }
        // Only the editor window gets these; sheets, panels and Settings keep their keys. It's remembered from
        // the timeline, which the full-screen viewer takes out of the window.
        if let w = TimelineCanvas.current?.window { editor = w }
        guard editor === window, window.attachedSheet == nil, window.sheetParent == nil,
              !(window is NSPanel) else { return false }

        if e.keyCode == 53, e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if model.viewerOnly { model.toggleViewerFullScreen(); return true }
            model.selection = []
            model.mediaSelection = []
            model.folderSelection = []
            model.incomingSelection = []
            model.tool = .move
            return true
        }
        guard let combo, let action = keys.action(for: combo) else { return false }
        // ⌘ shortcuts of menu items go to the menu, so it flashes.
        if action.inMenu, combo.command { return false }
        perform(action, model)
        return true
    }

    static func perform(_ a: ShortcutAction, _ model: EditorModel) {
        switch a {
        case .new: model.newProject()
        case .open: model.openProject()
        case .save: model.save()
        case .saveAs: model.saveAs()
        case .importMedia: model.showImportPanel()
        case .export: model.showExport = true
        case .newTab: Workspace.shared.newTab()
        case .closeTab: Workspace.shared.closeActive()
        case .previousTab: Workspace.shared.selectPrevious()
        case .nextTab: Workspace.shared.selectNext()
        case .undo: model.undo()
        case .redo: model.redo()
        case .playPause: model.togglePlay()
        case .stepBack: model.step(frames: -1)
        case .stepForward: model.step(frames: 1)
        case .previousEdit: model.jumpToEdit(forward: false)
        case .nextEdit: model.jumpToEdit(forward: true)
        case .goToStart: model.seek(to: 0)
        case .goToEnd: model.seek(to: model.project.duration)
        case .loop: model.loop.toggle()
        case .fullScreenViewer: model.toggleViewerFullScreen()
        case .selectTool: model.tool = .move
        case .cutTool: model.tool = .cut
        case .split: model.splitAtPlayhead()
        case .addDissolve: model.addTransitionAtPlayhead()
        case .detachAudio: model.detachAudio()
        case .duplicate: model.duplicateSelection()
        case .freezeFrame: model.freezeFrame()
        case .reverse: model.reverseSelection()
        case .toggleClipLock: model.toggleLockSelection()
        case .copyGrade: model.copyGrade()
        case .pasteGrade: model.pasteGrade()
        case .delete: model.deleteSelected()
        case .rippleDelete: model.deleteSelected(ripple: true)
        case .rippleTrimStart: model.rippleTrim(head: true)
        case .rippleTrimEnd: model.rippleTrim(head: false)
        case .revealInMedia: model.revealInMedia()
        case .addText: model.addAtPlayhead(.text)
        case .addMarker: model.addMarker()
        case .setIn: model.setInPoint()
        case .setOut: model.setOutPoint()
        case .clearInOut: model.clearRange()
        case .zoomIn: model.zoom(by: 1.4)
        case .zoomOut: model.zoom(by: 1 / 1.4)
        case .zoomToFit: model.zoomToFit()
        case .snapping: model.snapping.toggle()
        case .sticky: model.sticky.toggle()
        case .skimming: model.skimming.toggle()
        case .audioScrubbing: model.audioScrub.toggle()
        }
    }
}

extension ToolbarContent {
    /// Opts a toolbar item out of the system's shared glass background where that exists.
    @ToolbarContentBuilder
    func withoutGlass() -> some ToolbarContent {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
