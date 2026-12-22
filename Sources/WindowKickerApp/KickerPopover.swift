import AppKit
import SwiftUI
import WindowKickerCore

// Standalone Command Line Tools include SwiftUI.State but may omit the
// newer identically named macro plugin. Select the macOS 15 property wrapper.
typealias ViewState<Value> = SwiftUI.State<Value>

enum KickerPage: String {
    case home = "Window Kicker"
    case preview = "Kickoff Preview"
    case activity = "Activity"
    case settings = "Settings"
}

/// All destinations live in the same menu extra. Opening a page is a read-only
/// operation. The scheduler belongs to the app and outlives this view.
struct KickerPopover: View {
    let engine: WindowEngine
    let model: AppModel
    @ViewState private var path: [KickerPage]
    @ViewState private var expanded: Bool
    @ViewState private var refreshing = false
    @ViewState private var refreshed = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(engine: WindowEngine, model: AppModel, page: KickerPage = .home, expanded: Bool = false) {
        self.engine = engine
        self.model = model
        _path = State(initialValue: page == .home ? [] : [page])
        _expanded = State(initialValue: expanded)
    }

    private var page: KickerPage { path.last ?? .home }

    private var maximumBodyHeight: CGFloat {
        let visible = NSScreen.main?.visibleFrame.height ?? 820
        return min(page == .activity ? 420 : 680, max(180, visible - 160))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content }.frame(height: maximumBodyHeight)
            }
            .frame(maxHeight: maximumBodyHeight)
            .fixedSize(horizontal: false, vertical: true)
            .id(page)
            Divider()
            footer
        }
        .font(.system(size: 13))
        .tint(Color.accentColor)
        .frame(width: 392)
        .background {
            if reduceTransparency { Color(nsColor: .windowBackgroundColor) }
            else { Rectangle().fill(.regularMaterial) }
        }
        .onChange(of: page) { _, route in
            if route == .settings { model.rescan(); model.login.refresh() }
        }
        .onChange(of: engine.isSubscribed(.antigravity)) { _, on in
            if !on { expanded = false }
        }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .home, .preview:
            VStack(alignment: .leading, spacing: 0) {
                if engine.storageFailure {
                    warning("Couldn’t save changes. Checks have stopped. Check Application Support and restart Window Kicker.")
                } else if engine.legacyConflict {
                    warning("An older Window Kicker job is installed. Automatic and manual kickoffs are blocked until it’s retired.")
                }
                if page == .preview {
                    Text(previewExplanation)
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 12)
                    Divider()
                }
                ForEach(ProviderSource.allCases, id: \.self) { source in
                    if source != .codex { Divider() }
                    SubscriptionRow(source: source, engine: engine, preview: page == .preview,
                                    expanded: $expanded)
                }
            }
            .padding(.horizontal, 16)
        case .settings:
            SettingsView(engine: engine, model: model)
        case .activity:
            ActivityView(engine: engine)
        }
    }

    private var previewExplanation: String {
        if engine.state.paused {
            return "Viewing this page sends no prompts. Kickoffs are paused. Resume All starts a fresh grace period."
        }
        let minutes = engine.state.graceMinutes
        if minutes == 0 {
            return "Viewing this page sends no prompts. With no grace period, verified unused windows start at the next scheduled check."
        }
        return "Viewing this sends no prompts. Timers keep running. Using a window during the \(minutes)-minute grace period cancels its kickoff. Kick Off Now skips the wait once."
    }

    private func warning(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 10)
            Divider()
        }
    }

    @ViewBuilder private var header: some View {
        if page == .home {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(page.rawValue).font(.system(size: 15, weight: .semibold))
                    Text(status).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                sampleMenu
                Button {
                    engine.setPaused(!engine.state.paused)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: engine.state.paused ? "play.fill" : "pause.fill").font(.system(size: 9))
                        Text(engine.state.paused ? "Resume All" : "Pause All")
                    }
                }
                .buttonStyle(PillStyle())
                .disabled(engine.storageFailure || (!engine.state.paused && engine.subscriptions.isEmpty))
                .help("Pause all kickoffs while continuing usage checks for subscriptions that are on.")
            }
            .padding(.horizontal, 16).frame(minHeight: 64)
        } else {
            ZStack {
                Text(page.rawValue).font(.system(size: 15, weight: .semibold))
                HStack {
                    Button { _ = path.popLast() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                            Text("Back")
                        }
                    }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction)
                    Spacer()
                    sampleMenu
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 48)
        }
    }

    private var status: String {
        if engine.storageFailure { return "Checks stopped" }
        if engine.state.paused { return "All kickoffs paused" }
        if engine.health == .warning || engine.legacyConflict { return "Needs attention" }
        if !engine.checks.isEmpty || refreshing { return "Checking usage…" }
        if refreshed { return "Up to date" }
        switch engine.subscriptions.count {
        case 0: return "All subscriptions off"
        case 1: return "1 subscription on"
        default: return "\(engine.subscriptions.count) subscriptions on"
        }
    }

    @ViewBuilder private var sampleMenu: some View {
        if let session = model.demoSession {
            Menu {
                Picker("Sample data", selection: Binding(get: { model.scenario }, set: { model.select($0) })) {
                    ForEach(DemoScenario.allCases, id: \.self) { scenario in
                        Text(scenario.rawValue).tag(scenario)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button("Skip to Next Change") {
                    Task { await session.skipToNextChange(includeOtherModels: expanded && page == .home) }
                }
                .disabled(session.nextChange(includeOtherModels: expanded && page == .home) == nil)
                Button("Reset Demo Data") { model.select(.normal) }
            } label: {
                HStack(spacing: 5) {
                    Text("Sample data")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .pill()
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .fixedSize()
            .help("All accounts, kickoffs and settings in this demo are simulated.")
        }
    }

    private var footer: some View {
        HStack(spacing: 16) {
            if page == .settings {
                if model.demo {
                    Button("Reset Demo Data") { model.select(.normal) }.buttonStyle(PillStyle())
                } else {
                    Button("Show Data Folder") { NSWorkspace.shared.open(StateStore.directory) }
                        .buttonStyle(PillStyle())
                }
                Spacer()
                Button(action: refresh) {
                    Label(refreshed ? "Checked" : "Check Connections", systemImage: refreshSymbol)
                }
                .buttonStyle(PillStyle()).disabled(busy)
                .help("Look for tools on this Mac and refresh subscriptions that are on.")
            } else {
                if page == .home {
                    Button(action: refresh) {
                        Image(systemName: refreshSymbol).frame(width: 16, height: 22)
                    }
                    .disabled(busy || (engine.subscriptions.isEmpty && !engine.legacyConflict))
                    .accessibilityLabel("Refresh").help("Refresh usage without sending prompts")
                    .keyboardShortcut("r")
                    Button("Kickoff Preview") { path.append(.preview) }
                }
                if page != .activity {
                    Button("Activity") { path.append(.activity) }
                } else {
                    let count = engine.state.activity.count
                    Text(count == 1 ? "1 event" : "\(count) events")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { path.append(.settings) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "gearshape")
                        Text("Settings")
                    }
                }.keyboardShortcut(",")
                Button("Quit") { model.quit() }.keyboardShortcut("q")
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12.5))
        .padding(.horizontal, 16)
        .frame(minHeight: page == .settings ? 48 : 43)
    }

    private var busy: Bool { refreshing || !engine.checks.isEmpty || engine.storageFailure }
    private var refreshSymbol: String { refreshed ? "checkmark" : "arrow.clockwise" }

    private func refresh() {
        guard !busy else { return }
        refreshing = true
        Task {
            model.rescan()
            model.login.refresh()
            await engine.check(.refresh)
            refreshing = false
            guard engine.health != .warning else { return }
            refreshed = true
            try? await Task.sleep(for: .seconds(1.6))
            refreshed = false
        }
    }
}

/// Keep the selected state visible when the menu panel is nonactivating.
/// The accessibility representation preserves macOS switch actions and labels.
struct KickerSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Capsule()
                .fill(configuration.isOn ? Color.accentColor : Color.primary.opacity(0.15))
                .overlay(Capsule().strokeBorder(.primary.opacity(0.07), lineWidth: 0.8))
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 14, height: 14)
                        .shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                        .padding(.horizontal, 2)
                }
                .frame(width: 31, height: 18)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: configuration.isOn)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(configuration).toggleStyle(.switch)
        }
    }
}

struct PillStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.pill()
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.48)
    }
}

private extension View {
    func pill() -> some View {
        font(.system(size: 12, weight: .medium)).fixedSize()
            .padding(.horizontal, 10).frame(height: 26)
            .background(.background.opacity(0.68), in: Capsule())
            .overlay(Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.7))
            .contentShape(Capsule())
    }
}
