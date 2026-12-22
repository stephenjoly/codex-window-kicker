# Window Kicker implementation brief

The approved macOS 15+ release extends the SwiftUI popover from
`feat/mac-menu-bar-wrapper` (8e5e30c) with the scheduler safeguards in
`enable-window-kicker-for-claude` (44a7379). The new app owns its schedule
in process. The root legacy CLI is independent. There are no external design
frames. Use the existing native popover and Settings as the reference.

## Boundaries

Use Swift 6 and Foundation. Shared interfaces live in
`Sources/WindowKickerCore/Contracts.swift`. Tests use Swift Testing in
`Tests/WindowKickerCoreTests` with `@testable import WindowKickerCore`.
No real credentials, network, provider calls, service management or installer
operations in tests. Never run Claude Code, use a Claude model, or log raw output.
Use only your assigned source file and matching tests, no Git changes to the
index or commits. Verify your subset via swiftc -typecheck with Contracts.swift
and your source. The parent integrates, runs full tests and commits.

## Three independent assignments

- Processes.swift and ProcessTests.swift implement `public struct LocalCLI: CLIExecuting`
  with `public init()` and `public static func locate(_ name: String) -> URL?`.
  Search ~/.local/bin before Homebrew and standard paths, include Node in
  PATH, ignore API billing and configuration overrides. Run absolute paths with
  Foundation or POSIX, isolated working dir, bounded output, no raw logging,
  concurrent pipe draining, cancellation and process-tree timeout. For JSONL
  send the input immediately, close stdin when all replies through finalResponseID
  arrive, retain stdout. Return nonzero status for CLI errors. Throw only safe
  ProviderIssue errors for transport failures.
- Providers.swift and ProviderTests.swift implement `public struct LiveGateway: QuotaGateway`
  with `public init(paths: [ProviderSource: URL], runner: any CLIExecuting)`.
  No reference to LocalCLI. Reads always return one result per source provider.
  Codex uses app-server --stdio JSONL (initialize, initialized, account/read
  refreshToken false, account/rateLimits/read, model/list). Select codex limits
  by duration even if primary is weekly. Antigravity uses agy login --status,
  agy usage --json, agy models. Parse command.data.groups[].buckets[] by
  gemini-5h, gemini-weekly, 3p-5h, 3p-weekly, window 5h/weekly,
  remaining_fraction and optional ISO reset_time. Use SHA-256 account IDs.
  Claude monitoring only via codexbar usage --provider claude --source web,
  never fallback. No Claude execution. Only allow known Codex gpt-6-luna and
  Gemini gemini-4-hydrogen-low, and a validated available GPT slug on 3p.
  Verify identity before sending, isolate tools/settings, disable credit
  fallback, require exact pong. Fail safely on malformed output or untrusted
  model. Throw .unconfirmed for any uncertain post-dispatch outcome.
- Scheduling.swift and ScheduleTests.swift implement public
  `KickSchedule: Codable, Sendable, Equatable` (public init()) per bound
  provider/account. API `public mutating func evaluate(_ reading: ProviderReading, now: Date, graceMinutes: Int) -> KickDecision`,
  `public mutating func interrupt()` (clear only pending observation),
  `public mutating func beginAttempt(at: Date)` (persist before send),
  `public mutating func finishAttempt(at: Date, issue: ProviderIssue?)`,
  public read-only Date? properties lastAttemptAt, lastKickoffAt, lastConfirmedAt.
  `public enum KickDecision: Equatable, Sendable` cases
  `blocked, weeklyOnly, active, exhausted, waiting(until: Date), ready, cooldown(until: Date), awaitingConfirmation`.
  Caller enforces enabled, account binding, pause, dispatch, persistence.
  Evaluate on schedule only. Confirm activation on later fresh observed usage.
  Respect weekly caps, block invalid/stale inputs and non-executable providers,
  continuous idle only, grace 0...60, interrupted observations (poll every 5 min),
  cooldown 15 min on definite failure, protect across crash/timeouts and duplicate
  windows. Intact full agy 5h + available weekly + no reset indicates unused.
  Any future agy reset is active. Codex fresh zero sliding window per old runner
  or verified unused with no reset. Never act on an exhausted stale snapshot.

Parent owns package, UI, persistence, coordinator, fixtures, release, docs and verification.
