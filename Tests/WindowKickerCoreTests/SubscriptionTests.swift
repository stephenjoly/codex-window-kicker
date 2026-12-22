import Foundation
import Testing
@testable import WindowKickerCore

@MainActor
struct SubscriptionTests {
    private func session(_ scenario: DemoScenario) async throws -> DemoSession {
        let demo = try DemoSession(scenario, automatic: false)
        demo.engine.start()
        await demo.engine.check(.scheduled)
        return demo
    }

    @Test func sampleDataSkipsToAcceptanceThenConfirmation() async throws {
        let demo = try await session(.normal)
        let engine = demo.engine
        #expect(engine.subscriptions == [.codex, .antigravity, .claude])
        #expect(engine.health == .running)
        #expect(engine.state.activity.count == 14)
        let first = try #require(demo.nextChange())
        #expect((230...241).contains(first.timeIntervalSince(engine.now)))
        #expect(SubscriptionStatus(.antigravity, engine: engine, now: engine.now).canKick)
        #expect(!SubscriptionStatus(.codex, engine: engine, now: engine.now).canKick)
        let last = engine.schedule(for: .gemini)?.lastConfirmedAt
        await demo.skipToNextChange()
        #expect(engine.rows[.gemini]?.decision == .awaitingConfirmation)
        #expect(engine.schedule(for: .gemini)?.lastConfirmedAt == last)
        #expect(engine.state.activity.first?.message.hasPrefix("Prompt accepted") == true)
        await demo.skipToNextChange()
        #expect(engine.rows[.gemini]?.decision == .active)
        #expect(engine.schedule(for: .gemini)?.lastConfirmedAt != last)
        #expect(engine.state.activity.first?.message == "Window activation confirmed")
        #expect(engine.state.activity.count == 17)
    }

    @Test func longGraceSkipsPreserveContinuousObservations() async throws {
        let demo = try await session(.idle)
        let e = demo.engine
        e.setGraceMinutes(60)
        await e.check(.scheduled)
        await demo.skipToNextChange()
        for source in ProviderSource.allCases {
            #expect(e.rows[source.primary]?.decision == .awaitingConfirmation)
        }
        await demo.skipToNextChange()
        #expect(e.subscriptions.allSatisfy { e.rows[$0.primary]?.decision == .active })
        #expect(e.schedule(for: .partners)?.lastAttemptAt == nil)
    }

    @Test func movingGeminiDemoShowsOnlyVerifiedCountdownAndOneActivation() async throws {
        let demo = try await session(.moving)
        let e = demo.engine
        let start = e.now
        #expect(!e.canKickNow(.gemini))
        await demo.skipToNextChange()
        let status = SubscriptionStatus(.antigravity, engine: e, now: e.now)
        #expect(status.preview.hasPrefix("Window unused. Auto kickoff in"))
        #expect(status.canKick && status.quota?.resetsAt == nil)
        let meters = UsageDetails(e.rows[.gemini]).allowances
        #expect(meters.first?.resetStatus == "Window unused")
        #expect(meters.first?.timeRemaining(at: e.now) == nil)
        #expect(meters.last?.timeRemaining(at: e.now) != nil)
        #expect(e.rows[.gemini]?.reading?.session?.resetsAt != nil)
        #expect(e.rows[.partners]?.reading?.session?.resetsAt != nil)
        await demo.skipToNextChange()
        #expect(e.rows[.gemini]?.decision == .awaitingConfirmation)
        #expect((599...602).contains(e.now.timeIntervalSince(start)))
        await demo.skipToNextChange()
        #expect(e.schedule(for: .gemini)?.lastConfirmedAt != nil)
        #expect(UsageDetails(e.rows[.gemini]).allowances.first?.timeRemaining(at: e.now) != nil)
        #expect(e.state.activity.filter { $0.message.hasPrefix("Prompt accepted") }.count == 1)
        #expect(e.schedule(for: .partners)?.lastAttemptAt == nil)
    }

    @Test func pausePreservesChoicesAndDisablesManualSending() async throws {
        let demo = try await session(.idle)
        let e = demo.engine
        e.setPaused(true)
        await e.check(.scheduled)
        #expect(demo.nextChange() == nil)
        #expect(e.subscriptions.count == 3 && e.health == .paused)
        for source in e.subscriptions {
            let status = SubscriptionStatus(source, engine: e, now: e.now)
            #expect(!status.canKick && status.preview.contains("paused"))
            await e.kickNow(source.primary)
            #expect(e.schedule(for: source.primary)?.lastAttemptAt == nil)
        }
        e.setPaused(false)
        await e.check(.scheduled)
        let deadline = try #require(demo.nextChange())
        #expect((590...601).contains(deadline.timeIntervalSince(e.now)))
    }

    @Test func firstLaunchAndConnectionErrorsStayReadOnly() async throws {
        let empty = try await session(.fresh)
        let failed = try await session(.failure)
        #expect(empty.engine.nextChecks.isEmpty && empty.nextChange() == nil)
        #expect(failed.engine.health == .warning)
        for source in ProviderSource.allCases {
            let off = SubscriptionStatus(source, engine: empty.engine, now: empty.engine.now)
            #expect(!off.on && !off.canKick && off.quota == nil)
            let issue = SubscriptionStatus(source, engine: failed.engine, now: failed.engine.now)
            #expect(issue.on && !issue.canKick && issue.quota == nil && issue.issue != nil)
        }
        #expect(failed.nextChange() == nil)
    }

    @Test func weeklyAllowanceWinsWhenExhausted() async throws {
        let demo = try await session(.limits)
        let e = demo.engine
        let weekly = SubscriptionStatus(.codex, engine: e, now: e.now)
        let exhausted = SubscriptionStatus(.antigravity, engine: e, now: e.now)
        let capped = SubscriptionStatus(.claude, engine: e, now: e.now)
        #expect(weekly.quota?.remaining == 0.71 && weekly.preview.contains("Weekly limit only"))
        #expect(exhausted.quota?.remaining == 0 && exhausted.preview.contains("Limit reached"))
        #expect(capped.quota?.remaining == 0 && capped.preview.contains("Weekly limit reached"))
        #expect(!weekly.canKick && !exhausted.canKick && !capped.canKick)
        await demo.skipToNextChange()
        #expect(e.canKickNow(.gemini))
        #expect(!e.canKickNow(.claude) && !e.canKickNow(.codex))
    }

    @Test func demoClaudeKickLeavesOtherCountdownsAlone() async throws {
        let demo = try await session(.idle)
        let e = demo.engine
        let codex = e.rows[.codex]?.decision
        let gemini = e.rows[.gemini]?.decision
        await e.kickNow(.claude)
        #expect(e.rows[.claude]?.decision == .awaitingConfirmation)
        #expect(e.state.activity.count == 2)
        await demo.skipToNextChange()
        #expect(e.state.activity.count == 3)
        #expect(e.rows[.claude]?.decision == .active)
        #expect(e.rows[.codex]?.decision == codex && e.rows[.gemini]?.decision == gemini)
        #expect(e.state.activity.allSatisfy { $0.provider == .claude })
        let clockOffset = e.now.timeIntervalSinceNow
        #expect((14...17).contains(clockOffset))
        let reset = try await session(.normal)
        #expect(abs(reset.engine.now.timeIntervalSinceNow) < 1)
    }

    @Test func countdownShowsSecondsAndHandlesRollover() {
        let now = Date()
        #expect(Presentation.countdown(now.addingTimeInterval(240), now: now) == "4m 00s")
        #expect(Presentation.countdown(now.addingTimeInterval(0.1), now: now) == "1s")
        #expect(Presentation.countdown(now, now: now) == "now")
        #expect(Presentation.kickoffTime(now.addingTimeInterval(86400), now: now).hasPrefix("on "))
    }
}
