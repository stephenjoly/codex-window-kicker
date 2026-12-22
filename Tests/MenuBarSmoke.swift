import AppKit

// Run on an unlocked Mac from a terminal with existing Accessibility access.
// The test launches its own demo process. No global clicks, keystrokes,
// screen recording, provider tools or changes to Accessibility permissions.
struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func find(_ root: AXUIElement, role: String, name: String? = nil) -> AXUIElement? {
    if attribute(root, "AXRole") as? String == role,
       name == nil || ["AXTitle", "AXDescription"].contains(where: { attribute(root, $0) as? String == name }) {
        return root
    }
    for child in attribute(root, "AXChildren") as? [AXUIElement] ?? [] {
        if let found = find(child, role: role, name: name) { return found }
    }
    return nil
}

func frame(_ element: AXUIElement) throws -> CGRect {
    var origin = CGPoint.zero
    var size = CGSize.zero
    guard let position = attribute(element, "AXPosition"), let dimensions = attribute(element, "AXSize"),
          AXValueGetValue(position as! AXValue, .cgPoint, &origin),
          AXValueGetValue(dimensions as! AXValue, .cgSize, &size) else {
        throw Failure("Missing control bounds")
    }
    return CGRect(origin: origin, size: size)
}

func waitFor(_ description: String, _ ready: () -> Bool) throws {
    for _ in 0..<80 {
        if ready() { return }
        Thread.sleep(forTimeInterval: 0.05)
    }
    throw Failure("Timed out waiting for \(description)")
}

func verifyDemo(_ bundle: Bundle) throws {
    guard bundle.bundleIdentifier == "com.stephenjoly.window-kicker.demo",
          bundle.object(forInfoDictionaryKey: "WindowKickerDemo") as? Bool == true,
          let executable = bundle.executableURL else { throw Failure("Expected the demo bundle") }
    guard AXIsProcessTrusted(),
          (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true
    else { throw Failure("Requires an unlocked Mac and existing Accessibility access") }
    let process = Process()
    process.executableURL = executable
    process.arguments = ["--demo"]
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    let pid = process.processIdentifier
    let app = AXUIElementCreateApplication(pid)
    func panels() -> [CGRect] {
        let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        return (list ?? []).compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let rect = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: rect), bounds.width > 300 else { return nil }
            return bounds
        }
    }
    func button(_ name: String) -> AXUIElement? { find(app, role: "AXButton", name: name) }
    func press(_ name: String) throws {
        let target = name == "Icon" ? find(app, role: "AXMenuBarItem") : button(name)
        guard let target, AXUIElementPerformAction(target, kAXPressAction as CFString) == .success else {
            throw Failure("Couldn’t press \(name)")
        }
        // Give SwiftUI a turn to publish the new accessibility tree.
        Thread.sleep(forTimeInterval: 0.16)
    }

    // Check the window itself. An offscreen capture of just the hosted view
    // passes even when the window retains the previous tab's larger height.
    func measure(_ name: String, top: String = "Overview", bottom: String = "Quit") throws -> CGRect {
        try waitFor(name) { panels().count == 1 && button(top) != nil && button(bottom) != nil }
        guard let panel = panels().first, let first = button(top), let last = button(bottom) else {
            throw Failure("Missing \(name) controls")
        }
        let header = try frame(first).minY - panel.minY
        let footer = panel.maxY - (try frame(last)).maxY
        print("\(name) · height \(Int(panel.height)) · top \(Int(header)) · bottom \(Int(footer))")
        guard (0...44).contains(header), (0...44).contains(footer) else {
            throw Failure("Clipping or empty glass around \(name)")
        }
        return panel
    }

    let overview = try measure("Overview")
    for tab in ["ChatGPT (Codex)", "Claude"] {
        try press(tab)
        let panel = try measure(tab)
        guard panel.height < overview.height, abs(panel.minY - overview.minY) <= 2 else {
            throw Failure("\(tab) did not shrink in place")
        }
    }
    try press("Overview")
    guard try measure("Overview").height == overview.height else { throw Failure("Overview did not expand") }
    try press("Antigravity")
    try waitFor("Antigravity details") { button("Other Antigravity models") != nil }
    let detail = try measure("Antigravity")
    guard detail.height < overview.height, abs(detail.minY - overview.minY) <= 2 else {
        throw Failure("Tab did not shrink in place")
    }
    try press("Other Antigravity models")
    guard try measure("Expanded").height > detail.height else { throw Failure("Disclosure did not resize") }
    try press("Other Antigravity models")
    try press("Settings")
    _ = try measure("Settings", top: "Back", bottom: "Check Connections")
    try press("Back")
    try press("Activity")
    _ = try measure("Activity", top: "Back")
    try press("Back")
    try press("Icon")
    try waitFor("dismissal") { panels().isEmpty }
    try press("Icon")
    try waitFor("restored tab") { button("Other Antigravity models") != nil }
    guard abs(try measure("Reopened").height - detail.height) <= 2 else {
        throw Failure("Reopening lost the selected tab or its height")
    }
    try press("Quit")
    try waitFor("Quit") { !process.isRunning }
}

do {
    let path = CommandLine.arguments.dropFirst().first ?? "dist/Window Kicker Demo.app"
    guard let bundle = Bundle(url: URL(fileURLWithPath: path)) else { throw Failure("Build the demo first") }
    try verifyDemo(bundle)
} catch {
    FileHandle.standardError.write(Data("Menu verification failed. \(error)\n".utf8))
    exit(1)
}
