import AppKit
import ServiceManagement
import SwiftUI
import WindowKickerCore

struct SettingsView: View {
    let engine: WindowEngine
    let model: AppModel
    @ViewState private var editing = false
    @ViewState private var pendingMinutes: Int?
    @Environment(\.scenePhase) private var scenePhase

    private var minutes: Int { pendingMinutes ?? engine.state.graceMinutes }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !engine.isUsageOnly {
                section("General", note: graceExplanation) {
                    setting("Open at Login", icon: "power", isOn: Binding(
                        get: { model.demo ? model.demoLogin : model.login.requested },
                        set: { enabled in
                            if model.demo { model.demoLogin = enabled }
                            else { model.login.setEnabled(enabled) }
                        }))
                    if model.login.status == .requiresApproval || model.login.error != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(model.login.error ?? "Approve Window Kicker in System Settings to open it at login.")
                            Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                        }
                        .padding(10)
                    }
                    Divider().padding(.leading, 36)
                    grace
                }
            }
            section("Power", status: powerStatus, note: powerNote) {
                setting("Keep Mac Awake", icon: "laptopcomputer",
                        isOn: Binding(get: { model.power.mode != .normal },
                                      set: { model.setPower($0 ? .awake : .normal) }))
                    .help("Keep running while idle, even if the display sleeps.")
                Divider().padding(.leading, 36)
                setting(model.demo ? "Keep Awake with Lid Closed" : "Keep Display Awake",
                        icon: "display",
                        isOn: Binding(get: { model.power.mode == .display },
                                      set: { model.setPower($0 ? .display : .awake) }))
                    .help(model.demo ? "Simulate a closed lid without an external display."
                                     : "Keep the display and Mac awake while idle with the lid open.")
                if let error = model.power.errorMessage {
                    Divider()
                    HStack {
                        Text(error).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Button("Turn Off") { model.setPower(.normal) }
                    }.padding(10)
                }
            }
            section("Connections", note: connectionNote) {
                ForEach(ProviderSource.allCases, id: \.self) { source in
                    if source != .codex { Divider().padding(.leading, 36) }
                    ConnectionRow(source: source, model: model, engine: engine)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .onAppear { model.login.refresh(); model.rescan() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.login.refresh() }
        }
    }

    private var grace: some View {
        HStack(spacing: 8) {
            symbol("timer")
            Text("Grace period").fixedSize()
            Spacer(minLength: 0)
            Slider(value: Binding(get: { Double(minutes) }, set: { pendingMinutes = Int($0.rounded()) }),
                   in: 0...60) { dragging in
                editing = dragging
                if !dragging { commitGrace() }
            }
            .onChange(of: pendingMinutes) { _, _ in if !editing { commitGrace() } }
            .accessibilityLabel("Grace period in minutes").frame(minWidth: 52, maxWidth: 114)
            Text("\(minutes) min").monospacedDigit().frame(width: 48, alignment: .trailing)
            Stepper("Grace period", value: Binding(get: { minutes }, set: { engine.setGraceMinutes($0) }),
                    in: 0...60)
                .labelsHidden().accessibilityValue("\(minutes) minutes")
        }
        .disabled(engine.storageFailure)
        .padding(.horizontal, 11).frame(minHeight: 39)
    }

    private func commitGrace() {
        guard let value = pendingMinutes else { return }
        pendingMinutes = nil
        engine.setGraceMinutes(value)
    }

    private var graceExplanation: String {
        minutes == 0 ? "Verified unused windows start immediately. Each kickoff uses quota."
            : "Use the window first to cancel its kickoff. Each kickoff uses a little quota."
    }

    private var connectionNote: String {
        if model.demo { return "Sample data. Your Mac’s settings won’t change." }
        return engine.isUsageOnly ? "Checks only. Quit and reopen normally to configure kickoffs."
                                  : "Select a connection for its tool path and setup."
    }

    private var powerStatus: String {
        switch model.power.mode {
        case .normal: "System default"
        case .awake: "Mac awake"
        case .display: "Mac and display awake"
        }
    }

    private var powerNote: String {
        if model.demo { return "Closed-lid mode is simulated. Closing the lid can still put a Mac to sleep." }
        if model.power.mode == .awake { return "The display can sleep. Keep the lid open until you quit." }
        return "Applies until quit. Closing the lid can still put your Mac to sleep."
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary).frame(width: 17).accessibilityHidden(true)
    }

    private func setting(_ title: String, icon: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            symbol(icon)
            Text(title)
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(KickerSwitchStyle())
        }
        .padding(.horizontal, 11).frame(minHeight: 37)
    }

    private func section<Content: View>(_ title: String, status: String? = nil,
                                        note description: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                if let status { note(status) }
            }.padding(.horizontal, 2)
            VStack(spacing: 0) { content() }
                .frame(maxWidth: .infinity)
                .background(.background.opacity(0.46), in: RoundedRectangle(cornerRadius: 12))
            note(description).padding(.horizontal, 2)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).lineSpacing(1)
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct ConnectionRow: View {
    @ViewState private var expanded = false
    let source: ProviderSource
    let model: AppModel
    let engine: WindowEngine

    private var issue: ProviderIssue? {
        if !model.demo && model.paths[source] == nil { return .missingTool }
        let current = engine.rows[source.primary]?.issue
        if current == .missingTool && model.paths[source] != nil && !engine.isSubscribed(source) { return nil }
        return current
    }

    private var status: String {
        if engine.checks[source] != nil { return "Checking…" }
        if let issue {
            switch issue {
            case .signIn: return "Sign in"
            case .timeout: return "Timed out"
            case .missingTool: return "Tool missing"
            default: return "Unavailable"
            }
        }
        if !engine.isSubscribed(source) { return model.demo ? "Off" : "Tool found" }
        if engine.rows[source.primary]?.reading == nil { return "Not checked" }
        return "Connected"
    }

    private var guidance: String? {
        if model.demo && source == .claude && issue == nil { return "Sample subscription with simulated kickoffs" }
        switch issue {
        case .missingTool:
            switch source {
            case .codex: return "Install the Codex CLI and sign in with ChatGPT."
            case .antigravity: return "Install the Antigravity CLI and sign in with your Google plan."
            case .claude: return "Enable the CodexBar command-line tool for optional Claude web usage."
            }
        case .accountChanged: return "Turn this subscription off and back on to use the new account."
        case .unsupportedModel: return "The CLI doesn’t list the kickoff model. Usage stays visible."
        case .signIn, .identity, .unavailable:
            switch source {
            case .codex: return "Check your ChatGPT sign-in in the Codex CLI."
            case .antigravity: return "Check your Google sign-in and subscription in Antigravity."
            case .claude:
                if model.demo { return "This sample account is disconnected." }
                return issue == .signIn ? "CodexBar needs a signed-in claude.ai browser session. Then check connections again."
                    : "Check the Claude web source in CodexBar."
            }
        case .timeout, .invalidUsage: return "Check connectivity and the CLI version, then try again."
        default: return source == .claude && !model.demo ? "CodexBar checks web usage only. No kickoffs." : nil
        }
    }

    private var path: String? {
        if !model.demo { return model.paths[source]?.path }
        return source == .claude ? nil : "~/Demo/bin/" + source.executable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 8) {
                    SubscriptionMark(source: source).frame(width: 17, height: 17)
                    Text(source.title)
                    Spacer(minLength: 2)
                    if issue != nil {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .font(.caption).accessibilityHidden(true)
                    }
                    Text(status).font(.callout).foregroundStyle(.secondary)
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).frame(width: 10)
                }
                .frame(minHeight: 37).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(source.title + " connection")
            .accessibilityValue(status + (expanded ? ", expanded" : ", collapsed"))
            if expanded || issue != nil {
                VStack(alignment: .leading, spacing: 5) {
                    if expanded, let path {
                        Text(path).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    if let guidance { Text(guidance).font(.callout).fixedSize(horizontal: false, vertical: true) }
                }.padding(.leading, 25).padding(.bottom, 9)
            }
        }
        .padding(.horizontal, 11)
    }
}
