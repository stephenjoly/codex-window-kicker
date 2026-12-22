import SwiftUI
import WindowKickerCore

/// A mark on the track is the fraction of time left in this period.
struct AllowanceMeter: View {
    let value: UsageDetails.Allowance
    let provider: ProviderID
    let now: Date
    var compact = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var period: String {
        if provider == .gemini { return value.id == .session ? "Gemini 5-hour" : "Gemini weekly" }
        return value.label
    }

    private var available: String { Presentation.remaining(value.window.remaining) }
    private var reset: Date? { value.window.resetsAt }
    private var marker: Double? { value.timeRemaining(at: now) }

    private var deadline: String {
        if let status = value.resetStatus { return status }
        guard let reset else { return "No reset time" }
        return reset > now ? "Resets in " + Presentation.duration(reset, now: now) : "Reset pending"
    }

    private var fill: Color {
        if value.window.remaining == 0 { return .red }
        if value.window.remaining < 0.1 { return .orange }
        if contrast == .increased { return scheme == .dark ? .mint : Color(red: 0, green: 0.45, blue: 0.22) }
        return scheme == .dark ? Color(red: 0.32, green: 0.84, blue: 0.55)
                               : Color(red: 0.24, green: 0.71, blue: 0.43)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 6) {
            if compact {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value.label)
                    Spacer(minLength: 0)
                    Text(available).fontWeight(.semibold).monospacedDigit()
                        .foregroundStyle(value.window.remaining == 0 ? Color.red : Color.primary)
                }
                .font(.callout)
                track
                resetLabel
            } else {
                detail
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .help("The line shows how much time remains in this window. The fill shows available quota.")
    }

    @ViewBuilder private var detail: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                summary
                Spacer(minLength: 0)
                resetLabel
            }
            VStack(alignment: .leading, spacing: 3) {
                summary
                resetLabel
            }
        }
        track
        if let reset, reset > now {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let marker {
                    Text(pace(marker))
                    Spacer(minLength: 0)
                }
                Text(reset.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    .monospacedDigit()
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var track: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            Capsule()
                .fill(.primary.opacity(contrast == .increased ? 0.21 : 0.09))
                .overlay(alignment: .leading) {
                    Capsule().fill(fill).frame(width: width * value.window.remaining)
                }
                .overlay(alignment: .leading) {
                    if let marker {
                        let behind = marker > value.window.remaining
                        Rectangle()
                            .fill(behind ? Color.red : Color.white)
                            .frame(width: 2)
                            .shadow(color: .black.opacity(0.16), radius: 0.5)
                            .offset(x: min(max(0, width * marker - 1), max(0, width - 2)))
                    }
                }
                .clipShape(Capsule())
        }
        .frame(height: compact ? 5 : 6)
    }

    private var summary: some View {
        HStack(spacing: 4) {
            Text(period)
            Text(available).monospacedDigit().foregroundStyle(value.window.remaining == 0 ? Color.red : Color.primary)
        }
        .font(.system(size: 13, weight: .semibold)).fixedSize()
    }

    private var resetLabel: some View {
        Text(deadline).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
    }

    private func pace(_ fraction: Double) -> String {
        let difference = Int(((value.window.remaining - fraction) * 100).rounded())
        if difference == 0 { return "On pace" }
        return difference > 0 ? "\(difference)% in reserve" : "\(abs(difference))% below pace"
    }
}
