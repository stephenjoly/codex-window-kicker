import Foundation

/// Keep the two reported limits separate. Missing data never becomes 100%.
public struct UsageDetails: Sendable, Equatable {
    public struct Allowance: Identifiable, Equatable, Sendable {
        public enum Period: Sendable { case session, weekly }
        public let id: Period
        public let window: QuotaWindow

        public var label: String { id == .session ? "5-hour" : "Weekly" }

        /// Where the remaining balance would be at an even rate of use.
        /// The marker is omitted for unknown, expired and out-of-range resets.
        public func timeRemaining(at now: Date) -> Double? {
            guard let reset = window.resetsAt else { return nil }
            let duration: TimeInterval = id == .session ? 5 * 3600 : 7 * 86400
            let fraction = reset.timeIntervalSince(now) / duration
            return fraction > 0 && fraction < 1 ? fraction : nil
        }
    }

    public let allowances: [Allowance]
    public let updatedAt: Date?
    public let issue: ProviderIssue?

    public init(_ row: ProviderStatus?) {
        guard let row, !row.isStale, row.issue == nil || row.issue == .unsupportedModel,
              let reading = row.reading else {
            allowances = []
            updatedAt = nil
            issue = row?.issue
            return
        }
        var result: [Allowance] = []
        if let session = reading.session { result.append(Allowance(id: .session, window: session)) }
        if let weekly = reading.weekly { result.append(Allowance(id: .weekly, window: weekly)) }
        guard !result.isEmpty, result.allSatisfy({ (0...1).contains($0.window.remaining) }) else {
            allowances = []
            updatedAt = nil
            issue = .invalidUsage
            return
        }
        allowances = result
        updatedAt = reading.observedAt
        issue = row.issue
    }
}
