import Foundation

public enum KickDecision: Equatable, Sendable {
    case blocked, weeklyOnly, active, exhausted
    case checkingWindow(recheckAt: Date)
    case waiting(until: Date), ready, cooldown(until: Date), awaitingConfirmation
}

/// A full Gemini allowance can report "now + 5h" on every read. Never
/// infer movement from the countdown between observations.
struct GeminiReset: Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case checking, moving, fixed, other }
    let time: Date
    let reset: Date
    let kind: Kind

    var recheck: Date { time.addingTimeInterval(60) }

    func tracks(_ reading: ProviderReading) -> Bool {
        guard reading.session?.remaining == 1, let deadline = reading.session?.resetsAt else { return false }
        let elapsed = reading.observedAt.timeIntervalSince(time)
        let movement = deadline.timeIntervalSince(reset)
        return elapsed > 0 && elapsed <= 360 && movement > 0 &&
            abs(deadline.timeIntervalSince(reading.observedAt) - 18000) <= 60 &&
            abs(movement - elapsed) <= 10
    }

    init?(reading: ProviderReading, after previous: Self?) {
        guard reading.provider == .gemini, reading.session?.remaining == 1,
              let deadline = reading.session?.resetsAt, deadline > reading.observedAt else { return nil }
        time = reading.observedAt
        reset = deadline
        let nearFiveHours = abs(deadline.timeIntervalSince(time) - 18000) <= 60
        guard let previous, time > previous.time, time.timeIntervalSince(previous.time) <= 360 else {
            kind = nearFiveHours ? .checking : .other
            return
        }
        let elapsed = time.timeIntervalSince(previous.time)
        let movement = deadline.timeIntervalSince(previous.reset)
        if movement == 0 && (elapsed >= 45 || previous.kind == .fixed) {
            kind = .fixed
        } else if !nearFiveHours {
            kind = .other
        } else if previous.tracks(reading),
                  previous.kind == .moving || (previous.kind == .checking && (45...90).contains(elapsed)) {
            // Once verified, continue to compare on normal five-minute polls
            // and on the faster rechecks just before a send.
            kind = .moving
        } else {
            kind = .checking
        }
    }
}

/// Persist after beginAttempt and before dispatch. One instance belongs to one account/provider.
public struct KickSchedule: Codable, Sendable, Equatable {
    public private(set) var lastAttemptAt: Date?
    public private(set) var lastKickoffAt: Date?
    public private(set) var lastConfirmedAt: Date?
    private var provider: ProviderID?
    private var account: String?
    private var idleSince: Date?
    private var lastObservation: Date?
    private var retryAt: Date?
    private var unresolved = false
    private var protectedUntil: Date?
    private var observedReset: Date?
    private var fixedReset: Date?
    private(set) var geminiReset: GeminiReset?

    public init() {}

    /// An interrupted polling run loses its evidence of continuous inactivity, not attempt history.
    public mutating func interrupt() {
        idleSince = nil
        lastObservation = nil
        geminiReset = nil
    }

    public mutating func beginAttempt(at: Date) {
        guard !unresolved else { return }
        lastAttemptAt = at
        unresolved = true
        retryAt = nil
        protectedUntil = max(at.addingTimeInterval(5 * 3600), observedReset ?? at)
        interrupt()
    }

    public mutating func finishAttempt(at: Date, issue: ProviderIssue?) {
        guard unresolved, let started = lastAttemptAt, at >= started else { return }
        if let issue {
            switch issue {
            case .timeout, .unconfirmed, .cancelled:
                // Delivery may have occurred. Only later observations can settle this.
                break
            default:
                unresolved = false
                protectedUntil = nil
                retryAt = at.addingTimeInterval(15 * 60)
            }
        } else {
            // A pong confirms delivery, but quota activation still needs a fresh reading.
            lastKickoffAt = at
        }
        interrupt()
    }

    public mutating func evaluate(_ reading: ProviderReading, now: Date, graceMinutes: Int) -> KickDecision {
        evaluate(reading, now: now, graceMinutes: graceMinutes, demoClaude: false)
    }

    // Only the in-memory simulator can opt its synthetic Claude identity into scheduling.
    // LiveGateway separately rejects Claude, regardless of the selected model.
    mutating func evaluate(_ reading: ProviderReading, now: Date, graceMinutes: Int,
                           demoClaude: Bool) -> KickDecision {
        let simulated = demoClaude && reading.provider == .claude &&
            reading.accountID == "demo-claude" && reading.model == "demo-claude"
        guard now.timeIntervalSinceReferenceDate.isFinite,
              reading.observedAt.timeIntervalSinceReferenceDate.isFinite,
              (0...300).contains(now.timeIntervalSince(reading.observedAt)),
              reading.issue == nil,
              let identity = reading.accountID, !identity.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let model = reading.model, simulated || reading.provider.allows(model: model),
              valid(reading.session), valid(reading.weekly), let weekly = reading.weekly else {
            interrupt()
            return .blocked
        }
        if let provider, provider != reading.provider { interrupt(); return .blocked }
        if let account, account != identity { interrupt(); return .blocked }
        provider = reading.provider
        account = identity
        guard weekly.resetsAt.map({ $0 > now }) ?? true else { interrupt(); return .blocked }
        guard let session = reading.session else { interrupt(); return .weeklyOnly }
        // An expired quota is not evidence that a reset actually took place.
        guard session.resetsAt.map({ $0 > now }) ?? true else { interrupt(); return .blocked }
        let reset = session.resetsAt
        let active: Bool
        let confirmsActivation: Bool
        if reading.provider == .codex {
            // Codex can round a tiny amount of usage down to zero. A fresh
            // idle deadline slides forward. A fixed deadline is already running.
            if let reset {
                if fixedReset != reset { fixedReset = nil }
                // A reset appearing partway through an unused window can
                // mean the user just started it, even if usage rounds to 0%.
                // Treat it as running until we actually see it slide.
                let newDeadline = lastObservation != nil && observedReset == nil
                if session.remaining < 1 || newDeadline || (observedReset == reset && lastObservation.map {
                    reading.observedAt.timeIntervalSince($0) >= 30
                } == true) {
                    fixedReset = reset
                }
            } else { fixedReset = nil }
            let fresh = reset.map { (285 * 60...315 * 60).contains($0.timeIntervalSince(now)) } ?? true
            active = session.remaining < 1 || !fresh || (fixedReset != nil && fixedReset == reset)
            confirmsActivation = active
        } else if reading.provider == .gemini {
            let previous = geminiReset
            geminiReset = GeminiReset(reading: reading, after: previous)
            if geminiReset?.kind == .checking || (previous != nil && reset == nil) {
                idleSince = nil
                lastObservation = nil
            }
            active = session.remaining < 1 || geminiReset?.kind == .fixed || geminiReset?.kind == .other
            // An unchanged deadline must be observed twice *after* dispatch.
            // A full, moving allowance never confirms a prompt.
            confirmsActivation = session.remaining < 1 || (geminiReset?.kind == .fixed && reset != observedReset)
        } else {
            active = session.remaining < 1 || reset != nil
            confirmsActivation = active
        }
        if unresolved, let attempt = lastAttemptAt, reading.observedAt > attempt,
           reading.observedAt < attempt.addingTimeInterval(5 * 3600),
           confirmsActivation, session.remaining > 0 {
            lastConfirmedAt = reading.observedAt
            unresolved = false
            if let reset { protectedUntil = max(protectedUntil ?? reset, reset) }
        }
        if weekly.remaining == 0 || session.remaining == 0 { interrupt(); return .exhausted }
        if active && !(reading.provider == .gemini && unresolved) { interrupt(); return .active }
        if unresolved {
            guard let until = protectedUntil, now >= until,
                  let attempt = lastAttemptAt, reading.observedAt > attempt.addingTimeInterval(5 * 3600) else {
                return .awaitingConfirmation
            }
            unresolved = false
            interrupt()
            if active { return .active }
            geminiReset = GeminiReset(reading: reading, after: nil)
        }
        if let until = protectedUntil, now < until { interrupt(); return .cooldown(until: until) }
        if let until = retryAt, now < until { interrupt(); return .cooldown(until: until) }
        // Allow ordinary wakeup/CLI jitter at a five-minute cadence. A missed
        // observation must start a new grace period.
        if let prior = lastObservation,
           reading.observedAt < prior || reading.observedAt.timeIntervalSince(prior) > 360 {
            interrupt()
        }
        if idleSince == nil { idleSince = reading.observedAt }
        lastObservation = reading.observedAt
        observedReset = reset
        if let timer = geminiReset, timer.kind == .checking {
            return .checkingWindow(recheckAt: timer.recheck)
        }
        let deadline = idleSince!.addingTimeInterval(Double(min(60, max(0, graceMinutes))) * 60)
        // Replaying a cached reading cannot complete the observation period.
        return reading.observedAt >= deadline ? .ready : .waiting(until: deadline)
    }

    /// Only a scheduled pair for this exact reading can authorize rechecking
    /// a moving timer. The gateway receives the snapshot before beginAttempt.
    func verifiedMovement(for reading: ProviderReading) -> Bool {
        provider == .gemini && reading.provider == .gemini && reading.accountID == account &&
            geminiReset?.kind == .moving && geminiReset?.time == reading.observedAt &&
            geminiReset?.reset == reading.session?.resetsAt && reading.session?.remaining == 1 &&
            idleSince != nil && !unresolved
    }

    private func valid(_ window: QuotaWindow?) -> Bool {
        guard let window else { return true }
        return window.remaining.isFinite && (0...1).contains(window.remaining)
            && (window.resetsAt?.timeIntervalSinceReferenceDate.isFinite ?? true)
    }

}
