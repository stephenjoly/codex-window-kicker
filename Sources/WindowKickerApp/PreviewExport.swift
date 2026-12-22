import AppKit
import SwiftUI
import WindowKickerCore

/// Render the same SwiftUI views that ship in the menu app. Export mode
/// constructs only the in-memory demo and never touches a real account.
@MainActor
enum PreviewExport {
    enum ExportError: Error { case noDemo, noImage, invalidState }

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
                func show(_ file: String, _ page: KickerPage = .home, expanded: Bool = false) async throws {
                    let menu = KickerPopover(engine: engine, model: model, page: page, expanded: expanded)
                    try await capture(menu, scheme, base.appending(path: file + ".png"))
                }
                try await show("popover-\(scenario)")
                if CommandLine.arguments.contains("--key-screen-only") { return }
                switch scenario {
                case .normal:
                    guard engine.canKickNow(.gemini), engine.subscriptions.count == 3 else { throw ExportError.invalidState }
                    try await show("antigravity-limits", expanded: true)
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
