import Foundation
import Observation

public enum Health: Equatable { case running, paused, warning }
public enum CheckMode: Equatable, Sendable { case scheduled, refresh, dryCheck }

/// Only jobs for the same subscription can duplicate a kickoff. A plist
/// still counts when unloaded, since it may run at the next login.
public enum LegacyJobs {
    public static func sources(in directory: URL) -> Set<ProviderSource> {
        let labels: [ProviderSource: [String]] = [
            .codex: ["com.codex-window-kicker.agent", "com.stephenjoly.codex-window-kicker"],
            .claude: ["com.claude-window-kicker.agent"],
            .antigravity: ["com.antigravity-window-kicker.agent", "com.stephenjoly.antigravity-window-kicker"]
        ]
        return Set(labels.compactMap { source, names in
            names.contains { FileManager.default.fileExists(atPath: directory.appending(path: $0 + ".plist").path) }
                ? source : nil
        })
    }
}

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

/// This adapter is never given the app's persistent store. Even an accidental
/// dispatch from a usage-only session cannot call the underlying sender.
struct UsageOnlyGateway: QuotaGateway {
    let base: any QuotaReader

    func read(_ source: ProviderSource) async -> [ProviderReading] {
        await base.read(source)
    }

    func send(_ reading: ProviderReading) async throws {
        throw ProviderIssue.rejected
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
    public private(set) var legacySources: Set<ProviderSource> = []
    public private(set) var connecting: Set<ProviderSource> = []
    public let isDemo: Bool
    public let isUsageOnly: Bool
    private var readSources: Set<ProviderSource> = []
    public var now: Date { clock() }
    public var subscriptions: [ProviderSource] { ProviderSource.allCases.filter(isSubscribed) }

    @ObservationIgnored private let gateway: any QuotaGateway
    @ObservationIgnored private let store: any StateStoring
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private let legacyCheck: @MainActor () -> Set<ProviderSource>
    @ObservationIgnored private let automatic: Bool
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var jobs: [ProviderSource: Task<Void, Never>] = [:]
    @ObservationIgnored private var requestIDs: [ProviderSource: UUID] = [:]
    // Manual observations can disprove continuous inactivity. They never
    // start or extend qualification, and Dry Check never writes history.
    @ObservationIgnored private var interrupted: Set<ProviderID> = []
    @ObservationIgnored private var demoWaits: [ProviderID: TimeInterval] = [:]

    public init(gateway: any QuotaGateway, store: any StateStoring,
                automatic: Bool = true, clock: @escaping @MainActor () -> Date = Date.init,
                legacyCheck: @escaping @MainActor () -> Set<ProviderSource> = { [] }) throws {
        self.isDemo = gateway is DemoGateway && store is MemoryStore
        self.isUsageOnly = gateway is UsageOnlyGateway
        self.gateway = gateway
        self.store = store
        self.automatic = automatic
        self.clock = clock
        self.legacyCheck = legacyCheck
        self.state = try store.load()
        self.legacySources = legacyCheck()
        // Older builds could bind the secondary Antigravity group. Never keep
        // a hidden second sender behind the single subscription switch.
        if let account = state.bindings.removeValue(forKey: .partners) {
            state[.partners, account].interrupt()
        }
        if isDemo, let demo = gateway as? DemoGateway {
            switch demo.scenario {
            case .normal: demoWaits = [.gemini: 360]
            case .idle: demoWaits = [.gemini: 180, .claude: 360]
            default: break
            }
        }
    }

    /// Explicit, ephemeral access to real usage. Never inherit an older
    /// installation's opt-ins, history, cooldowns or model authorizations.
    public convenience init(usageOnly gateway: any QuotaReader,
                            sources: Set<ProviderSource> = Set(ProviderSource.allCases),
                            automatic: Bool = true,
                            clock: @escaping @MainActor () -> Date = Date.init) throws {
        try self.init(gateway: UsageOnlyGateway(base: gateway), store: MemoryStore(),
                      automatic: automatic, clock: clock)
        self.readSources = sources
    }

    public var health: Health {
        if storageFailure { return .warning }
        if !running || state.paused { return .paused }
        if subscriptions.isEmpty { return .paused }
        for source in subscriptions {
            if legacySources.contains(source) && !monitorsOnly(source) { return .warning }
            guard let row = rows[source.primary] else { continue }
            if row.issue != nil || row.isStale || row.decision == .blocked { return .warning }
            if row.decision == .awaitingConfirmation, let schedule = schedule(for: source.primary),
               let attempt = schedule.lastAttemptAt, (schedule.lastKickoffAt ?? .distantPast) < attempt {
                return .warning
            }
            if let checked = row.checkedAt, clock().timeIntervalSince(checked) > 900 { return .warning }
        }
        return .running
    }

    public func isSubscribed(_ source: ProviderSource) -> Bool {
        if isUsageOnly { return readSources.contains(source) }
        if source == .claude && !isDemo { return state.monitorClaude }
        return connecting.contains(source) || state.bindings[source.primary] != nil ||
            state.monitors?.contains(source) == true
    }

    public func monitorsOnly(_ source: ProviderSource) -> Bool {
        isUsageOnly || (!isDemo && source == .claude) || state.monitors?.contains(source) == true
    }

    public func kickoffsEnabled(_ source: ProviderSource) -> Bool {
        running && !sleeping && !storageFailure && !state.paused && !monitorsOnly(source) &&
            !legacySources.contains(source) && state.bindings[source.primary] != nil
    }

    public func isEnabled(_ id: ProviderID) -> Bool {
        id == id.source.primary && isSubscribed(id.source)
    }

    public func canEnable(_ id: ProviderID) -> Bool {
        guard !monitorsOnly(id.source), id == id.source.primary, !storageFailure, !legacySources.contains(id.source),
              let row = rows[id], let reading = row.reading, row.issue == nil, !row.isStale,
              reading.session != nil, reading.weekly != nil,
              let model = reading.model, id.allows(model: model) || isDemoClaude(reading),
              let account = reading.accountID, !account.isEmpty,
              (0...300).contains(clock().timeIntervalSince(reading.observedAt)) else { return false }
        return true
    }

    private func isDemoClaude(_ reading: ProviderReading) -> Bool {
        isDemo && reading.provider == .claude && reading.accountID == "demo-claude" && reading.model == "demo-claude"
    }

    public func canKickNow(_ id: ProviderID) -> Bool {
        guard running, !sleeping, !state.paused, canEnable(id), !interrupted.contains(id),
              checks[id.source] == nil, let row = rows[id], !row.sending,
              let account = state.bindings[id], account == row.reading?.accountID,
              case .waiting(let until) = row.decision, until > clock() else { return false }
        return true
    }

    /// Early sends are possible only during an existing scheduled wait. A new
    /// observation must prove it's still the same window, account and model.
    public func kickNow(_ id: ProviderID) async {
        legacySources = legacyCheck()
        guard canKickNow(id), case .waiting(let until) = rows[id]?.decision else { return }
        await check(.scheduled, requested: [id.source], earlyDeadline: until)
    }

    public func schedule(for id: ProviderID) -> KickSchedule? {
        guard !monitorsOnly(id.source) else { return nil }
        guard let account = state.bindings[id] ?? rows[id]?.reading?.accountID else { return nil }
        return state[id, account]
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
        connecting.removeAll()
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
        connecting.removeAll()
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
        guard !isUsageOnly, state.paused != paused else { return }
        state.paused = paused
        state.interrupt()
        record(paused ? "All kickoffs paused" : "Kickoffs resumed")
        persist()
        cancel()
        scheduleNow()
    }

    public func setEnabled(_ enabled: Bool, for id: ProviderID) {
        let source = id.source
        guard id == source.primary, !storageFailure, isSubscribed(source) != enabled else { return }
        if isUsageOnly {
            guard running, !sleeping else { return }
            cancel(source)
            if enabled {
                readSources.insert(source)
            } else {
                readSources.remove(source)
                for group in source.providers { rows[group] = nil }
            }
            record(enabled ? "Usage checks turned on" : "Usage checks turned off", id)
            scheduleNow(source)
            return
        }
        // Honour the mode shown when the switch was pressed even if a file
        // disappeared since the last scan. A monitor has no account binding.
        let monitoring = monitorsOnly(source) || (enabled && legacySources.contains(source))
        legacySources = legacyCheck()
        if enabled {
            guard running, !sleeping else { return }
            // No background polling while off. Bind only to the verified reading
            // returned by the first check after this explicit switch-on.
            if id == .claude && !isDemo {
                state.monitorClaude = true
                record("Web usage checks turned on", id)
            } else if monitoring || legacySources.contains(source) {
                state.monitors = (state.monitors ?? []).union([source])
                record("Usage checks on. An older job blocks kickoffs.", id)
            } else {
                connecting.insert(source)
            }
        } else {
            connecting.remove(source)
            state.monitors?.remove(source)
            if source == .claude { state.monitorClaude = false }
            for group in source.providers {
                if let account = state.bindings.removeValue(forKey: group) {
                    state[group, account].interrupt()
                }
                rows[group] = nil
                interrupted.remove(group)
            }
            record(monitoring ? "Usage checks turned off" : "Checks and kickoffs turned off", id)
        }
        demoWaits[id] = nil
        cancel(source)
        guard persist() else { return }
        scheduleNow(source)
    }

    public func setGraceMinutes(_ value: Int) {
        let minutes = min(60, max(0, value))
        guard !isUsageOnly, state.graceMinutes != minutes else { return }
        state.graceMinutes = minutes
        state.interrupt()
        persist()
        cancel()
        scheduleNow()
    }

    public func recordPowerChange(_ message: String) {
        record(message)
        persist()
    }

    public func clearReport() { dryReport.removeAll() }

    /// Start work without blocking the menu. A manual check never replaces an
    /// automatic one already in flight, or moves a scheduled deadline back.
    public func check(_ mode: CheckMode, sources requested: [ProviderSource]? = nil) async {
        await check(mode, requested: requested, earlyDeadline: nil)
    }

    private func check(_ mode: CheckMode, requested: [ProviderSource]?, earlyDeadline: Date?) async {
        guard running, !sleeping, !storageFailure else { return }
        legacySources = legacyCheck()
        if mode == .dryCheck { dryReport.removeAll() }
        var started: [Task<Void, Never>] = []
        for source in subscriptions where requested?.contains(source) != false {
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
            if earlyDeadline != nil { rows[source.primary]?.sending = true }
            let job = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.poll(source, mode: mode, request: request, earlyDeadline: earlyDeadline)
                guard self.requestIDs[source] == request else { return }
                self.rows[source.primary]?.sending = false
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
        for item in subscriptions where source == nil || source == item { nextChecks[item] = clock() }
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
            demoWaits[item.primary] = nil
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

    private func poll(_ source: ProviderSource, mode: CheckMode, request: UUID, earlyDeadline: Date?) async {
        let started = clock()
        let values = monitorsOnly(source) ? await gateway.readUsage(source) : await gateway.read(source)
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
            // Secondary limits are part of the same subscription. Do not show
            // another account's quota if the CLI login changes.
            if let bound = state.bindings[source.primary], let observed = reading.accountID, observed != bound {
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
            if mode == .scheduled, id == .codex, connecting.contains(source),
               reading.session == nil, reading.weekly != nil, row.issue == nil || row.issue == .unsupportedModel,
               reading.accountID?.isEmpty == false {
                connecting.remove(source)
                state.monitors = (state.monitors ?? []).union([source])
                record("Weekly usage checks on. No five-hour kickoff.", id)
            }
            if monitorsOnly(source) {
                // A model is not needed to display valid quota information.
                // Do not enter the authorization, grace or attempt paths.
                if row.issue == .unsupportedModel, reading.session != nil || reading.weekly != nil {
                    row.issue = nil
                }
                if row.issue == nil && reading.session == nil && reading.weekly == nil {
                    row.issue = .invalidUsage
                }
                if !isUsageOnly && id == .codex && row.issue == nil && reading.session == nil {
                    row.decision = .weeklyOnly
                } else {
                    row.decision = nil
                }
                if row.issue != prior?.issue, let error = row.issue {
                    record(error.summary, id, warning: true)
                } else if row.issue == nil && (prior == nil || prior?.issue != nil) && id == source.primary {
                    record("Live usage available", id)
                }
                if mode == .dryCheck { dryReport[id] = row.issue?.summary ?? "Live usage only" }
                rows[id] = row
                continue
            }
            if mode == .scheduled, id == source.primary, connecting.remove(source) != nil {
                legacySources = legacyCheck()
                guard !legacySources.contains(source), (row.issue == nil || row.issue == .unsupportedModel),
                      let account = reading.accountID, !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      reading.weekly != nil, (id != .claude || isDemoClaude(reading)) else {
                    // Do not leave a latent authorization to bind a later login.
                    let issue = row.issue ?? (legacySources.contains(source) ? .rejected : .invalidUsage)
                    row.issue = issue
                    row.reading = nil
                    rows[id] = row
                    record(issue.summary, id, warning: true)
                    persist()
                    return
                }
                state.bindings[id] = account
                if id == .claude { state.monitorClaude = true }
                state[id, account].interrupt()
                record("Checks and kickoffs turned on", id)
            }
            let bound = state.bindings[id]
            let account = bound ?? reading.accountID
            var schedule = account.map { state[id, $0] } ?? KickSchedule()
            if interrupted.contains(id) { schedule.interrupt() }
            let previousTimer = schedule.geminiReset
            let previousConfirmation = schedule.lastConfirmedAt
            var decision: KickDecision = .blocked
            if row.issue == nil {
                if mode == .scheduled, isDemo, let elapsed = demoWaits.removeValue(forKey: id) {
                    // Reconstruct two fixture observations for the already-running demo.
                    // Wake, pause, changing a setting and live accounts never get this credit.
                    for seconds in [elapsed, elapsed / 2] {
                        let date = reading.observedAt.addingTimeInterval(-seconds)
                        let seed = ProviderReading(provider: id, observedAt: date, accountID: reading.accountID,
                                                   session: reading.session, weekly: reading.weekly, model: reading.model)
                        _ = schedule.evaluate(seed, now: date, graceMinutes: state.graceMinutes, demoClaude: isDemo)
                    }
                }
                decision = schedule.evaluate(reading, now: now, graceMinutes: state.graceMinutes, demoClaude: isDemo)
            } else { schedule.interrupt() }
            if mode == .dryCheck {
                dryReport[id] = Self.describe(decision, row: row, provider: id)
            }
            let eligible = id == source.primary && kickoffsEnabled(source) &&
                (id != .claude || isDemoClaude(reading))
            let early = earlyDeadline != nil && id == source.primary
            let unchangedWait = earlyDeadline.map { decision == .waiting(until: $0) || decision == .ready } ?? false
            let shouldSend = eligible && (early
                ? unchangedWait && prior?.reading?.model == reading.model
                : decision == .ready)
            if mode != .scheduled, bound != nil {
                switch decision {
                case .checkingWindow, .waiting, .ready:
                    // A consistent refresh cannot supply or displace the
                    // second scheduled observation.
                    if previousTimer?.kind == .checking, previousTimer?.tracks(reading) == true { break }
                    // A manual read can end an active window, but it cannot
                    // start a new countdown or restore a lost qualification.
                    if case .waiting = prior?.decision,
                       !interrupted.contains(id), decision == prior?.decision || decision == .ready {
                        break
                    }
                    interrupted.insert(id)
                    row.decision = nil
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
                    if previousConfirmation != schedule.lastConfirmedAt {
                        record("Window activation confirmed", id)
                    }
                    state[id, bound] = schedule
                }
                if row.issue != prior?.issue && row.issue != .unsupportedModel {
                    if let issue = row.issue { record(issue.summary, id, warning: true) }
                    else if prior?.issue != nil { record("Usage available again", id) }
                }
                if eligible && !shouldSend {
                    switch decision {
                    case .checkingWindow(let date), .waiting(let date), .cooldown(let date):
                        deadline = min(deadline, date)
                    case .awaitingConfirmation:
                        if let timer = schedule.geminiReset, timer.kind == .checking || timer.kind == .other {
                            deadline = min(deadline, timer.recheck)
                        }
                    default: break
                    }
                }
            }
            rows[id] = row
            if mode == .scheduled, shouldSend, let bound {
                await dispatch(reading, account: bound, request: request, early: early)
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

    private func dispatch(_ reading: ProviderReading, account: String, request: UUID, early: Bool) async {
        let id = reading.provider
        legacySources = legacyCheck()
        guard kickoffsEnabled(id.source), current(id.source, request), state.bindings[id] == account,
              reading.accountID == account, id == id.source.primary,
              id != .claude || isDemoClaude(reading) else { return }
        let verified = state[id, account]
        state[id, account].beginAttempt(at: clock())
        record(early ? "Kick Off Now requested. Checking the window again." : "Checking again before kickoff", id)
        guard persist() else { return }
        rows[id]?.sending = true
        var failure: ProviderIssue?
        do { try await gateway.send(reading, verifying: verified) }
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
        if provider == .partners { return "Other models share the Antigravity subscription" }
        if let issue = row.issue { return issue.summary }
        if provider == .claude && row.reading?.model == nil { return "Web usage only" }
        switch decision {
        case .blocked: return "No verified window"
        case .active: return "Window active"
        case .checkingWindow: return "Checking window…"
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
