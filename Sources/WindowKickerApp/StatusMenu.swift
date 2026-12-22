import AppKit
import SwiftUI
import WindowKickerCore

/// The status icon, an explicit preview launch and reopening the app all
/// present the same view hierarchy. Closing it never stops the engine.
@MainActor
final class StatusMenu: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let model: AppModel
    private let display = MenuDisplay()
    private var pendingOpen: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
        super.init()
        let host = NSHostingController(rootView: MenuContent(model: model, display: display))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = false
        item.button?.target = self
        item.button?.action = #selector(toggle)
        updateIcon()
    }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil) }
        else { show() }
    }

    /// AppKit initially gives a new status item an empty frame, then moves
    /// it into place. Showing against a moving anchor can immediately dismiss
    /// a transient popover. An explicit click always wins over startup.
    func openWhenPlaced() {
        pendingOpen?.cancel()
        pendingOpen = Task { [weak self] in
            var previous: NSRect?
            for _ in 0..<15 {
                guard !Task.isCancelled else { return }
                if let window = self?.item.button?.window,
                   let screen = window.screen, !window.frame.isEmpty,
                   window.frame.intersects(screen.frame) {
                    if window.frame == previous {
                        self?.show()
                        return
                    }
                    previous = window.frame
                } else {
                    previous = nil
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func show() {
        pendingOpen?.cancel()
        pendingOpen = nil
        guard !popover.isShown, let button = item.button, let screen = button.window?.screen else { return }
        display.height = screen.visibleFrame.height
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func updateIcon() {
        guard let button = item.button else { return }
        let (symbol, title) = withObservationTracking {
            let health = model.engine?.health ?? .warning
            var message = health.title
            if let engine = model.engine {
                if health == .warning {
                    if let source = engine.subscriptions.first(where: { engine.rows[$0.primary]?.issue != nil }),
                       let issue = engine.rows[source.primary]?.issue {
                        message = source.title + " · " + issue.summary
                    }
                } else if health == .running && engine.subscriptions.allSatisfy(engine.monitorsOnly) {
                    return ("waveform.path.ecg", "Window Kicker · Monitoring only · Kickoffs off")
                } else if health == .running && !engine.isDemo && engine.kickoffsEnabled(.antigravity)
                            && !engine.kickoffsEnabled(.codex) {
                    message = "Gemini kickoffs on"
                }
            }
            return (health.symbol, "Window Kicker · " + message)
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateIcon() }
        }
        if button.toolTip == title { return }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        image?.isTemplate = true
        button.image = image
        button.toolTip = title
        button.setAccessibilityLabel(title)
    }
}

@MainActor @Observable
private final class MenuDisplay {
    var height: CGFloat?
}

private struct MenuContent: View {
    let model: AppModel
    let display: MenuDisplay

    var body: some View {
        if let engine = model.engine {
            KickerPopover(engine: engine, model: model, availableHeight: display.height)
                .id(ObjectIdentifier(engine))
        } else {
            LaunchProblem(model: model)
        }
    }
}
