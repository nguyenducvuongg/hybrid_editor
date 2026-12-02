import AppKit
import SwiftUI

/// Editroom > Settings… (⌘,): keyboard shortcuts, and Magic (on or off, and the AI apps it can use).
struct SettingsView: View {
    @ObservedObject var model: EditorModel

    enum Tab: String, CaseIterable, Identifiable {
        case general = "General", shortcuts = "Shortcuts", magic = "AI & Connections"
        case skills = "Skills", plugins = "Plugins", explore = "Explore"
        case updates = "Updates"
        var id: Self { self }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .shortcuts: "keyboard"
            case .magic: "sparkles"
            case .skills: "book.closed"
            case .plugins: "puzzlepiece.extension"
            case .explore: "safari"
            case .updates: "arrow.down.circle"
            }
        }
        /// The tab's name kept in UserDefaults (`magic` stays stable for existing links/tests).
        var key: String {
            switch self {
            case .magic: "magic"
            default: rawValue.lowercased()
            }
        }
    }

    private struct SidebarGroup: Identifiable {
        let id: String
        let title: String
        let tabs: [Tab]
    }

    private static let sidebarGroups: [SidebarGroup] = [
        SidebarGroup(id: "editor", title: "Editor", tabs: [.general, .shortcuts]),
        SidebarGroup(id: "ai", title: "AI & Ecosystem", tabs: [.magic, .skills, .plugins, .explore]),
        SidebarGroup(id: "app", title: "Application", tabs: [.updates]),
    ]

    @AppStorage("settingsTab") private var tabKey = "shortcuts"
    @State private var hovered: Tab?
    /// A new theme rebuilds these views, so every colour is read again.
    @ObservedObject private var themes = ThemeStore.shared
    /// Legacy keys (`appearance`, `integrations`) map cleanly onto `General` and `AI & Connections`.
    private var tab: Tab {
        if tabKey == "appearance" { return .general }
        if tabKey == "integrations" { return .magic }
        return Tab.allCases.first { $0.key == tabKey } ?? .shortcuts
    }

    var body: some View {
        HStack(spacing: 0) {
            // macOS System Settings / Xcode-style grouped sidebar: scales cleanly beyond 8 tabs.
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Self.sidebarGroups) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.title.uppercased())
                                .font(Theme.label(9.5))
                                .kerning(1.2)
                                .foregroundStyle(Theme.textFaint)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 3)

                            ForEach(group.tabs) { item in
                                sidebarButton(item)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 14)
            }
            .frame(width: 192)
            .background(Theme.bg)

            Hairline(vertical: true)

            VStack(alignment: .leading, spacing: 0) {
                switch tab {
                case .general: GeneralSettings()
                case .shortcuts: ShortcutSettings()
                case .magic: AIConnectionsSettingsView()
                case .skills: SkillsSettingsView()
                case .plugins: PluginsSettingsView()
                case .explore: ExploreCatalogView()
                case .updates: UpdateSettings()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.panel)
        }
        .id(themes.look)
        .frame(width: 780, height: 620)
        .background(Theme.panel)
        .navigationTitle("Settings")
        .preferredColorScheme(Theme.scheme)
    }

    private func sidebarButton(_ item: Tab) -> some View {
        let selected = tab == item
        return Button { tabKey = item.key } label: {
            HStack(spacing: 9) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(selected ? Theme.accent : Theme.textDim)
                    .frame(width: 20)
                Text(item.rawValue)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.text : Theme.textDim)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(selected ? Theme.raised : (hovered == item ? Theme.hover : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(selected ? Theme.stroke : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? item : (hovered == item ? nil : hovered) }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A settings page's name, at the top of what scrolls (the tab above already says where you are).
struct PageTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(Theme.text)
            .padding(.top, 4)
            .padding(.bottom, 16)
    }
}

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(Theme.label()).kerning(1.4).foregroundStyle(Theme.textFaint)
    }
}

// MARK: General

/// The themes, each shown as a small picture of the editor in its colours; how media and times are shown;
/// and whether projects save themselves.
private struct GeneralSettings: View {
    @ObservedObject var themes = ThemeStore.shared
    @AppStorage(MediaLayout.key) private var mediaLayout = MediaLayout.thumbnails
    @AppStorage(EditorModel.autosaveKey) private var autosave = true

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 0) {
        PageTitle("General")
        VStack(alignment: .leading, spacing: 18) {
            SettingsSection("Theme") {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(AppTheme.allCases) { theme in
                        ThemeChoice(theme: theme, selected: themes.theme == theme) { themes.theme = theme }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 12)
                .padding(.bottom, 10)
            }
            SettingsSection("View") {
                SettingsRow("Media") {
                    SegmentedChoice(options: MediaLayout.allCases.map { ($0, $0.name) }, selection: $mediaLayout)
                }
                Divider().overlay(Theme.stroke)
                SettingsRow("Show time as") {
                    SegmentedChoice(options: [(TimeStyle.timecode, "00:00:05:15"), (TimeStyle.simple, "0:05.50")],
                                    selection: $themes.timeStyle, mono: true)
                }
            }
            SettingsSection("Saving") {
                SettingsRow("Auto-save", detail: autosave ? "Saved projects save themselves as you edit."
                                                          : "Projects change only when you save (⌘S).") {
                    Toggle("", isOn: $autosave)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                        .tint(Theme.accent)
                }
            }
            SettingsSection("Transcription") {
                SpeechLanguageRow()
            }
        }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        }
    }
}

/// The language what's said in clips is heard in (captions, cutting by what's said, search, AI apps): the Mac's
/// own by default, or one picked here. Languages this Mac can't hear are said, not guessed at.
private struct SpeechLanguageRow: View {
    @AppStorage(Transcripts.languageKey) private var chosen = ""
    @State private var languages: [Locale] = []
    @State private var unavailable: [String] = []

    private static func name(_ l: Locale) -> String { Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier }
    private var macLanguage: String {
        Locale.current.localizedString(forLanguageCode: Locale.current.language.languageCode?.identifier ?? "") ?? "your Mac's"
    }

    private var detail: String {
        var lines = [chosen.isEmpty ? "Automatic uses your Mac's language (\(macLanguage))." : "Captions and search hear speech in this language."]
        if !unavailable.isEmpty {
            lines.append("\(unavailable.joined(separator: ", ")) can't be transcribed on this Mac.")
        }
        return lines.joined(separator: " ")
    }

    var body: some View {
        SettingsRow("Speech language", detail: detail) {
            Picker("", selection: $chosen) {
                Text("Automatic").tag("")
                Divider()
                ForEach(languages, id: \.identifier) { l in Text(Self.name(l)).tag(l.identifier) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        }
        .task {
            let supported = await Transcripts.supportedLanguages()
            languages = supported.sorted { Self.name($0).localizedCompare(Self.name($1)) == .orderedAscending }
            // The Mac's other languages that can't be heard (Vietnamese, say), so it's clear before captions are tried.
            let codes = Set(supported.compactMap { $0.language.languageCode?.identifier })
            var seen = Set<String>()
            unavailable = Locale.preferredLanguages.compactMap { id -> String? in
                guard let code = Locale(identifier: id).language.languageCode?.identifier, !codes.contains(code), seen.insert(code).inserted else { return nil }
                return Locale.current.localizedString(forLanguageCode: code)
            }
        }
        .onChange(of: chosen) { _, _ in Transcripts.shared.languageChanged() }
    }
}

/// A small grey label over a rounded box of settings, like the inspector's section names.
struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased())
                .font(Theme.label())
                .kerning(1.5)
                .foregroundStyle(Theme.textFaint)
                .padding(.leading, 2)
            VStack(spacing: 0) { content }
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
        }
    }
}

/// One setting: its name (and a line on what it does) on the left, its control on the right.
struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let control: Control

    init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13)).foregroundStyle(Theme.text)
                if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(Theme.textDim) }
            }
            Spacer(minLength: 0)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// A segmented switch in Editroom's own greys (the system one is drawn in the system's colours).
private struct SegmentedChoice<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var mono = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, name in
                Button { selection = value } label: {
                    Text(name)
                        .font(mono ? Theme.mono(11.5) : .system(size: 12))
                        .foregroundStyle(selection == value ? Theme.text : Theme.textDim)
                        .padding(.horizontal, 11)
                        .frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(selection == value ? Theme.ink.opacity(0.16) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(0.06)))
        .fixedSize()
    }
}

private struct ThemeChoice: View {
    let theme: AppTheme
    let selected: Bool
    let pick: () -> Void
    @State private var hovering = false

    /// Auto: Light on the left, Dark on the right.
    @ViewBuilder private var preview: some View {
        if theme == .auto {
            ZStack {
                ThemePreview(palette: AppTheme.light.palette)
                ThemePreview(palette: AppTheme.dark.palette).mask(RightHalf())
            }
        } else {
            ThemePreview(palette: theme.palette)
        }
    }

    var body: some View {
        Button(action: pick) {
            VStack(spacing: 7) {
                preview
                    .frame(height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.ink.opacity(0.12), lineWidth: 1))
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Theme.accent : (hovering ? Theme.ink.opacity(0.25) : .clear), lineWidth: 2))
                Text(theme.name)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.text : Theme.textDim)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The right half of a box: Auto's Dark half.
private struct RightHalf: Shape {
    func path(in r: CGRect) -> Path {
        Path(CGRect(x: r.midX, y: r.minY, width: r.width / 2, height: r.height))
    }
}

/// The editor in miniature, in a theme's colours: Media, viewer and inspector over the timeline.
private struct ThemePreview: View {
    let palette: Palette

    private func c(_ hex: UInt32, _ a: Double = 1) -> Color { Color(hex: hex, alpha: a) }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let top = h * 0.11, split = h * 0.56
            ZStack(alignment: .topLeading) {
                c(palette.bg)
                // Title bar, with the Export pill.
                c(palette.panel).frame(width: w, height: top)
                Capsule().fill(c(palette.text)).frame(width: w * 0.12, height: top * 0.5)
                    .offset(x: w * 0.84, y: top * 0.25)
                // Media, with a few items.
                c(palette.panel).frame(width: w * 0.22, height: split - top).offset(y: top)
                ForEach(0..<3) { i in
                    RoundedRectangle(cornerRadius: 1.5).fill(c(palette.video))
                        .frame(width: w * 0.08, height: h * 0.07)
                        .offset(x: w * 0.025, y: top + h * 0.06 + CGFloat(i) * h * 0.11)
                    Capsule().fill(c(palette.textDim, 0.7)).frame(width: w * 0.08, height: 2)
                        .offset(x: w * 0.12, y: top + h * 0.085 + CGFloat(i) * h * 0.11)
                }
                // The viewer: black, in every theme.
                Color.black.frame(width: w * 0.42, height: split - top - h * 0.12)
                    .offset(x: w * 0.29, y: top + h * 0.05)
                Circle().fill(c(palette.text)).frame(width: h * 0.05, height: h * 0.05)
                    .offset(x: w * 0.5 - h * 0.025, y: split - h * 0.065)
                // Inspector.
                c(palette.panel).frame(width: w * 0.22, height: split - top).offset(x: w * 0.78, y: top)
                ForEach(0..<3) { i in
                    Capsule().fill(c(palette.ink, 0.12)).frame(width: w * 0.16, height: 2)
                        .offset(x: w * 0.81, y: top + h * 0.08 + CGFloat(i) * h * 0.09)
                }
                // Timeline: ruler, lanes and clips, and the playhead.
                c(palette.panel).frame(width: w, height: h * 0.07).offset(y: split)
                ForEach(0..<3) { i in
                    c(palette.lane).frame(width: w, height: h * 0.1).offset(y: split + h * 0.09 + CGFloat(i) * h * 0.12)
                }
                ForEach(Array([(0.04, 0.2), (0.25, 0.28), (0.54, 0.16)].enumerated()), id: \.offset) { _, clip in
                    RoundedRectangle(cornerRadius: 2).fill(c(palette.video))
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(c(palette.clipStroke)))
                        .frame(width: w * clip.1, height: h * 0.1)
                        .offset(x: w * clip.0, y: split + h * 0.09)
                    RoundedRectangle(cornerRadius: 2).fill(c(palette.audio))
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(c(palette.clipStroke)))
                        .frame(width: w * clip.1, height: h * 0.1)
                        .offset(x: w * clip.0, y: split + h * 0.21)
                }
                RoundedRectangle(cornerRadius: 2).fill(c(palette.audio))
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(c(palette.clipStroke)))
                    .frame(width: w * 0.66, height: h * 0.1)
                    .offset(x: w * 0.04, y: split + h * 0.33)
                c(palette.accent).frame(width: 1.5, height: h - split).offset(x: w * 0.36, y: split)
            }
        }
    }
}

// MARK: Shortcuts

/// Listens for the next key press while a shortcut is being changed.
@MainActor
private final class ShortcutRecorder: ObservableObject {
    @Published var note: String?
    private var monitor: Any?
    private var noteTimer: Timer?

    func start(_ action: ShortcutAction) {
        stop()
        ShortcutStore.shared.recording = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let eventBox = UnsafeSendable<NSEvent?>(e)
            return MainActor.assumeIsolated {
                guard let self, let action = ShortcutStore.shared.recording, let ev = eventBox.value else { return eventBox }
                // Escape cancels.
                if let combo = KeyCombo(event: ev) {
                    if let taken = ShortcutStore.shared.set(action, to: combo) {
                        self.show("\(combo.display) was \(taken.title)'s shortcut, so \(taken.title) no longer has it.")
                    }
                }
                self.stop()
                return UnsafeSendable<NSEvent?>(nil)
            }.value
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        ShortcutStore.shared.recording = nil
    }

    private func show(_ s: String) {
        note = s
        noteTimer?.invalidate()
        noteTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.note = nil }
        }
    }
}

private struct ShortcutSettings: View {
    @ObservedObject var keys = ShortcutStore.shared
    @StateObject private var recorder = ShortcutRecorder()
    @State private var search = ""

    /// The skimming choice under Play / Pause shows with it, and for searches about skimming.
    private var showsSkim: Bool {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return matches(.playPause) || (!q.isEmpty && ["skim", "playhead", "space"].contains { $0.hasPrefix(q) || q.hasPrefix($0) })
    }

    private func matches(_ a: ShortcutAction) -> Bool {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        return a.title.lowercased().contains(q) || keys.combos(a).contains { $0.display.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                PageTitle("Shortcuts")
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.textFaint)
                    TextField("Search shortcuts", text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.text)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
                .padding(.bottom, 16)
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(ShortcutAction.Group.allCases, id: \.self) { group in
                        let actions = ShortcutAction.allCases.filter { $0.group == group && matches($0) }
                        let skim = group == .playback && showsSkim
                        if !actions.isEmpty || skim {
                            VStack(alignment: .leading, spacing: 4) {
                                SectionLabel(text: group.rawValue).padding(.leading, 10)
                                VStack(spacing: 0) {
                                    if skim && !actions.contains(.playPause) { SkimPlayRow() }
                                    ForEach(actions) { a in
                                        ShortcutRow(action: a, keys: keys, recorder: recorder)
                                        if a == .playPause, skim { SkimPlayRow() }
                                    }
                                }
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
                            }
                        }
                    }
                }
              }
              .padding(.horizontal, 24)
              .padding(.vertical, 16)
            }

            Divider().overlay(Theme.stroke)
            HStack {
                Text(recorder.note ?? (keys.recording != nil ? "Press the new shortcut, or Esc to cancel." : "Click a shortcut to change it. Right-click for more."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(recorder.note != nil ? Theme.text : Theme.textDim)
                    .lineLimit(2)
                Spacer()
                PillButton(title: "Restore Defaults", prominent: false) {
                    recorder.stop()
                    keys.resetAll()
                }
                .disabled(keys.changed.isEmpty)
            }
            .padding(.horizontal, 24)
            .frame(height: 52)
        }
        .onDisappear { recorder.stop() }
    }
}

/// Under Play / Pause: where space plays from while skimming.
private struct SkimPlayRow: View {
    @AppStorage(EditorModel.playFromSkimmerKey) private var fromSkimmer = true

    var body: some View {
        HStack(spacing: 8) {
            Text("↳  While skimming, play from")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textDim)
            Spacer()
            SegmentedChoice(options: [(false, "Playhead"), (true, "Skimmer")], selection: $fromSkimmer)
        }
        .padding(.leading, 24)
        .padding(.trailing, 12)
        .frame(height: 34)
    }
}

private struct ShortcutRow: View {
    let action: ShortcutAction
    @ObservedObject var keys: ShortcutStore
    @ObservedObject var recorder: ShortcutRecorder
    @State private var hovering = false

    private var recording: Bool { keys.recording == action }

    var body: some View {
        HStack(spacing: 8) {
            Text(action.title)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.text)
            if keys.isChanged(action) {
                Circle().fill(Theme.accent).frame(width: 5, height: 5).help("Changed from the default")
            }
            Spacer()
            if recording {
                Text("Press keys…")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(Capsule().fill(Theme.accent.opacity(0.25)))
                    .overlay(Capsule().strokeBorder(Theme.accent.opacity(0.8)))
            } else if keys.combos(action).isEmpty {
                Text("None").font(.system(size: 11.5)).foregroundStyle(Theme.textFaint)
            } else {
                HStack(spacing: 4) {
                    ForEach(keys.combos(action), id: \.self) { KeyCap(text: $0.display) }
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink.opacity(hovering || recording ? 0.05 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { recording ? recorder.stop() : recorder.start(action) }
        .contextMenu {
            Button("Change Shortcut") { recorder.start(action) }
            Button("Remove Shortcut") { keys.clear(action) }
                .disabled(keys.combos(action).isEmpty)
            Button("Restore Default (\(action.defaults.map(\.display).joined(separator: ", ")))") { keys.reset(action) }
                .disabled(!keys.isChanged(action))
        }
    }
}

private struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 7)
            .frame(minWidth: 24, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.ink.opacity(0.1)))
    }
}

// MARK: AI & Connections (Option C: Unified 3 Sub-Tabs)

enum AIConnectionsSubTab: String, CaseIterable, Identifiable {
    case agents
    case api
    case media

    var id: String { rawValue }

    var title: String {
        switch self {
        case .agents: "Agents & MCP"
        case .api: "API & Local Models"
        case .media: "Media & Engines"
        }
    }
}

struct AIConnectionsSettingsView: View {
    var forcedSubTab: AIConnectionsSubTab? = nil

    @ObservedObject private var server = MCPServer.shared
    @ObservedObject private var connect = AgentConnect.shared
    @AppStorage("settingsTab") private var tabKey = "shortcuts"
    @AppStorage("aiConnectionsSubTab") private var subTabRaw = AIConnectionsSubTab.agents.rawValue
    @AppStorage("magicEnabled") private var magicEnabled = true
    @AppStorage("magicShowWork") private var showWork = true

    @State private var chatPrefs = ChatProviderPrefs.load()
    @State private var mcpTestResult: AgentDiagnosticResult?
    @State private var testingMCP = false

    @State private var antigravityResult: AgentDiagnosticResult?
    @State private var busyAntigravity = false
    @State private var showAntigravityGuide = false
    @State private var copiedAntigravityJSON = false
    @State private var copiedAntigravityCLI = false

    @State private var agentResults: [AgentApp: AgentDiagnosticResult] = [:]
    @State private var testingAgent: AgentApp?

    private var activeSubTab: AIConnectionsSubTab {
        if let forcedSubTab { return forcedSubTab }
        return AIConnectionsSubTab(rawValue: subTabRaw) ?? .agents
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageTitle("AI & Connections")

                // Option C horizontal sub-tab switcher
                HStack(spacing: 4) {
                    ForEach(AIConnectionsSubTab.allCases) { item in
                        let selected = activeSubTab == item
                        Button {
                            if tabKey == "integrations" { tabKey = "magic" }
                            subTabRaw = item.rawValue
                        } label: {
                            Text(item.title)
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? Theme.text : Theme.textDim)
                                .frame(maxWidth: .infinity)
                                .frame(height: 28)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? Theme.raised : .clear))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(selected ? Theme.stroke : .clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.bg))
                .padding(.bottom, 18)

                switch activeSubTab {
                case .agents:
                    agentsSubTabContent
                case .api:
                    APIModelsSettingsContent()
                case .media:
                    MediaEnginesSettingsContent()
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .onAppear {
            connect.refresh()
            if forcedSubTab == nil, tabKey == "integrations" {
                subTabRaw = AIConnectionsSubTab.media.rawValue
            }
        }
        .onChange(of: tabKey) { _, newVal in
            if newVal == "integrations" {
                subTabRaw = AIConnectionsSubTab.media.rawValue
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            connect.refresh()
        }
    }

    // MARK: Sub-tab 1 — Agents & MCP

    private var agentsSubTabContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let res = antigravityResult, res.ok {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color(hex: 0x39B54A))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(res.headline)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color(hex: 0x39B54A))
                        Text(res.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textDim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button { antigravityResult = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 10)).foregroundStyle(Theme.textFaint)
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(hex: 0x39B54A).opacity(0.11)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(hex: 0x39B54A).opacity(0.45)))
            }

            antigravityCard

            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "Các Agent MCP Khác")
                VStack(spacing: 10) {
                    ForEach([AgentApp.claude, .claudeCode, .chatgpt]) { app in
                        AgentConnectionCard(
                            app: app,
                            state: connect.states[app] ?? .ready,
                            connect: connect,
                            testing: testingAgent == app,
                            diagnostic: agentResults[app],
                            onTest: { runAgentTest(app) }
                        )
                    }
                }
                OwnAgentRow(enabled: server.enabled)
            }

            localMCPSection
            quickCutAndOnboardingSection
        }
    }

    private var antigravityCard: some View {
        let state = connect.states[.antigravity] ?? .ready
        let isLiveHandshake = server.lastVerifiedHandshake?.clientName.lowercased().contains("antigravity") == true
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Antigravity 2.0 (Trợ lý AI chính)")
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    AppBadgeIcon(app: .antigravity, nativeIcon: connect.antigravityAppURL.map { NSWorkspace.shared.icon(forFile: $0.path) })
                        .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("Antigravity 2.0")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            badgePill("PRIMARY", tint: Theme.accent)
                            if isLiveHandshake {
                                badgePill("LIVE", tint: Color(hex: 0x39B54A))
                            }
                        }
                        HStack(spacing: 10) {
                            miniLight("MCP \(MCPServer.formatPort(server.listeningPort ?? MCPServer.port))", ok: server.running)
                            miniLight("Config JSON", ok: connect.antigravityConnected)
                            miniLight("agy CLI", ok: connect.antigravityCLI != nil)
                        }
                    }
                    Spacer()

                    if busyAntigravity || state == .working {
                        ProgressView().controlSize(.small)
                    } else {
                        HStack(spacing: 6) {
                            PillButton(title: "Test kết nối", prominent: false) {
                                testAntigravityOnly()
                            }
                            if connect.antigravityConnected {
                                PillButton(title: "Disconnect", prominent: false) {
                                    antigravityResult = nil
                                    connect.disconnect(.antigravity)
                                }
                            } else {
                                PillButton(title: "Kết nối Antigravity", prominent: true) {
                                    connectAndVerifyAntigravity()
                                }
                            }
                        }
                    }
                }

                Divider().overlay(Theme.stroke)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Model `agy` CLI")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text("Để trống để dùng model mặc định của tài khoản Antigravity.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textDim)
                    }
                    Spacer()
                    TextField("Auto (default)", text: $chatPrefs.antigravityModel)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 210)
                        .onChange(of: chatPrefs.antigravityModel) { _, _ in chatPrefs.save() }
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Đường dẫn `agy` CLI")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.textDim)
                        Text(connect.antigravityCLI?.path ?? "Chưa phát hiện — vẫn dùng được qua Antigravity IDE MCP hoặc chọn thủ công.")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(connect.antigravityCLI != nil ? Theme.textFaint : Color(hex: 0xE5A93B))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    PillButton(title: "Chọn `agy`…", prominent: false) { pickAntigravityBinary() }
                    if !connect.customAntigravityCLIPath.isEmpty {
                        Button("Reset") { connect.customAntigravityCLIPath = "" }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                    }
                    if connect.antigravityCLI == nil && connect.antigravityAppURL == nil,
                       let dl = AgentApp.antigravity.download {
                        PillButton(title: "Tải Antigravity", prominent: false) { NSWorkspace.shared.open(dl) }
                    }
                }

                if let res = antigravityResult, !res.ok {
                    DiagnosticResultBox(result: res)
                } else if let res = antigravityResult, !res.checks.isEmpty {
                    DiagnosticResultBox(result: res)
                }

                DisclosureGroup("Hướng dẫn kết nối Antigravity (3 bước cho người dùng mới)", isExpanded: $showAntigravityGuide) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Cài đặt Antigravity IDE / CLI (nếu chưa có) và đăng nhập tài khoản.")
                        Text("2. Bấm \"Kết nối Antigravity\" ở trên — Hybrid Editor tự động sao lưu và ghi cấu hình chuẩn vào `~/.gemini/config/mcp_config.json` & `~/.gemini/antigravity/mcp_config.json`.")
                        Text("3. Bấm \"Test kết nối\". Khi thấy thông báo xanh \"Đã kết nối Antigravity thành công\", bạn có thể gõ lệnh ngay trong thanh Hybrid AI (⌘L) hoặc tải lại danh sách MCP trong Antigravity IDE.")
                        HStack(spacing: 8) {
                            PillButton(title: copiedAntigravityJSON ? "Đã copy JSON" : "Copy JSON MCP", prominent: false) {
                                copyAntigravityJSON()
                            }
                            PillButton(title: copiedAntigravityCLI ? "Đã copy lệnh" : "Copy `agy mcp add`", prominent: false) {
                                let cmd = "agy mcp add --type http editroom \(MCPServer.endpoint) && agy mcp enable editroom"
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(cmd, forType: .string)
                                copiedAntigravityCLI = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedAntigravityCLI = false }
                            }
                            PillButton(title: "Mở thư mục cấu hình", prominent: false) {
                                let dir = connect.antigravityConfigURL.deletingLastPathComponent()
                                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                                NSWorkspace.shared.activateFileViewerSelecting([dir])
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textDim)
                    .padding(.top, 6)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.text)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.stroke))
        }
    }

    private var localMCPSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Local MCP Server (127.0.0.1)")
            VStack(spacing: 0) {
                ToggleRow(
                    title: "Let AI apps edit in Hybrid Editor",
                    note: server.enabled
                        ? "On: connected agents live-attach on \(MCPServer.shared.localEndpoint ?? MCPServer.endpoint) and every turn maps to Undo (⌘Z)."
                        : "Off: external agents cannot connect; only local Quick Cuts on this Mac can run.",
                    isOn: $server.enabled,
                    boxed: false
                )
                Divider().overlay(Theme.stroke)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Endpoint Diagnostics").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text)
                            if server.isSecondaryInstance, let port = server.listeningPort {
                                badgePill("Secondary · \(MCPServer.formatPort(port))", tint: Color(hex: 0xE5A93B))
                            }
                        }
                        Text(mcpTestResult?.headline ?? (server.running ? "Listening at \(server.localEndpoint ?? MCPServer.endpoint)" : "MCP server stopped"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(
                                mcpTestResult.map { $0.ok ? Color(hex: 0x39B54A) : Color(hex: 0xE5735C) }
                                    ?? (server.running ? Theme.textDim : Color(hex: 0xE5A93B))
                            )
                    }
                    Spacer()
                    if testingMCP {
                        ProgressView().controlSize(.small)
                    } else {
                        PillButton(title: "Test MCP Server", prominent: false) {
                            testingMCP = true
                            Task {
                                mcpTestResult = await AgentDiagnosticsService.testLocalMCP()
                                testingMCP = false
                            }
                        }
                        .disabled(!server.enabled)
                    }
                }
                .padding(14)
            }
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.stroke))

            if let problem = server.problem, server.enabled {
                Text(problem).font(.system(size: 11.5)).foregroundStyle(Color(hex: 0xE5A93B))
            }
            if let last = server.lastVerifiedHandshake {
                HStack(spacing: 6) {
                    Circle().fill(Color(hex: 0x39B54A)).frame(width: 7, height: 7)
                    Text("Live handshake verified: \(last.clientName) (\(last.at.formatted(date: .omitted, time: .standard)))")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: 0x39B54A))
                }
            }
            TimelineView(.periodic(from: .now, by: 5)) { context in
                let active = server.clients.values.filter { context.date.timeIntervalSince($0.lastSeen) < 60 }
                if !active.isEmpty {
                    HStack(spacing: 10) {
                        Text("Working now:").font(.system(size: 11.5)).foregroundStyle(Theme.textDim)
                        ForEach(active.sorted { $0.lastSeen > $1.lastSeen }) { c in
                            HStack(spacing: 5) {
                                Circle().fill(Color(nsColor: MCPTools.color(for: c.name))).frame(width: 7, height: 7)
                                Text(c.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.text)
                            }
                        }
                    }
                }
            }
        }
    }

    private var quickCutAndOnboardingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Quick Cut & Hướng dẫn")
            VStack(spacing: 0) {
                ToggleRow(
                    title: "Enable Quick Cut (On-Device)",
                    note: "Quick Cut runs fast rule-based and Apple Intelligence edits directly on this Mac without an API key.",
                    isOn: $magicEnabled,
                    boxed: false
                )
                Divider().overlay(Theme.stroke)
                ToggleRow(
                    title: "Show AI cursor & live preview",
                    note: "Watch live edits animate onto the timeline. Off applies each turn cleanly in one step.",
                    isOn: $showWork,
                    boxed: false
                )
                .disabled(!magicEnabled)
                .opacity(magicEnabled ? 1 : 0.4)
                Divider().overlay(Theme.stroke)
                SettingsRow("Hướng dẫn thiết lập cho người dùng mới", detail: "Mở lại trình hướng dẫn 3 bước kết nối AI & bắt đầu dựng video.") {
                    PillButton(title: "Mở Hướng dẫn…", prominent: false) {
                        NotificationCenter.default.post(name: .hybridShowOnboarding, object: nil)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.stroke))
        }
    }

    // MARK: Actions

    private func connectAndVerifyAntigravity() {
        busyAntigravity = true
        antigravityResult = nil
        chatPrefs.save()
        Task {
            let res = await AgentDiagnosticsService.connectAndVerifyAntigravity(connect: connect, server: server)
            antigravityResult = res
            busyAntigravity = false
        }
    }

    private func testAntigravityOnly() {
        busyAntigravity = true
        Task {
            let res = await AgentDiagnosticsService.testAgent(.antigravity, connect: connect, server: server)
            antigravityResult = res
            busyAntigravity = false
        }
    }

    private func runAgentTest(_ app: AgentApp) {
        testingAgent = app
        Task {
            let res = await AgentDiagnosticsService.testAgent(app, connect: connect, server: server)
            agentResults[app] = res
            testingAgent = nil
        }
    }

    private func pickAntigravityBinary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = "Chọn tệp thực thi `agy` (ví dụ ~/.gemini/antigravity/bin/agy)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        connect.customAntigravityCLIPath = url.path
    }

    private func copyAntigravityJSON() {
        let endpoint = server.isPrimaryPort ? (server.localEndpoint ?? MCPServer.endpoint) : MCPServer.endpoint
        let snippet = """
        {
          "mcpServers": {
            "editroom": {
              "type": "http",
              "url": "\(endpoint)",
              "serverUrl": "\(endpoint)"
            }
          }
        }
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
        copiedAntigravityJSON = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedAntigravityJSON = false }
    }

    private func badgePill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .kerning(0.5)
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.15)))
    }

    private func miniLight(_ label: String, ok: Bool) -> some View {
        HStack(spacing: 4) {
            Circle().fill(ok ? Color(hex: 0x39B54A) : Color(hex: 0xE5A93B)).frame(width: 6, height: 6)
            Text(label).font(.system(size: 10.5)).foregroundStyle(Theme.textDim)
        }
    }
}

private struct DiagnosticResultBox: View {
    let result: AgentDiagnosticResult

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(result.headline)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(result.ok ? Color(hex: 0x39B54A) : Color(hex: 0xE5735C))
            ForEach(result.checks) { check in
                HStack(spacing: 6) {
                    Image(systemName: check.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(check.passed ? Color(hex: 0x39B54A) : Color(hex: 0xE5735C))
                    Text("\(check.title): \(check.detail)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !result.ok, let remediation = result.remediation, !remediation.isEmpty {
                Text("Gợi ý: \(remediation)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textFaint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill((result.ok ? Color(hex: 0x39B54A) : Color(hex: 0xE5735C)).opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder((result.ok ? Color(hex: 0x39B54A) : Color(hex: 0xE5735C)).opacity(0.35)))
    }
}

/// Reusable per-agent card with guided steps and end-to-end connection testing (`Claude`, `Claude Code`, `ChatGPT`).
private struct AgentConnectionCard: View {
    let app: AgentApp
    let state: AgentConnect.State
    @ObservedObject var connect: AgentConnect
    let testing: Bool
    let diagnostic: AgentDiagnosticResult?
    let onTest: () -> Void

    @State private var expandedGuide = false
    @State private var copiedCmd = false

    private var icon: NSImage? {
        switch app {
        case .claude, .claudeCode:
            guard let url = AgentConnect.appURL(AgentConnect.claudeBundleID) else { return nil }
            return NSWorkspace.shared.icon(forFile: url.path)
        case .chatgpt:
            guard let url = AgentConnect.chatgptBundleIDs.lazy.compactMap(AgentConnect.appURL).first else { return nil }
            return NSWorkspace.shared.icon(forFile: url.path)
        case .antigravity:
            return nil
        }
    }

    private var note: String {
        switch (app, state) {
        case (_, .missing): "Chưa phát hiện trên máy (bấm Hướng dẫn để cài đặt hoặc kết nối thủ công)."
        case (_, .working): "Đang thiết lập…"
        case (_, .failed(let message)): message
        case (.claude, .ready):
            connect.claudeAppOff && connect.claudeExtensionInstalled
                ? "Đang tạm ngắt kết nối với Claude Desktop."
                : "Thêm tiện ích Hybrid Editor (.mcpb) vào ứng dụng Claude Desktop."
        case (.claude, .waiting): "Hãy nhấn Install trên hộp thoại của ứng dụng Claude."
        case (.claude, .connected): "Đã kết nối. Claude Desktop có thể chỉnh sửa trực tiếp qua MCP."
        case (.chatgpt, .ready): "Thêm cấu hình `[mcp_servers.editroom]` vào ChatGPT Codex (~/.codex/config.toml)."
        case (.chatgpt, .connected): "Đã kết nối. ChatGPT Codex có thể chỉnh sửa trực tiếp qua MCP."
        case (.claudeCode, .ready): "Đăng ký Hybrid Editor MCP vào Claude Code (`claude mcp add`)."
        case (.claudeCode, .connected): "Đã kết nối. Phiên Claude Code mới có thể gọi tool Hybrid Editor."
        default: ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                AppBadgeIcon(app: app, nativeIcon: icon)
                    .frame(width: 30, height: 30)
                    .opacity(state == .missing ? 0.6 : 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(app.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(isFailed ? Color(hex: 0xE5735C) : Theme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    if testing {
                        ProgressView().controlSize(.small)
                    } else {
                        PillButton(title: "Test kết nối", prominent: false) { onTest() }
                    }
                    actionButton
                }
            }

            if let diagnostic {
                DiagnosticResultBox(result: diagnostic)
            }

            DisclosureGroup("Hướng dẫn kết nối \(app.title)", isExpanded: $expandedGuide) {
                guideContent
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textDim)
                    .padding(.top, 4)
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.textDim)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.stroke))
    }

    private var isFailed: Bool { if case .failed = state { true } else { false } }

    @ViewBuilder
    private var guideContent: some View {
        switch app {
        case .claude:
            VStack(alignment: .leading, spacing: 4) {
                Text("1. Cài ứng dụng Claude Desktop trên macOS.")
                Text("2. Bấm Connect -> bấm Install khi hộp thoại Claude Extension hiện ra.")
                Text("3. Mở cuộc trò chuyện mới trong Claude và bấm 'Test kết nối' ở trên để kiểm tra.")
            }
        case .claudeCode:
            VStack(alignment: .leading, spacing: 5) {
                Text("1. Cài Claude Code CLI (`npm install -g @anthropic-ai/claude-code`).")
                Text("2. Bấm Connect hoặc chạy trực tiếp lệnh sau trong Terminal:")
                PillButton(title: copiedCmd ? "Đã copy lệnh" : "Copy `claude mcp add`", prominent: false) {
                    let cmd = "claude mcp add --scope user --transport http editroom \(MCPServer.endpoint)"
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(cmd, forType: .string)
                    copiedCmd = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedCmd = false }
                }
            }
        case .chatgpt:
            VStack(alignment: .leading, spacing: 4) {
                Text("1. Bấm Connect để ghi `[mcp_servers.editroom]` vào `~/.codex/config.toml` (có sao lưu tự động).")
                Text("2. Khởi động lại phiên Codex / ChatGPT rồi bấm 'Test kết nối' để xác nhận stdio MCP.")
            }
        case .antigravity:
            EmptyView()
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch state {
        case .missing:
            if let url = app.download {
                PillButton(title: app == .claudeCode ? "Hướng dẫn cài" : "Tải \(app.title)", prominent: false) { NSWorkspace.shared.open(url) }
            }
        case .working:
            ProgressView().controlSize(.small).frame(width: 52)
        case .waiting:
            HStack(spacing: 6) {
                PillButton(title: "Cancel", prominent: false) { connect.cancelWaiting() }
                PillButton(title: "Open Again", prominent: false) { connect.reopenClaude() }
            }
        case .connected:
            PillButton(title: "Disconnect", prominent: false) { connect.disconnect(app) }
        case .ready:
            PillButton(title: "Connect", prominent: true) {
                if !MCPServer.shared.enabled { MCPServer.shared.enabled = true }
                connect.connect(app)
            }
        case .failed:
            PillButton(title: "Try Again", prominent: true) { connect.connect(app) }
        }
    }
}

/// For AI apps without a Connect button: copyable prompt and raw HTTP JSON config.
private struct OwnAgentRow: View {
    let enabled: Bool
    @State private var copiedPrompt = false
    @State private var copiedJSON = false

    private var prompt: String {
        let launcher = Bundle.main.executablePath ?? "/Applications/Hybrid Editor.app/Contents/MacOS/Hybrid Editor"
        return """
        Connect to Hybrid Editor, the video editor on my Mac, and edit only through its MCP tools (never screenshots or clicks). \
        Its MCP server runs as the command "\(launcher)" with the argument --mcp (stdio; it opens Hybrid Editor when needed), \
        or at \(MCPServer.endpoint) (Streamable HTTP) while Hybrid Editor is open. Add it to your MCP settings as "editroom" \
        (or use the entry if it's already there). Then call get_project and list_media, wrap multi-step edits with begin_agent_turn/commit_agent_turn, and follow Hybrid Editor instructions.
        """
    }

    private var jsonConfig: String {
        """
        {
          "mcpServers": {
            "editroom": {
              "type": "http",
              "url": "\(MCPServer.endpoint)"
            }
          }
        }
        """
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Ứng dụng AI / MCP khác (Cursor, Windsurf, Zed…)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text("Copy prompt tự nối hoặc dán cấu hình HTTP MCP vào trình chỉnh sửa AI bất kỳ.")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            HStack(spacing: 6) {
                PillButton(title: copiedJSON ? "Copied JSON" : "Copy JSON", prominent: false) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(jsonConfig, forType: .string)
                    copiedJSON = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedJSON = false }
                }
                PillButton(title: copiedPrompt ? "Copied Prompt" : "Copy Prompt", prominent: false) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(prompt, forType: .string)
                    copiedPrompt = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedPrompt = false }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.stroke))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}

private struct ToggleRow: View {
    let title: String
    let note: String
    @Binding var isOn: Bool
    /// In its own box; false when it shares one with other rows.
    var boxed = true

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                // Small, like the rest of Editroom's controls (the standard switch looks oversized here).
                .controlSize(.small)
                .tint(Theme.accent)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(boxed ? Theme.field : .clear))
    }
}

/// Crisp brand icon badge for AI apps (uses macOS app bundle icon when installed, or a styled SF Symbol squircle).
private struct AppBadgeIcon: View {
    let app: AgentApp
    let nativeIcon: NSImage?

    var body: some View {
        if let nativeIcon {
            Image(nsImage: nativeIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(backgroundStyle)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Theme.ink.opacity(0.12))
                )
                .overlay(
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(foregroundColor)
                )
        }
    }

    private var backgroundStyle: AnyShapeStyle {
        switch app {
        case .antigravity:
            return AnyShapeStyle(LinearGradient(
                colors: [Color(hex: 0x26294A), Color(hex: 0x161824)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ))
        case .claude, .claudeCode:
            return AnyShapeStyle(Color(hex: 0xD97757))
        case .chatgpt:
            return AnyShapeStyle(Color(hex: 0x2B2D33))
        }
    }

    private var symbol: String {
        switch app {
        case .antigravity: "sparkles"
        case .claude: "asterisk"
        case .claudeCode: "terminal"
        case .chatgpt: "circle.dashed"
        }
    }

    private var foregroundColor: Color {
        switch app {
        case .antigravity: Theme.accent
        case .claude, .claudeCode, .chatgpt: .white
        }
    }
}

// MARK: Updates

/// Which version this is, and checking for new ones (Updates).
private struct UpdateSettings: View {
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development" }
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—" }
    @ObservedObject private var updates = Updates.shared
    private var checked: String {
        guard let d = updates.lastCheck else { return "Never" }
        return d.formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            PageTitle("Updates")
            VStack(alignment: .leading, spacing: 16) {
                Card(title: "Software Update") {
                    VStack(alignment: .leading, spacing: 12) {
                        Row(name: "Installed version", value: "\(version) (\(build))")
                        Row(name: "Last checked", value: checked)
                        Divider().overlay(Theme.stroke)
                        Toggle("Check for updates automatically", isOn: Binding(get: { updates.automatic }, set: { updates.automatic = $0 }))
                            .toggleStyle(.checkbox)
                            // The grey it's always had: the accent is lighter on Light, for alerts' main buttons.
                            .tint(Color(red: 0.557, green: 0.557, blue: 0.541))
                            .font(.system(size: 12))
                            .disabled(!updates.running)
                        PillButton(title: "Check for Updates…", prominent: false) { updates.check() }
                            .disabled(!updates.canCheck)
                        if !updates.running {
                            Text("This build doesn't check for updates.")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textFaint)
                        }
                    }
                }
                Card(title: "Release Notes") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Each update lists what's new before you install it. Every version's notes are on GitHub.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textDim)
                            .fixedSize(horizontal: false, vertical: true)
                        PillButton(title: "View GitHub Releases", prominent: false) {
                            NSWorkspace.shared.open(URL(string: "https://github.com/nguyenducvuongg/hybrid_editor/releases")!)
                        }
                    }
                }
            }
          }
          .padding(.horizontal, 24)
          .padding(.vertical, 16)
        }
    }

    private struct Card<Content: View>: View {
        let title: String
        @ViewBuilder let content: Content
        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.field))
        }
    }

    private struct Row: View {
        let name: String
        let value: String
        var body: some View {
            HStack(spacing: 8) {
                Text(name).foregroundStyle(Theme.textDim)
                Text(value).foregroundStyle(Theme.text).textSelection(.enabled)
            }
            .font(.system(size: 12.5))
        }
    }
}
