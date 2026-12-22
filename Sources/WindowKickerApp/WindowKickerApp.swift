import AppKit
import ServiceManagement
import SwiftUI
import WindowKickerCore

@main
struct WindowKickerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            if let engine = model.engine {
                KickerPopover(engine: engine, model: model)
                    .id(ObjectIdentifier(engine))
            } else {
                LaunchProblem(model: model)
            }
        } label: {
            HealthIcon(model: model)
        }
        .menuBarExtraStyle(.window)

        // A discoverable, keyboard-accessible copy of the real menu content
        // for the demo or an explicitly requested read-only review.
        // Ordinary launches still present only the menu bar icon.
        Window(model.demo ? "Window Kicker Demo" : "Window Kicker", id: "review") {
            if model.showReviewWindow, let engine = model.engine {
                KickerPopover(engine: engine, model: model,
                              detailSource: engine.isUsageOnly ? .antigravity : nil)
                    .id(ObjectIdentifier(engine))
                    .containerBackground(.regularMaterial, for: .window)
            }
        }
        .defaultLaunchBehavior(model.showReviewWindow ? .presented : .suppressed)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)
        .commandsRemoved()
    }
}

private struct HealthIcon: View {
    let model: AppModel
    var body: some View {
        let health = model.engine?.health ?? .warning
        Image(systemName: health.symbol)
            .symbolRenderingMode(.monochrome)
            .accessibilityLabel("Window Kicker, " + health.title)
            .help("Window Kicker · " + health.title)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let model = AppModel.shared
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(clockChanged),
                                               name: .NSSystemClockDidChange, object: nil)
        if let directory = model.renderDirectory {
            Task {
                do {
                    try await PreviewExport.run(model: model, directory: directory)
                    NSApp.terminate(nil)
                } catch {
                    FileHandle.standardError.write(Data("Unable to render native previews.\n".utf8))
                    exit(1)
                }
            }
        } else {
            model.engine?.start()
        }
    }

    @objc private func sleep() { AppModel.shared.engine?.sleep() }
    @objc private func wake() { AppModel.shared.engine?.wake() }
    @objc private func clockChanged() {
        guard let engine = AppModel.shared.engine, !engine.sleeping else { return }
        engine.wake()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // AppKit enters a nested event loop for terminateLater, which can
        // prevent a main-actor task from replying. Cancel synchronously here.
        AppModel.shared.power.stop()
        if let engine = AppModel.shared.engine, engine.running { engine.stop() }
        return .terminateNow
    }
}

/// The live viewer is only handed a reader. It cannot initiate a model request.
private struct InstalledUsageReader: QuotaReader {
    func read(_ source: ProviderSource) async -> [ProviderReading] {
        await LiveGateway(paths: InstalledGateway.paths(), runner: LocalCLI()).readUsage(source)
    }
}

private struct InstalledGateway: QuotaGateway {
    static func paths() -> [ProviderSource: URL] {
        var paths: [ProviderSource: URL] = [:]
        for source in ProviderSource.allCases { paths[source] = LocalCLI.locate(source.executable) }
        return paths
    }

    func read(_ source: ProviderSource) async -> [ProviderReading] {
        await LiveGateway(paths: Self.paths(), runner: LocalCLI()).read(source)
    }

    func send(_ reading: ProviderReading) async throws {
        try await LiveGateway(paths: Self.paths(), runner: LocalCLI()).send(reading)
    }
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()
    let demo: Bool
    let showReviewWindow: Bool
    let renderDirectory: URL?
    let power: PowerController
    var demoLogin = false
    private(set) var engine: WindowEngine?
    private(set) var demoSession: DemoSession?
    var scenario: DemoScenario { demoSession?.scenario ?? .normal }
    private(set) var paths: [ProviderSource: URL] = [:]
    private(set) var launchError: String?
    let login: LoginItem

    private init() {
        let args = CommandLine.arguments
        let render = args.firstIndex(of: "--render-previews")
        if let render, args.indices.contains(render + 1) {
            renderDirectory = URL(fileURLWithPath: args[render + 1], isDirectory: true)
        } else {
            renderDirectory = nil
        }
        demo = args.contains("--demo") || render != nil
            || Bundle.main.object(forInfoDictionaryKey: "WindowKickerDemo") as? Bool == true
        let usageOnly = !demo && args.contains("--usage-only")
        showReviewWindow = render == nil && (demo || (usageOnly && args.contains("--show-window")))
        power = PowerController(demo: demo)
        login = LoginItem(demo || usageOnly ? nil : SMAppService.mainApp)
        if demo {
            select(.normal, start: false)
        } else if usageOnly {
            openLiveUsage(start: false)
        } else {
            rescan()
            do {
                engine = try WindowEngine(gateway: InstalledGateway(), store: StateStore(),
                                          legacyCheck: Self.hasLegacyJob)
            } catch StoreError.alreadyRunning {
                launchError = "Another copy of Window Kicker is running. Use its menu bar icon or quit it first."
            } catch {
                launchError = "Window Kicker couldn’t read its saved state. Check the files in Application Support before restarting. Kickoffs are stopped."
            }
        }
    }

    /// This is a separate session. A normal launch still starts with
    /// everything off on first use, and the demo never touches live tools.
    func openLiveUsage(start: Bool = true) {
        guard !demo, engine == nil || (engine?.subscriptions.isEmpty == true
            && engine?.storageFailure == false && engine?.isUsageOnly == false) else { return }
        do {
            rescan()
            let live = try WindowEngine(usageOnly: InstalledUsageReader())
            engine?.stop()
            engine = live
            if start { live.start() }
        } catch {
            launchError = "Couldn’t start live usage. Quit and try again."
        }
    }

    private static func hasLegacyJob() -> Bool {
        let agents = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents")
        return ["com.codex-window-kicker.agent", "com.claude-window-kicker.agent",
                "com.stephenjoly.codex-window-kicker"].contains { label in
            FileManager.default.fileExists(atPath: agents.appending(path: label + ".plist").path)
        }
    }

    func rescan() {
        if !demo { paths = InstalledGateway.paths() }
    }

    func setPower(_ mode: PowerMode) {
        let previous = power.mode
        power.set(mode)
        guard power.mode != previous else { return }
        let message: String = switch power.mode {
        case .normal: "Keep Mac Awake turned off"
        case .awake: "Mac awake until quit. The screen can sleep."
        case .display: demo ? "Simulated closed-lid mode turned on" : "Mac and display awake until quit"
        }
        engine?.recordPowerChange(message)
    }

    func quit() {
        setPower(.normal)
        Task {
            await engine?.stopAndWait()
            NSApp.terminate(nil)
        }
    }

    func select(_ selection: DemoScenario, start: Bool = true) {
        guard demo else { return }
        engine?.stop()
        power.stop()
        demoLogin = false
        demoSession = try? DemoSession(selection, automatic: renderDirectory == nil)
        engine = demoSession?.engine
        if start { engine?.start() }
    }
}

private struct LaunchProblem: View {
    let model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Window Kicker", systemImage: "exclamationmark.triangle").font(.headline)
            Text(model.launchError ?? "Couldn’t open the demo.").fixedSize(horizontal: false, vertical: true)
            HStack {
                if !model.demo {
                    Button("Show Data Folder") { NSWorkspace.shared.open(StateStore.directory) }
                }
                Spacer()
                Button("Quit") { model.quit() }
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

extension Health {
    var symbol: String {
        switch self {
        case .running: "bolt.circle.fill"
        case .paused: "pause.circle"
        case .warning: "exclamationmark.triangle.fill"
        }
    }
    var title: String {
        switch self {
        case .running: "Running"
        case .paused: "Paused"
        case .warning: "Needs attention"
        }
    }
}
