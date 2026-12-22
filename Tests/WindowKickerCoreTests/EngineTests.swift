import Foundation
import Testing
@testable import WindowKickerCore

@MainActor
private final class Fixture: QuotaGateway {
    var now = Date(timeIntervalSince1970: 2_000_000_000)
    var account = "fixture-a"
    var issue: ProviderIssue?
    var reset: Date?
    var remaining = 1.0
    var weeklyRemaining = 0.76
    var codexModel = "gpt-6-luna"
    var partnerModel: String?
    var readingAge: TimeInterval = 0
    var sent: [ProviderID] = []
    var readCount = 0
    var reads: [ProviderSource] = []
    var slow = false
    var cancelled = false
    var eligible = true
    var attemptError: ProviderIssue?
    var legacy: Set<ProviderSource> = []

    func read(_ source: ProviderSource) async -> [ProviderReading] {
        readCount += 1
        reads.append(source)
        if slow {
            do { try await Task.sleep(for: .seconds(20)) } catch { cancelled = true }
        }
        return source.providers.map { id in
            ProviderReading(provider: id, observedAt: now.addingTimeInterval(-readingAge), accountID: account,
                            session: eligible ? QuotaWindow(remaining: remaining, resetsAt: reset) : nil,
                            weekly: QuotaWindow(remaining: weeklyRemaining, resetsAt: nil),
                            model: id == .codex ? codexModel : (id == .gemini ? "gemini-4-hydrogen-low" : partnerModel),
                            issue: issue)
        }
    }

    func send(_ reading: ProviderReading) async throws {
        sent.append(reading.provider)
        if let attemptError { throw attemptError }
    }

    func engine(store: (any StateStoring)? = nil, automatic: Bool = false) throws -> WindowEngine {
        let engine = try WindowEngine(gateway: self, store: store ?? MemoryStore(), automatic: automatic,
                                      clock: { self.now }, legacyCheck: { self.legacy })
        engine.start()
        return engine
    }

    func advance(_ interval: TimeInterval) { now.addTimeInterval(interval) }
}

@MainActor
private final class BrokenStore: StateStoring {
    var failWrites = false
    func load() throws -> SavedState { SavedState() }
    func save(_ state: SavedState) throws {
        if failWrites { throw StoreError.cannotAccess }
    }
}

@MainActor
struct EngineTests {
    @Test func defaultOffAndManualChecksDoNotQualify() async throws {
        let f = Fixture()
        let store = MemoryStore()
        let e = try f.engine(store: store)
        await e.check(.scheduled)
        #expect(e.health == .paused)
        #expect(f.readCount == 0)
        #expect(e.state.graceMinutes == 10)
        #expect(e.state.bindings.isEmpty)
        #expect(f.sent.isEmpty)
        #expect(!e.canEnable(.claude))
        e.setEnabled(true, for: .gemini)
        let previous = store.state[.gemini, f.account]
        await e.check(.dryCheck)
        f.advance(600)
        await e.check(.refresh)
        #expect(previous == store.state[.gemini, f.account])
        #expect(e.dryReport[.gemini] == "Would wait for grace period")
        #expect(f.sent.isEmpty)
        await e.check(.scheduled)
        #expect(e.rows[.gemini]?.decision == .waiting(until: f.now.addingTimeInterval(600)))
    }

    @Test func independentToggleDeadlineAndLaterConfirmation() async throws {
        let f = Fixture()
        let e = try f.engine()
        await e.check(.refresh)
        e.setGraceMinutes(2)
        e.setEnabled(true, for: .gemini)
        await e.check(.scheduled)
        #expect(e.nextChecks[.antigravity] == f.now.addingTimeInterval(120))
        f.advance(120)
        await e.check(.scheduled)
        #expect(f.sent == [.gemini])
        #expect(e.schedule(for: .gemini)?.lastKickoffAt == f.now)
        #expect(e.schedule(for: .gemini)?.lastConfirmedAt == nil)
        #expect(e.nextChecks[.antigravity] == f.now.addingTimeInterval(15))
        f.advance(15)
        f.remaining = 0.9
        f.reset = f.now.addingTimeInterval(77)
        await e.check(.scheduled)
        #expect(e.schedule(for: .gemini)?.lastConfirmedAt == f.now)
        #expect(e.nextChecks[.antigravity] == f.now.addingTimeInterval(78))
        #expect(f.sent.count == 1)
        e.setGraceMinutes(-10)
        #expect(e.state.graceMinutes == 0)
        e.setGraceMinutes(70)
        #expect(e.state.graceMinutes == 60)
    }

    @Test func sleepPauseAndRelaunchResetGraceButKeepChoices() async throws {
        let f = Fixture(), store = MemoryStore()
        let e = try f.engine(store: store)
        await e.check(.refresh)
        e.setEnabled(true, for: .codex)
        await e.check(.scheduled)
        f.advance(300)
        await e.check(.scheduled)
        e.sleep()
        let count = f.readCount
        f.advance(300)
        await e.check(.scheduled)
        #expect(f.readCount == count)
        e.wake()
        #expect(e.nextChecks[.codex] == f.now)
        await e.check(.scheduled)
        #expect(f.sent.isEmpty)
        e.setPaused(true)
        e.stop()
        let next = try f.engine(store: store)
        #expect(next.state.paused)
        #expect(next.isEnabled(.codex))
        next.setPaused(false)
        await next.check(.scheduled)
        #expect(next.rows[.codex]?.decision == .waiting(until: f.now.addingTimeInterval(600)))
        #expect(f.sent.isEmpty)
    }

    @Test func errorsStaleAndChangedAccountBlock() async throws {
        let f = Fixture()
        let e = try f.engine()
        await e.check(.refresh)
        e.setEnabled(true, for: .codex)
        await e.check(.scheduled)
        e.setGraceMinutes(0)
        f.issue = .signIn
        await e.check(.scheduled)
        #expect(e.rows[.codex]?.isStale == true)
        #expect(e.health == .warning)
        f.issue = nil
        f.account = "different-account"
        await e.check(.scheduled)
        #expect(e.rows[.codex]?.issue == .accountChanged)
        #expect(e.rows[.codex]?.reading == nil)
        #expect(f.sent.isEmpty)
        e.setEnabled(false, for: .codex)
        await e.check(.refresh)
        #expect(e.rows[.codex] == nil)
        e.setGraceMinutes(10)
        e.setEnabled(true, for: .codex)
        await e.check(.scheduled)
        #expect(e.canEnable(.codex))
        #expect(e.state.bindings[.codex] == "different-account")
    }

    @Test func priorSchedulerAndStorageFailureBlockDispatch() async throws {
        let f = Fixture(), store = BrokenStore()
        let e = try f.engine(store: store)
        await e.check(.refresh)
        e.setEnabled(true, for: .gemini)
        await e.check(.scheduled)
        e.setGraceMinutes(0)
        f.legacy = [.antigravity]
        await e.check(.scheduled)
        #expect(e.legacySources.contains(.antigravity))
        #expect(f.sent.isEmpty)
        f.legacy = []
        store.failWrites = true
        await e.check(.scheduled, sources: [.antigravity])
        #expect(e.storageFailure)
        #expect(e.health == .warning)
        #expect(f.sent.isEmpty)
    }

    @Test func installedAgentsOnlyAffectTheirOwnSubscription() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(LegacyJobs.sources(in: folder).isEmpty)
        for label in ["com.codex-window-kicker.agent", "com.stephenjoly.codex-window-kicker"] {
            try Data().write(to: folder.appending(path: label + ".plist"))
            #expect(LegacyJobs.sources(in: folder) == [.codex])
        }
        try Data().write(to: folder.appending(path: "com.claude-window-kicker.agent.plist"))
        #expect(LegacyJobs.sources(in: folder) == [.codex, .claude])
        try Data().write(to: folder.appending(path: "com.antigravity-window-kicker.agent.plist"))
        #expect(LegacyJobs.sources(in: folder) == Set(ProviderSource.allCases))
    }

    @Test func realSchedulerWaitsForFixedGeminiResetThenStartsExactlyOnce() async throws {
        let f = Fixture(), store = MemoryStore()
        f.legacy = [.codex, .claude]
        let engine = try f.engine(store: store)
        engine.setEnabled(true, for: .codex)
        engine.setEnabled(true, for: .gemini)
        f.reset = f.now.addingTimeInterval(18000)
        await engine.check(.scheduled)
        #expect(engine.health == .running)
        #expect(engine.monitorsOnly(.codex) && !engine.kickoffsEnabled(.codex))
        #expect(engine.kickoffsEnabled(.antigravity) && !engine.isSubscribed(.claude))
        #expect(store.state.bindings == [.gemini: f.account])
        #expect(engine.rows[.gemini]?.decision == .checkingWindow(recheckAt: f.now.addingTimeInterval(60)))
        #expect(!engine.canKickNow(.gemini))
        f.advance(60)
        await engine.check(.scheduled)
        #expect(engine.rows[.gemini]?.decision == .active)
        #expect(SubscriptionStatus(.antigravity, engine: engine, now: f.now).detail?.contains("Timer running") == true)
        await engine.kickNow(.gemini)
        f.advance(17930)
        await engine.check(.scheduled)
        #expect(engine.nextChecks[.antigravity] == f.now.addingTimeInterval(11))
        f.advance(11)
        await engine.check(.scheduled)
        #expect(engine.rows[.gemini]?.decision == .blocked && f.sent.isEmpty)
        f.reset = nil
        f.advance(300)
        await engine.check(.scheduled)
        #expect(engine.canKickNow(.gemini) && !engine.canKickNow(.codex))
        #expect(engine.rows[.gemini]?.decision == .waiting(until: f.now.addingTimeInterval(600)))
        f.advance(300)
        await engine.check(.scheduled)
        #expect(f.sent.isEmpty)
        f.advance(300)
        await engine.check(.scheduled)
        #expect(f.sent == [.gemini])
        #expect(engine.schedule(for: .gemini)?.lastConfirmedAt == nil)
        f.advance(15)
        f.remaining = 0.999
        f.reset = f.now.addingTimeInterval(17985)
        await engine.check(.scheduled)
        #expect(engine.schedule(for: .gemini)?.lastConfirmedAt == f.now)
        #expect(f.sent == [.gemini] && !f.reads.contains(.claude))
    }

    @Test func geminiManualChecksNeverVerifyMovementAndPauseRestartsGrace() async throws {
        let f = Fixture(), e = try f.engine()
        e.setEnabled(true, for: .gemini)
        let first = f.now
        func read(_ mode: CheckMode, after seconds: Double) async {
            f.advance(seconds)
            f.reset = f.now.addingTimeInterval(18000)
            await e.check(mode)
        }
        await read(.scheduled, after: 0)
        #expect(e.nextChecks[.antigravity] == first.addingTimeInterval(60))
        let status = SubscriptionStatus(.antigravity, engine: e, now: f.now)
        #expect(status.headline == "Checking window…" && !status.canKick)
        #expect(status.preview == status.headline && status.quota?.resetsAt == nil)
        await read(.refresh, after: 55)
        await read(.dryCheck, after: 1)
        #expect(!e.canKickNow(.gemini) && f.sent.isEmpty)
        await read(.scheduled, after: 4)
        #expect(e.rows[.gemini]?.decision == .waiting(until: first.addingTimeInterval(600)))
        e.setPaused(true)
        await read(.scheduled, after: 0)
        e.setPaused(false)
        await read(.scheduled, after: 0)
        #expect(!e.canKickNow(.gemini) && f.sent.isEmpty)
        await read(.scheduled, after: 60)
        #expect(e.rows[.gemini]?.decision == .waiting(until: first.addingTimeInterval(660)))
        #expect(e.canKickNow(.gemini))
        await read(.scheduled, after: 300)
        f.remaining = 0.99
        await read(.scheduled, after: 240)
        #expect(e.rows[.gemini]?.decision == .active && f.sent.isEmpty)
    }

    @Test func geminiZeroGraceStillWaitsAndCannotConfirmFromSlidingResets() async throws {
        let f = Fixture(), e = try f.engine()
        e.setGraceMinutes(0)
        e.setEnabled(true, for: .gemini)
        for seconds in [0.0, 56, 15, 60, 300] {
            f.advance(seconds)
            f.reset = f.now.addingTimeInterval(18000)
            await e.check(.scheduled)
            if seconds == 0 {
                await e.kickNow(.gemini)
                #expect(f.sent.isEmpty)
            } else {
                #expect(f.sent == [.gemini])
                #expect(e.rows[.gemini]?.decision == .awaitingConfirmation)
                #expect(e.schedule(for: .gemini)?.lastConfirmedAt == nil)
            }
        }
        f.advance(60)
        await e.check(.scheduled)
        #expect(e.schedule(for: .gemini)?.lastConfirmedAt == f.now)
        #expect(f.sent == [.gemini])
    }

    @Test func aMonitoringSwitchCannotBecomeAnAutomaticSenderOnRelaunch() async throws {
        for source in [ProviderSource.codex, .antigravity] {
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            let f = Fixture(), store = try StateStore(directory: folder)
            f.legacy = [source]
            let first = try f.engine(store: store)
            first.setGraceMinutes(0)
            first.setEnabled(true, for: source.primary)
            await first.check(.scheduled)
            #expect(first.monitorsOnly(source) && first.state.bindings.isEmpty && f.sent.isEmpty)
            first.stop()
            f.legacy = []
            let next = try f.engine(store: store)
            await next.check(.scheduled)
            await next.kickNow(source.primary)
            #expect(next.isSubscribed(source) && next.monitorsOnly(source))
            #expect(!next.canEnable(source.primary) && next.state.history.isEmpty && f.sent.isEmpty)
            next.setEnabled(false, for: source.primary)
            next.setEnabled(true, for: source.primary)
            await next.check(.scheduled)
            #expect(f.sent == [source.primary])
        }
    }

    @Test func weeklyOnlySwitchCannotApproveAFuturePlan() async throws {
        let f = Fixture()
        f.eligible = false
        let engine = try f.engine()
        engine.setGraceMinutes(0)
        engine.setEnabled(true, for: .codex)
        await engine.check(.scheduled)
        #expect(engine.state.bindings.isEmpty && engine.monitorsOnly(.codex))
        f.eligible = true
        f.advance(300)
        await engine.check(.scheduled)
        #expect(f.sent.isEmpty && engine.schedule(for: .codex) == nil)
        #expect(SubscriptionStatus(.codex, engine: engine, now: f.now).preview.contains("Monitoring only"))
    }

    @Test func uncertainOutcomeIsNotRetriedAfterRestart() async throws {
        let f = Fixture(), store = MemoryStore()
        let e = try f.engine(store: store)
        await e.check(.refresh)
        e.setGraceMinutes(0)
        e.setEnabled(true, for: .codex)
        f.attemptError = .unconfirmed
        await e.check(.scheduled)
        #expect(f.sent == [.codex])
        #expect(e.schedule(for: .codex)?.lastKickoffAt == nil)
        e.stop()
        let next = try f.engine(store: store)
        f.advance(1200)
        await next.check(.scheduled)
        #expect(f.sent == [.codex])
        #expect(next.rows[.codex]?.decision == .awaitingConfirmation)
    }

    @Test func disablingLiveSourceDiscardsBothLateReadings() async throws {
        let f = Fixture()
        let e = try WindowEngine(usageOnly: f, sources: [.antigravity], automatic: false, clock: { f.now })
        e.start()
        await e.check(.scheduled)
        #expect(e.rows[.gemini]?.reading != nil && e.rows[.partners]?.reading != nil)
        f.slow = true
        let request = Task { await e.check(.refresh) }
        for _ in 0..<200 where f.readCount < 2 { await Task.yield() }
        #expect(f.readCount == 2)
        e.setEnabled(false, for: .gemini)
        await request.value
        #expect(f.cancelled && f.sent.isEmpty)
        #expect(e.rows[.gemini] == nil && e.rows[.partners] == nil)
        #expect(e.nextChecks.isEmpty && e.checks.isEmpty && e.health == .paused)
        f.slow = false
        e.setEnabled(true, for: .gemini)
        await e.check(.scheduled)
        #expect(e.health == .running && e.state.bindings.isEmpty)
        #expect(e.rows[.gemini]?.reading != nil && e.rows[.partners]?.reading != nil)
        await e.stopAndWait()
    }

    @Test func quitCancelsSlowPollAndStopsNewWork() async throws {
        let f = Fixture()
        f.slow = true
        let e = try f.engine()
        e.setEnabled(true, for: .codex)
        let request = Task { await e.check(.scheduled, sources: [.codex]) }
        while f.readCount == 0 { await Task.yield() }
        await e.check(.refresh, sources: [.codex])
        #expect(f.readCount == 1)
        await e.stopAndWait()
        await request.value
        await e.check(.scheduled)
        #expect(f.cancelled)
        #expect(f.readCount == 1)
        #expect(e.nextChecks.isEmpty)
        #expect(e.rows[.codex]?.reading == nil)
    }

    @Test func weeklyOnlyAndDisabledMonitoring() async throws {
        let f = Fixture()
        let e = try f.engine()
        await e.check(.scheduled)
        #expect(f.readCount == 0)
        e.setEnabled(true, for: .codex)
        f.eligible = false
        e.setEnabled(true, for: .claude)
        await e.check(.scheduled)
        #expect(!e.canEnable(.codex))
        #expect(e.rows[.codex]?.decision == .weeklyOnly)
        #expect(e.health == .running)
        #expect(f.reads.count == 2)
        #expect(!f.reads.contains(.antigravity))
        e.setEnabled(false, for: .claude)
        #expect(e.rows[.claude] == nil)
        #expect(f.sent.isEmpty)
    }

    @Test func manualObservationCanInvalidateButNeverAccumulateGrace() async throws {
        let f = Fixture(), store = MemoryStore()
        let e = try f.engine(store: store)
        await e.check(.refresh)
        e.setEnabled(true, for: .gemini)
        e.setGraceMinutes(5)
        await e.check(.scheduled)
        let saved = store.state[.gemini, f.account]
        f.advance(240)
        f.remaining = 0.98
        await e.check(.dryCheck)
        #expect(e.dryReport[.gemini] == "Window active")
        #expect(saved == store.state[.gemini, f.account])
        f.advance(60)
        f.remaining = 1
        await e.check(.scheduled)
        #expect(f.sent.isEmpty)
        #expect(e.rows[.gemini]?.decision == .waiting(until: f.now.addingTimeInterval(300)))
    }

    @Test func automaticClockStartsChecksAndQuitStopsThem() async throws {
        let f = Fixture()
        let engine = try f.engine(automatic: true)
        #expect(engine.nextChecks.isEmpty)
        engine.setEnabled(true, for: .gemini)
        for _ in 0..<200 where engine.rows[.gemini] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(engine.rows[.codex] == nil)
        #expect(engine.rows[.gemini]?.reading != nil)
        engine.setGraceMinutes(0)
        for _ in 0..<200 where f.sent.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(f.sent == [.gemini])
        await engine.stopAndWait()
        let count = f.readCount
        engine.wake()
        await engine.check(.scheduled)
        #expect(!engine.running)
        #expect(engine.nextChecks.isEmpty)
        #expect(f.readCount == count)
    }

    @Test func demoAndFirstLaunchHaveSeparateInMemoryState() async throws {
        let date = Date()
        let fresh = DemoGateway.initialState(.fresh, now: date)
        #expect(fresh.bindings.isEmpty && !fresh.monitorClaude)
        let demo = try DemoSession(.idle, automatic: false)
        let engine = demo.engine
        engine.start()
        engine.setGraceMinutes(0)
        await engine.check(.scheduled)
        #expect(engine.schedule(for: .gemini)?.lastKickoffAt != nil)
        #expect(engine.schedule(for: .gemini)?.lastConfirmedAt == nil)
        await demo.skipToNextChange()
        #expect(engine.schedule(for: .gemini)?.lastConfirmedAt != nil)
        #expect(engine.isEnabled(.claude))
        #expect(engine.schedule(for: .claude)?.lastKickoffAt != nil)
        #expect(!engine.canEnable(.partners))
        engine.stop()
    }

    @Test func previewIsPureAndEarlyKickRechecksJustOneSubscription() async throws {
        let f = Fixture(), store = MemoryStore()
        let e = try f.engine(store: store)
        e.setEnabled(true, for: .gemini)
        e.setEnabled(true, for: .codex)
        await e.check(.scheduled)
        f.advance(61)
        let before = store.state[.gemini, f.account]
        let untouched = e.nextChecks[.codex]
        for _ in 0..<3 {
            let preview = SubscriptionStatus(.antigravity, engine: e, now: f.now)
            #expect(preview.canKick && preview.preview.contains("8m 59s"))
        }
        #expect(before == store.state[.gemini, f.account])
        #expect(f.readCount == 2 && f.sent.isEmpty)
        async let first: Void = e.kickNow(.gemini)
        async let second: Void = e.kickNow(.gemini)
        _ = await (first, second)
        await e.kickNow(.gemini)
        #expect(f.readCount == 3 && f.reads.last == .antigravity)
        #expect(f.sent == [.gemini])
        #expect(!e.canKickNow(.gemini))
        #expect(e.nextChecks[.codex] == untouched)
        #expect(e.state.graceMinutes == 10)
        let pending = SubscriptionStatus(.antigravity, engine: e, now: f.now)
        #expect(pending.preview.hasPrefix("Prompt accepted"))
        #expect(store.state[.gemini, f.account].lastAttemptAt != nil)
        #expect(store.state[.gemini, f.account].lastConfirmedAt == nil)
        f.advance(15)
        f.remaining = 0.97
        f.reset = f.now.addingTimeInterval(17985)
        await e.check(.scheduled, sources: [.antigravity])
        let confirmed = SubscriptionStatus(.antigravity, engine: e, now: f.now)
        #expect(confirmed.preview.hasPrefix("Window confirmed"))
        #expect(f.sent == [.gemini])
    }

    @Test func earlyKickNeverOverridesFreshEligibilityOrAuthorization() async throws {
        for change in ["used", "weekly", "model", "identity", "auth", "clock", "stale", "pause",
                       "job", "sleep", "off", "past", "storage", "weeklyOnly", "expired", "newReset"] {
            let f = Fixture(), store = BrokenStore()
            let e = try f.engine(store: store)
            e.setEnabled(true, for: .codex)
            await e.check(.scheduled)
            #expect(e.canKickNow(.codex))
            switch change {
            case "used": f.remaining = 0.98
            case "weekly": f.weeklyRemaining = 0
            case "model": f.codexModel = "unverified"
            case "identity": f.account = "other"
            case "auth": f.issue = .signIn
            case "clock": f.advance(-1)
            case "stale": f.readingAge = 301
            case "pause": e.setPaused(true)
            case "job": f.legacy = [.codex]
            case "sleep": e.sleep()
            case "off": e.setEnabled(false, for: .codex)
            case "past": f.advance(700)
            case "storage": store.failWrites = true
            case "weeklyOnly": f.eligible = false
            case "expired": f.reset = f.now
            case "newReset": f.reset = f.now.addingTimeInterval(18000)
            default: Issue.record("Missing fixture")
            }
            await e.kickNow(.codex)
            #expect(f.sent.isEmpty, "Should block \(change)")
            if change == "storage" { #expect(e.storageFailure) }
        }
    }

    @Test func newResetAtDeadlineBlocksEvenWhenUsageRoundsDownToZero() async throws {
        let f = Fixture()
        let e = try f.engine()
        e.setGraceMinutes(5)
        e.setEnabled(true, for: .codex)
        await e.check(.scheduled)
        f.advance(300)
        f.reset = f.now.addingTimeInterval(18000)
        await e.check(.scheduled)
        #expect(f.sent.isEmpty && e.rows[.codex]?.decision == .active)
        f.advance(300)
        await e.check(.scheduled)
        #expect(f.sent.isEmpty && e.rows[.codex]?.decision == .active)
        f.advance(300)
        f.reset = f.now.addingTimeInterval(18000)
        await e.check(.scheduled)
        #expect(e.rows[.codex]?.decision == .waiting(until: f.now.addingTimeInterval(300)))
    }

    @Test func offCancelsEarlyCheckAndReenableStartsOver() async throws {
        let f = Fixture()
        let e = try f.engine()
        e.setEnabled(true, for: .gemini)
        await e.check(.scheduled)
        f.advance(250)
        f.slow = true
        let request = Task { await e.kickNow(.gemini) }
        for _ in 0..<200 where f.readCount < 2 { await Task.yield() }
        #expect(f.readCount == 2)
        #expect(!e.canKickNow(.gemini))
        e.setEnabled(false, for: .gemini)
        await request.value
        #expect(f.cancelled && f.sent.isEmpty)
        #expect(e.rows[.gemini] == nil && e.rows[.partners] == nil)
        #expect(e.nextChecks.isEmpty && e.checks.isEmpty)
        f.slow = false
        f.advance(15)
        await e.check(.scheduled)
        await e.check(.refresh)
        await e.check(.dryCheck)
        #expect(f.readCount == 2)
        e.setEnabled(true, for: .gemini)
        await e.check(.scheduled)
        #expect(e.rows[.gemini]?.decision == .waiting(until: f.now.addingTimeInterval(600)))
    }

    @Test func failedFirstCheckRequiresExplicitRetryAndNoLatentLogin() async throws {
        let f = Fixture(), store = MemoryStore()
        let e = try f.engine(store: store)
        f.issue = .signIn
        e.setGraceMinutes(0)
        e.setEnabled(true, for: .codex)
        await e.check(.scheduled)
        #expect(!e.isSubscribed(.codex))
        #expect(e.connecting.isEmpty && e.nextChecks.isEmpty)
        #expect(store.state.bindings.isEmpty)
        #expect(SubscriptionStatus(.codex, engine: e, now: f.now).issue == .signIn)
        f.issue = nil
        f.account = "new-sign-in"
        await e.check(.scheduled)
        #expect(f.sent.isEmpty && f.readCount == 1)
        e.setEnabled(true, for: .codex)
        await e.check(.scheduled)
        #expect(store.state.bindings[.codex] == f.account)
        #expect(f.sent == [.codex])
    }

    @Test func onlyPrimaryGroupMaySendAndAChangedLoginHidesBothLimits() async throws {
        let f = Fixture()
        f.partnerModel = "gpt-6"
        var old = SavedState()
        old.bindings[.partners] = f.account
        old.bindings[.gemini] = f.account
        old.graceMinutes = 0
        let store = MemoryStore(old)
        let e = try f.engine(store: store)
        e.setEnabled(true, for: .partners)
        await e.check(.scheduled)
        #expect(e.subscriptions == [.antigravity])
        #expect(store.state.bindings[.partners] == nil)
        #expect(e.rows[.partners]?.reading != nil && !e.isEnabled(.partners))
        #expect(f.sent == [.gemini])
        f.account = "other"
        await e.check(.scheduled)
        #expect(e.rows[.gemini]?.issue == .accountChanged)
        #expect(e.rows[.partners]?.issue == .accountChanged)
        #expect(e.rows[.partners]?.reading == nil)
    }

    @Test func liveClaudeCannotSendEvenWithMatchingSyntheticIdentity() async throws {
        let f = Fixture()
        f.partnerModel = "demo-claude"
        f.account = "demo-claude"
        let e = try f.engine()
        e.setGraceMinutes(0)
        e.setEnabled(true, for: .claude)
        await e.check(.scheduled)
        await e.kickNow(.claude)
        #expect(!e.isDemo && e.isSubscribed(.claude))
        #expect(e.state.bindings[.claude] == nil)
        #expect(f.sent.isEmpty && f.reads == [.claude])
        let web = SubscriptionStatus(.claude, engine: e, now: f.now)
        #expect(!web.canKick && web.preview.contains("Web usage only"))
        e.setEnabled(false, for: .claude)
        await e.check(.refresh)
        #expect(f.readCount == 1)
    }

    @Test func diskStoreLockAndCorruption() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try StateStore(directory: folder)
        #expect(throws: StoreError.alreadyRunning) { try StateStore(directory: folder) }
        var state = SavedState()
        state.paused = true
        state.graceMinutes = 37
        try store.save(state)
        #expect(try store.load().graceMinutes == 37)
        let file = folder.appending(path: "state.json")
        let bad = Data("corrupt".utf8)
        try bad.write(to: file)
        #expect(throws: StoreError.invalidState) { try store.load() }
        #expect(try Data(contentsOf: file) == bad)
    }
}
