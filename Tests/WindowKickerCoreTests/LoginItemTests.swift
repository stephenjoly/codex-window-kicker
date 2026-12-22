#if os(macOS)
import ServiceManagement
import Testing
@testable import WindowKickerCore

@MainActor
private final class LoginFixture: LoginService {
    var status: SMAppService.Status = .notRegistered
    var needsApproval = false
    var failure = false
    var updates = [Bool]()

    func register() throws {
        if failure { throw StoreError.cannotAccess }
        updates.append(true)
        status = needsApproval ? .requiresApproval : .enabled
    }

    func unregister() throws {
        updates.append(false)
        status = .notRegistered
    }
}

@MainActor
struct LoginItemTests {
    @Test func registrationIsOptInAndRestoredWithNoSecondRequest() {
        let service = LoginFixture()
        let login = LoginItem(service)
        #expect(!login.requested)
        #expect(service.updates.isEmpty)
        login.setEnabled(true)
        let afterLogin = LoginItem(service)
        #expect(afterLogin.status == .enabled)
        afterLogin.setEnabled(true)
        #expect(service.updates == [true])
        afterLogin.setEnabled(false)
        #expect(!afterLogin.requested)
        #expect(service.updates == [true, false])
    }

    @Test func approvalChangesAreReadFromSystemInsteadOfSavedPreferences() {
        let service = LoginFixture()
        service.needsApproval = true
        let login = LoginItem(service)
        login.setEnabled(true)
        #expect(login.status == .requiresApproval && login.requested)
        service.status = .enabled
        login.refresh()
        #expect(login.status == .enabled)
        service.status = .requiresApproval
        login.refresh()
        #expect(login.status == .requiresApproval)
        login.setEnabled(false)
        #expect(login.status == .notRegistered)
    }

    @Test func registrationFailureAndDemoNeverClaimSuccess() {
        let service = LoginFixture()
        service.failure = true
        let login = LoginItem(service)
        login.setEnabled(true)
        #expect(login.error != nil && !login.requested)
        let demo = LoginItem(nil)
        demo.setEnabled(true)
        #expect(!demo.requested && demo.error == nil)
    }
}
#endif
