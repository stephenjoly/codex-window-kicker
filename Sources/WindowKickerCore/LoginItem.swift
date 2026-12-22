#if os(macOS)
import Observation
import ServiceManagement

/// Only the main app is registered. This never installs a background helper.
@MainActor
public protocol LoginService: AnyObject {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginService {}

@MainActor @Observable
public final class LoginItem {
    private let service: (any LoginService)?
    public private(set) var status: SMAppService.Status = .notRegistered
    public private(set) var error: String?

    public init(_ service: (any LoginService)?) {
        self.service = service
        refresh()
    }

    public var requested: Bool { status == .enabled || status == .requiresApproval }

    public func refresh() {
        let current = service?.status ?? .notRegistered
        if current != status { error = nil }
        status = current
    }

    public func setEnabled(_ enabled: Bool) {
        guard let service else { return }
        refresh()
        guard requested != enabled else { return }
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
            error = nil
        } catch {
            self.error = "Couldn’t update Open at Login. Check Login Items in System Settings."
        }
        refresh()
        if status == .notFound {
            error = "Move Window Kicker to Applications and open it there before enabling Open at Login."
        }
    }
}
#endif
