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
        #expect(schedule.evaluate(reading(provider: .gemini, reset: epoch.addingTimeInterval(18000), model: "gemini-4-hydrogen-low"), now: epoch, graceMinutes: 0) == .checkingWindow(recheckAt: epoch.addingTimeInterval(60)))
        var unused = KickSchedule()
        #expect(unused.evaluate(reading(provider: .gemini, model: "gemini-4-hydrogen-low"), now: epoch, graceMinutes: 0) == .ready)
        var codex = KickSchedule()
        #expect(codex.evaluate(reading(reset: epoch.addingTimeInterval(18000)), now: epoch, graceMinutes: 0) == .ready)
        #expect(codex.evaluate(reading(remaining: 0, reset: epoch.addingTimeInterval(-1)), now: epoch, graceMinutes: 0) == .blocked)
        #expect(codex.evaluate(reading(weekly: 0), now: epoch, graceMinutes: 0) == .exhausted)
    }

    private func gemini(_ offset: Double, skew: Double = 0, left: Double = 1, weekly: Double = 0.90) -> ProviderReading {
        reading(offset, provider: .gemini, remaining: left, reset: epoch.addingTimeInterval(offset + 18000 + skew),
                weekly: weekly, model: "gemini-4-hydrogen-low")
    }

    @Test func geminiRequiresTwoFreshChecksEvenWithNoGrace() {
        let first = gemini(0)
        var schedule = KickSchedule()
        #expect(schedule.evaluate(first, now: epoch, graceMinutes: 0) == .checkingWindow(recheckAt: epoch.addingTimeInterval(60)))
        #expect(!schedule.verifiedMovement(for: first))
        for (elapsed, skew, ready) in [(56.0, 0.0, true), (60, 10, true), (60, -10, true), (60, 11, false),
                                       (60, -11, false), (0, 0, false), (20, 0, false), (100, 0, false),
                                       (60, -60, false), (361, 0, false)] {
            var copy = schedule
            let next = gemini(elapsed, skew: skew)
            let decision = copy.evaluate(next, now: next.observedAt, graceMinutes: 0)
            #expect((decision == .ready) == ready)
            #expect(copy.verifiedMovement(for: next) == ready)
        }
        for skew in [-61.0, -60, 60, 61] {
            var fresh = KickSchedule()
            _ = fresh.evaluate(gemini(0, skew: skew), now: epoch, graceMinutes: 0)
            let second = gemini(60, skew: skew)
            #expect((fresh.evaluate(second, now: second.observedAt, graceMinutes: 0) == .ready) == (abs(skew) <= 60))
        }
    }

    @Test func geminiVerificationCountsTowardGraceAndStopsOnActivity() {
        var schedule = KickSchedule()
        for offset in [0.0, 60, 360] {
            let sample = gemini(offset)
            let decision = schedule.evaluate(sample, now: sample.observedAt, graceMinutes: 10)
            if offset > 0 { #expect(decision == .waiting(until: epoch.addingTimeInterval(600))) }
        }
        for invalid in [gemini(600, skew: -240), gemini(600, left: 0.99999), gemini(600, weekly: 0),
                        gemini(600, skew: -11), gemini(721), gemini(1)] {
            var copy = schedule
            #expect(copy.evaluate(invalid, now: invalid.observedAt, graceMinutes: 10) != .ready)
            #expect(!copy.verifiedMovement(for: invalid))
        }
        let final = gemini(600)
        var interrupted = schedule
        interrupted.interrupt()
        #expect(interrupted.evaluate(final, now: final.observedAt, graceMinutes: 0)
                == .checkingWindow(recheckAt: epoch.addingTimeInterval(660)))
        #expect(schedule.evaluate(final, now: final.observedAt, graceMinutes: 10) == .ready)
    }

    @Test func movingGeminiDeadlineNeverConfirmsOrRetriesAnAttempt() throws {
        for outcome: ProviderIssue? in [nil, .unconfirmed, .timeout] {
            var schedule = KickSchedule()
            _ = schedule.evaluate(gemini(0), now: epoch, graceMinutes: 0)
            let second = gemini(60)
            #expect(schedule.evaluate(second, now: second.observedAt, graceMinutes: 0) == .ready)
            schedule.beginAttempt(at: second.observedAt)
            schedule.finishAttempt(at: second.observedAt, issue: outcome)
            for offset in [75.0, 135, 435, 735] {
                let sample = gemini(offset)
                #expect(schedule.evaluate(sample, now: sample.observedAt, graceMinutes: 0) == .awaitingConfirmation)
                #expect(schedule.lastConfirmedAt == nil)
            }
            schedule = try JSONDecoder().decode(KickSchedule.self, from: JSONEncoder().encode(schedule))
            schedule.interrupt()
            let full = gemini(795)
            #expect(schedule.evaluate(full, now: full.observedAt, graceMinutes: 0) == .awaitingConfirmation)
            #expect(schedule.lastConfirmedAt == nil)
            let fixed = gemini(855, skew: -60)
            #expect(schedule.evaluate(fixed, now: fixed.observedAt, graceMinutes: 0) == .active)
            #expect(schedule.lastConfirmedAt == fixed.observedAt)
            let idle = gemini(915)
            let until = try #require(fixed.session?.resetsAt)
            #expect(schedule.evaluate(idle, now: idle.observedAt, graceMinutes: 0)
                    == .cooldown(until: until))
        }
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
