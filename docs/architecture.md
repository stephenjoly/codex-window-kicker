# How Window Kicker works

## App lifecycle

`AppDelegate` owns one `StatusMenu`. Its `NSStatusItem` presents a transient
`NSPopover` anchored to the status button. The demo and explicit live
preview wait for the button to settle on screen. The same hosting controller
is reused on reopen, preserving the tab and navigation stack. SwiftUI
publishes the content's preferred size to the popover whenever the page,
disclosure or usage changes. AppKit draws the material. Only the body
scrolls when space is tight on the status button’s display.

`SubscriptionTabs` selects Overview or one provider inside `KickerPopover`.
Switching tabs never polls or changes a provider.
Kickoff Preview, Activity and Settings use a separate page stack so Back
returns to the selected tab. Switching off a subscription leaves its tab
available while clearing both the quota readings and any disclosure.
`AppDelegate` starts the engine independently of the popover. Sleep cancels
work and clears pending grace periods. Wake and wall-clock changes request
new readings. Choosing Quit cancels the alarm and outstanding children.
The optional [main app login item](https://developer.apple.com/documentation/servicemanagement/smappservice)
uses macOS registration status as its source of truth. Removing the login
item leaves the current session running.

`PowerController` uses IOKit assertions for this process. Keep Mac Awake
prevents system idle sleep. Keep Display Awake also prevents idle display
sleep. Power starts at the system default on every launch. The controller
acquires a replacement before releasing its current assertion and retries
cleanup on failure. Quit releases the assertions. The app does not override
lid closure or change system power settings.

In the demo, `DemoGateway` and `MemoryStore` replace live connections and
disk persistence before startup. A separate bundle identifier keeps the
demo isolated. The native popover and screenshot exporter share
the same SwiftUI views. `DemoSession` shares an adjustable in-memory clock
between the engine and gateway. Skipping time preserves intermediate
observations during long waits. The demo simulates login, power and a
separate Claude account. None of these choices persist.

## Live usage viewer

The regular app offers **View Live Usage** when all sources are off.
The `--usage-only` launch option goes directly to that mode and skips
loading saved settings or registering a login item. An optional
`--show-window` opens the menu popover directly on Overview in either mode.
When entering the viewer from the regular app, the stopped all-off
scheduler retains its exclusive lock. **Set Up Kickoffs** restores it
without transferring any viewer choices. A direct `--usage-only` launch
has no scheduler to restore.
The demo bundle and screenshot exporter always select synthetic data,
even when given these options.

The viewer uses an in-memory store and an independent set of enabled
sources. `InstalledUsageReader` conforms only to `QuotaReader`. Its
Codex app-server conversation ends at the rate-limit response and
Antigravity checks identity around the quota read. Neither fetches a
model list. `UsageOnlyGateway` rejects all sends. The engine bypasses
account binding, qualification, early kickoff and dispatch. Turning a
switch off clears that source and cancels in-flight reads. A normal
launch keeps the scheduler's opt-ins separate from these choices.

`UsageDetails` extracts each reported allowance from a fresh reading.
Failed refreshes hide previous numbers. A pace mark compares remaining
quota to time until reset divided by five hours or seven days. The
app omits the mark for missing, past or implausibly distant resets.
The display never supplies evidence for kickoff eligibility.

## Checks and attempts

`WindowEngine` serializes preferences and state on the main actor. Sources
can poll concurrently, with one outstanding poll per source. ChatGPT,
Antigravity and Claude each have a switch. Off cancels the source job and
removes pending checks, both quota readings where applicable, and the
account binding. Attempt history survives. The next poll for an enabled
source is due in five minutes or at the first known reset, grace or retry
deadline, whichever comes first. Pause All allows usage checks to continue.

1. `LegacyJobs` maps known local LaunchAgent files to individual subscriptions.
   Switching on with a matching file or with only a weekly Codex allowance
   stores a monitoring choice in `SavedState.monitors` without a binding.
   Monitoring bypasses model discovery and authorization. Removing the
   file or gaining a five-hour allowance cannot turn a monitor into a sender.
   A conflict found later blocks the matching sender, including early sends.
   For a sending subscription, the first scheduled check binds a verified
   account with a weekly quota. A failed connection leaves no pending authorization for
   another sign-in. A changed identity requires an explicit switch off and
   back on. The live Claude switch authorizes web reads only.
2. `KickSchedule` rejects unknown identities, unverified models, bad fractions,
   readings older than five minutes, expired reset dates and missing weekly
   data. Weekly-only Codex stays idle. An exhausted session or week blocks
   a prompt. Fully available Codex with no reset or a fresh sliding reset
   around five hours is a candidate. A newly appearing deadline during
   grace or a fixed deadline across distinct polls indicates activity even
   if Codex rounds usage to zero.

   A full Gemini five-hour allowance with no reset (including the exact
   Unix epoch sentinel) follows the usual grace period. Other expired
   resets remain blocked. For a full allowance reporting a reset within
   60 seconds of five hours away, schedule a second observation a minute
   later. Both readings must meet that condition, be 45–90 seconds apart
   and advance the reset by the elapsed time within 10 seconds. Count
   grace from the first reading. Even zero grace requires verification.
   Subsequent checks must keep tracking the clock. A fixed deadline or
   any consumption stops the wait.
3. Each scheduled observation must still qualify. Errors, account changes,
   active usage, a gap longer than six minutes, clock rollback or interrupted
   scheduling discard the previous grace period. Refresh and the core dry
   check use a copy of the schedule. A contradictory manual reading can
   invalidate evidence without adding time. Kickoff Preview reads a
   `SubscriptionStatus` snapshot without starting any check.
   **Kick Off Now** is a separate action. It is offered only while waiting
   for a verified unused window. An immediate scheduled check must find the
   same binding, model and deadline, or that the window is already due.
   It cannot override a limit, a pause, a stale reading or a pending attempt.
4. Before dispatch, save the attempt to disk. Failure to save stops further
   automation. The gateway repeats the account, model and quota checks
   immediately before sending one restricted prompt. For moving Gemini
   resets the gateway checks a copy of the verified schedule against the
   fresh reading. A lone timestamp cannot qualify. A definite preflight
   failure waits at least 15 minutes. After a possible submission, a crash,
   timeout or unexpected reply blocks a second attempt for the protected
   window, at least five hours.
5. Only an exact `pong` response records a successful kickoff. A later
   observation of active usage in that window records activation. The first
   confirmation check is scheduled about 15 seconds after dispatch.
   Gemini requires consumption or two post-dispatch observations of a
   newly fixed reset. A moving timestamp leaves confirmation pending.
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
  `3p-weekly`. The additional quota is in the Antigravity tab. Only Gemini
  can receive a kickoff. Older secondary bindings are retired on load,
  with their history preserved. The [headless prompt](https://antigravity.google/docs/cli/headless/)
  requires a supported model, strict tool permissions and JSON success.
  [Session settings](https://antigravity.google/docs/cli/reference/) disable
  Google AI credit fallback. Provider-side billing policies still apply.
- **Claude** uses the CodexBar web source without storing an account
  identifier. The live gateway rejects all Claude prompts. Only the
  in-memory demo can schedule its synthetic Claude identity.

`LocalCLI` uses a private temporary directory, an environment allowlist,
a deadline per invocation and a one-megabyte limit on each output stream.
It cancels the process group on timeout or termination. Raw output stays
in memory. The CLI itself can still maintain its own preferences and logs.

## Local storage and portability

A per-user advisory lock allows a single persistent scheduler. Atomic writes to
`state.json` include account-bound attempts, pause state, toggles, grace
and at most 100 activity events. Invalid saved state blocks startup instead
of silently forgetting a previous attempt. Keep that file private.

`WindowKickerCore` separates policy, scheduling and storage from SwiftUI.
A Linux target would need alternate process and hashing support. The current
release contains only the native Mac app and its isolated demo.
