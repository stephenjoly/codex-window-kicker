import Foundation
import Testing
@testable import WindowKickerCore

struct ScheduleTests {
    let epoch = Date(timeIntervalSince1970: 2_000_000_000)

    func reading(_ offset: Double = 0, provider: ProviderID = .codex,
                 remaining: Double = 1, reset: Date? = nil, weekly: Double = 1,
                 account: String? = "synthetic-account", model: String? = "gpt-6-luna",
                 issue: ProviderIssue? = nil) -> ProviderReading {
        ProviderReading(provider: provider, observedAt: epoch.addingTimeInterval(offset),
                        accountID: account, session: QuotaWindow(remaining: remaining, resetsAt: reset),
                        weekly: QuotaWindow(remaining: weekly, resetsAt: nil), model: model, issue: issue)
    }

    @Test func continuousIdleAndInterruptedObservation() {
        var schedule = KickSchedule()
        #expect(schedule.evaluate(reading(), now: epoch, graceMinutes: 10) == .waiting(until: epoch.addingTimeInterval(600)))
        #expect(schedule.evaluate(reading(300), now: epoch.addingTimeInterval(300), graceMinutes: 10) == .waiting(until: epoch.addingTimeInterval(600)))
        schedule.interrupt()
        #expect(schedule.evaluate(reading(600), now: epoch.addingTimeInterval(600), graceMinutes: 10) == .waiting(until: epoch.addingTimeInterval(1200)))
        _ = schedule.evaluate(reading(900), now: epoch.addingTimeInterval(900), graceMinutes: 10)
        #expect(schedule.evaluate(reading(1200), now: epoch.addingTimeInterval(1200), graceMinutes: 10) == .ready)
    }

    @Test func missedPollAndCachedReadingCannotCompleteGrace() {
        var schedule = KickSchedule()
        _ = schedule.evaluate(reading(), now: epoch, graceMinutes: 5)
        #expect(schedule.evaluate(reading(), now: epoch.addingTimeInterval(300), graceMinutes: 5) == .waiting(until: epoch.addingTimeInterval(300)))
        #expect(schedule.evaluate(reading(601), now: epoch.addingTimeInterval(601), graceMinutes: 5) == .waiting(until: epoch.addingTimeInterval(901)))
    }

    @Test func definiteFailureCanRetryAfterCooldown() {
        var schedule = KickSchedule()
        _ = schedule.evaluate(reading(), now: epoch, graceMinutes: 0)
        schedule.beginAttempt(at: epoch)
        schedule.finishAttempt(at: epoch, issue: .rejected)
        #expect(schedule.evaluate(reading(300), now: epoch.addingTimeInterval(300), graceMinutes: 0) == .cooldown(until: epoch.addingTimeInterval(900)))
        #expect(schedule.evaluate(reading(900), now: epoch.addingTimeInterval(900), graceMinutes: 0) == .ready)
    }

    @Test func uncertainOutcomesAndCrashSurvivePersistence() throws {
        for issue: ProviderIssue? in [nil, .timeout, .cancelled, .unconfirmed] {
            var schedule = KickSchedule()
            _ = schedule.evaluate(reading(), now: epoch, graceMinutes: 0)
            schedule.beginAttempt(at: epoch)
            if let issue { schedule.finishAttempt(at: epoch, issue: issue) }
            schedule = try JSONDecoder().decode(KickSchedule.self, from: JSONEncoder().encode(schedule))
            schedule.interrupt()
            #expect(schedule.lastAttemptAt == epoch)
            #expect(schedule.evaluate(reading(900), now: epoch.addingTimeInterval(900), graceMinutes: 0) == .awaitingConfirmation)
        }
    }

    @Test func deliveryNeedsLaterObservedActivationAndProtectsWindow() {
        var schedule = KickSchedule()
        _ = schedule.evaluate(reading(), now: epoch, graceMinutes: 0)
        schedule.beginAttempt(at: epoch)
        schedule.finishAttempt(at: epoch, issue: nil)
        #expect(schedule.lastKickoffAt == epoch)
        #expect(schedule.lastConfirmedAt == nil)
        #expect(schedule.evaluate(reading(300, remaining: 0.99, reset: epoch.addingTimeInterval(18000)), now: epoch.addingTimeInterval(300), graceMinutes: 0) == .active)
        #expect(schedule.lastConfirmedAt == epoch.addingTimeInterval(300))
        #expect(schedule.evaluate(reading(600), now: epoch.addingTimeInterval(600), graceMinutes: 0) == .cooldown(until: epoch.addingTimeInterval(18000)))
    }

    @Test func resetAndExhaustionStatus() {
        var schedule = KickSchedule()
        #expect(schedule.evaluate(reading(provider: .gemini, reset: epoch.addingTimeInterval(18000), model: "gemini-4-hydrogen-low"), now: epoch, graceMinutes: 0) == .active)
        var unused = KickSchedule()
        #expect(unused.evaluate(reading(provider: .gemini, model: "gemini-4-hydrogen-low"), now: epoch, graceMinutes: 0) == .ready)
        var codex = KickSchedule()
        #expect(codex.evaluate(reading(reset: epoch.addingTimeInterval(18000)), now: epoch, graceMinutes: 0) == .ready)
        #expect(codex.evaluate(reading(remaining: 0, reset: epoch.addingTimeInterval(-1)), now: epoch, graceMinutes: 0) == .blocked)
        #expect(codex.evaluate(reading(weekly: 0), now: epoch, graceMinutes: 0) == .exhausted)
    }

    @Test func invalidInputsAndBinding() {
        let invalid = [reading(account: nil), reading(model: "untrusted"), reading(remaining: .nan),
                       reading(issue: .invalidUsage), reading(-301), reading(1), reading(provider: .claude)]
        for value in invalid {
            var schedule = KickSchedule()
            #expect(schedule.evaluate(value, now: epoch, graceMinutes: 0) == .blocked)
        }
        var bound = KickSchedule()
        _ = bound.evaluate(reading(), now: epoch, graceMinutes: 0)
        #expect(bound.evaluate(reading(account: "different"), now: epoch, graceMinutes: 0) == .blocked)
    }

    @Test func nextDayActivityDoesNotConfirmYesterday() {
        var schedule = KickSchedule()
        _ = schedule.evaluate(reading(), now: epoch, graceMinutes: 0)
        schedule.beginAttempt(at: epoch)
        schedule.finishAttempt(at: epoch, issue: .unconfirmed)
        let nextDay = reading(86400, remaining: 0.45)
        #expect(schedule.evaluate(nextDay, now: nextDay.observedAt, graceMinutes: 0) == .active)
        #expect(schedule.lastConfirmedAt == nil)
        #expect(schedule.lastKickoffAt == nil)
    }

    @Test func fullCodexBucketsDistinguishFixedAndSlidingResets() {
        var fixed = KickSchedule()
        let reset = epoch.addingTimeInterval(18000)
        #expect(fixed.evaluate(reading(reset: reset), now: epoch, graceMinutes: 5)
                == .waiting(until: epoch.addingTimeInterval(300)))
        var sliding = fixed
        let now = epoch.addingTimeInterval(300)
        #expect(fixed.evaluate(reading(300, reset: reset), now: now, graceMinutes: 5) == .active)
        fixed.interrupt()
        #expect(fixed.evaluate(reading(301, reset: reset), now: now.addingTimeInterval(1), graceMinutes: 0) == .active)
        #expect(sliding.evaluate(reading(300, reset: reset.addingTimeInterval(300)), now: now, graceMinutes: 5) == .ready)
    }

    @Test func clockRollbackRestartsGrace() {
        var schedule = KickSchedule()
        _ = schedule.evaluate(reading(), now: epoch, graceMinutes: 10)
        _ = schedule.evaluate(reading(300), now: epoch.addingTimeInterval(300), graceMinutes: 10)
        #expect(schedule.evaluate(reading(120), now: epoch.addingTimeInterval(120), graceMinutes: 10)
                == .waiting(until: epoch.addingTimeInterval(720)))
    }
}
