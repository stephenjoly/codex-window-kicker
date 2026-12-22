# Window Kicker

The app targets macOS 15 and Swift 6. The original zsh utility at the
repository root remains a standalone legacy installation. Keep one
scheduler per subscription.

- `WindowKickerCore` owns provider transport, eligibility, storage and the
  in-process scheduler. The SwiftUI menu observes `WindowEngine` on the main
  actor. One status item presents one native popover sized to SwiftUI’s
  preferred content size. Dismissal preserves the selected tab and keeps
  checks running. Quit ends the session.
- The approved standalone design is `preview/window-kicker.html`. Keep
  its styles, icons and sample data in one shareable offline file.
  The native menu and demo share SwiftUI views. Overview, ChatGPT,
  Antigravity and Claude are tabs in the native popover. Kickoff Preview,
  Activity and Settings keep the selected tab when you return. The
  standalone HTML preview retains the earlier subscription list.
- ChatGPT (Codex), Antigravity and Claude each have one switch. Off stops
  checks and kickoffs. The regular app starts with all three off. The HTML
  preview and native demo start with three sample subscriptions on.
- Each live sending subscription binds to a verified account fingerprint.
  Switching accounts requires an explicit off and on. Weekly-only Codex
  never qualifies. A switch enabled with a matching legacy job or a
  weekly-only Codex plan is persisted as a monitor without a sending
  binding. Changing plans or removing the job cannot authorize prompts.
  Legacy conflicts apply per subscription. Antigravity uses Gemini.
  Its separate Claude/GPT quota appears under Antigravity → Claude & GPT
  in the native menu. The browser mockup keeps this under the Gemini
  percentage.
- View Live Usage and `--usage-only` use an in-memory, read-only viewer.
  All three usage sources start on in that session. `--show-window`
  opens the same popover on Overview in either mode. Set Up Kickoffs
  restores the regular app's stopped, all-off engine when available.
  Neither the viewer nor the demo can send real prompts. Never put
  account readings in demo screenshots.
- Show both session and weekly allowances when available. The line on
  each meter represents remaining time at even usage. A missing reset
  alone does not establish that a window is unused.
- At 100% Gemini can return a reset five hours from each observation.
  Verify movement with two scheduled samples about a minute apart.
  Count that minute toward grace. Recheck movement before sending and
  never use a moving deadline to confirm activation.
- Live Claude is optional CodexBar web usage only. Only the isolated
  demo simulates Claude kickoffs. Never invoke a Claude CLI.
- Refresh and dry checks never send prompts. Kickoff Preview reads the
  existing deadlines. Kick Off Now requests a fresh check for one eligible
  window and skips only its remaining grace period. All other guards apply.
- Record attempts before dispatch. A successful response and the next
  observation of an active window are separate events. Sleep, pause,
  Quit and interrupted polls invalidate evidence of continuous inactivity.
  Never persist raw CLI responses, email addresses or authentication data.
- Live Power uses IOKit idle-sleep assertions until Quit. Closing the lid
  may still suspend the Mac. Only the demos simulate closed-lid operation.
  The live login item uses `SMAppService.mainApp`. The demos simulate it.
- `DemoSession` uses a synthetic clock, `DemoGateway` and `MemoryStore`.
  Use `./scripts/test.zsh` for the offline Swift tests. Packaging and
  verification use `scripts/build-app.zsh` and `scripts/verify-release.zsh`.
  Separate ad-hoc signed ZIPs and light/dark native screenshots go in the
  ignored `dist` directory. `swift Tests/MenuBarSmoke.swift` checks the
  real menu frame on a Mac. See the [walkthrough](docs/testing.md).
- [Migration](docs/migration.md) requires separate approval. The retirement
  script defaults to inspection. Test it only with the fake launchctl
  in `Tests/legacy-migration.zsh` unless a real change has been approved.
