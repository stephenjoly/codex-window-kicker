# How Window Kicker works

## App lifecycle

`WindowKickerApp` owns a single menu-bar scene, Settings and Activity.
`AppDelegate` starts the engine independently of the popover. Sleep cancels
work and clears pending grace periods. Wake and wall-clock changes request
new readings. Choosing Quit cancels the alarm and outstanding children.
The optional [main app login item](https://developer.apple.com/documentation/servicemanagement/smappservice)
uses macOS registration status as its source of truth. Removing the login
item leaves the current session running.

In the demo, `DemoGateway` and `MemoryStore` replace live connections and
disk persistence before startup. A separate bundle identifier keeps the
demo isolated. The preview window, menu and screenshot exporter share
the same SwiftUI views.

## Checks and attempts

`WindowEngine` serializes preferences and state on the main actor. Sources
can poll concurrently, with one outstanding poll per source. The two
Antigravity rows share an account reading and have independent histories.
The next poll is due in five minutes or at the first known reset, grace or
retry deadline, whichever comes first. Polling continues when paused.
Only scheduled checks can dispatch or build up grace.

1. The user binds a provider to the current account fingerprint. Both the
   session and weekly windows must exist to enable a new binding. A changed
   identity needs an explicit switch off, refresh and switch on.
2. `KickSchedule` rejects unknown identities, unverified models, bad fractions,
   readings older than five minutes, expired reset dates and missing weekly
   data. Weekly-only Codex stays idle. An exhausted session or week blocks
   a prompt. Fully available Codex with no reset or a fresh sliding reset
   around five hours is a candidate. A fixed deadline across distinct polls
   indicates activity even if Codex rounds usage to zero. For Antigravity the five-hour bucket
   must be completely full with no reset time. A future Antigravity reset
   counts as active even if the provider rounds the quota to 100%.
3. Each scheduled observation must still qualify. Errors, account changes,
   active usage, a gap longer than six minutes, clock rollback or interrupted
   scheduling discard the previous grace period. Dry Check uses a copy of
   the schedule. A contradictory manual reading can invalidate prior evidence
   for the next scheduled check without adding any time to it.
4. Before dispatch, save the attempt to disk. Failure to save stops further
   automation. The gateway repeats the account, model and quota checks
   immediately before sending one restricted prompt. A definite preflight
   failure waits at least 15 minutes. After a possible submission, a crash,
   timeout or unexpected reply blocks a second attempt for the protected
   window, at least five hours.
5. Only an exact `pong` response records a successful kickoff. A later
   observation of active usage in that window records activation. The first
   confirmation check is scheduled about 15 seconds after dispatch.
   Activation can also reflect the user's own activity. It cannot prove
   which prompt started the provider's timer.

## Adapters

- **Codex** uses the [app-server protocol](https://developers.openai.com/codex/app-server/)
  over stdio. Read the ChatGPT account, subscription limits and available
  models. Match five-hour and weekly buckets by 300 and 10,080 minutes,
  independent of order. An ephemeral read-only command disables user rules,
  plugins, shell tools and subagents. No API key overrides are inherited.
- **Antigravity** reads login status on both sides of `agy usage --json` and
  `agy models`. Pair `gemini-5h` with `gemini-weekly`, and `3p-5h` with
  `3p-weekly`. The [headless prompt](https://antigravity.google/docs/cli/headless/)
  requires a supported model, strict tool permissions and JSON success.
  [Session settings](https://antigravity.google/docs/cli/reference/) disable
  Google AI credit fallback. Provider-side billing policies still apply.
- **Claude** has no send path. Optional monitoring runs only the CodexBar
  web source. It does not need to store an account identifier.

`LocalCLI` uses a private temporary directory, an environment allowlist,
a deadline per invocation and a one-megabyte limit on each output stream.
It cancels the process group on timeout or termination. Raw output stays
in memory. The CLI itself can still maintain its own preferences and logs.

## Local storage and portability

A per-user advisory lock allows a single live engine. Atomic writes to
`state.json` include account-bound attempts, pause state, toggles, grace
and at most 100 activity events. Invalid saved state blocks startup instead
of silently forgetting a previous attempt. Keep that file private.

`WindowKickerCore` separates policy, scheduling and storage from SwiftUI.
A Linux target would need alternate process and hashing support. The current
release contains only the native Mac app and its isolated demo.
