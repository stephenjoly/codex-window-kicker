import SwiftUI
import WindowKickerCore

struct ActivityView: View {
    let engine: WindowEngine

    var body: some View {
        if engine.state.activity.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "clock").font(.system(size: 26)).foregroundStyle(.secondary).padding(.bottom, 4)
                Text("No activity yet").font(.system(size: 15, weight: .semibold))
                Text(engine.isUsageOnly ? "Connection changes and usage check errors will appear here." :
                    "Subscription changes, kickoffs and pauses will appear here.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(width: 220)
            }.frame(maxWidth: .infinity, minHeight: 202)
        } else {
            let events = Dictionary(grouping: engine.state.activity) { Calendar.current.startOfDay(for: $0.date) }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(events.keys.sorted(by: >), id: \.self) { date in
                    Text(dayTitle(date)).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary).padding(.top, 14).padding(.bottom, 4)
                    ForEach(events[date] ?? []) { entry in
                        event(entry).padding(.vertical, 8)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
    }

    private func dayTitle(_ date: Date) -> String {
        let today = Calendar.current.startOfDay(for: engine.now)
        if date == today { return "Today" }
        if date == Calendar.current.date(byAdding: .day, value: -1, to: today) { return "Yesterday" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private func event(_ entry: ActivityEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if let source = entry.provider?.source { SubscriptionMark(source: source) }
                else { Image(systemName: "bolt.circle").foregroundStyle(.secondary) }
            }.frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.provider?.source.title ?? "Window Kicker").fontWeight(.medium)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if entry.warning { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Text(entry.message).font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineSpacing(1).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Text(entry.date, style: .time).font(.system(size: 11.5))
                .foregroundStyle(.secondary).monospacedDigit().fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}
