import AppKit
import ServiceManagement
import SwiftUI
import WindowKickerCore

struct SettingsView: View {
    let engine: WindowEngine
    let model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Open at Login", isOn: Binding(
                    get: { model.login.requested },
                    set: model.login.setEnabled))
                    .disabled(model.demo)
                if model.login.status == .requiresApproval || model.login.error != nil {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(model.login.error ?? "Approve Window Kicker in System Settings to open it at login.")
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                LabeledContent("Grace period") {
                    HStack(spacing: 10) {
                        Slider(value: Binding(get: { model.grace }, set: { model.grace = $0.rounded() }), in: 0...60) { editing in
                            model.draggingGrace = editing
                            if !editing { engine.setGraceMinutes(Int(model.grace)) }
                        }
                        .onChange(of: model.grace) { _, new in
                            // Keyboard adjustments do not always enter a drag gesture.
                            if !model.draggingGrace { engine.setGraceMinutes(Int(new)) }
                        }
                        .accessibilityLabel("Grace period in minutes")
                        .frame(width: 154)
                        Text("\(Int(model.grace)) min").monospacedDigit().frame(width: 48, alignment: .trailing)
                        Stepper("Minutes", value: Binding(
                            get: { Int(model.grace) },
                            set: { model.grace = Double($0); engine.setGraceMinutes($0) }
                        ), in: 0...60).labelsHidden()
                    }
                }
                .disabled(engine.storageFailure)
                Toggle("Monitor Claude via CodexBar web", isOn: Binding(
                    get: { engine.state.monitorClaude },
                    set: engine.setClaudeMonitoring))
                    .disabled(engine.storageFailure)
            } header: {
                Text("Automatic kickoffs")
            } footer: {
                Text(explanation)
                    .foregroundStyle(.secondary).font(.callout)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                ForEach(ProviderSource.allCases, id: \.self) { source in
                    ConnectionRow(source: source, model: model, engine: engine)
                }
            } header: {
                Text("Connections")
            } footer: {
                Text(model.demo
                     ? "Demo uses synthetic accounts. Open at Login is unavailable and changes are temporary."
                     : "Window Kicker uses existing sign-ins. It never installs tools. Quitting stops all checks.")
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                if !model.demo {
                    Button("Show Data Folder") { NSWorkspace.shared.open(StateStore.directory) }
                }
                Spacer()
                Button("Check Connections", systemImage: "arrow.clockwise") {
                    model.rescan()
                    Task { await engine.check(.refresh) }
                }
                .disabled(!engine.checks.isEmpty || engine.storageFailure)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
        .frame(width: 520, height: 590)
        .onAppear {
            model.grace = Double(engine.state.graceMinutes)
            model.rescan()
            model.login.refresh()
        }
        .onChange(of: model.scenario) { model.grace = Double(engine.state.graceMinutes) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.login.refresh()
        }
    }

    private var explanation: String {
        if model.grace == 0 { return "Start each enabled window at the first verified idle check. Each kickoff uses a small amount of quota." }
        return "Wait \(Int(model.grace)) \(model.grace == 1 ? "minute" : "minutes") after detecting an unused window. Using it yourself cancels the kickoff. Each kickoff uses a small amount of quota."
    }
}

private struct ConnectionRow: View {
    let source: ProviderSource
    let model: AppModel
    let engine: WindowEngine

    private var title: String {
        switch source {
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .claude: "Claude · CodexBar web"
        }
    }

    private var issue: ProviderIssue? {
        if !model.demo && model.paths[source] == nil { return .missingTool }
        return engine.rows[source.providers[0]]?.issue
    }

    private var status: String {
        if engine.checks[source] != nil { return "Checking…" }
        if source == .claude && !engine.state.monitorClaude { return "Monitoring off" }
        if let issue { return issue.summary }
        if engine.rows[source.providers[0]]?.reading == nil { return "Not checked" }
        return model.demo ? "Simulated" : "Connected"
    }

    private var guidance: String? {
        if engine.legacyConflict && source == .codex { return "Retire old LaunchAgents before enabling the new scheduler." }
        switch issue {
        case .missingTool:
            switch source {
            case .codex: return "Install the Codex CLI and sign in with ChatGPT."
            case .antigravity: return "Install the Antigravity CLI and sign in with your Google plan."
            case .claude: return "Install CodexBar with its command-line tool to enable optional web monitoring."
            }
        case .accountChanged: return "Switch off the kicker and refresh before enabling the new account."
        case .unsupportedModel: return "Your installed CLI doesn’t list the configured model. Usage stays visible."
        case .signIn, .identity, .unavailable:
            switch source {
            case .codex: return "Check your ChatGPT sign-in in the Codex CLI."
            case .antigravity: return "Check your Google sign-in and subscription in Antigravity."
            case .claude: return "Check the Claude web source in CodexBar. No Claude CLI is used."
            }
        case .timeout, .invalidUsage: return "Check connectivity and the CLI version, then try again."
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                Text(status).font(.callout).foregroundStyle(.secondary)
            }
            if issue != .missingTool && (model.demo || model.paths[source] != nil) {
                Text(model.demo ? "~/Demo/bin/" + source.executable : model.paths[source]?.path ?? "")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(model.demo ? "Simulated tool path" : model.paths[source]?.path ?? "")
            }
            if let guidance {
                Text(guidance).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ActivityView: View {
    let engine: WindowEngine
    let demo: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(demo ? "Demo activity" : "Recent activity").font(.headline)
                Spacer()
                Text("Last 100 events").font(.caption).foregroundStyle(.secondary)
            }.padding(16)
            Divider()
            if engine.state.activity.isEmpty {
                ContentUnavailableView("No activity yet", systemImage: "clock",
                                       description: Text("Kickoffs, pauses and connection changes will appear here."))
            } else {
                List(engine.state.activity) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: item.warning ? "exclamationmark.triangle" : "clock")
                            .foregroundStyle(item.warning ? Color.orange : Color.secondary)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.provider?.title ?? "Window Kicker").font(.body.weight(.medium))
                            Text(item.message).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Text(item.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.plain)
            }
        }
        .frame(minWidth: 430, minHeight: 270)
    }
}
