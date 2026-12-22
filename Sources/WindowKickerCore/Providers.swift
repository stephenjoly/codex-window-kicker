import Foundation
import CryptoKit
import CoreFoundation

/// All subprocess access is injected. Output is parsed in memory and never logged.
public struct LiveGateway: QuotaGateway {
    private let paths: [ProviderSource: URL]
    private let runner: any CLIExecuting
    public init(paths: [ProviderSource: URL], runner: any CLIExecuting) {
        self.paths = paths; self.runner = runner
    }
    private func run(_ source: ProviderSource, _ args: [String], input: Data? = nil, final: Int? = nil) async throws -> Data {
        guard let path = paths[source], path.isFileURL, path.path.hasPrefix("/") else { throw ProviderIssue.missingTool }
        try Task.checkCancellation()
        let result = try await runner.run(CLIRequest(executable: path, arguments: args, input: input, finalResponseID: final))
        guard result.status == 0 else {
            if args == ["login", "--status"] || Self.isAuthFailure(result.errors) || Self.isAuthFailure(result.output) {
                throw ProviderIssue.signIn
            }
            throw ProviderIssue.unavailable
        }
        return result.output
    }
    private static func isAuthFailure(_ data: Data) -> Bool {
        let text = String(decoding: data.prefix(8192), as: UTF8.self).lowercased()
        // CodexBar's web source can report a missing browser session as
        // structured JSON or on stderr. Never surface the raw error.
        if text.contains("no claude") && text.contains("session") && text.contains("cookie") {
            return true
        }
        return ["unauthorized", "401", "sign in", "not logged in", "not signed in", "login required",
                "authentication required", "not authenticated", "token expired", "expired token",
                "session expired", "has expired", "invalid_grant"].contains(where: text.contains)
    }
    public func read(_ source: ProviderSource) async -> [ProviderReading] {
        await fetch(source, includeModels: true)
    }

    /// A usage display doesn't need a model catalogue. Keep both identity
    /// checks around the Antigravity reading and validate the same quotas.
    public func readUsage(_ source: ProviderSource) async -> [ProviderReading] {
        await fetch(source, includeModels: false)
    }

    private func fetch(_ source: ProviderSource, includeModels: Bool) async -> [ProviderReading] {
        let now = Date()
        do {
            switch source {
            case .codex:
                var messages: [[String: Any]] = [
                    ["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "window_kicker", "version": "1.0"]]],
                    ["method": "initialized"],
                    ["id": 2, "method": "account/read", "params": ["refreshToken": false]],
                    ["id": 3, "method": "account/rateLimits/read"]]
                if includeModels {
                    messages.append(["id": 4, "method": "model/list", "params": ["limit": 100]])
                }
                let input = try messages.reduce(into: Data()) { data, item in
                    data.append(try JSONSerialization.data(withJSONObject: item)); data.append(10)
                }
                let data = try await run(source, ["app-server", "--stdio"], input: input, final: includeModels ? 4 : 3)
                return [try Self.codex(data, at: now)]
            case .antigravity:
                let login = try await run(source, ["login", "--status"])
                let identity = try Self.loginIdentity(login)
                let usage = try await run(source, ["usage", "--json"])
                let observedAt = Date()
                let models = includeModels ? try await run(source, ["models"]) : Data()
                // Detect account changes during the multi-command observation.
                guard try Self.loginIdentity(try await run(source, ["login", "--status"])) == identity else { throw ProviderIssue.accountChanged }
                return try Self.antigravity(usage, models: models, identity: identity, at: observedAt)
            case .claude:
                return [try Self.claude(try await run(source, ["usage", "--provider", "claude", "--source", "web", "--format", "json", "--json-only"]), at: now)]
            }
        } catch {
            let issue = (error as? ProviderIssue) ?? (error is CancellationError ? .cancelled : .invalidUsage)
            return source.providers.map { ProviderReading(provider: $0, observedAt: now, issue: issue) }
        }
    }
    public func send(_ reading: ProviderReading) async throws {
        try await send(reading, verifying: KickSchedule())
    }
    public func send(_ reading: ProviderReading, verifying schedule: KickSchedule) async throws {
        guard reading.provider == .codex || reading.provider == .gemini else { throw ProviderIssue.unsupportedModel }
        if let issue = reading.issue { throw issue }
        guard let identity = reading.accountID else { throw ProviderIssue.identity }
        guard let model = reading.model, reading.provider.allows(model: model) else { throw ProviderIssue.unsupportedModel }
        let fresh = await read(reading.provider.source)
        guard let current = fresh.first(where: { $0.provider == reading.provider }) else { throw ProviderIssue.invalidUsage }
        if let issue = current.issue { throw issue }
        guard current.accountID == identity else { throw ProviderIssue.accountChanged }
        guard current.model == model else { throw ProviderIssue.unsupportedModel }
        if reading.session?.resetsAt == nil && current.session?.resetsAt != nil { throw ProviderIssue.rejected }
        // Someone may have started using the window between the poll and dispatch.
        // Recheck the full eligibility policy, without advancing the durable timer.
        var guardCheck = KickSchedule()
        if reading.provider == .gemini, reading.session?.resetsAt != nil {
            guard schedule.verifiedMovement(for: reading), current.session?.resetsAt != nil,
                  (0...300).contains(Date().timeIntervalSince(reading.observedAt)) else {
                throw ProviderIssue.rejected
            }
            guardCheck = schedule
        }
        guard guardCheck.evaluate(current, now: Date(), graceMinutes: 0) == .ready else {
            throw ProviderIssue.rejected
        }
        try Task.checkCancellation()
        let args: [String]
        if reading.provider == .codex {
            var command = ["exec", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config",
                           "--ignore-rules", "--no-subagents", "--sandbox", "read-only", "--color", "never"]
            for feature in ["hooks", "plugins", "apps", "browser_use", "browser_use_external",
                            "computer_use", "image_generation", "multi_agent", "multi_agent_v2",
                            "shell_tool", "unified_exec"] { command += ["--disable", feature] }
            command += ["-m", model, "-c", "model_reasoning_effort=\"low\"", "Reply exactly: pong"]
            args = command
        } else {
            // Published agy settings override billing and deny tool actions even when user allow rules exist.
            let settings = #"{"useG1Credits":false,"toolPermission":"strict","permissions":{"deny":["command(*)","unsandboxed(*)","read_file(*)","write_file(*)","read_url(*)","execute_url(*)","mcp(*)"]},"modelProvider":"","customModelsConfig":{}}"#
            args = ["-p", "Reply exactly: pong", "--model", model, "--effort", "low", "--output-format", "json",
                    "--no-server", "--mode", "plan", "--print-timeout", "25s",
                    "--disable-slash-commands", "--settings", settings]
        }
        // Once handed to transport, neither an exit code nor a timeout proves no usage occurred.
        do {
            let output = try await run(reading.provider.source, args)
            let reply: String?
            if reading.provider == .codex {
                reply = String(data: output, encoding: .utf8)
            } else {
                let result = try Self.object(output)
                guard result["status"] as? String == "SUCCESS" else { throw ProviderIssue.unconfirmed }
                reply = result["response"] as? String
            }
            guard reply?.trimmingCharacters(in: .whitespacesAndNewlines) == "pong" else { throw ProviderIssue.unconfirmed }
        } catch { throw ProviderIssue.unconfirmed }
    }
    static func fingerprint(_ identity: String, source: ProviderSource) -> String {
        SHA256.hash(data: Data((source.rawValue + ":" + identity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private static func object(_ data: Data) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ProviderIssue.invalidUsage }; return value
    }
    private static func number(_ value: Any?) throws -> Double {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { throw ProviderIssue.invalidUsage }; return n.doubleValue
    }
    private static func date(_ value: Any?) throws -> Date? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = value as? String {
            let formatter = ISO8601DateFormatter()
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions.insert(.withFractionalSeconds)
            if let date = formatter.date(from: text) { return date }
        }
        throw ProviderIssue.invalidUsage
    }
    private static func fraction(_ value: Double, reset: Date?) throws -> QuotaWindow {
        guard (0...1).contains(value) else { throw ProviderIssue.invalidUsage }
        return QuotaWindow(remaining: value, resetsAt: reset)
    }
    static func codex(_ data: Data, at now: Date) throws -> ProviderReading {
        guard let text = String(data: data, encoding: .utf8) else { throw ProviderIssue.invalidUsage }
        var replies: [Int: [String: Any]] = [:]
        for line in text.split(separator: "\n") {
            let item = try object(Data(line.utf8))
            guard item["method"] == nil else { continue }
            let rawID = try number(item["id"])
            guard let id = Int(exactly: rawID) else { throw ProviderIssue.invalidUsage }
            if item["error"] != nil && isAuthFailure(Data(line.utf8)) { throw ProviderIssue.signIn }
            guard replies[id] == nil, item["error"] == nil, let result = item["result"] as? [String: Any] else { throw ProviderIssue.invalidUsage }
            replies[id] = result
        }
        guard replies[1] != nil, let account = replies[2]?["account"] as? [String: Any], account["type"] as? String == "chatgpt",
              let email = account["email"] as? String,
              !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ProviderIssue.signIn }
        guard let limits = replies[3] else { throw ProviderIssue.invalidUsage }
        let quota: [String: Any]?
        if let raw = limits["rateLimitsByLimitId"], !(raw is NSNull) {
            quota = (raw as? [String: Any])?["codex"] as? [String: Any]
        }
        else { quota = limits["rateLimits"] as? [String: Any] }
        guard let quota, (quota["limitId"] as? String ?? "codex") == "codex" else { throw ProviderIssue.invalidUsage }
        var session: QuotaWindow?, weekly: QuotaWindow?
        for key in ["primary", "secondary"] {
            guard let raw = quota[key], !(raw is NSNull) else { continue }
            guard let window = raw as? [String: Any] else { throw ProviderIssue.invalidUsage }
            let duration = try number(window["windowDurationMins"])
            let used = try number(window["usedPercent"])
            let reset: Date?
            if let raw = window["resetsAt"], !(raw is NSNull) { reset = Date(timeIntervalSince1970: try number(raw)) } else { reset = nil }
            let parsed = try fraction(1 - used / 100, reset: reset)
            if duration == 300 { guard session == nil else { throw ProviderIssue.invalidUsage }; session = parsed }
            else if duration == 10080 { guard weekly == nil else { throw ProviderIssue.invalidUsage }; weekly = parsed }
            else { throw ProviderIssue.invalidUsage }
        }
        guard session != nil || weekly != nil else { throw ProviderIssue.invalidUsage }
        let models = replies[4]?["data"] as? [[String: Any]]
        let available = models?.contains { $0["model"] as? String == "gpt-6-luna" && $0["hidden"] as? Bool != true } == true
        if let flag = limits["ordinaryUsageAllowed"], !(flag is NSNull) {
            guard let number = flag as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw ProviderIssue.invalidUsage
            }
        }
        let reached = quota["rateLimitReachedType"]
        let allowed = limits["ordinaryUsageAllowed"] as? Bool != false && (reached == nil || reached is NSNull)
        let identity = email + "/" + (limits["accountId"] as? String ?? "")
        let blocked = !allowed && session?.remaining != 0 && weekly?.remaining != 0
        let issue: ProviderIssue? = blocked ? .unavailable : (available ? nil : .unsupportedModel)
        return ProviderReading(provider: .codex, observedAt: now, accountID: fingerprint(identity, source: .codex),
                               session: session, weekly: weekly, model: available ? "gpt-6-luna" : nil, issue: issue)
    }
    static func loginIdentity(_ data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8),
              let regex = try? NSRegularExpression(pattern: #"[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#) else { throw ProviderIssue.identity }
        let lower = text.lowercased()
        guard !["not signed in", "not logged in", "unauthenticated", "authentication required",
                "signed out", "not authenticated", "unauthorized", "invalid_grant", "expired"]
            .contains(where: lower.contains) else { throw ProviderIssue.signIn }
        let emails = Set(regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]).lowercased() } })
        guard emails.count == 1, let email = emails.first else { throw ProviderIssue.identity }; return email
    }
    static func antigravity(_ data: Data, models: Data, identity: String, at now: Date) throws -> [ProviderReading] {
        let root = try object(data)
        if let status = root["status"] as? String, status != "SUCCESS" { throw ProviderIssue.invalidUsage }
        guard let command = root["command"] as? [String: Any], let payload = command["data"] as? [String: Any], let groups = payload["groups"] as? [[String: Any]] else { throw ProviderIssue.invalidUsage }
        if let email = payload["email"] as? String, email.lowercased() != identity.lowercased() { throw ProviderIssue.accountChanged }
        var windows: [String: QuotaWindow] = [:]
        for group in groups {
            guard let buckets = group["buckets"] as? [[String: Any]] else { throw ProviderIssue.invalidUsage }
            for bucket in buckets {
                guard let id = bucket["id"] as? String, ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"].contains(id) else { continue }
                guard windows[id] == nil, bucket["window"] as? String == (id.hasSuffix("-5h") ? "5h" : "weekly") else { throw ProviderIssue.invalidUsage }
                let remaining = try number(bucket["remaining_fraction"])
                let reset = try date(bucket["reset_time"])
                // Some agy versions encode "no reset yet" at the Unix epoch.
                // Only the exact sentinel on a full bucket is equivalent to
                // an omitted reset. Never discard a real, even expired, date.
                let noReset = remaining == 1 && reset?.timeIntervalSince1970 == 0
                windows[id] = try fraction(remaining, reset: noReset ? nil : reset)
            }
        }
        guard let text = String(data: models, encoding: .utf8) else { throw ProviderIssue.unsupportedModel }
        // Only complete slug tokens from the available-model command; never infer from labels or paths.
        let tokens = text.split(whereSeparator: \.isNewline).compactMap { line in
            line.split(whereSeparator: \.isWhitespace).first.map(String.init)
        }
        return [ProviderID.gemini, .partners].map { provider in
            let prefix = provider == .gemini ? "gemini" : "3p"
            // A subscription can omit a quota group. Never borrow another group's limits.
            guard let session = windows[prefix + "-5h"], let weekly = windows[prefix + "-weekly"] else {
                return ProviderReading(provider: provider, observedAt: now, issue: .invalidUsage)
            }
            let model = tokens.filter { provider.allows(model: $0) }.sorted().first
            return ProviderReading(provider: provider, observedAt: now, accountID: fingerprint(identity, source: .antigravity), session: session, weekly: weekly, model: model, issue: model == nil ? .unsupportedModel : nil)
        }
    }
    static func claude(_ data: Data, at now: Date) throws -> ProviderReading {
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]], rows.count == 1,
              rows[0]["provider"] as? String == "claude" else { throw ProviderIssue.invalidUsage }
        guard let usage = rows[0]["usage"] as? [String: Any] else {
            throw isAuthFailure(data) ? ProviderIssue.signIn : ProviderIssue.unavailable
        }
        func window(_ key: String) throws -> QuotaWindow? {
            guard let raw = usage[key], !(raw is NSNull) else { return nil }
            guard let obj = raw as? [String: Any] else { throw ProviderIssue.invalidUsage }
            return try fraction(1 - number(obj["usedPercent"]) / 100, reset: date(obj["resetsAt"]))
        }
        let session = try window("primary"), weekly = try window("secondary")
        guard session != nil || weekly != nil else { throw ProviderIssue.invalidUsage }
        // The web source may omit the user's email. This provider is always read-only.
        return ProviderReading(provider: .claude, observedAt: now, session: session, weekly: weekly)
    }
}
