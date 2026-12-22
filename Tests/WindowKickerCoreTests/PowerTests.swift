#if os(macOS)
import IOKit.pwr_mgt
import Testing
@testable import WindowKickerCore

@MainActor
private final class PowerFixture: PowerBackend {
    struct Failure: Error {}
    var creations: [PowerMode] = []
    var releases: [IOPMAssertionID] = []
    var active: Set<IOPMAssertionID> = []
    var failCreate = false
    var failRelease = false
    var failedIDs: Set<IOPMAssertionID> = []
    private var next: IOPMAssertionID = 0

    func create(_ mode: PowerMode) throws -> IOPMAssertionID {
        if failCreate { throw Failure() }
        next += 1
        creations.append(mode)
        active.insert(next)
        return next
    }

    func release(_ assertion: IOPMAssertionID) throws {
        releases.append(assertion)
        if failRelease || failedIDs.contains(assertion) { throw Failure() }
        active.remove(assertion)
    }
}

@MainActor
struct PowerTests {
    @Test func transitionsAndIdempotency() {
        let backend = PowerFixture()
        let power = PowerController(backend: backend)
        #expect(power.mode == .normal && backend.active.isEmpty)
        power.stop()
        power.set(.awake)
        power.set(.awake)
        #expect(backend.creations == [.awake] && backend.releases.isEmpty)
        power.set(.display)
        #expect(power.mode == .display && backend.active.count == 1)
        power.set(.awake)
        #expect(backend.creations == [.awake, .display, .awake])
        power.stop()
        power.stop()
        #expect(power.mode == .normal && backend.active.isEmpty)
        #expect(backend.releases.count == 3 && power.errorMessage == nil)
    }

    @Test func failedAcquisitionPreservesMode() {
        let backend = PowerFixture()
        let power = PowerController(backend: backend)
        backend.failCreate = true
        power.set(.display)
        #expect(power.mode == .normal && power.errorMessage != nil)
        backend.failCreate = false
        power.set(.awake)
        backend.failCreate = true
        power.set(.display)
        #expect(power.mode == .awake && backend.active.count == 1)
        power.stop()
        #expect(backend.active.isEmpty && power.errorMessage == nil)
    }

    @Test func failedReleaseAndRollbackRemainAvailableForCleanup() {
        let backend = PowerFixture()
        let power = PowerController(backend: backend)
        power.set(.awake)
        backend.failRelease = true
        power.set(.display)
        #expect(power.mode == .awake && power.errorMessage != nil)
        #expect(backend.active.count == 2)
        power.stop()
        #expect(power.mode == .awake && power.errorMessage != nil)
        backend.failRelease = false
        power.stop()
        #expect(power.mode == .normal && backend.active.isEmpty)
        #expect(power.errorMessage == nil)
    }

    @Test func failedTransitionRollsBackReplacement() {
        let backend = PowerFixture()
        let power = PowerController(backend: backend)
        power.set(.awake)
        backend.failedIDs = backend.active
        power.set(.display)
        #expect(power.mode == .awake && power.errorMessage != nil)
        #expect(backend.active == backend.failedIDs)
        backend.failedIDs = []
        power.stop()
        #expect(backend.active.isEmpty)
    }

    @Test func failedStopCanBeRetried() {
        let backend = PowerFixture()
        let power = PowerController(backend: backend)
        power.set(.display)
        backend.failRelease = true
        power.stop()
        #expect(power.mode == .display && backend.active.count == 1)
        backend.failRelease = false
        power.stop()
        #expect(power.mode == .normal && backend.active.isEmpty)
    }

    @Test func demoSimulatesModesWithoutAssertions() {
        let power = PowerController(demo: true)
        for mode: PowerMode in [.awake, .display, .normal, .display] {
            power.set(mode)
            #expect(power.mode == mode && power.errorMessage == nil)
        }
        power.stop()
        power.stop()
        #expect(power.mode == .normal && power.errorMessage == nil)
    }
}
#endif
