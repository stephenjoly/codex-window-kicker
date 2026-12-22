# Window Kicker

A native macOS 15+ menu-bar app for watching AI subscription limits and starting
unused five-hour windows while your Mac is awake. One icon shows whether
kickoffs are running, paused or need attention. Click it for remaining quota,
the next reset in local time, a countdown and the last successful kickoff.

**All three subscriptions start off on a normal first launch.** Each switch controls
one subscription. Off stops its checks and kickoffs. A kickoff sends a short
prompt and consumes a small amount of quota.

## Start Antigravity automatically

Open the regular **Window Kicker.app** and switch on **Antigravity**.
Check for **Gemini kickoffs on** beside **Pause All** and open
**Kickoff Preview**. The switch in the separate usage viewer only reads
limits. A waveform menu icon means the app is monitoring only.

Gemini can show 100% with a reset five hours from every check.
**Checking window…** means Window Kicker is comparing two readings about
a minute apart. A fixed reset means the timer is running. If the reset
moves with the clock, **Window unused** replaces the reset countdown and
**Auto kickoff in…** shows the remaining grace period. The minute spent
checking counts toward that wait, even with grace set to zero.

**Kick Off Now** can skip the remaining wait once verification succeeds.
**Activity** records the prompt response and subsequent window confirmation
separately. A moving reset alone never confirms a kickoff.

## See your real limits without sending prompts

Open **Window Kicker.app**, click its menu icon and choose **View Live Usage**
when all three subscriptions are off. You can also start the viewer directly
from a local build, even if you already have a scheduler.

```sh
./scripts/build-app.zsh
open -n 'dist/Window Kicker.app' --args --usage-only --show-window
```

**Live usage** reads the signed-in tools already on your Mac. Each switch
controls checks for one subscription. The viewer starts all three checks
in memory, never sends prompts and discards its choices when you quit.
Click outside to dismiss the popover. The menu icon brings you back to
the same tab. Hover over the icon for the source of a connection warning.
If you entered from the regular app, choose **Set Up Kickoffs** to return
with all switches off. If you launched with `--usage-only`, quit and
reopen the regular app without that flag.

**Overview** shows all three subscriptions. Click a name or choose the
**ChatGPT**, **Antigravity** or **Claude** tab for full-width meters, the
last update and local reset times. Use **⌘1** through **⌘4** to switch tabs
in order. Opening a tab never changes the switch or sends a prompt. Use
**Back** in Settings, Activity or Kickoff Preview to return to your tab.

The green bar shows how much quota remains. The small mark shows the
share of the period left. It turns red when usage is ahead of an even
pace. Missing reset times stay unknown. A weekly-only account has no
five-hour meter.
**Settings → Connections** shows tool status. Click a row for its path.
Share the demo below when you want to keep your own limits private.

## Try the native demo

Open `dist/Window Kicker Demo.app` on a Mac. To build from source, use the
Swift 6 toolchain from Xcode or Command Line Tools.

```sh
./scripts/build-app.zsh
open 'dist/Window Kicker Demo.app'
```

The demo opens **Overview** under the menu-bar icon. The popover resizes
as you change tabs. Click outside to dismiss it and click the icon to reopen it.
**Sample data → Unused windows** gives each subscription a different countdown.
Open **Kickoff Preview**, click **Kick Off Now** for Claude, then choose
**Sample data → Skip to Next Change**. Look in **Activity** for separate
prompt acceptance and window confirmation events.

All three demo accounts, the clock, power controls and login setting are
simulated. The demo uses no provider tools, disk history or login registration.
See the [two-minute walkthrough](docs/testing.md) for more scenarios.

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

Claude kickoffs are simulated in the HTML preview and native demo. The live
app supports Claude usage through the optional CodexBar web connection only.

To try the automatic path, choose **Sample data → Reset Demo Data** and
then **Skip to Next Change**. The lightning bolt closes and reopens the popover.
The half-filled circle switches appearances. After **Quit**, click the app
icon on the simulated desktop to reopen it.

## Power settings

Under **Settings → Power**, **Keep Mac Awake** prevents idle sleep while
allowing the display to sleep. **Keep Display Awake** keeps both awake while
the lid is open. Turning off the display option leaves **Keep Mac Awake** on.
Turning off **Keep Mac Awake** clears both. **Pause All** only pauses kickoffs.
**Quit** releases both controls. They start off again at the next launch.

The HTML preview and native demo simulate **Keep Awake with Lid Closed**.
Apple says that closing the lid can still put the [Mac](https://developer.apple.com/documentation/iokit/kiopmassertiontypepreventuseridlesystemsleep)
or [display](https://developer.apple.com/documentation/iokit/kiopmassertiontypepreventuseridledisplaysleep)
to sleep when an app prevents idle sleep. The live app uses only the supported
idle controls. It does not change system power preferences.

## Enable automatic kickoffs

1. Check for another scheduler on the **same subscription** and
   [retire it first](docs/migration.md). With an older Codex job you can
   still monitor Codex and automate Antigravity. A switch enabled
   for monitoring stays that way until you explicitly turn it off and
   back on after resolving the conflict.
2. Copy **Window Kicker.app** from `dist` to Applications and open it.
   The pause icon is the expected first-launch state. Find it at the right
   of the menu bar. The regular app has no Dock icon or main window.
3. Open **Settings** and check the detected tools. **Check Connections**
   rescans paths and refreshes only subscriptions that are on. Window Kicker
   never installs tools or signs you in. Set the grace period from 0 to 60
   minutes. The default is 10. At zero, the first verified idle observation
   can trigger a prompt immediately.
4. Turn on the subscriptions you want. **Kickoff Preview** displays the same
   timers as the home page. Opening it sends no prompt and leaves the timers
   running. During a verified wait, **Kick Off Now** skips the rest of that
   wait once. It checks the account, model and limits again before sending.
5. **Pause All** preserves your provider choices and continues usage monitoring.
   **Quit** stops all checks. Closing the popover or Settings leaves them running.
   Turn on **Open at Login** to launch the same app at your next login. macOS
   may require approval in System Settings → General → Login Items.

### Connections

The viewer and regular app both use these sources. Only the regular
app can automate a subscription after you explicitly enable it.

| Row | What to have ready | Automatic kickoff |
| --- | --- | --- |
| ChatGPT (Codex) | [Codex CLI](https://developers.openai.com/codex/cli/) signed into ChatGPT | `gpt-6-luna` when both five-hour and weekly quotas are verified. Weekly-only accounts are monitored. |
| Antigravity | [Antigravity CLI](https://antigravity.google/docs/cli/reference/) with a Google subscription | `gemini-4-hydrogen-low` when available. Open Antigravity, then Claude & GPT for the additional limit. Only Gemini receives kickoffs. |
| Claude | Optional [CodexBar CLI](https://github.com/steipete/CodexBar) with its web source configured | Web monitoring only, off by default. Never runs a Claude CLI or sends a Claude prompt. |

The app checks `~/.local/bin`, Homebrew, Volta and standard system directories.
**Refresh** polls usage without dispatching a kickoff. **Activity** records
connection changes, pauses and attempts. An accepted prompt and the next
observation of an active window are separate events.

## What runs on your Mac

The Swift scheduler normally checks every five minutes and wakes earlier at
known reset and grace deadlines. Sleep cancels pending work. Wake starts a
fresh check without replaying missed intervals. If an account changes, switch
the subscription off and back on to authorize the new account.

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
