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
        VStack(alignment: .leading, spacing: 17) {
            section("General", note: graceExplanation) {
                setting("Open at Login", isOn: Binding(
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
                Divider()
                grace
            }
            section("Power", status: powerStatus, note: powerNote) {
                setting("Keep Mac Awake", info: model.power.mode == .display ? "Agents and window checks keep running until you quit." : "The screen can sleep while agents and window checks keep running.",
                        isOn: Binding(get: { model.power.mode != .normal },
                                      set: { model.setPower($0 ? .awake : .normal) }))
                Divider()
                setting(model.demo ? "Keep Awake with Lid Closed" : "Keep Display Awake",
                        info: model.demo ? "Keep the Mac and its built-in screen on without an external monitor."
                                         : "Keep the screen on while the Mac is idle with the lid open.",
                        isOn: Binding(get: { model.power.mode == .display },
                                      set: { model.setPower($0 ? .display : .awake) }))
                if let error = model.power.errorMessage {
                    Divider()
                    HStack {
                        Text(error).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Button("Turn Off") { model.setPower(.normal) }
                    }.padding(10)
                }
            }
            section("Connections", note: model.demo
                    ? "Sample accounts only. Your Mac’s settings won’t change."
                    : "Check Connections looks for tools and refreshes subscriptions that are on.") {
                ForEach(ProviderSource.allCases, id: \.self) { source in
                    if source != .codex { Divider() }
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
            Text("Grace period")
            Spacer(minLength: 5)
            Slider(value: Binding(get: { Double(minutes) }, set: { pendingMinutes = Int($0.rounded()) }),
                   in: 0...60) { dragging in
                editing = dragging
                if !dragging { commitGrace() }
            }
            .onChange(of: pendingMinutes) { _, _ in if !editing { commitGrace() } }
            .accessibilityLabel("Grace period in minutes").frame(width: 116)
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
        let first = minutes == 0 ? "Kick off at the first verified unused window."
            : "Using a window within \(minutes) \(minutes == 1 ? "minute" : "minutes") cancels its automatic kickoff."
        return first + " Each kickoff uses a little quota."
    }

    private var powerStatus: String {
        switch model.power.mode {
        case .normal: "System default"
        case .awake: "Mac awake until quit"
        case .display: "Mac and screen on until quit"
        }
    }

    private var powerNote: String {
        model.demo
            ? "Preview only. On a real Mac, closing the lid can still turn off the screen or put the Mac to sleep."
            : "Applies until you quit. Closing the lid can still turn off the screen or put your Mac to sleep."
    }

    private func setting(_ title: String, info: String? = nil, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let info { note(info) }
            }
            Spacer(minLength: 0)
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(KickerSwitchStyle())
        }
        .padding(.horizontal, 11).padding(.vertical, 8).frame(minHeight: 37)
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
                .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.10), lineWidth: 0.8))
            note(description).padding(.horizontal, 2)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).lineSpacing(1)
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct ConnectionRow: View {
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
        if let issue { return issue.summary }
        if !engine.isSubscribed(source) { return "Off" }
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
            case .claude: return model.demo ? "This sample account is disconnected." : "Check the Claude web source in CodexBar."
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
        HStack(alignment: .top, spacing: 11) {
            SubscriptionMark(source: source).frame(width: 17, height: 17)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(source.title).fontWeight(.medium).fixedSize()
                    Spacer(minLength: 4)
                    Text(status).font(.system(size: 12)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                }
                if let path {
                    Text(path).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(path)
                }
                if let guidance { Text(guidance).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
    }
}
