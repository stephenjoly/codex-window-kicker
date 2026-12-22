import Foundation
import Testing
@testable import WindowKickerCore

private actor FixtureCLI: CLIExecuting {
    var results: [CLIResult]
    var requests: [CLIRequest] = []
    init(_ strings: [String]) { results = strings.map { CLIResult(status: 0, output: Data($0.utf8)) } }
    func run(_ request: CLIRequest) throws -> CLIResult {
        requests.append(request)
        guard !results.isEmpty else { throw ProviderIssue.timeout }
        return results.removeFirst()
    }
    func captured() -> [CLIRequest] { requests }
}

struct ProviderTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func codex(primary: String = #"{"usedPercent":0,"windowDurationMins":10080,"resetsAt":1800604800}"#,
                      secondary: String = "null", email: String = "synthetic@example.invalid", model: String = "gpt-6-luna") -> String {
        """
        {"id":1,"result":{"userAgent":"fixture"}}
        {"id":2,"result":{"account":{"type":"chatgpt","email":"\(email)"}}}
        {"id":3,"result":{"rateLimits":{"primary":\(primary),"secondary":\(secondary)}}}
        {"id":4,"result":{"data":[{"model":"\(model)","hidden":false}],"nextCursor":null}}
        """
    }
    static let usage = #"{"command":{"data":{"groups":[{"buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":1},{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.8},{"id":"3p-5h","window":"5h","remaining_fraction":1,"reset_time":"2027-01-15T12:30:00.123Z"},{"id":"3p-weekly","window":"weekly","remaining_fraction":0.9}]}]}}}"#
    static let models = "gemini-4-hydrogen-low\ngpt-6-luna\nclaude-do-not-use"
    @MainActor @Test func legacyCodexMonitorUsesOnlyUsageProtocol() async throws {
        let limits = Self.codex().split(separator: "\n").prefix(3).joined(separator: "\n")
        let transport = FixtureCLI([limits])
        let gateway = LiveGateway(paths: [.codex: URL(fileURLWithPath: "/synthetic/codex")], runner: transport)
        let engine = try WindowEngine(gateway: gateway, store: MemoryStore(), automatic: false,
                                      legacyCheck: { [.codex] })
        engine.start()
        engine.setGraceMinutes(0)
        engine.setEnabled(true, for: .codex)
        await engine.check(.scheduled)
        let requests = await transport.captured()
        #expect(requests.count == 1 && requests.first?.finalResponseID == 3)
        #expect(engine.state.bindings.isEmpty && engine.state.history.isEmpty)
        #expect(engine.rows[.codex]?.reading?.weekly?.remaining == 1)
        #expect(engine.health == .running && engine.monitorsOnly(.codex))
        engine.stop()
    }

    @Test func usageOnlyDoesNotRequestModelCatalogues() async throws {
        let login = "Signed in as synthetic@example.invalid"
        let limits = Self.codex().split(separator: "\n").prefix(3).joined(separator: "\n")
        let transport = FixtureCLI([limits, login, Self.usage, login])
        let gateway = LiveGateway(paths: [.codex: URL(fileURLWithPath: "/synthetic/codex"),
                                          .antigravity: URL(fileURLWithPath: "/synthetic/agy")], runner: transport)
        let codex = try #require(await gateway.readUsage(.codex).first)
        #expect(codex.weekly?.remaining == 1 && codex.session == nil && codex.model == nil)
        let groups = await gateway.readUsage(.antigravity)
        #expect(groups.map(\.weekly?.remaining) == [0.8, 0.9])
        #expect(groups.allSatisfy { $0.model == nil })
        let requests = await transport.captured()
        #expect(requests.map(\.arguments) == [["app-server", "--stdio"], ["login", "--status"],
                                             ["usage", "--json"], ["login", "--status"]])
        let stdio = try #require(requests.first)
        #expect(stdio.finalResponseID == 3)
        let methods = try #require(stdio.input).split(separator: 10).map {
            try (JSONSerialization.jsonObject(with: $0) as? [String: Any])?["method"] as? String
        }
        #expect(methods == ["initialize", "initialized", "account/read", "account/rateLimits/read"])
    }

    @Test func usageOnlyStillDetectsAccountAndPlanChanges() async throws {
        let login = "Signed in as synthetic@example.invalid"
        let other = "Signed in as other@example.invalid"
        let limits = Self.codex().split(separator: "\n").prefix(3).joined(separator: "\n")
            .replacingOccurrences(of: #""rateLimits":"#, with: #""ordinaryUsageAllowed":false,"rateLimits":"#)
        let transport = FixtureCLI([limits, login, Self.usage, other])
        let gateway = LiveGateway(paths: [.codex: URL(fileURLWithPath: "/synthetic/codex"),
                                          .antigravity: URL(fileURLWithPath: "/synthetic/agy")], runner: transport)
        #expect(await gateway.readUsage(.codex).first?.issue == .unavailable)
        let rows = await gateway.readUsage(.antigravity)
        #expect(rows.count == 2 && rows.allSatisfy { $0.issue == .accountChanged && $0.session == nil })
    }

    @Test func weeklyPrimaryDoesNotBecomeSession() throws {
        let reading = try LiveGateway.codex(Data(Self.codex().utf8), at: now)
        #expect(reading.session == nil)
        #expect(reading.weekly?.remaining == 1)
        #expect(reading.accountID?.count == 64)
        #expect(reading.accountID?.contains("synthetic") == false)
    }
    @Test func swappedDurations() throws {
        let session = #"{"usedPercent":25,"windowDurationMins":300,"resetsAt":1800018000}"#
        let reading = try LiveGateway.codex(Data(Self.codex(secondary: session).utf8), at: now)
        #expect(reading.session?.remaining == 0.75)
        #expect(reading.weekly?.remaining == 1)
    }
    @Test(arguments: ["-1", "101", "true", "\"0\"", "null"])
    func invalidPercent(_ percent: String) {
        let raw = "{\"usedPercent\":\(percent),\"windowDurationMins\":300}"
        #expect(throws: (any Error).self) { try LiveGateway.codex(Data(Self.codex(primary: raw).utf8), at: now) }
    }
    @Test func rejectsDuplicateAndMissingReplies() {
        let fixture = Self.codex()
        #expect(throws: (any Error).self) { try LiveGateway.codex(Data((fixture + "\n" + fixture).utf8), at: now) }
        #expect(throws: (any Error).self) { try LiveGateway.codex(Data("{}".utf8), at: now) }
    }
    @Test func unsupportedModelIsVisibleButBlocked() throws {
        let reading = try LiveGateway.codex(Data(Self.codex(model: "gpt-untrusted").utf8), at: now)
        #expect(reading.issue == .unsupportedModel)
        #expect(reading.weekly != nil)
    }
    @Test func loginStatusSuppliesIdentityWithoutUsageEmail() throws {
        let identity = try LiveGateway.loginIdentity(Data("Signed in as synthetic@example.invalid\n".utf8))
        let rows = try LiveGateway.antigravity(Data(Self.usage.utf8), models: Data(Self.models.utf8), identity: identity, at: now)
        #expect(rows.map(\.provider) == [.gemini, .partners])
        #expect(rows[0].accountID == rows[1].accountID)
        #expect(rows[0].session?.resetsAt == nil)
        #expect(rows[1].session?.resetsAt != nil)
        #expect(rows[1].model == "gpt-6-luna")
    }
    @Test func onlyFullAntigravityBucketsAcceptTheExactUnixEpochSentinel() throws {
        for (stamp, fraction, eligible) in [
            ("1970-01-01T00:00:00Z", "1", true),
            ("1970-01-01T00:00:00Z", "0.99999", false),
            ("1970-01-01T00:00:01Z", "1", false),
            ("2024-08-30T10:00:00Z", "1", false),
            ("2034-03-01T16:25:00Z", "1", false)
        ] {
            let raw = Self.usage.replacingOccurrences(of: #""id":"gemini-5h","window":"5h","remaining_fraction":1"#,
                with: #""id":"gemini-5h","window":"5h","remaining_fraction":\#(fraction),"reset_time":"\#(stamp)""#)
            let value = try LiveGateway.antigravity(Data(raw.utf8), models: Data(Self.models.utf8),
                                                     identity: "fixture@example.invalid", at: now)[0]
            #expect((value.session?.resetsAt == nil) == eligible)
            var schedule = KickSchedule()
            #expect((schedule.evaluate(value, now: now, graceMinutes: 0) == .ready) == eligible)
        }
    }

    @Test func agyPreflightRejectsNewTimerEvenAtFullQuota() async throws {
        let login = "Signed in as synthetic@example.invalid"
        let stamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(18000))
        let usage = Self.usage.replacingOccurrences(of: #""id":"gemini-5h""#,
            with: #""id":"gemini-5h","reset_time":"\#(stamp)""#)
        let transport = FixtureCLI([login, usage, Self.models, login])
        let gateway = LiveGateway(paths: [.antigravity: URL(fileURLWithPath: "/synthetic/agy")], runner: transport)
        let reading = try LiveGateway.antigravity(Data(Self.usage.utf8), models: Data(Self.models.utf8),
                                                  identity: "synthetic@example.invalid", at: .now)[0]
        await #expect(throws: ProviderIssue.rejected) { try await gateway.send(reading) }
        #expect(await transport.captured().count == 4)
    }
    @Test func agyPreflightRequiresVerifiedAndContinuingMovement() async throws {
        let identity = "synthetic@example.invalid"
        let login = "Signed in as " + identity
        let now = Date()
        func usage(at date: Date) -> String {
            let stamp = ISO8601DateFormatter().string(from: date.addingTimeInterval(18000))
            return Self.usage.replacingOccurrences(of: #""id":"gemini-5h""#,
                with: #""id":"gemini-5h","reset_time":"\#(stamp)""#)
        }
        func sample(_ offset: Double) throws -> ProviderReading {
            let time = now.addingTimeInterval(offset)
            return try LiveGateway.antigravity(Data(usage(at: time).utf8), models: Data(Self.models.utf8),
                                                identity: identity, at: time)[0]
        }

        let first = try sample(-68), last = try sample(-8)
        var verified = KickSchedule()
        _ = verified.evaluate(first, now: first.observedAt, graceMinutes: 0)
        #expect(verified.evaluate(last, now: last.observedAt, graceMinutes: 0) == .ready)
        let moving = usage(at: now)
        let consumed = moving.replacingOccurrences(of: #""remaining_fraction":1"#, with: #""remaining_fraction":0.999"#)
        let exhausted = moving.replacingOccurrences(of: #""remaining_fraction":0.8"#, with: #""remaining_fraction":0"#)
        for (proof, fresh, allowed) in [(verified, moving, true), (KickSchedule(), moving, false),
                                        (verified, usage(at: last.observedAt), false), (verified, Self.usage, false),
                                        (verified, usage(at: now.addingTimeInterval(30)), false),
                                        (verified, consumed, false), (verified, exhausted, false)] {
            let cli = FixtureCLI([login, fresh, Self.models, login, #"{"status":"SUCCESS","response":"pong"}"#])
            let gateway = LiveGateway(paths: [.antigravity: URL(fileURLWithPath: "/synthetic/agy")], runner: cli)
            if allowed {
                try await gateway.send(last, verifying: proof)
            } else {
                await #expect(throws: ProviderIssue.rejected) { try await gateway.send(last, verifying: proof) }
            }
            let requests = await cli.captured()
            #expect(requests.count == (allowed ? 5 : 4))
            if allowed {
                let args = try #require(requests.last?.arguments)
                #expect(args.contains("gemini-4-hydrogen-low") && args.contains("Reply exactly: pong"))
                #expect(args.contains { $0.contains(#""useG1Credits":false"#) })
            }
        }
    }
    @Test func ambiguousIdentityBlocked() {
        #expect(throws: ProviderIssue.identity) { try LiveGateway.loginIdentity(Data("a@example.invalid b@example.invalid".utf8)) }
        #expect(throws: ProviderIssue.signIn) { try LiveGateway.loginIdentity(Data("Not signed in".utf8)) }
    }
    @Test(arguments: ["2", "-0.1", "true", "\"1\""])
    func malformedBuckets(_ fraction: String) {
        let usage = Self.usage.replacingOccurrences(of: "\"remaining_fraction\":1", with: "\"remaining_fraction\":\(fraction)")
        #expect(throws: (any Error).self) { try LiveGateway.antigravity(Data(usage.utf8), models: Data(Self.models.utf8), identity: "synthetic@example.invalid", at: now) }
    }
    @Test func resetAndWindowMustBeValid() {
        for usage in [Self.usage.replacingOccurrences(of: "2027-01-15T12:30:00.123Z", with: "tomorrow"), Self.usage.replacingOccurrences(of: "\"window\":\"5h\"", with: "\"window\":\"weekly\"")] {
            #expect(throws: (any Error).self) { try LiveGateway.antigravity(Data(usage.utf8), models: Data(Self.models.utf8), identity: "synthetic@example.invalid", at: now) }
        }
    }
    @Test func incidentalPathsDoNotAuthorizeModels() throws {
        let rows = try LiveGateway.antigravity(Data(Self.usage.utf8), models: Data("/tmp/gpt-6-luna /tmp/gemini-4-hydrogen-low Claude".utf8), identity: "synthetic@example.invalid", at: now)
        #expect(rows.allSatisfy { $0.issue == .unsupportedModel })
    }
    @Test func missingToolReturnsEverySourceProvider() async {
        let gateway = LiveGateway(paths: [:], runner: FixtureCLI([]))
        let rows = await gateway.read(.antigravity)
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.issue == .missingTool })
    }
    @Test func neverDispatchesClaude() async {
        let transport = FixtureCLI([])
        let gateway = LiveGateway(paths: [:], runner: transport)
        await #expect(throws: ProviderIssue.unsupportedModel) { try await gateway.send(ProviderReading(provider: .claude, observedAt: now)) }
        #expect(await transport.captured().isEmpty)
    }
    @Test func identityMismatchBlocksBeforeDispatch() async throws {
        let transport = FixtureCLI([Self.codex(email: "other@example.invalid")])
        let gateway = LiveGateway(paths: [.codex: URL(fileURLWithPath: "/synthetic/codex")], runner: transport)
        let reading = try LiveGateway.codex(Data(Self.codex().utf8), at: now)
        await #expect(throws: ProviderIssue.accountChanged) { try await gateway.send(reading) }
        #expect(await transport.captured().count == 1)
    }
    @Test func guardedCodexSendAndUncertainOutcome() async throws {
        let fixture = Self.codex(secondary: #"{"usedPercent":0,"windowDurationMins":300}"#)
        let reading = try LiveGateway.codex(Data(fixture.utf8), at: now)
        for response in ["pong\n", "unexpected"] {
            let transport = FixtureCLI([fixture, response])
            let gateway = LiveGateway(paths: [.codex: URL(fileURLWithPath: "/synthetic/codex")], runner: transport)
            if response == "pong\n" { try await gateway.send(reading) }
            else { await #expect(throws: ProviderIssue.unconfirmed) { try await gateway.send(reading) } }
            let requests = await transport.captured()
            #expect(requests.count == 2)
            #expect(requests[0].finalResponseID == 4)
            #expect(requests[1].arguments.contains("--ignore-user-config"))
            #expect(requests[1].arguments.contains("shell_tool"))
        }
    }
    @Test func agySendRechecksLoginAndDisablesCredits() async throws {
        let login = "Signed in as synthetic@example.invalid"
        let transport = FixtureCLI([login, Self.usage, Self.models, login, #"{"status":"SUCCESS","response":"pong"}"#])
        let gateway = LiveGateway(paths: [.antigravity: URL(fileURLWithPath: "/synthetic/agy")], runner: transport)
        let reading = try LiveGateway.antigravity(Data(Self.usage.utf8), models: Data(Self.models.utf8), identity: "synthetic@example.invalid", at: now)[0]
        try await gateway.send(reading)
        let requests = await transport.captured()
        #expect(requests.count == 5)
        #expect(requests[0].arguments == ["login", "--status"])
        #expect(requests[3].arguments == ["login", "--status"])
        #expect(requests[4].arguments.contains { $0.contains("\"useG1Credits\":false") })
        #expect(requests[4].arguments.contains("--no-server"))
        #expect(!requests[4].arguments.contains("--dangerously-skip-permissions"))
    }
    @Test func interveningActivityAndMissingWeeklyNeverSend() async throws {
        let initial = Self.codex(secondary: #"{"usedPercent":0,"windowDurationMins":300}"#)
        let reading = try LiveGateway.codex(Data(initial.utf8), at: now)
        for payload in [Self.codex(secondary: #"{"usedPercent":2,"windowDurationMins":300}"#),
                        Self.codex(primary: #"{"usedPercent":0,"windowDurationMins":300}"#)] {
            let transport = FixtureCLI([payload])
            let gateway = LiveGateway(paths: [.codex: URL(fileURLWithPath: "/synthetic/codex")], runner: transport)
            await #expect(throws: ProviderIssue.rejected) { try await gateway.send(reading) }
            #expect(await transport.captured().count == 1)
        }
    }
    @Test func loginWithAuthFailureCannotSupplyIdentity() {
        for message in ["Not signed in", "Session expired", "Token has expired", "invalid_grant"] {
            #expect(throws: ProviderIssue.signIn) {
                try LiveGateway.loginIdentity(Data((message + " for synthetic@example.invalid").utf8))
            }
        }
    }

    @Test func newResetDuringPreflightBlocksDeliveryEvenAtZeroPercentUsed() async throws {
        let reading = try LiveGateway.codex(Data(Self.codex(secondary: #"{"usedPercent":0,"windowDurationMins":300}"#).utf8), at: now)
        let reset = Int(Date().timeIntervalSince1970) + 18000
        let observed = Self.codex(secondary: #"{"usedPercent":0,"windowDurationMins":300,"resetsAt":\#(reset)}"#)
        let transport = FixtureCLI([observed])
        let gateway = LiveGateway(paths: [.codex: URL(fileURLWithPath: "/synthetic/codex")], runner: transport)
        await #expect(throws: ProviderIssue.rejected) { try await gateway.send(reading) }
        #expect(await transport.captured().count == 1)
    }
    @Test func missingClaudeBrowserSessionGivesActionableGuidance() {
        let raw = #"[{"provider":"claude","error":{"message":"No Claude session cookies found in browser"}}]"#
        #expect(throws: ProviderIssue.signIn) { try LiveGateway.claude(Data(raw.utf8), at: now) }
        let unavailable = #"[{"provider":"claude","error":{"message":"No Claude usage available"}}]"#
        #expect(throws: ProviderIssue.unavailable) { try LiveGateway.claude(Data(unavailable.utf8), at: now) }
    }

    @Test func claudeWebOnlyMonitoring() throws {
        let raw = #"[{"provider":"claude","usage":{"accountEmail":"synthetic@example.invalid","primary":{"usedPercent":12,"resetsAt":null}}}]"#
        let reading = try LiveGateway.claude(Data(raw.utf8), at: now)
        #expect(reading.model == nil)
        #expect(reading.session?.remaining == 0.88)
    }

    @Test func webMonitoringNeverFallsBackToAnotherTool() async throws {
        let raw = #"[{"provider":"claude","usage":{"primary":{"usedPercent":12}}}]"#
        let transport = FixtureCLI([raw, #"[{"provider":"claude","error":{"message":"sign in required"}}]"#])
        let gateway = LiveGateway(paths: [.claude: URL(fileURLWithPath: "/synthetic/codexbar")], runner: transport)
        let reading = try #require(await gateway.read(.claude).first)
        #expect(reading.session?.remaining == 0.88)
        #expect(reading.accountID == nil)
        #expect(await gateway.read(.claude).first?.issue == .signIn)
        let requests = await transport.captured()
        #expect(requests.count == 2)
        #expect(requests.allSatisfy {
            $0.executable.lastPathComponent == "codexbar" &&
                $0.arguments == ["usage", "--provider", "claude", "--source", "web", "--format", "json", "--json-only"]
        })
    }

    @Test func missingQuotaGroupKeepsSiblingIndependent() throws {
        for (group, missing) in [("3p-weekly", 1), ("gemini-5h", 0)] {
            let usage = Self.usage.replacingOccurrences(of: group, with: "unknown")
            let rows = try LiveGateway.antigravity(Data(usage.utf8), models: Data(Self.models.utf8),
                                                   identity: "fixture@example.invalid", at: now)
            #expect(rows[missing].issue == .invalidUsage)
            #expect(rows[missing].model == nil)
            #expect(rows[1 - missing].issue == nil)
            #expect(rows[1 - missing].weekly != nil)
        }
    }

    @Test func malformedLimitMapAndDuplicateBucketsAreRejected() {
        let malformed = Self.codex().replacingOccurrences(of: "\"rateLimits\":", with: "\"rateLimitsByLimitId\":[],\"rateLimits\":")
        #expect(throws: ProviderIssue.invalidUsage) { try LiveGateway.codex(Data(malformed.utf8), at: now) }
        let duplicate = Self.usage.replacingOccurrences(of: "3p-weekly", with: "gemini-weekly")
        #expect(throws: ProviderIssue.invalidUsage) {
            try LiveGateway.antigravity(Data(duplicate.utf8), models: Data(Self.models.utf8),
                                        identity: "fixture@example.invalid", at: now)
        }
    }

    @Test(arguments: ["claude-4", "gpt-6-claude", "gpt-fixture", "gpt-6\n", "gpt-6 --unsafe"])
    func invalidPartnerSlugsAreRejected(_ model: String) {
        #expect(!ProviderID.partners.allows(model: model))
    }
}
