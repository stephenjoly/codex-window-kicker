import Foundation

public enum DemoScenario: String, CaseIterable, Sendable {
    case normal = "In use"
    case fresh = "First launch"
    case idle = "Unused window"
    case limits = "Usage limits"
    case failure = "Connection errors"
}

/// The preview uses the production engine with an in-memory store and a
/// synthetic gateway. No code path here delegates to a real CLI.
public actor DemoGateway: QuotaGateway {
    public let scenario: DemoScenario
    private let start: Date
    private var sent: [ProviderID: Date] = [:]

    public init(_ scenario: DemoScenario = .normal, start: Date = .now) {
        self.scenario = scenario
        self.start = start
    }

    public nonisolated static func initialState(_ scenario: DemoScenario, now: Date) -> SavedState {
        var state = SavedState()
        if scenario == .fresh { return state }
        state.monitorClaude = true
        state.bindings = [.codex: "demo-codex", .gemini: "demo-antigravity"]
        if scenario != .idle {
            for (provider, offset) in [(ProviderID.codex, -10020.0), (.gemini, -4980.0)] {
                let at = now.addingTimeInterval(offset)
                let account = "demo-" + provider.source.rawValue
                state[provider, account].beginAttempt(at: at)
                state[provider, account].finishAttempt(at: at.addingTimeInterval(1), issue: nil)
                state.record(ActivityEntry(date: at, provider: provider, message: "Simulated prompt accepted"))
            }
        }
        return state
    }

    public func read(_ source: ProviderSource) async -> [ProviderReading] {
        let now = Date()
        return source.providers.map { id in
            if scenario == .failure {
                let problems: [ProviderID: ProviderIssue] = [.codex: .signIn, .gemini: .timeout,
                                                            .partners: .timeout, .claude: .missingTool]
                return ProviderReading(provider: id, observedAt: now, issue: problems[id])
            }
            var session: QuotaWindow?
            let model: String?
            switch id {
            case .codex:
                model = "gpt-6-luna"
                if scenario != .limits {
                    session = QuotaWindow(remaining: 0.68, resetsAt: start.addingTimeInterval(7980))
                }
            case .gemini:
                model = "gemini-4-hydrogen-low"
                if let at = sent[id] {
                    session = QuotaWindow(remaining: 0.999, resetsAt: at.addingTimeInterval(18000))
                } else if scenario == .idle {
                    session = QuotaWindow(remaining: 1, resetsAt: nil)
                } else {
                    session = QuotaWindow(remaining: scenario == .limits ? 0 : 0.42,
                                          resetsAt: start.addingTimeInterval(13020))
                }
            case .partners:
                model = nil
                session = QuotaWindow(remaining: 1, resetsAt: nil)
            case .claude:
                model = nil
                session = QuotaWindow(remaining: 0.86, resetsAt: start.addingTimeInterval(3060))
            }
            let weekly = QuotaWindow(remaining: scenario == .limits && id == .claude ? 0 : 0.71,
                                     resetsAt: start.addingTimeInterval(212400))
            return ProviderReading(provider: id, observedAt: now, accountID: "demo-" + source.rawValue,
                                   session: session, weekly: weekly, model: model,
                                   issue: id == .partners ? .unsupportedModel : nil)
        }
    }

    public func send(_ reading: ProviderReading) async throws {
        guard reading.provider == .gemini, scenario == .idle, sent[.gemini] == nil else {
            throw ProviderIssue.rejected
        }
        sent[reading.provider] = .now
    }
}
