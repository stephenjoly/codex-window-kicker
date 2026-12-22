import SwiftUI
import WindowKickerCore

struct SubscriptionRow: View {
    let source: ProviderSource
    let engine: WindowEngine
    let preview: Bool
    @Binding var expanded: Bool

    var body: some View {
        // Only a running countdown needs a second-by-second update. All
        // scheduling and deadline checks remain in the engine.
        let ticking = if case .waiting = engine.rows[source.primary]?.decision { true } else { false }
        TimelineView(.periodic(from: .now, by: ticking ? 1 : 30)) { _ in
            let now = engine.now
            let status = SubscriptionStatus(source, engine: engine, now: now)
            HStack(alignment: .top, spacing: 10) {
                SubscriptionMark(source: source).frame(width: 18, height: 18).padding(.top, 1)
                VStack(alignment: .leading, spacing: preview ? 0 : 8) {
                    rowTitle(status)
                    if !preview, let window = status.quota {
                        QuotaBar(remaining: window.remaining, paused: engine.state.paused)
                    }
                    HStack(spacing: 8) {
                        message(status)
                        Spacer(minLength: 0)
                        if status.canKick {
                            Button("Kick Off Now") {
                                Task { await engine.kickNow(source.primary) }
                            }
                            .buttonStyle(PillStyle())
                            .help("Check \(source.title) again, then send one prompt if this window is still unused.")
                            .accessibilityLabel("Kick Off Now for " + source.title)
                        }
                    }
                    if !preview && source == .antigravity && status.on && expanded {
                        otherModels(now: now)
                    }
                }
            }
            .padding(.vertical, 12)
        }
    }

    private func rowTitle(_ status: SubscriptionStatus) -> some View {
        HStack(spacing: 10) {
            Text(source.title).fontWeight(.semibold)
            Spacer(minLength: 0)
            if !preview {
                if source == .antigravity && status.on && (status.quota != nil || engine.rows[.partners]?.reading != nil) {
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 4) {
                            Text(status.quota.map { "Gemini · " + Presentation.remaining($0.remaining) } ?? "Other models")
                                .foregroundStyle(status.quota?.remaining == 0 ? Color.orange : Color.primary)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .padding(.horizontal, 4)
                        .frame(height: 20)
                        .background(.primary.opacity(expanded ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(expanded ? "Hide other Antigravity limits" : "Show other Antigravity limits")
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                } else if let quota = status.quota {
                    Text(Presentation.remaining(quota.remaining))
                        .foregroundStyle(quota.remaining == 0 ? Color.orange : Color.primary)
                }
                Toggle(source.title, isOn: Binding(
                    get: { engine.isSubscribed(source) },
                    set: { engine.setEnabled($0, for: source.primary) }
                ))
                .toggleStyle(KickerSwitchStyle()).labelsHidden()
                .disabled(engine.storageFailure || engine.sleeping ||
                    (!status.on && engine.legacyConflict && source != .claude))
                .help(source == .claude && !engine.isDemo
                      ? "Check Claude usage via the CodexBar web source. No kickoffs."
                      : "Turn checks and kickoffs on or off for \(source.title).")
            }
        }
        .font(.system(size: 12.5, weight: .medium))
        .frame(minHeight: 20)
    }

    private func message(_ status: SubscriptionStatus) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if status.issue != nil && status.issue != .unsupportedModel {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.system(size: 11))
                }
                Text(preview ? status.preview : status.headline)
                    .font(.system(size: 12))
                    .monospacedDigit().lineSpacing(1)
                    .foregroundStyle(preview || (!status.on && status.issue == nil) ? .secondary : .primary)
            }
            if !preview, let detail = status.detail {
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func otherModels(now: Date) -> some View {
        let other = engine.rows[.partners]
        let window = other?.reading?.weekly?.remaining == 0 ? other?.reading?.weekly : other?.reading?.session
        return VStack(alignment: .leading, spacing: 4) {
            Divider().padding(.vertical, 3)
            HStack {
                Text("Other models").fontWeight(.semibold)
                Spacer()
                if let window, other?.isStale == false { Text(Presentation.remaining(window.remaining)) }
            }
            if let window, other?.isStale == false {
                Text(Presentation.reset(window, now: now, weekly: other?.reading?.weekly?.remaining == 0))
            } else {
                Text(other?.issue?.summary ?? "Waiting for usage")
            }
            Text("Claude and GPT share this Antigravity limit. Kickoffs use Gemini.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
    }
}

private struct QuotaBar: View {
    let remaining: Double
    let paused: Bool

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(.primary.opacity(0.12))
                .overlay(alignment: .leading) {
                    Capsule().fill(paused ? Color.secondary : Color.accentColor)
                        .frame(width: proxy.size.width * (remaining.isFinite ? min(1, max(0, remaining)) : 0))
                }
        }.frame(height: 4).accessibilityHidden(true)
    }
}

/// The same small vector marks as the approved mockup, drawn at display scale.
struct SubscriptionMark: View {
    let source: ProviderSource
    @Environment(\.colorScheme) private var appearance

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 16, y: size.height / 16)
            let middle = CGPoint(x: 8, y: 8)
            var path = Path()
            switch source {
            case .codex:
                let tile = CGRect(x: 0.5, y: 0.5, width: 15, height: 15)
                context.fill(Path(roundedRect: tile, cornerRadius: 4), with: .color(.primary))
                path.move(to: CGPoint(x: 4.7, y: 5.2))
                path.addLine(to: CGPoint(x: 7.5, y: 8))
                path.addLine(to: CGPoint(x: 4.7, y: 10.8))
                path.move(to: CGPoint(x: 8.8, y: 10.9))
                path.addLine(to: CGPoint(x: 11.5, y: 10.9))
                context.stroke(path, with: .color(appearance == .dark ? .black : .white),
                               style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            case .antigravity:
                path.move(to: CGPoint(x: 3.2, y: 13.6))
                path.addCurve(to: CGPoint(x: 8, y: 2.8), control1: CGPoint(x: 3.2, y: 7.2),
                              control2: CGPoint(x: 5.3, y: 2.8))
                path.addCurve(to: CGPoint(x: 12.8, y: 13.6), control1: CGPoint(x: 10.7, y: 2.8),
                              control2: CGPoint(x: 12.8, y: 7.2))
                let colors = Gradient(colors: [Color(red: 0.26, green: 0.52, blue: 0.96),
                    Color(red: 0.20, green: 0.66, blue: 0.33), Color(red: 0.98, green: 0.74, blue: 0.02),
                    Color(red: 0.92, green: 0.26, blue: 0.21)])
                context.stroke(path, with: .linearGradient(colors, startPoint: CGPoint(x: 3, y: 8),
                               endPoint: CGPoint(x: 13, y: 8)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            case .claude:
                for i in 0..<12 {
                    let angle = Double(i) * .pi / 6
                    let length = i.isMultiple(of: 2) ? 6.8 : 6.2
                    path.move(to: middle)
                    path.addLine(to: CGPoint(x: 8 + length * cos(angle), y: 8 + length * sin(angle)))
                }
                context.stroke(path, with: .color(Color(red: 0.85, green: 0.47, blue: 0.34)),
                               style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}
