import AppKit
import SwiftUI
import WindowKickerCore

/// Render the same SwiftUI views that ship in the menu app. Export mode
/// constructs only the in-memory demo and never touches a real account.
@MainActor
enum PreviewExport {
    enum ExportError: Error { case noDemo, noImage }

    static func run(model: AppModel, directory: URL) async throws {
        guard model.demo else { throw ExportError.noDemo }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for scenario in DemoScenario.allCases {
            model.select(scenario)
            guard let engine = model.engine else { throw ExportError.noDemo }
            await engine.check(.scheduled)
            for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
                let base = directory.appending(path: name, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
                let menu = KickerPopover(engine: engine, model: model)
                try await capture(menu, scheme, base.appending(path: "popover-\(scenario).png"))
                if scenario == .normal {
                    try await capture(SettingsView(engine: engine, model: model), scheme, base.appending(path: "settings.png"))
                    try await capture(ActivityView(engine: engine, demo: true).frame(width: 510, height: 410),
                                      scheme, base.appending(path: "activity.png"))
                    await engine.check(.dryCheck)
                    model.showDryCheck = true
                    try await capture(menu, scheme, base.appending(path: "dry-check.png"))
                    model.showDryCheck = false
                    engine.setPaused(true)
                    try await capture(menu, scheme, base.appending(path: "paused.png"))
                    engine.setPaused(false)
                    await engine.check(.scheduled)
                } else if scenario == .failure {
                    try await capture(SettingsView(engine: engine, model: model), scheme,
                                      base.appending(path: "settings-connections.png"))
                }
            }
        }
    }

    static func capture<Content: View>(_ content: Content, _ scheme: ColorScheme, _ url: URL) async throws {
        let view = NSHostingView(rootView: content
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.controlActiveState, .key)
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
