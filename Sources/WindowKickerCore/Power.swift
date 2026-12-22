#if os(macOS)
import IOKit.pwr_mgt
import Foundation
import Observation

public enum PowerMode: Equatable, Sendable {
    case normal, awake, display
}

@MainActor
protocol PowerBackend: AnyObject {
    func create(_ mode: PowerMode) throws -> IOPMAssertionID
    func release(_ assertion: IOPMAssertionID) throws
}

private struct PowerFailure: Error {}

@MainActor
private final class SessionPowerBackend: PowerBackend {
    func create(_ mode: PowerMode) throws -> IOPMAssertionID {
        // These documented idle assertions are process/session scoped. They do
        // not override lid closure, forced sleep, or change system settings.
        let type = mode == .display
            ? kIOPMAssertionTypePreventUserIdleDisplaySleep
            : kIOPMAssertionTypePreventUserIdleSystemSleep
        var identifier = IOPMAssertionID(0)
        guard IOPMAssertionCreateWithName(
            type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Window Kicker session power mode" as CFString, &identifier
        ) == kIOReturnSuccess else { throw PowerFailure() }
        return identifier
    }

    func release(_ assertion: IOPMAssertionID) throws {
        guard IOPMAssertionRelease(assertion) == kIOReturnSuccess else {
            throw PowerFailure()
        }
    }
}

/// Opt-in idle sleep prevention. The owner must call `stop()` on shutdown.
/// `.awake` allows display sleep; `.display` prevents idle display and system sleep.
@MainActor @Observable
public final class PowerController {
    public private(set) var mode: PowerMode = .normal
    public private(set) var errorMessage: String?
    private let backend: (any PowerBackend)?
    private var assertion: IOPMAssertionID?
    // Retain failed rollback releases so a later stop can retry every assertion.
    private var pendingRelease: [IOPMAssertionID] = []

    public convenience init(demo: Bool) {
        self.init(backend: demo ? nil : SessionPowerBackend())
    }

    init(backend: (any PowerBackend)?) {
        self.backend = backend
    }

    public func set(_ requested: PowerMode) {
        guard let backend else {
            mode = requested
            errorMessage = nil
            return
        }
        do {
            try cleanPending(using: backend)
            guard requested != mode else {
                errorMessage = nil
                return
            }
            if requested == .normal {
                if let assertion { try backend.release(assertion) }
                assertion = nil
            } else {
                // Acquire first: a failed creation leaves the current mode intact.
                let replacement = try backend.create(requested)
                do {
                    if let assertion { try backend.release(assertion) }
                } catch {
                    do { try backend.release(replacement) }
                    catch { pendingRelease.append(replacement) }
                    throw error
                }
                assertion = replacement
            }
            mode = requested
            errorMessage = nil
        } catch {
            errorMessage = "macOS couldn’t change the sleep setting. Try again or quit to release it."
        }
    }

    public func stop() {
        set(.normal)
    }

    private func cleanPending(using backend: any PowerBackend) throws {
        while let identifier = pendingRelease.first {
            try backend.release(identifier)
            pendingRelease.removeFirst()
        }
    }
}
#endif
