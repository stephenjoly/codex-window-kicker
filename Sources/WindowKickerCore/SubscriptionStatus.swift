import Foundation

/// A snapshot shared by the subscription list and its read-only preview.
/// Constructing this value never polls, qualifies a window or advances time.
public struct SubscriptionStatus {
    public let on: Bool
    public let canKick: Bool
    public let quota: QuotaWindow?
    public let issue: ProviderIssue?
    public let headline: String
    public let detail: String?
    public let preview: String

    @MainActor public init(_ source: ProviderSource, engine: WindowEngine, now: Date) {
        let id = source.primary
        let row = engine.rows[id] ?? ProviderStatus()
        let usage = row.reading
        let web = source == .claude && !engine.isDemo
        let olderJob = engine.legacySources.contains(source)
        let schedule = engine.schedule(for: id)
        let history = schedule?.lastKickoffAt.map { "Last kickoff " + Presentation.ago($0, now: now) }
        let confirmed = schedule?.lastConfirmedAt.map { (0..<60).contains(now.timeIntervalSince($0)) } ?? false
        let weekly = usage?.session == nil || usage?.weekly?.remaining == 0
        let enabled = engine.isSubscribed(source)
        on = enabled
        canKick = engine.canKickNow(id)
        issue = row.issue
        quota = enabled ? UsageDetails(row).allowances.first(where: { $0.id == (weekly ? .weekly : .session) })?.window : nil

        let title: String
        var subtitle: String?
        var explanation: String?
        if row.sending {
            title = "Checking again before kickoff…"
        } else if let problem = row.issue, problem != .unsupportedModel || !enabled {
            title = (enabled ? "" : "Off · ") + problem.summary
            switch problem {
            case .accountChanged: subtitle = "Turn off and back on to use the new account."
            case .unconfirmed: subtitle = "Waiting for updated usage before trying again."
            case .missingTool: subtitle = "Check the tool path in Settings."
            case .signIn, .unavailable:
                if !engine.isDemo && source == .claude {
                    subtitle = problem == .signIn ? "CodexBar needs a signed-in claude.ai browser session."
                        : "Check the Claude web connection in CodexBar."
                } else { subtitle = "Check the connection in Settings." }
            case .timeout: subtitle = "Check your connection and refresh."
            default: if !enabled { subtitle = "Check Connections in Settings, then turn on again." }
            }
        } else if !enabled {
            if web { title = "Off · Turn on to check web usage only" }
            else if olderJob { title = "Off · Usage only while an older job is installed" }
            else { title = "Off · No checks or kickoffs" }
        } else if engine.connecting.contains(source) {
            title = "Checking your subscription…"
        } else if case .checkingWindow = row.decision {
            title = "Checking window…"
        } else if case .awaitingConfirmation = row.decision {
            let accepted = schedule?.lastKickoffAt.map { $0 >= (schedule?.lastAttemptAt ?? .distantFuture) } ?? false
            title = accepted ? "Prompt accepted" : "Delivery uncertain"
            subtitle = "Waiting for the provider to confirm the window."
        } else if case .waiting(let date) = row.decision, engine.kickoffsEnabled(source) {
            if date > now {
                title = "Auto kickoff in \(Presentation.countdown(date, now: now)) \(Presentation.kickoffTime(date, now: now))"
                explanation = (id == .gemini ? "Window unused. " : "") + title + "."
            } else {
                title = "Checking again before kickoff…"
            }
            subtitle = id == .gemini ? history : ["Window unused", history].compactMap { $0 }.joined(separator: " · ")
        } else if case .cooldown(let date) = row.decision {
            title = "Retry allowed \(Presentation.kickoffTime(date, now: now))"
            subtitle = "Waiting before another attempt"
        } else if let quota {
            let reset = Presentation.reset(quota, now: now, weekly: weekly)
            let active = row.decision == .active || quota.resetsAt != nil || quota.remaining < 1
            let prefix = confirmed ? "Window confirmed" : "Window active"
            var note: String?
            if weekly || quota.remaining == 0 {
                title = reset
                if weekly {
                    note = quota.remaining == 0 ? "Weekly limit reached" : "Weekly limit only · No five-hour kickoff"
                } else {
                    note = "Limit reached"
                }
                explanation = [note, reset].compactMap { $0 }.joined(separator: " · ")
            } else if row.decision == .blocked || row.issue == .unsupportedModel {
                title = reset
                note = row.issue?.summary ?? "Couldn’t verify this window"
            } else if active && row.decision != .ready {
                title = prefix + " · " + reset
                if let end = quota.resetsAt, end > now {
                    explanation = (confirmed ? "Window confirmed. Active until " : "Already active until ")
                        + Presentation.localTime(end, now: now) + "."
                    if !engine.isDemo && !confirmed && engine.kickoffsEnabled(source) {
                        let recheck = "Recheck " + Presentation.kickoffTime(end, now: now)
                        note = "Timer running · " + recheck
                        explanation = "Timer running. " + recheck + " for an unused window."
                    }
                }
            } else {
                title = row.decision == .ready ? "Checking again before kickoff…" : "Reset time unavailable"
            }
            if web {
                note = "Web usage only · No kickoffs"
                explanation = nil
            } else if engine.monitorsOnly(source) {
                if !weekly || quota.remaining > 0 {
                    note = weekly ? "Monitoring only · No five-hour limit" : "Monitoring only · Kickoffs off"
                }
                explanation = nil
            } else if engine.state.paused || olderJob {
                note = engine.state.paused ? "Kickoffs paused" : "Kickoffs blocked by an older job"
                explanation = nil
            }
            let items = [note, history].compactMap { $0 }
            subtitle = items.isEmpty ? nil : items.joined(separator: " · ")
        } else {
            title = engine.checks[source] == nil ? "Waiting for usage" : "Checking usage…"
        }
        headline = title
        detail = subtitle
        preview = explanation ?? [title, subtitle].compactMap { $0 }.joined(separator: ". ")
    }
}
