import AppKit
import SwiftUI
import WindowKickerCore

/// Render the same SwiftUI views that ship in the menu app. Export mode
/// constructs only the in-memory demo and never touches a real account.
@MainActor
enum PreviewExport {
    enum ExportError: Error { case noDemo, noImage, invalidState }

    /// Simulate weekly-only, dual-quota and disconnected sources without
    /// passing a provider transport to the screenshot exporter.
    private struct SampleReader: QuotaReader {
        func read(_ source: ProviderSource) async -> [ProviderReading] {
            switch source {
            case .codex: await DemoGateway(.limits).read(.codex)
            case .antigravity: await DemoGateway(.fresh).read(.antigravity)
            case .claude: [ProviderReading(provider: .claude, observedAt: .now, issue: .signIn)]
            }
        }
    }

    /// Exercise the regular scheduler's presentation with fake limits and
    /// no route to any CLI. A full bucket can still have a running timer.
    private struct SampleSchedule: QuotaGateway {
        let start: Date
        func read(_ source: ProviderSource) async -> [ProviderReading] {
            let rows = await SampleReader().read(source)
            return rows.map { row in
                guard row.provider == .gemini else { return row }
                return ProviderReading(provider: .gemini, observedAt: row.observedAt, accountID: row.accountID,
                                       session: QuotaWindow(remaining: 1, resetsAt: start.addingTimeInterval(17400)),
                                       weekly: row.weekly, model: row.model)
            }
        }
        func send(_ reading: ProviderReading) async throws { throw ExportError.invalidState }
    }

    static func run(model: AppModel, directory: URL) async throws {
        guard model.demo else { throw ExportError.noDemo }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
            let base = directory.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            for scenario in DemoScenario.allCases {
                model.select(scenario)
                guard let engine = model.engine, engine.isDemo, let session = model.demoSession else {
                    throw ExportError.noDemo
                }
                await engine.check(.scheduled)
                func show(_ file: String, _ page: KickerPage = .home,
                          detail: ProviderSource? = nil, expanded: Bool = false) async throws {
                    let menu = KickerPopover(engine: engine, model: model, page: page,
                                             detailSource: detail, expanded: expanded)
                    try await capture(menu, scheme, base.appending(path: file + ".png"))
                }
                try await show("popover-\(scenario)")
                if CommandLine.arguments.contains("--key-screen-only") { return }
                switch scenario {
                case .normal:
                    guard engine.canKickNow(.gemini), engine.subscriptions.count == 3 else { throw ExportError.invalidState }
                    let saved = engine.state
                    let nextChecks = engine.nextChecks
                    try await show("codex-detail", detail: .codex)
                    try await show("antigravity-detail", detail: .antigravity)
                    try await show("antigravity-limits", expanded: true)
                    try await show("claude-detail", detail: .claude)
                    guard engine.state.activity == saved.activity, engine.state.bindings == saved.bindings,
                          engine.state.history == saved.history, engine.nextChecks == nextChecks else {
                        throw ExportError.invalidState
                    }
                    let viewer = try WindowEngine(usageOnly: SampleReader(), automatic: false)
                    viewer.start()
                    await viewer.check(.scheduled)
                    guard viewer.isUsageOnly, !viewer.canKickNow(.gemini),
                          viewer.rows[.codex]?.reading?.session == nil,
                          viewer.rows[.gemini]?.reading?.weekly != nil,
                          viewer.rows[.claude]?.issue == .signIn else { throw ExportError.invalidState }
                    func sampleTab(_ name: String, _ source: ProviderSource?) async throws {
                        let menu = KickerPopover(engine: viewer, model: model, detailSource: source)
                        try await capture(menu, scheme, base.appending(path: name + ".png"))
                    }
                    try await sampleTab("usage-overview", nil)
                    try await sampleTab("usage-weekly", .codex)
                    try await sampleTab("usage-only", .antigravity)
                    try await sampleTab("usage-disconnected", .claude)
                    viewer.setEnabled(false, for: .gemini)
                    try await sampleTab("usage-off", .antigravity)
                    guard viewer.rows[.partners] == nil, viewer.nextChecks[.antigravity] == nil,
                          viewer.state.history.isEmpty, viewer.state.bindings.isEmpty else {
                        throw ExportError.invalidState
                    }
                    viewer.stop()
                    let mixed = try WindowEngine(gateway: SampleSchedule(start: .now), store: MemoryStore(),
                                                 automatic: false, legacyCheck: { [.codex, .claude] })
                    mixed.start()
                    mixed.setEnabled(true, for: .codex)
                    mixed.setEnabled(true, for: .gemini)
                    await mixed.check(.scheduled)
                    guard mixed.kickoffsEnabled(.antigravity), mixed.monitorsOnly(.codex),
                          !mixed.isSubscribed(.claude), mixed.rows[.gemini]?.decision == .active,
                          mixed.schedule(for: .gemini)?.lastAttemptAt == nil else { throw ExportError.invalidState }
                    for (file, source) in [("sample-auto-overview", nil), ("sample-gemini-on", ProviderSource.antigravity)] {
                        let menu = KickerPopover(engine: mixed, model: model, detailSource: source)
                        try await capture(menu, scheme, base.appending(path: file + ".png"))
                    }
                    mixed.stop()
                    try await show("activity", .activity)
                    try await show("settings", .settings)
                    model.setPower(.awake)
                    try await show("power-awake", .settings)
                    model.setPower(.display)
                    try await show("power-lid", .settings)
                    model.setPower(.normal)
                    engine.setEnabled(false, for: .claude)
                    try await show("claude-off")
                    engine.setPaused(true)
                    try await show("paused")
                case .fresh:
                    guard engine.state.activity.isEmpty, engine.subscriptions.isEmpty else { throw ExportError.invalidState }
                    try await show("empty-activity", .activity)
                case .moving:
                    guard case .checkingWindow = engine.rows[.gemini]?.decision, !engine.canKickNow(.gemini)
                        else { throw ExportError.invalidState }
                    try await show("gemini-checking", detail: .antigravity)
                    await session.skipToNextChange()
                    guard engine.canKickNow(.gemini) else { throw ExportError.invalidState }
                    try await show("gemini-unused", detail: .antigravity)
                    try await show("gemini-preview", .preview)
                    await session.skipToNextChange()
                    guard engine.rows[.gemini]?.decision == .awaitingConfirmation else { throw ExportError.invalidState }
                    try await show("gemini-accepted", detail: .antigravity)
                    await session.skipToNextChange()
                    guard engine.schedule(for: .gemini)?.lastConfirmedAt != nil else { throw ExportError.invalidState }
                    try await show("gemini-confirmed", detail: .antigravity)
                case .idle:
                    guard engine.subscriptions.allSatisfy({ engine.canKickNow($0.primary) }) else {
                        throw ExportError.invalidState
                    }
                    try await show("kickoff-preview", .preview)
                    await engine.kickNow(.claude)
                    guard engine.rows[.claude]?.decision == .awaitingConfirmation else { throw ExportError.invalidState }
                    try await show("prompt-accepted", .preview)
                    await session.skipToNextChange()
                    guard engine.schedule(for: .claude)?.lastConfirmedAt != nil else { throw ExportError.invalidState }
                    try await show("window-confirmed", .preview)
                    try await show("claude-activity", .activity)
                case .failure:
                    try await show("settings-connections", .settings)
                case .limits: break
                }
            }
        }
    }

    static func capture<Content: View>(_ content: Content, _ scheme: ColorScheme, _ url: URL) async throws {
        let view = NSHostingView(rootView: content
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.appearsActive, true)
            .environment(\.colorScheme, scheme))
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        view.appearance = appearance
        let size = view.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = view
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(200))
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw ExportError.noImage }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else { throw ExportError.noImage }
        try data.write(to: url, options: .atomic)
    }
}
