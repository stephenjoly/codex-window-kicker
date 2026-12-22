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
    var sent: [ProviderID] = []
    var readCount = 0
    var slow = false
    var cancelled = false
    var eligible = true
    var attemptError: ProviderIssue?
    var legacy = false

    func read(_ source: ProviderSource) async -> [ProviderReading] {
        readCount += 1
        if slow {
            do { try await Task.sleep(for: .seconds(20)) } catch { cancelled = true }
        }
        return source.providers.map { id in
            ProviderReading(provider: id, observedAt: now, accountID: account,
                            session: eligible ? QuotaWindow(remaining: remaining, resetsAt: reset) : nil,
                            weekly: QuotaWindow(remaining: 0.76, resetsAt: nil),
                            model: id == .codex ? "gpt-6-luna" : (id == .gemini ? "gemini-4-hydrogen-low" : nil),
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
        #expect(e.canEnable(.codex))
    }

    @Test func priorSchedulerAndStorageFailureBlockDispatch() async throws {
        let f = Fixture(), store = BrokenStore()
        let e = try f.engine(store: store)
        await e.check(.refresh)
        e.setGraceMinutes(0)
        e.setEnabled(true, for: .gemini)
        f.legacy = true
        await e.check(.scheduled)
        #expect(e.legacyConflict)
        #expect(f.sent.isEmpty)
        f.legacy = false
        store.failWrites = true
        await e.check(.scheduled, sources: [.antigravity])
        #expect(e.storageFailure)
        #expect(e.health == .warning)
        #expect(f.sent.isEmpty)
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

    @Test func quitCancelsSlowPollAndStopsNewWork() async throws {
        let f = Fixture()
        f.slow = true
        let e = try f.engine()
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
        #expect(f.readCount == 2)
        e.setEnabled(true, for: .codex)
        f.eligible = false
        e.setClaudeMonitoring(true)
        await e.check(.scheduled)
        #expect(!e.canEnable(.codex))
        #expect(e.rows[.codex]?.decision == .weeklyOnly)
        #expect(e.health == .running)
        #expect(f.readCount == 5)
        e.setClaudeMonitoring(false)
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
        for _ in 0..<200 where engine.rows[.gemini] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(engine.rows[.codex]?.reading != nil)
        #expect(engine.rows[.gemini]?.reading != nil)
        engine.setGraceMinutes(0)
        engine.setEnabled(true, for: .gemini)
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
        let state = DemoGateway.initialState(.idle, now: date)
        let engine = try WindowEngine(gateway: DemoGateway(.idle, start: date),
                                      store: MemoryStore(state), automatic: false)
        engine.start()
        engine.setGraceMinutes(0)
        await engine.check(.scheduled)
        #expect(engine.schedule(for: .gemini)?.lastKickoffAt != nil)
        #expect(engine.schedule(for: .gemini)?.lastConfirmedAt == nil)
        await engine.check(.scheduled)
        #expect(engine.schedule(for: .gemini)?.lastConfirmedAt != nil)
        #expect(!engine.isEnabled(.claude))
        #expect(!engine.canEnable(.partners))
        engine.stop()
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
