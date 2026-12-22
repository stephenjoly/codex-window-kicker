# Window Kicker

The native app targets macOS 15 and Swift 6. The original zsh utility at
the repository root remains a standalone legacy installation. Do not run it
alongside the native scheduler for the same account.

- WindowKickerCore owns provider transport, eligibility, persistence and the
  in-process scheduler. The UI observes WindowEngine on the main actor.
- Only a scheduled observation can initiate a prompt. Enabling binds one
  provider to a fingerprint. Refresh and Dry Check never dispatch a prompt.
  A changed identity requires disabling and explicitly enabling again.
- Every attempt is recorded before dispatch. A confirmed CLI response and a
  later observed window activation are separate events. Sleep, pause, Quit
  and failed polls invalidate evidence of continuous inactivity.
- Quota windows are identified by their durations or IDs. Weekly-only Codex
  is a normal state. Antigravity has separate Gemini and third-party buckets.
  Claude has no execution path. Its optional monitor uses CodexBar web only.
- `preview/window-kicker.html` is a standalone design preview. Keep its
  styles, icons and simulated data in the file so it works offline.
  The three sample subscriptions are ChatGPT (Codex), Antigravity and
  Claude. Each switch controls checks and kickoffs together. Antigravity
  uses Gemini for simulated kickoffs. Its other model limit has a separate
  reset under the Gemini percentage. It is independent of direct Claude.
- The HTML preview starts with all three switches on. Claude kickoffs and
  Open at Login are simulated. Native automation still starts off, has no
  direct Claude execution path and requires a supported GPT model to kick
  off Antigravity's separate third-party window.
- HTML Settings, Activity and Kickoff Preview share the popover and Back
  navigation. Preview reads the simulated scheduler's live deadlines.
  Kick Off Now skips the remaining grace period for one eligible window,
  rechecks it and simulates a prompt. The native Dry Check stays read-only.
- The HTML Power switches simulate three states. The default allows sleep,
  the first keeps the Mac awake and the second includes the built-in display
  with the lid closed. No monitor or browser wake lock is required to try the
  demo. Quit ends the simulation. The native app has no power controls.
- The native demo uses DemoGateway and MemoryStore. Offline tests use fixture
  transports and temporary state. Run `./scripts/test.zsh` on macOS.
- Never persist raw CLI responses, email addresses or authentication data.
- The local build and packaging checks are in `scripts/build-app.zsh` and
  `scripts/verify-release.zsh`. They produce separate signed app and demo
  ZIPs in the ignored `dist` directory. See [testing](docs/testing.md).
- [Migration](docs/migration.md) is a separate operation. The retirement
  script defaults to inspection. Test it only with the fake launchctl
  in `Tests/legacy-migration.zsh` unless a real change has been approved.
