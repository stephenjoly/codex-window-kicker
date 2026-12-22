# Window Kicker

A native macOS 15+ menu-bar app for watching AI subscription limits and starting
unused five-hour windows while your Mac is awake. One icon shows whether
kickoffs are running, paused or need attention. Click it for remaining quota,
the next reset in local time, a countdown and the last successful kickoff.

**Automatic kickoffs start off.** Enable each supported provider separately.
A kickoff sends a short prompt and consumes a small amount of quota.

## Preview the interface in a browser

Download [window-kicker.html](preview/window-kicker.html) and open it in a
browser. You can share that file on its own. The interactive mock-up uses
sample data and works offline. It leaves your accounts, login items and
installed app untouched.

1. Each subscription has one switch. Turn **Claude** off to stop its
   checks and kickoffs. **ChatGPT (Codex)** and **Antigravity** keep running.
   Turn Claude back on to resume checking it.
2. Click the **Gemini** percentage on the Antigravity row to see the
   separate limit for other models. Both limits belong to Antigravity.
   The standalone Claude subscription has its own window.
3. Choose **Sample data → Unused windows**. Open **Kickoff Preview** to
   compare the three countdowns without changing them. Click **Kick Off Now**
   for Claude to recheck that window and skip its remaining wait once.
4. After **Prompt accepted**, choose **Sample data → Skip to Next Change**
   to see **Window confirmed**. Open **Activity** to see both events.
5. Open **Settings** to change the grace period or try Power. Both
   Settings and Activity stay inside the popover. **Back** or Escape
   returns to the previous page.

Claude kickoffs are simulated in this HTML preview. The native app currently
supports Claude usage through the optional CodexBar web connection only.

To try the automatic path, choose **Sample data → Reset Demo Data** and
then **Skip to Next Change**. The lightning bolt closes and reopens the popover.
The half-filled circle switches appearances. After **Quit**, click the app
icon on the simulated desktop to reopen it.

### Try the Power settings in the HTML preview

In **Settings → Power**, turn on **Keep Mac Awake** to simulate agents and
window checks continuing while the screen sleeps. Choose **Keep Awake
with Lid Closed** to simulate keeping both the Mac and built-in display on
without an external monitor. Either switch can be your starting point.

Turning off the closed-lid option leaves **Keep Mac Awake** on. Turning off
**Keep Mac Awake** clears both switches. **Pause All** pauses kickoffs only.
**Quit** ends the simulated session. **Activity** lists each change.

These controls exist only in the HTML preview and never change power settings.
Apple says closing the lid can still put the [Mac](https://developer.apple.com/documentation/iokit/kiopmassertiontypepreventuseridlesystemsleep)
or [display](https://developer.apple.com/documentation/iokit/kiopmassertiontypepreventuseridledisplaysleep)
to sleep when an app prevents idle sleep.

## Try the native demo without an account

Build with the Swift 6 toolchain from Xcode or Command Line Tools on a Mac.

```sh
./scripts/build-app.zsh
open 'dist/Window Kicker Demo.app'
```

The demo opens the same controls as the menu in a preview window. Pick **Demo →
Unused window** to see the grace period. The [two-minute walkthrough](docs/testing.md)
also covers first launch, limits, connection problems, Dry Check and Activity.
All demo data is synthetic. No model requests, disk history or login registration.

## Use the app

1. If you have an older local or remote scheduler, [retire it first](docs/migration.md).
   One account should have only one scheduler. The app blocks activation when
   it finds a known local LaunchAgent file.
2. Copy **Window Kicker.app** from `dist` to Applications and open it.
   The pause icon is the expected first-launch state. Find it at the right
   of the menu bar. The regular app has no Dock icon or main window.
3. Open **Settings** using the gear. Check detected CLI paths and sign-ins,
   then use **Check Connections** after fixing a connection. Window Kicker
   never installs tools or signs you in.
4. Run **Dry Check** to see eligibility without sending prompts or advancing
   the grace period. Enable the providers you want. The default wait is
   10 minutes, adjustable from 0 to 60. At zero, the first verified idle
   observation can trigger a prompt immediately.
5. **Pause All** preserves your provider choices and continues usage monitoring.
   **Quit** stops all checks. Closing the popover or Settings leaves them running.
   Turn on **Open at Login** to launch the same app at your next login. macOS
   may require approval in System Settings → General → Login Items.

### Connections

| Row | What to have ready | Automatic kickoff |
| --- | --- | --- |
| Codex | [Codex CLI](https://developers.openai.com/codex/cli/) signed into ChatGPT | `gpt-6-luna` when both five-hour and weekly quotas are verified. Weekly-only accounts are monitored. |
| Antigravity Gemini | [Antigravity CLI](https://antigravity.google/docs/cli/reference/) with a Google subscription | `gemini-4-hydrogen-low` when available. |
| Antigravity Claude/GPT | Same Antigravity sign-in, separate limits | Only when the CLI lists a supported GPT model and both limits are available. Otherwise monitoring only. |
| Claude | Optional [CodexBar CLI](https://github.com/steipete/CodexBar) with its web source configured | Web monitoring only, off by default. Never runs a Claude CLI or sends a Claude prompt. |

The app checks `~/.local/bin`, Homebrew, Volta and standard system directories.
**Refresh** polls usage without dispatching a kickoff. **Activity** records
connection changes, pauses and attempts. An accepted prompt and the next
observation of an active window are separate events.

## What runs on your Mac

The Swift scheduler normally checks every five minutes and wakes earlier at
known reset and grace deadlines. Sleep cancels pending work. Wake starts a
fresh check without replaying missed intervals. If an account changes, switch
its toggle off, refresh and deliberately enable the new account.

The app keeps preferences, hashed account identifiers, recent activity and
attempt history in `~/Library/Application Support/WindowKicker`. It does not
store raw CLI output, passwords or provider tokens. The provider tools manage
their own sign-ins. See [how scheduling works](docs/architecture.md).

## Build and verify

```sh
./scripts/test.zsh
./Tests/legacy-migration.zsh
./scripts/build-app.zsh
./scripts/verify-release.zsh
```

The default builds contain Apple silicon and Intel code. For a faster local
build, pass `--native` to **both** release scripts. The second script launches
the isolated demo from an extracted ZIP and exports native light and dark
screenshots to `dist/Screenshots`. It needs a logged-in Mac desktop.

`dist/Window-Kicker.zip` and `dist/Window-Kicker-Demo.zip` each contain an
ad-hoc signed app. Check `dist/SHA256SUMS` before sharing. These local builds
are not notarized. Gatekeeper may require manual approval on another Mac.

The [original Codex shell utility](docs/legacy-cli.md) is separate. The root
`install.zsh` installs that older LaunchAgent. The Swift app needs no worker
installation, Linux server or remote connection.
