import Foundation
import Testing
@testable import WindowKickerCore

@MainActor
private final class UsageFixture: QuotaGateway {
    var date = Date(timeIntervalSince1970: 2_000_000_000)
    var reads: [ProviderSource] = []
    var sends: [ProviderID] = []
    var failure: ProviderIssue?
    var weeklyOnly = false
    var idle = false
    var withModel = true

    func read(_ source: ProviderSource) async -> [ProviderReading] {
        reads.append(source)
        return source.providers.map { id in
            if let failure { return ProviderReading(provider: id, observedAt: date, issue: failure) }
            let available = withModel && id != .partners
            let session = QuotaWindow(remaining: idle ? 1 : 0.61, resetsAt: idle ? nil : date.addingTimeInterval(120))
            return ProviderReading(provider: id, observedAt: date, accountID: "fixture",
                session: weeklyOnly ? nil : session,
                weekly: QuotaWindow(remaining: 0.9, resetsAt: date.addingTimeInterval(42000)),
                model: available ? (id == .codex ? "gpt-6-luna" : "gemini-4-hydrogen-low") : nil,
                issue: available ? nil : .unsupportedModel)
        }
    }

    func send(_ reading: ProviderReading) async throws { sends.append(reading.provider) }

    func engine() throws -> WindowEngine {
        let engine = try WindowEngine(usageOnly: self, automatic: false, clock: { self.date })
        engine.start()
        return engine
    }
}

@MainActor
struct LiveUsageTests {
    @Test func liveUsageNeverAuthorizesAPrompt() async throws {
        let f = UsageFixture()
        f.idle = true
        let engine = try f.engine()
        #expect(engine.isUsageOnly && !engine.isDemo)
        #expect(engine.subscriptions == ProviderSource.allCases)
        engine.setGraceMinutes(0)
        engine.setPaused(false)
        for _ in 0..<4 {
            await engine.check(.scheduled)
            for source in engine.subscriptions {
                #expect(!engine.canEnable(source.primary) && !engine.canKickNow(source.primary))
                await engine.kickNow(source.primary)
                #expect(engine.schedule(for: source.primary) == nil)
                #expect(engine.rows[source.primary]?.decision == nil)
            }
            f.date.addTimeInterval(300)
        }
        #expect(f.reads.count == 12 && f.sends.isEmpty)
        #expect(engine.state.bindings.isEmpty && engine.state.history.isEmpty)
        #expect(engine.state.graceMinutes == 10)
        let adapter = UsageOnlyGateway(base: f)
        let reading = try #require(engine.rows[.codex]?.reading)
        await #expect(throws: ProviderIssue.rejected) { try await adapter.send(reading) }
        #expect(f.sends.isEmpty)
    }

    @Test func missingModelStillDisplaysBothIndependentAllowances() async throws {
        let f = UsageFixture()
        f.withModel = false
        let engine = try f.engine()
        await engine.check(.scheduled)
        #expect(engine.health == .running)
        for id in [ProviderID.gemini, .partners] {
            let row = try #require(engine.rows[id])
            #expect(row.issue == nil && !row.isStale)
            #expect(row.reading?.weekly?.remaining == 0.90)
            #expect(row.reading?.session?.remaining == 0.61)
        }
        #expect(engine.nextChecks[.antigravity] == f.date.addingTimeInterval(121))
        engine.setEnabled(false, for: .gemini)
        #expect(engine.rows[.partners] == nil && engine.rows[.gemini] == nil)
        #expect(engine.nextChecks[.antigravity] == nil)
        f.reads.removeAll()
        await engine.check(.refresh)
        #expect(!f.reads.contains(.antigravity) && f.reads.count == 2)
        engine.setEnabled(true, for: .gemini)
        #expect(engine.nextChecks[.antigravity] == f.date && engine.state.bindings.isEmpty)
    }

    @Test func metersReflectOnlyTheObservedWindows() async throws {
        let f = UsageFixture()
        let engine = try f.engine()
        await engine.check(.scheduled)
        let values = UsageDetails(engine.rows[.gemini])
        #expect(values.updatedAt == f.date)
        #expect(values.allowances.map(\.id) == [.session, .weekly])
        #expect(values.allowances.map(\.window.remaining) == [0.61, 0.90])
        let short = try #require(values.allowances.first)
        #expect(short.timeRemaining(at: f.date) == 120.0 / 18_000)
        #expect(short.timeRemaining(at: f.date.addingTimeInterval(120)) == nil)
        #expect(short.timeRemaining(at: f.date.addingTimeInterval(-20_000)) == nil)
        f.idle = true
        await engine.check(.scheduled)
        let noReset = UsageDetails(engine.rows[.partners])
        #expect(noReset.allowances.first?.timeRemaining(at: f.date) == nil)
        #expect(noReset.allowances.first?.window.resetsAt == nil)
        let noResetStatus = SubscriptionStatus(.antigravity, engine: engine, now: f.date)
        #expect(!noResetStatus.headline.contains("unused"))
        f.weeklyOnly = true
        await engine.check(.refresh)
        #expect(UsageDetails(engine.rows[.codex]).allowances.map(\.id) == [.weekly])
        #expect(UsageDetails(engine.rows[.partners]).allowances.map(\.id) == [.weekly])
        f.failure = .unavailable
        await engine.check(.refresh)
        let issue = UsageDetails(engine.rows[.codex])
        #expect(issue.issue == .unavailable && issue.allowances.isEmpty && issue.updatedAt == nil)
    }

    @Test func weeklyOnlyAndFailedRefreshNeverInventASession() async throws {
        let f = UsageFixture()
        f.weeklyOnly = true
        let engine = try WindowEngine(usageOnly: f, sources: [.codex], automatic: false, clock: { f.date })
        engine.start()
        await engine.check(.scheduled)
        #expect(engine.rows[.codex]?.reading?.session == nil)
        #expect(engine.rows[.codex]?.reading?.weekly?.remaining == 0.90)
        #expect(f.reads == [.codex])
        f.failure = .signIn
        await engine.check(.refresh)
        #expect(engine.rows[.codex]?.isStale == true)
        #expect(SubscriptionStatus(.codex, engine: engine, now: f.date).quota == nil)
        #expect(engine.health == .warning)
        f.failure = nil
        await engine.check(.refresh)
        #expect(engine.health == .running)
        engine.sleep()
        await engine.check(.scheduled)
        #expect(f.reads.count == 3)
        engine.wake()
        #expect(engine.nextChecks[.codex] == f.date)
        await engine.stopAndWait()
        #expect(engine.nextChecks.isEmpty)
        #expect(f.sends.isEmpty)
    }
}
