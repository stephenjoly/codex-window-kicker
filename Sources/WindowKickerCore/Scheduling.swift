import Foundation

public enum KickDecision: Equatable, Sendable {
    case blocked, weeklyOnly, active, exhausted
    case waiting(until: Date), ready, cooldown(until: Date), awaitingConfirmation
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

    public init() {}

    /// An interrupted polling run loses its evidence of continuous inactivity, not attempt history.
    public mutating func interrupt() {
        idleSince = nil
        lastObservation = nil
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
        } else {
            active = session.remaining < 1 || reset != nil
        }
        if unresolved, let attempt = lastAttemptAt, reading.observedAt > attempt,
           reading.observedAt < attempt.addingTimeInterval(5 * 3600),
           active, session.remaining > 0 {
            lastConfirmedAt = reading.observedAt
            unresolved = false
            if let reset { protectedUntil = max(protectedUntil ?? reset, reset) }
        }
        if weekly.remaining == 0 || session.remaining == 0 { interrupt(); return .exhausted }
        if active { interrupt(); return .active }
        if unresolved {
            guard let until = protectedUntil, now >= until,
                  let attempt = lastAttemptAt, reading.observedAt > attempt.addingTimeInterval(5 * 3600) else {
                interrupt(); return .awaitingConfirmation
            }
            unresolved = false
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
        let deadline = idleSince!.addingTimeInterval(Double(min(60, max(0, graceMinutes))) * 60)
        // Replaying a cached reading cannot complete the observation period.
        return reading.observedAt >= deadline ? .ready : .waiting(until: deadline)
    }

    private func valid(_ window: QuotaWindow?) -> Bool {
        guard let window else { return true }
        return window.remaining.isFinite && (0...1).contains(window.remaining)
            && (window.resetsAt?.timeIntervalSinceReferenceDate.isFinite ?? true)
    }

}
