import AppKit
import SwiftUI
import WindowKickerCore

struct KickerPopover: View {
    let engine: WindowEngine
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            VStack(alignment: .leading, spacing: 0) {
                header(now: context.date)
                Divider()
                if engine.storageFailure {
                    warning("Couldn’t save the last check. Kickoffs are stopped. Check the data folder in Settings.")
                } else if engine.legacyConflict {
                    warning("An older scheduler is installed. Retire it before turning on kickoffs.")
                }
                if model.showDryCheck {
                    dryCheckResults
                } else {
                    ForEach(ProviderID.allCases) { id in
                        ProviderRow(engine: engine, id: id, now: context.date)
                        Divider()
                    }
                }
                actions
            }
            .padding(.horizontal, 16)
            .frame(width: 390)
        }
    }

    private func header(now: Date) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Window Kicker").font(.system(size: 15, weight: .semibold))
                Text(status(now: now))
                    .foregroundStyle(.secondary)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.87)
            }
            Spacer(minLength: 4)
            if model.demo {
                Menu {
                    Picker("Demo scenario", selection: Binding(get: { model.scenario }, set: { model.select($0) })) {
                        ForEach(DemoScenario.allCases, id: \.self) { scenario in
                            Text(scenario.rawValue).tag(scenario)
                        }
                    }
                } label: { Text("Demo") }
                .fixedSize()
                .controlSize(.small)
                .help("Synthetic usage only. Choose a scenario.")
            }
            Button(engine.state.paused ? "Resume All" : "Pause All",
                   systemImage: engine.state.paused ? "play.fill" : "pause.fill") {
                model.showDryCheck = false
                engine.setPaused(!engine.state.paused)
            }
            .controlSize(.small)
            .disabled(engine.storageFailure || (!engine.state.paused && engine.state.bindings.isEmpty))
        }
        .padding(.vertical, 13)
    }

    private func status(now: Date) -> String {
        if engine.checks.values.contains(.dryCheck) { return "Checking without sending prompts…" }
        if !engine.checks.isEmpty { return "Checking usage…" }
        if engine.health == .warning { return "Needs attention" }
        if engine.state.paused { return "All kickoffs paused" }
        let count = engine.state.bindings.count
        if count == 0 { return "Monitoring only" }
        let checked = engine.rows.values.compactMap(\.checkedAt).max()
        let suffix = checked.map { " · Checked " + Presentation.ago($0, now: now) } ?? ""
        return "\(count) enabled" + suffix
    }

    private func warning(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.primary)
                .symbolRenderingMode(.multicolor)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 10)
            Divider()
        }
    }

    private var dryCheckResults: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Dry Check").font(.headline)
                Text("These results don’t send prompts or advance the grace period.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(.vertical, 14)
            ForEach(ProviderID.allCases) { id in
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    Text(id.title).fontWeight(.medium)
                    Text(engine.dryReport[id] ?? (id == .claude && !engine.state.monitorClaude
                                                ? "Web monitoring off" : "Checking…"))
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(.vertical, 9)
            }
            Divider()
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if model.showDryCheck {
                Button("Back", systemImage: "chevron.left") {
                    model.showDryCheck = false
                    engine.clearReport()
                }
            } else {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    model.rescan()
                    Task { await engine.check(.refresh) }
                }
                .keyboardShortcut("r")
                .disabled(!engine.checks.isEmpty || engine.storageFailure)
                Button("Dry Check") {
                    model.showDryCheck = true
                    Task { await engine.check(.dryCheck) }
                }
                .help("See what would happen without sending a prompt")
                .disabled(!engine.checks.isEmpty || engine.storageFailure)
            }
            Button("Activity") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "activity")
            }
            Spacer(minLength: 4)
            Button("Settings", systemImage: "gearshape") {
                model.rescan()
                model.login.refresh()
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            .labelStyle(.iconOnly)
            .help("Settings")
            .keyboardShortcut(",")
            Button("Quit") { model.quit() }
                .help("Quit Window Kicker and stop all checks")
                .keyboardShortcut("q")
        }
        .buttonStyle(.borderless)
        .controlSize(.regular)
        .padding(.vertical, 13)
    }
}

private struct ProviderRow: View {
    let engine: WindowEngine
    let id: ProviderID
    let now: Date
    private var row: ProviderStatus { engine.rows[id] ?? ProviderStatus() }
    private var reading: ProviderReading? { row.reading }
    private var schedule: KickSchedule? { engine.schedule(for: id) }
    private var weeklyOnly: Bool { reading?.session == nil && reading?.weekly != nil }
    private var weeklyCapped: Bool { reading?.weekly?.remaining == 0 }
    private var window: QuotaWindow? {
        if weeklyCapped { return reading?.weekly }
        return reading?.session ?? reading?.weekly
    }
    private var onlyMonitor: Bool {
        id == .claude || (id == .partners && reading?.model == nil && !engine.isEnabled(id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 8) {
                Text(id.title).font(.body.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 2)
                if let window, !row.isStale {
                    Text(Presentation.remaining(window.remaining))
                        .monospacedDigit().font(.callout.weight(.medium))
                        .foregroundStyle(window.remaining == 0 ? Color.orange : Color.primary)
                }
                control
            }
            if let window, !row.isStale {
                ProgressView(value: window.remaining, total: 1)
                    .progressViewStyle(QuotaBar(monitorOnly: onlyMonitor))
                    .accessibilityLabel(id.title + " quota remaining")
                    .accessibilityValue(Presentation.remaining(window.remaining))
                Text(Presentation.reset(window, now: now, weekly: weeklyOnly || weeklyCapped))
                    .font(.callout).monospacedDigit().foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note {
                Text(note)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 11)
        .accessibilityElement(children: .contain)
        .help(tooltip)
    }

    @ViewBuilder private var control: some View {
        if onlyMonitor {
            Image(systemName: "eye")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 18)
                .accessibilityLabel("Monitoring only")
                .help("Monitoring only")
        } else {
            Toggle(id.title + " automatic kickoff",
                   isOn: Binding(get: { engine.isEnabled(id) }, set: { engine.setEnabled($0, for: id) }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                .disabled(!engine.isEnabled(id) && !engine.canEnable(id))
                .help(toggleHelp)
        }
    }

    private var toggleHelp: String {
        if engine.isEnabled(id) { return "Turn off automatic kickoffs" }
        if weeklyOnly { return "This account has no five-hour window." }
        if engine.legacyConflict { return "Retire the older scheduler first." }
        if !engine.canEnable(id) { return "Check this connection in Settings." }
        return "Start unused windows after the grace period"
    }

    private var note: String? {
        if row.sending { return "Sending kickoff…" }
        if id == .claude && !engine.state.monitorClaude { return "Enable web monitoring in Settings" }
        if row.isStale, let previous = reading {
            if let reset = (previous.session ?? previous.weekly)?.resetsAt {
                return "Stale · Last known reset " + Presentation.localTime(reset, now: now)
            }
            return "Stale · Last checked " + Presentation.ago(previous.observedAt, now: now)
        }
        if reading == nil { return row.issue == nil ? "Checking usage…" : nil }
        var parts: [String] = []
        if weeklyOnly { parts.append("Weekly limit only") }
        else if weeklyCapped { parts.append("Weekly limit reached") }
        else if onlyMonitor { parts.append("Monitoring only") }
        else if engine.isEnabled(id) && !engine.state.paused {
            switch row.decision {
            case .waiting(let date): parts.append("Grace period · " + Presentation.duration(date, now: now) + " left")
            case .cooldown(let date): parts.append("Recheck in " + Presentation.duration(date, now: now))
            case .awaitingConfirmation: parts.append("Waiting for confirmation")
            case .exhausted: parts.append("Limit reached")
            case .blocked: if row.issue == nil { parts.append("Waiting for a verified quota") }
            default: break
            }
        }
        if let last = schedule?.lastKickoffAt {
            parts.append("Last kickoff " + Presentation.ago(last, now: now))
        } else if parts.isEmpty {
            parts.append(engine.isEnabled(id) ? "No kickoffs yet" : "Automatic kickoff off")
        }
        return parts.joined(separator: " · ")
    }

    private var warning: String? {
        guard let issue = row.issue else { return nil }
        if issue == .unsupportedModel && onlyMonitor { return nil }
        if issue == .accountChanged { return "Account changed. Switch off, refresh, then re-enable." }
        if issue == .missingTool { return "\(id.source.executable) missing. See Settings." }
        return issue.summary
    }

    private var tooltip: String {
        if id == .partners && onlyMonitor { return "This group needs an available GPT model for automatic kickoffs." }
        if id == .claude { return "Read-only Claude usage from CodexBar’s web source." }
        var details: [String] = []
        if let weekly = reading?.weekly { details.append("Weekly quota · " + Presentation.remaining(weekly.remaining)) }
        if let date = schedule?.lastConfirmedAt { details.append("Window confirmed " + Presentation.localTime(date, now: now)) }
        return details.joined(separator: "\n")
    }
}

private struct QuotaBar: ProgressViewStyle {
    let monitorOnly: Bool

    func makeBody(configuration: Configuration) -> some View {
        let fraction = configuration.fractionCompleted ?? 0
        let color = fraction < 0.1 ? Color.orange : (monitorOnly ? .secondary : .accentColor)
        GeometryReader { bar in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: bar.size.width * fraction)
            }
        }
        .frame(height: 4)
        .padding(.vertical, 2)
    }
}
