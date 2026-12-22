import Foundation
import Observation
import Synchronization

/// The engine and its synthetic gateway share a clock. Advancing this clock
/// cannot affect the system clock, persisted accounts or live provider paths.
private final class DemoClock: Sendable {
    private let offset = Mutex<TimeInterval>(0)
    var now: Date { offset.withLock { Date().addingTimeInterval($0) } }
    func advance(to target: Date) {
        offset.withLock { $0 = max($0, target.timeIntervalSinceNow) }
    }
}

@MainActor @Observable
public final class DemoSession {
    public let engine: WindowEngine
    public let scenario: DemoScenario
    public private(set) var advancing = false
    private let clock: DemoClock

    public init(_ scenario: DemoScenario, automatic: Bool = true) throws {
        let clock = DemoClock()
        let start = clock.now
        self.clock = clock
        self.scenario = scenario
        let gateway = DemoGateway(scenario, start: start, clock: { clock.now })
        let store = MemoryStore(DemoGateway.initialState(scenario, now: start))
        self.engine = try WindowEngine(gateway: gateway, store: store, automatic: automatic, clock: { clock.now })
    }

    public func nextChange(includeOtherModels: Bool = false) -> Date? {
        guard engine.running, !engine.sleeping, !advancing, engine.checks.isEmpty else { return nil }
        var dates: [Date] = []
        for source in engine.subscriptions {
            guard let row = engine.rows[source.primary], let usage = row.reading, row.issue == nil else { continue }
            switch row.decision {
            case .checkingWindow(let date), .waiting(let date), .cooldown(let date): dates.append(date)
            case .awaitingConfirmation:
                if let date = engine.nextChecks[source] { dates.append(date) }
            default:
                let bucket = usage.weekly?.remaining == 0 ? usage.weekly : usage.session
                if let date = bucket?.resetsAt { dates.append(date) }
            }
            if includeOtherModels, source == .antigravity,
               let reset = engine.rows[.partners]?.reading?.session?.resetsAt { dates.append(reset) }
        }
        return dates.min()
    }

    public func skipToNextChange(includeOtherModels: Bool = false) async {
        guard let event = nextChange(includeOtherModels: includeOtherModels) else { return }
        advancing = true
        defer { advancing = false }
        let target = event.addingTimeInterval(0.25)
        repeat {
            guard engine.running, !engine.sleeping, !Task.isCancelled else { return }
            // Preserve continuous idle observations even when skipping a long grace period.
            let waiting = engine.rows.values.contains { if case .waiting = $0.decision { true } else { false } }
            clock.advance(to: waiting ? min(target, clock.now.addingTimeInterval(300)) : target)
            await engine.check(.scheduled)
        } while clock.now < target
    }
}
