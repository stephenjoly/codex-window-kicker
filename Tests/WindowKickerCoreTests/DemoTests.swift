import Foundation
import Testing
@testable import WindowKickerCore

private final class DemoClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: Double) { lock.lock(); defer { lock.unlock() }; value.addTimeInterval(seconds) }
}

@Test func demoPreviewFixtures() async {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let gateway = DemoGateway(start: now, clock: { now })
    let codex = await gateway.read(.codex)[0]
    let antigravity = await gateway.read(.antigravity)
    let claude = await gateway.read(.claude)[0]
    #expect(codex.session?.remaining == 0.68)
    #expect(antigravity[0].session == QuotaWindow(remaining: 1, resetsAt: nil))
    #expect(antigravity[1].model == nil)
    #expect(antigravity[1].issue == .unsupportedModel)
    #expect(antigravity[1].session == QuotaWindow(remaining: 0.42, resetsAt: now.addingTimeInterval(5640)))
    #expect(claude.model == "demo-claude" && claude.accountID == "demo-claude")
    #expect(claude.session?.remaining == 0.86)
    let state = DemoGateway.initialState(.normal, now: now)
    #expect(state.bindings.count == 3 && state.bindings[.partners] == nil && state.monitorClaude)
    for id in [ProviderID.codex, .gemini, .claude] {
        #expect(state[id, state.bindings[id]!].lastConfirmedAt != nil)
    }
    var geminiHistory = state[.gemini, "demo-antigravity"]
    #expect(geminiHistory.evaluate(antigravity[0], now: now, graceMinutes: 0) == .ready)
    #expect(DemoGateway.initialState(.fresh, now: now).bindings.isEmpty)
}

@Test func demoAcceptanceActivationAndResets() async throws {
    let start = Date(timeIntervalSince1970: 2_000_000_000)
    let clock = DemoClock(start)
    let gateway = DemoGateway(.idle, start: start, clock: { clock.now() })
    for source in ProviderSource.allCases {
        let idle = await gateway.read(source)[0]
        #expect(idle.session?.remaining == 1)
        try await gateway.send(idle)
        #expect(await gateway.read(source)[0].session?.resetsAt == nil)
        await #expect(throws: ProviderIssue.rejected) { try await gateway.send(idle) }
    }
    clock.advance(15)
    for source in ProviderSource.allCases {
        let active = await gateway.read(source)[0]
        #expect(active.observedAt == clock.now())
        #expect(active.session?.remaining == 0.999)
        #expect(active.session?.resetsAt == start.addingTimeInterval(18000))
    }
    clock.advance(18000)
    let idleAgain = await gateway.read(.codex)[0]
    #expect(idleAgain.session?.resetsAt == nil)
    try await gateway.send(idleAgain)
}

@Test func demoLimitsOutagesAndValidation() async throws {
    let start = Date(timeIntervalSince1970: 2_000_000_000)
    let clock = DemoClock(start)
    let limits = DemoGateway(.limits, start: start, clock: { clock.now() })
    #expect(await limits.read(.codex)[0].session == nil)
    #expect(await limits.read(.antigravity)[0].session?.remaining == 0)
    #expect(await limits.read(.claude)[0].weekly?.remaining == 0)
    clock.advance(212401)
    #expect(await limits.read(.claude)[0].weekly?.remaining == 1)
    #expect(await limits.read(.antigravity)[0].session?.remaining == 1)
    let failure = DemoGateway(.failure, start: start, clock: { clock.now() })
    #expect(await failure.read(.claude)[0].issue == .unavailable)
    let idle = DemoGateway(.idle, start: start, clock: { clock.now() })
    let valid = await idle.read(.claude)[0]
    let wrong = ProviderReading(provider: .claude, observedAt: valid.observedAt,
        accountID: "wrong", session: valid.session, weekly: valid.weekly, model: valid.model)
    await #expect(throws: ProviderIssue.rejected) { try await idle.send(wrong) }
    clock.advance(301)
    await #expect(throws: ProviderIssue.rejected) { try await idle.send(valid) }
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try await idle.send(await idle.read(.claude)[0])
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}
