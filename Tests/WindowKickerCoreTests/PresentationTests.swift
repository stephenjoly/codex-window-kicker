import Foundation
import Testing
@testable import WindowKickerCore

struct PresentationTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func quotaRoundingPreservesLimitAndUsage() {
        #expect(Presentation.remaining(0) == "0% left")
        #expect(Presentation.remaining(0.0002) == "<1% left")
        #expect(Presentation.remaining(0.331) == "33% left")
        #expect(Presentation.remaining(0.9999) == ">99% left")
        #expect(Presentation.remaining(1) == "100% left")
        #expect(Presentation.remaining(.nan) == "Unknown")
    }

    @Test func countdownDoesNotRoundDownToZero() {
        #expect(Presentation.duration(now, now: now) == "now")
        #expect(Presentation.duration(now.addingTimeInterval(42), now: now) == "<1m")
        #expect(Presentation.duration(now.addingTimeInterval(3601), now: now) == "1h 1m")
        #expect(Presentation.duration(now.addingTimeInterval(18000), now: now) == "5h 0m")
        #expect(Presentation.duration(now.addingTimeInterval(176400), now: now) == "2d 1h")
    }

    @Test func pendingResetIsNotDisplayedAsIdle() {
        let unused = QuotaWindow(remaining: 1, resetsAt: nil)
        let expired = QuotaWindow(remaining: 1, resetsAt: now)
        #expect(Presentation.reset(unused, now: now) == "Reset time unavailable")
        #expect(Presentation.reset(unused, now: now, weekly: true) == "Reset time unavailable")
        #expect(Presentation.reset(expired, now: now) == "Waiting for updated usage")
        let tomorrow = now.addingTimeInterval(86400)
        let reset = Presentation.reset(QuotaWindow(remaining: 0.24, resetsAt: tomorrow), now: now)
        #expect(reset.contains(tomorrow.formatted(date: .abbreviated, time: .shortened)))
    }
}
