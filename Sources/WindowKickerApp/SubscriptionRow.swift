import SwiftUI
import WindowKickerCore

struct SubscriptionRow: View {
    let source: ProviderSource
    let engine: WindowEngine
    let preview: Bool
    @Binding var detailSource: ProviderSource?
    @Binding var expanded: Bool
    private var detailed: Bool { source == detailSource && !preview }

    private var id: ProviderID { source.primary }

    var body: some View {
        let ticking = if case .waiting = engine.rows[id]?.decision { true } else { false }
        TimelineView(.periodic(from: .now, by: ticking ? 1 : 15)) { _ in
            let now = engine.now
            let status = SubscriptionStatus(source, engine: engine, now: now)
            let usage = UsageDetails(engine.rows[id])
            VStack(alignment: .leading, spacing: detailed ? 12 : 9) {
                header(status, usage: usage, now: now)
                if detailed { Divider() }
                if !preview && status.on && !engine.connecting.contains(source) {
                    if detailed {
                        meters(usage, provider: id, now: now)
                    } else if !usage.allowances.isEmpty {
                        HStack(alignment: .top, spacing: 20) {
                            ForEach(usage.allowances) { allowance in
                                AllowanceMeter(value: allowance, provider: id, now: now, compact: true)
                            }
                        }
                    }
                }
                if let text = message(for: status, usage: usage, now: now) {
                    VStack(alignment: .leading, spacing: 3) {
                        action(status, text: text)
                        if detailed, case .waiting = engine.rows[id]?.decision,
                           let history = status.detail {
                            Text(history).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if detailed && source == .antigravity && status.on && engine.rows[.partners] != nil {
                    Divider()
                    otherModels(now: now)
                }
            }
            .padding(.vertical, 12)
        }
    }

    private func header(_ status: SubscriptionStatus, usage: UsageDetails, now: Date) -> some View {
        HStack(spacing: 10) {
            let opensTab = !preview && !detailed
            let heading = HStack(spacing: 9) {
                if !detailed { SubscriptionMark(source: source).frame(width: 18, height: 18) }
                VStack(alignment: .leading, spacing: detailed ? 4 : 2) {
                    HStack(spacing: 5) {
                        Text(source.title).font(.system(size: 14, weight: .semibold))
                        if opensTab {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                    }
                    if !preview && status.on {
                        if engine.checks[source] != nil {
                            Text("Updating…").font(.callout).foregroundStyle(.secondary)
                        } else if let date = usage.updatedAt {
                            Text(Presentation.updated(date, now: now)).font(.callout).foregroundStyle(.secondary)
                        } else if detailed, let date = engine.rows[id]?.checkedAt {
                            Text("Checked " + Presentation.ago(date, now: now)).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            if opensTab {
                Button { detailSource = source } label: {
                    heading.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open the \(source.title) tab")
                .accessibilityLabel(source.title + " details")
                .accessibilityValue(usage.updatedAt.map { Presentation.updated($0, now: now) } ?? status.headline)
            } else {
                heading.accessibilityAddTraits(.isHeader)
            }
            if !preview {
                Toggle(source.title, isOn: Binding(
                    get: { engine.isSubscribed(source) },
                    set: { engine.setEnabled($0, for: id) }
                ))
                .toggleStyle(KickerSwitchStyle()).labelsHidden()
                .disabled(engine.storageFailure || engine.sleeping)
                .help(switchHelp)
            }
        }
    }

    private var switchHelp: String {
        if engine.isUsageOnly { return "Turn live usage checks on or off. This session can’t send prompts." }
        if source == .claude && !engine.isDemo { return "Check web usage with CodexBar. No kickoffs." }
        if engine.monitorsOnly(source) || engine.legacySources.contains(source) {
            return "Turn usage checks on or off. No kickoffs for this subscription."
        }
        return "Turn checks and kickoffs on or off for \(source.title)."
    }

    private func meters(_ usage: UsageDetails, provider: ProviderID, now: Date) -> some View {
        ForEach(usage.allowances) { allowance in
            AllowanceMeter(value: allowance, provider: provider, now: now)
        }
    }

    private func message(for status: SubscriptionStatus, usage: UsageDetails, now: Date) -> String? {
        if preview { return status.preview }
        if !status.on && status.issue == nil { return engine.isUsageOnly ? "Off · No usage checks" : status.headline }
        if status.issue != nil && status.issue != .unsupportedModel {
            if source == .claude, !engine.isDemo, status.issue == .signIn, let detail = status.detail {
                return detail
            }
            return [status.headline, status.detail].compactMap { $0 }.joined(separator: ". ")
        }
        if usage.allowances.isEmpty || engine.connecting.contains(source) { return status.headline }
        if engine.isUsageOnly {
            if let weekly = usage.allowances.first(where: { $0.id == .weekly }), weekly.window.remaining == 0 {
                return "Weekly limit reached"
            }
            if usage.allowances.map(\.id) == [.weekly] { return detailed ? "No five-hour limit reported" : nil }
            return nil
        }
        if engine.rows[id]?.sending == true { return status.headline }
        if engine.legacySources.contains(source) && !engine.monitorsOnly(source) {
            return "Kickoffs blocked by an older job for this subscription."
        }
        switch engine.rows[id]?.decision {
        case .waiting, .cooldown, .ready: return status.headline
        case .awaitingConfirmation: return status.preview
        default:
            if let date = engine.schedule(for: id)?.lastConfirmedAt, (0..<60).contains(now.timeIntervalSince(date)) {
                return "Window confirmed · " + Presentation.ago(date, now: now)
            }
            return status.detail
        }
    }

    private func action(_ status: SubscriptionStatus, text: String) -> some View {
        HStack(alignment: .center, spacing: 6) {
            if status.issue != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .font(.callout).accessibilityHidden(true)
            }
            Text(text).font(.callout).monospacedDigit().lineSpacing(1)
                .foregroundStyle(status.canKick || status.issue != nil ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if status.canKick {
                Button("Kick Off Now") { Task { await engine.kickNow(id) } }
                    .buttonStyle(PillStyle())
                    .help("Check \(source.title) again, then send one prompt if this window is still unused.")
                    .accessibilityLabel("Kick Off Now for " + source.title)
            }
        }
    }

    private func otherModels(now: Date) -> some View {
        let other = UsageDetails(engine.rows[.partners])
        return VStack(alignment: .leading, spacing: 12) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Text("Claude & GPT").fontWeight(.semibold)
                    Spacer(minLength: 5)
                    if !expanded, let allowance = other.allowances.first {
                        Text(allowance.label + " · " + Presentation.remaining(allowance.window.remaining))
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    Image(systemName: expanded ? "chevron.up" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                .font(.callout).frame(minHeight: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("See the separate limit for other Antigravity models.")
            .accessibilityLabel("Other Antigravity models")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                if other.allowances.isEmpty {
                    Text(other.issue?.summary ?? "Waiting for usage").font(.callout).foregroundStyle(.secondary)
                } else {
                    meters(other, provider: .partners, now: now)
                }
                Text(engine.isUsageOnly ? "This allowance is part of Antigravity." :
                    "This limit belongs to Antigravity. Kickoffs use Gemini.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The same small vector marks as the approved mockup, drawn at display scale.
struct SubscriptionMark: View {
    let source: ProviderSource
    var tint: Color? = nil
    @Environment(\.colorScheme) private var appearance

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 16, y: size.height / 16)
            let middle = CGPoint(x: 8, y: 8)
            var path = Path()
            switch source {
            case .codex:
                let tile = CGRect(x: 0.5, y: 0.5, width: 15, height: 15)
                context.fill(Path(roundedRect: tile, cornerRadius: 4), with: .color(tint ?? .primary))
                if tint != nil { context.blendMode = .destinationOut }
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
                let shading = tint.map { GraphicsContext.Shading.color($0) }
                    ?? .linearGradient(colors, startPoint: CGPoint(x: 3, y: 8), endPoint: CGPoint(x: 13, y: 8))
                context.stroke(path, with: shading, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            case .claude:
                for i in 0..<12 {
                    let angle = Double(i) * .pi / 6
                    let length = i.isMultiple(of: 2) ? 6.8 : 6.2
                    path.move(to: middle)
                    path.addLine(to: CGPoint(x: 8 + length * cos(angle), y: 8 + length * sin(angle)))
                }
                context.stroke(path, with: .color(tint ?? Color(red: 0.85, green: 0.47, blue: 0.34)),
                               style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}
