import Foundation

public enum DemoScenario: String, CaseIterable, Sendable {
    case normal = "In use"
    case fresh = "First launch"
    case idle = "Unused windows"
    case moving = "Moving Gemini reset"
    case limits = "Usage limits"
    case failure = "Connection errors"
}

/// Entirely synthetic: this gateway never delegates to a provider or a CLI.
public actor DemoGateway: QuotaGateway {
    public let scenario: DemoScenario
    private let start: Date
    private let clock: @Sendable () -> Date
    private var sent: [ProviderID: Date] = [:]

    public init(_ scenario: DemoScenario = .normal, start: Date = .now,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.scenario = scenario
        self.start = start
        self.clock = clock
    }

    public nonisolated static func initialState(_ scenario: DemoScenario, now: Date) -> SavedState {
        var state = SavedState()
        guard scenario != .fresh else { return state }
        state.bindings = [.codex: "demo-codex", .gemini: "demo-antigravity", .claude: "demo-claude"]
        state.monitorClaude = true
        let offsets: [(ProviderID, Double)] = scenario == .normal
            ? [(.codex, -10020), (.gemini, -18360), (.claude, -14940)]
            : (scenario == .limits ? [(.gemini, -4980)] : [])
        for (id, offset) in offsets {
            let at = now.addingTimeInterval(offset)
            let account = state.bindings[id]!
            var schedule = KickSchedule()
            schedule.beginAttempt(at: at)
            schedule.finishAttempt(at: at, issue: nil)
            let confirmed = at.addingTimeInterval(15)
            _ = schedule.evaluate(ProviderReading(provider: id, observedAt: confirmed,
                accountID: account, session: QuotaWindow(remaining: 0.999, resetsAt: at.addingTimeInterval(18000)),
                weekly: QuotaWindow(remaining: 0.71, resetsAt: now.addingTimeInterval(212400)),
                model: id == .claude ? "demo-claude" : (id == .codex ? "gpt-6-luna" : "gemini-4-hydrogen-low")),
                now: confirmed, graceMinutes: 10, demoClaude: id == .claude)
            state[id, account] = schedule
            state.record(ActivityEntry(date: at.addingTimeInterval(-2), provider: id, message: "Checking again before kickoff"))
            state.record(ActivityEntry(date: at, provider: id, message: "Prompt accepted. Waiting for quota confirmation."))
            state.record(ActivityEntry(date: confirmed, provider: id, message: "Window activation confirmed"))
        }
        if scenario == .normal {
            for id in [ProviderID.codex, .gemini, .claude] {
                state.record(ActivityEntry(date: now.addingTimeInterval(-54000), provider: id,
                                           message: "Checks and kickoffs turned on"))
            }
            state.record(ActivityEntry(date: now.addingTimeInterval(-25200), provider: .gemini,
                                       message: "Check timed out", warning: true))
            state.record(ActivityEntry(date: now.addingTimeInterval(-24900), provider: .gemini,
                                       message: "Usage available again"))
        }
        if scenario == .failure {
            for id in [ProviderID.codex, .gemini, .claude] {
                state.record(ActivityEntry(date: now.addingTimeInterval(-120), provider: id,
                                           message: "Simulated usage unavailable", warning: true))
            }
        }
        state.activity.sort { $0.date > $1.date }
        return state
    }

    public func read(_ source: ProviderSource) async -> [ProviderReading] {
        let now = clock()
        return source.providers.map { reading($0, now: now) }
    }

    private func reading(_ id: ProviderID, now: Date) -> ProviderReading {
        if scenario == .failure {
            let issues: [ProviderID: ProviderIssue] = [.codex: .signIn, .gemini: .timeout,
                                                       .partners: .timeout, .claude: .unavailable]
            return ProviderReading(provider: id, observedAt: now, issue: issues[id])
        }
        let model: String?
        let account: String
        var remaining: Double
        var reset: Date?
        switch id {
        case .codex:
            model = "gpt-6-luna"; account = "demo-codex"
            remaining = 0.68; reset = start.addingTimeInterval(7980)
        case .gemini:
            model = "gemini-4-hydrogen-low"; account = "demo-antigravity"
            remaining = scenario == .limits ? 0 : 0.42
            reset = start.addingTimeInterval(13020)
        case .claude:
            model = "demo-claude"; account = "demo-claude"
            remaining = 0.86; reset = start.addingTimeInterval(3060)
        case .partners:
            model = nil; account = "demo-antigravity"
            remaining = 0.42; reset = start.addingTimeInterval(5640)
        }
        if id != .partners && (scenario == .idle || (scenario == .normal && id == .gemini)) {
            remaining = 1; reset = nil
        }
        if scenario == .moving, id == .gemini {
            remaining = 1
            reset = now.addingTimeInterval(18000)
        }
        if let at = sent[id], now >= at.addingTimeInterval(15), now < at.addingTimeInterval(18000) {
            remaining = 0.999; reset = at.addingTimeInterval(18000)
        }
        if let deadline = reset, now >= deadline { remaining = 1; reset = nil }
        let weeklyOffset = id == .partners || (scenario == .normal && id == .gemini) ? 190800.0 : 212400.0
        var weeklyReset = start.addingTimeInterval(weeklyOffset)
        var weeklyRemaining = id == .partners ? 0.76 : (scenario == .normal && id == .gemini ? 0.64 : 0.71)
        if scenario == .limits && id == .claude { weeklyRemaining = 0 }
        if now >= weeklyReset {
            weeklyReset = weeklyReset.addingTimeInterval((floor(now.timeIntervalSince(weeklyReset) / 604800) + 1) * 604800)
            weeklyRemaining = 1
        }
        return ProviderReading(provider: id, observedAt: now, accountID: account,
            session: scenario == .limits && id == .codex ? nil : QuotaWindow(remaining: remaining, resetsAt: reset),
            weekly: QuotaWindow(remaining: weeklyRemaining, resetsAt: weeklyReset), model: model,
            issue: id == .partners ? .unsupportedModel : nil)
    }

    public func send(_ candidate: ProviderReading) async throws {
        try await send(candidate, verifying: KickSchedule())
    }

    public func send(_ candidate: ProviderReading, verifying schedule: KickSchedule) async throws {
        try Task.checkCancellation()
        let now = clock()
        let current = reading(candidate.provider, now: now)
        let moving = scenario == .moving && schedule.verifiedMovement(for: candidate)
            && current.session?.resetsAt == now.addingTimeInterval(18000)
        guard candidate.provider != .partners,
              (0...300).contains(now.timeIntervalSince(candidate.observedAt)),
              candidate.issue == nil, current.issue == nil,
              candidate.accountID == current.accountID, candidate.model == current.model,
              moving || (candidate.session == current.session && current.session?.resetsAt == nil),
              candidate.weekly == current.weekly, current.session?.remaining == 1,
              let weekly = current.weekly, weekly.remaining > 0,
              sent[candidate.provider].map({ now >= $0.addingTimeInterval(18000) }) ?? true else {
            throw ProviderIssue.rejected
        }
        try Task.checkCancellation()
        sent[candidate.provider] = now
    }
}
