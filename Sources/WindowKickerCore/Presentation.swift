import Foundation

public extension ProviderSource {
    var title: String {
        switch self {
        case .codex: "ChatGPT (Codex)"
        case .antigravity: "Antigravity"
        case .claude: "Claude"
        }
    }
}

public extension ProviderID {
    var title: String {
        switch self {
        case .codex: "Codex"
        case .gemini: "Antigravity Gemini"
        case .partners: "Antigravity Claude/GPT"
        case .claude: "Claude"
        }
    }
}

public enum Presentation {
    public static func countdown(_ date: Date, now: Date) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval.isFinite, interval > 0 else { return "now" }
        guard interval <= 3600 else { return duration(date, now: now) }
        let seconds = Int(ceil(interval))
        if seconds < 60 { return "\(seconds)s" }
        return String(format: "%dm %02ds", seconds / 60, seconds % 60)
    }

    public static func kickoffTime(_ date: Date, now: Date) -> String {
        let prefix = Calendar.current.isDate(date, inSameDayAs: now) ? "at " : "on "
        return prefix + localTime(date, now: now)
    }

    public static func remaining(_ fraction: Double) -> String {
        guard fraction.isFinite && (0...1).contains(fraction) else { return "Unknown" }
        if fraction > 0 && fraction < 0.01 { return "<1% left" }
        if fraction < 1 && fraction >= 0.995 { return ">99% left" }
        return "\(Int((fraction * 100).rounded()))% left"
    }

    public static func duration(_ date: Date, now: Date) -> String {
        let delta = date.timeIntervalSince(now)
        guard delta.isFinite, delta > 0 else { return "now" }
        if delta < 60 { return "<1m" }
        if delta > 366 * 86400 { return "over a year" }
        let minutes = Int(ceil(delta / 60))
        if minutes >= 1440 { return "\(minutes / 1440)d \((minutes % 1440) / 60)h" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(minutes)m"
    }

    public static func localTime(_ date: Date, now: Date) -> String {
        date.formatted(date: Calendar.current.isDate(date, inSameDayAs: now) ? .omitted : .abbreviated,
                       time: .shortened)
    }

    public static func reset(_ window: QuotaWindow, now: Date, weekly: Bool = false) -> String {
        guard let date = window.resetsAt else { return "Reset time unavailable" }
        if date <= now { return "Waiting for updated usage" }
        return "Resets in \(duration(date, now: now)) · \(localTime(date, now: now))"
    }

    public static func updated(_ date: Date?, now: Date) -> String {
        guard let date, date <= now else { return "Waiting for usage" }
        return "Updated " + ago(date, now: now)
    }

    public static func ago(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h ago" }
        return localTime(date, now: now)
    }
}
