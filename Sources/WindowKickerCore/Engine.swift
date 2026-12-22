import Foundation
import Observation

public enum Health: Equatable { case running, paused, warning }
public enum CheckMode: Equatable, Sendable { case scheduled, refresh, dryCheck }

public struct ProviderStatus: Sendable {
    public var reading: ProviderReading?
    public var checkedAt: Date?
    public var issue: ProviderIssue?
    public var decision: KickDecision?
    public var sending = false
    public var isStale = false

    public init() {}
}

public extension ProviderIssue {
    var summary: String {
        switch self {
        case .missingTool: "CLI not found"
        case .signIn: "Sign-in needed"
        case .identity: "Couldn’t verify account"
        case .invalidUsage: "Unexpected quota data"
        case .unavailable: "Couldn’t read usage"
        case .timeout: "Check timed out"
        case .unsupportedModel: "No supported kickoff model"
        case .accountChanged: "Account changed"
        case .rejected: "Eligibility changed before sending"
        case .unconfirmed: "Delivery uncertain"
        case .cancelled: "Check stopped"
        }
    }
}

/// All changes to preferences, the attempt journal and UI state are serialized here.
/// Only scheduled observations can qualify a window. Each source has one in-flight task.
@Observable @MainActor
public final class WindowEngine {
    public private(set) var state: SavedState
    public private(set) var rows: [ProviderID: ProviderStatus] = [:]
    public private(set) var running = false
    public private(set) var sleeping = false
    public private(set) var storageFailure = false
    public private(set) var checks: [ProviderSource: CheckMode] = [:]
    public private(set) var nextChecks: [ProviderSource: Date] = [:]
    public private(set) var dryReport: [ProviderID: String] = [:]
    public private(set) var legacyConflict = false

    @ObservationIgnored private let gateway: any QuotaGateway
    @ObservationIgnored private let store: any StateStoring
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private let legacyCheck: @MainActor () -> Bool
    @ObservationIgnored private let automatic: Bool
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var jobs: [ProviderSource: Task<Void, Never>] = [:]
    @ObservationIgnored private var requestIDs: [ProviderSource: UUID] = [:]
    // Manual observations can disprove continuous inactivity. They never
    // start or extend qualification, and Dry Check never writes history.
    @ObservationIgnored private var interrupted: Set<ProviderID> = []

    public init(gateway: any QuotaGateway, store: any StateStoring,
                automatic: Bool = true, clock: @escaping @MainActor () -> Date = Date.init,
                legacyCheck: @escaping @MainActor () -> Bool = { false }) throws {
        self.gateway = gateway
        self.store = store
        self.automatic = automatic
        self.clock = clock
        self.legacyCheck = legacyCheck
        self.state = try store.load()
        self.legacyConflict = legacyCheck()
    }

    public var health: Health {
        if storageFailure { return .warning }
        if !running || state.paused || state.bindings.isEmpty { return .paused }
        if legacyConflict { return .warning }
        for id in state.bindings.keys {
            guard let row = rows[id] else { continue }
            if row.issue != nil || row.isStale || row.decision == .blocked { return .warning }
            if let checked = row.checkedAt, clock().timeIntervalSince(checked) > 900 { return .warning }
        }
        return .running
    }

    public func isEnabled(_ id: ProviderID) -> Bool { state.bindings[id] != nil }

    public func canEnable(_ id: ProviderID) -> Bool {
        guard id != .claude, !storageFailure, !legacyConflict,
              let row = rows[id], let reading = row.reading, row.issue == nil, !row.isStale,
              reading.session != nil, reading.weekly != nil,
              let model = reading.model, id.allows(model: model),
              let account = reading.accountID, !account.isEmpty,
              (0...300).contains(clock().timeIntervalSince(reading.observedAt)) else { return false }
        return true
    }

    public func schedule(for id: ProviderID) -> KickSchedule? {
        guard let account = state.bindings[id] ?? rows[id]?.reading?.accountID else { return nil }
        return state[id, account]
    }

    private var sources: [ProviderSource] {
        ProviderSource.allCases.filter { $0 != .claude || state.monitorClaude }
    }

    public func start() {
        guard !running else { return }
        running = true
        sleeping = false
        state.interrupt()
        scheduleNow()
    }

    public func stop() {
        running = false
        cancel()
        state.interrupt()
        persist()
    }

    public func stopAndWait() async {
        let outstanding = Array(jobs.values)
        stop()
        for task in outstanding { await task.value }
    }

    public func sleep() {
        guard running else { return }
        sleeping = true
        cancel()
        state.interrupt()
        persist()
    }

    public func wake() {
        guard running else { return }
        cancel()
        state.interrupt()
        sleeping = false
        scheduleNow()
    }

    public func setPaused(_ paused: Bool) {
        guard state.paused != paused else { return }
        state.paused = paused
        state.interrupt()
        record(paused ? "All kickoffs paused" : "Kickoffs resumed")
        persist()
        cancel()
        scheduleNow()
    }

    public func setEnabled(_ enabled: Bool, for id: ProviderID) {
        legacyConflict = legacyCheck()
        guard isEnabled(id) != enabled else { return }
        if enabled {
            guard canEnable(id), let account = rows[id]?.reading?.accountID else { return }
            state.bindings[id] = account
            state[id, account].interrupt()
        } else if let account = state.bindings.removeValue(forKey: id) {
            state[id, account].interrupt()
        }
        record(enabled ? "Automatic kickoff on" : "Automatic kickoff off", id)
        persist()
        cancel(id.source)
        scheduleNow(id.source)
    }

    public func setGraceMinutes(_ value: Int) {
        let minutes = min(60, max(0, value))
        guard state.graceMinutes != minutes else { return }
        state.graceMinutes = minutes
        state.interrupt()
        persist()
        cancel()
        scheduleNow()
    }

    public func setClaudeMonitoring(_ enabled: Bool) {
        guard state.monitorClaude != enabled else { return }
        state.monitorClaude = enabled
        record(enabled ? "Web monitoring on" : "Web monitoring off", .claude)
        persist()
        cancel(.claude)
        if enabled { scheduleNow(.claude) }
        else { rows.removeValue(forKey: .claude); arm() }
    }

    public func clearReport() { dryReport.removeAll() }

    /// Start work without blocking the menu. A manual check never replaces an
    /// automatic one already in flight, or moves a scheduled deadline back.
    public func check(_ mode: CheckMode, sources requested: [ProviderSource]? = nil) async {
        guard running, !sleeping, !storageFailure else { return }
        legacyConflict = legacyCheck()
        if mode == .dryCheck { dryReport.removeAll() }
        var started: [Task<Void, Never>] = []
        for source in sources where requested?.contains(source) != false {
            if jobs[source] != nil {
                if mode == .dryCheck {
                    for id in source.providers { dryReport[id] = "Another check is in progress. Try again shortly." }
                }
                continue
            }
            let request = UUID()
            requestIDs[source] = request
            checks[source] = mode
            if mode == .scheduled { nextChecks[source] = nil }
            let job = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.poll(source, mode: mode, request: request)
                guard self.requestIDs[source] == request else { return }
                self.jobs[source] = nil
                self.requestIDs[source] = nil
                self.checks[source] = nil
                self.arm()
            }
            jobs[source] = job
            started.append(job)
        }
        arm()
        for task in started { await task.value }
    }

    private func scheduleNow(_ source: ProviderSource? = nil) {
        guard running, !sleeping else { return }
        for item in sources where source == nil || source == item { nextChecks[item] = clock() }
        arm()
    }

    private func arm() {
        alarm?.cancel()
        guard automatic, running, !sleeping, !storageFailure,
              let next = nextChecks.filter({ jobs[$0.key] == nil }).values.min() else { return }
        let wait = max(0, min(300, next.timeIntervalSince(clock())))
        alarm = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            let due = self.nextChecks.filter { $0.value <= self.clock() }.map(\.key)
            await self.check(.scheduled, sources: due)
        }
    }

    private func cancel(_ source: ProviderSource? = nil) {
        alarm?.cancel()
        for item in ProviderSource.allCases where source == nil || source == item {
            jobs.removeValue(forKey: item)?.cancel()
            requestIDs[item] = nil
            checks[item] = nil
            nextChecks[item] = nil
            for id in item.providers {
                rows[id]?.sending = false
                rows[id]?.decision = nil
            }
        }
        dryReport.removeAll()
    }

    private func current(_ source: ProviderSource, _ request: UUID) -> Bool {
        running && !sleeping && !storageFailure && !Task.isCancelled && requestIDs[source] == request
    }

    private func poll(_ source: ProviderSource, mode: CheckMode, request: UUID) async {
        let started = clock()
        let values = await gateway.read(source)
        guard current(source, request) else { return }
        var deadline = started.addingTimeInterval(300)
        for id in source.providers {
            guard current(source, request) else { return }
            let matching = values.filter { $0.provider == id }
            let reading = matching.count == 1 ? matching[0]
                : ProviderReading(provider: id, observedAt: clock(), issue: .invalidUsage)
            let now = clock()
            let prior = rows[id]
            var row = prior ?? ProviderStatus()
            row.checkedAt = now
            row.issue = reading.issue
            row.isStale = false
            if !(0...300).contains(now.timeIntervalSince(reading.observedAt)) { row.issue = .invalidUsage }
            if let bound = state.bindings[id], let observed = reading.accountID, observed != bound {
                row.issue = .accountChanged
            }
            if row.issue == nil || row.issue == .unsupportedModel {
                row.reading = reading
                for reset in [reading.session?.resetsAt, reading.weekly?.resetsAt].compactMap({ $0 }) where reset > now {
                    deadline = min(deadline, reset.addingTimeInterval(1))
                }
            } else {
                if row.issue == .accountChanged { row.reading = nil }
                row.isStale = row.reading != nil
            }
            let bound = state.bindings[id]
            let account = bound ?? reading.accountID
            var schedule = account.map { state[id, $0] } ?? KickSchedule()
            if interrupted.contains(id) { schedule.interrupt() }
            let previousConfirmation = schedule.lastConfirmedAt
            var decision: KickDecision = .blocked
            if row.issue == nil {
                decision = schedule.evaluate(reading, now: now, graceMinutes: state.graceMinutes)
            } else { schedule.interrupt() }
            if mode == .dryCheck {
                dryReport[id] = Self.describe(decision, row: row, provider: id)
            }
            let eligible = bound != nil && !state.paused && !legacyConflict && id != .claude
            if mode != .scheduled, bound != nil {
                switch decision {
                case .waiting, .ready: break
                default:
                    interrupted.insert(id)
                    row.decision = eligible ? decision : nil
                }
            }
            if mode == .scheduled {
                interrupted.remove(id)
                row.decision = eligible ? decision : nil
                if let bound {
                    if !eligible { schedule.interrupt() }
                    if eligible && previousConfirmation != schedule.lastConfirmedAt {
                        record("Window activation confirmed", id)
                    }
                    state[id, bound] = schedule
                }
                if row.issue != prior?.issue && row.issue != .unsupportedModel {
                    if let issue = row.issue { record(issue.summary, id, warning: true) }
                    else if prior?.issue != nil { record("Usage available again", id) }
                }
                if eligible {
                    switch decision {
                    case .waiting(let date), .cooldown(let date): deadline = min(deadline, date)
                    default: break
                    }
                }
            }
            rows[id] = row
            if mode == .scheduled, eligible, decision == .ready, let bound {
                await dispatch(reading, account: bound, request: request)
                deadline = min(deadline, clock().addingTimeInterval(15))
            }
        }
        guard current(source, request) else { return }
        if mode == .scheduled {
            nextChecks[source] = max(clock().addingTimeInterval(1), deadline)
            persist()
        } else if let next = nextChecks[source] {
            nextChecks[source] = min(next, deadline)
        }
    }

    private func dispatch(_ reading: ProviderReading, account: String, request: UUID) async {
        let id = reading.provider
        legacyConflict = legacyCheck()
        guard !legacyConflict, current(id.source, request), !state.paused, state.bindings[id] == account,
              reading.accountID == account, id != .claude else { return }
        state[id, account].beginAttempt(at: clock())
        record("Checking again before kickoff", id)
        guard persist() else { return }
        rows[id]?.sending = true
        var failure: ProviderIssue?
        do { try await gateway.send(reading) }
        catch { failure = (error as? ProviderIssue) ?? .unconfirmed }
        guard current(id.source, request) else { return }
        state[id, account].finishAttempt(at: clock(), issue: failure)
        rows[id]?.sending = false
        rows[id]?.issue = failure
        rows[id]?.decision = .awaitingConfirmation
        record(failure?.summary ?? "Prompt accepted. Waiting for quota confirmation.", id, warning: failure != nil)
        persist()
    }

    private static func describe(_ decision: KickDecision, row: ProviderStatus, provider: ProviderID) -> String {
        if row.issue == .unsupportedModel && provider == .partners { return "Monitoring only" }
        if let issue = row.issue { return issue.summary }
        if provider == .claude { return "Monitoring only" }
        switch decision {
        case .blocked: return "No verified window"
        case .active: return "Window active"
        case .weeklyOnly: return "Weekly limit only"
        case .exhausted: return "At limit"
        case .waiting: return "Would wait for grace period"
        case .ready: return "Would qualify if enabled"
        case .cooldown: return "Waiting before retry"
        case .awaitingConfirmation: return "Waiting for confirmation"
        }
    }

    private func record(_ message: String, _ provider: ProviderID? = nil, warning: Bool = false) {
        state.record(ActivityEntry(date: clock(), provider: provider, message: message, warning: warning))
    }

    @discardableResult
    private func persist() -> Bool {
        guard !storageFailure else { return false }
        do { try store.save(state); return true }
        catch {
            storageFailure = true
            cancel()
            return false
        }
    }
}
