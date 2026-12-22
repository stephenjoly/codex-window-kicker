# Two-minute demo

Open **Window Kicker Demo.app**. **Overview** appears under the menu-bar
icon. The demo never runs a provider CLI, prevents sleep, changes login
items or writes account history.

1. Choose **Sample data → In use**. **Overview** shows all three switches
   and an Antigravity countdown starting around four minutes. Use **⌘2**
   for ChatGPT and **⌘3** for Antigravity. Check both meters and expand
   **Claude & GPT** to see the extra Antigravity limit. Open **Activity**
   and choose **Back**. The Antigravity tab should still be selected.
   Press **⌘4** and turn Claude off. Its tab should stay open. Press
   **⌘1** and confirm that the other two switches are still on.
   Click **Pause All**, then **Resume All** and **Refresh**.
2. Choose **Sample data → Unused windows**. Open **Kickoff Preview** to
   see three different countdowns. Viewing this page leaves the timers
   running. Select **Kick Off Now** for Claude. Only the Claude button
   should disappear. Look for **Prompt accepted**.
3. Select **Sample data → Skip to Next Change** or wait about 15 seconds
   for **Window confirmed**. In **Activity**, check that the request,
   acceptance and confirmation appear separately.
4. Open **Settings**. Toggle **Open at Login** and **Keep Awake with Lid
   Closed**. Both Power switches should now be on. Turn the second one
   off. **Keep Mac Awake** should stay on. Turn that off too. Set the
   grace period to **0 min** to start any remaining eligible windows on
   their next check. Use **Back** to return through Activity and Preview.
5. Choose **Sample data → First launch**. All three switches should be
   off, with no activity. **Usage limits** shows a weekly-only account,
   an exhausted five-hour window and an exhausted weekly allowance.
   **Connection errors** shows a warning icon and connection guidance.
6. Select **Reset Demo Data**, then **Antigravity**. The popover should
   shrink under the icon, with no empty bands above the tabs or below
   the footer. Click outside and reopen it from the icon. Antigravity
   should still be selected. **Quit** removes both the icon and popover.

For a hands-free kickoff, choose **Sample data → Reset Demo Data**, then
**Skip to Next Change** twice. The first skip reaches the Antigravity
deadline. The second reaches its confirmation check.

## Verify a moving Gemini reset

1. Choose **Sample data → Moving Gemini reset**. In **Overview** and
   **Antigravity**, look for **Checking window…** at 100%. Open
   **Kickoff Preview**. Gemini should have no **Kick Off Now** button yet.
2. Choose **Skip to Next Change**. Look for **Window unused** with about
   nine minutes of a ten-minute wait left. The five-hour meter has no
   reset countdown or pace mark. The weekly meter keeps both.
3. Skip again to see **Prompt accepted**, then once more for **Window
   confirmed**. Check **Activity** for one acceptance and one confirmation.

## Review your own usage

1. With a local build, run
   `open -n 'dist/Window Kicker.app' --args --usage-only --show-window`.
   Alternatively, choose **View Live Usage** in the regular app with all
   subscriptions off. Look for **Kickoffs off** and the waveform menu icon.
   The viewer opens on **Overview**. The icon’s tooltip identifies
   a provider with a connection error.
2. Select the **ChatGPT** and **Antigravity** tabs. A provider that only
   reports weekly limits should show only a weekly meter. Check local
   reset times. A missing reset time should have no pace marker.
   The **Claude** tab uses CodexBar’s web source.
3. Turn one subscription off. Its readings should disappear. Click
   **Refresh** and check that the other subscriptions update. **Activity**
   should show connection events. There should be no kickoff controls.
4. Open **Settings** and select a connection to see its tool path. Leave
   the power switches off during this check. Dismiss the popover, then click
   the icon to return to Settings. Choose **Quit** to stop the checks.
   When you entered from the regular app, you can also use **Back**
   and **Set Up Kickoffs** to return to the all-off scheduler.

This walkthrough reads your accounts. For a private offline comparison,
open the release screenshots. The viewer examples use synthetic data.
See `usage-overview.png` for all three switches, `usage-weekly.png` for
weekly-only ChatGPT, `usage-only.png` for Antigravity and
`usage-disconnected.png` for a missing web session.
The **Overview** example in `sample-auto-overview.png` shows monitoring
for weekly-only ChatGPT, Gemini kickoffs on and Claude off. Compare
`sample-gemini-on.png` with the **Antigravity** tab. A full allowance
with an existing timer shows a recheck time and no early kickoff button.

## Local verification

After building, run `swift Tests/MenuBarSmoke.swift` on an unlocked Mac
from a terminal with existing Accessibility access. Leave the popover
open while the test runs. It launches a private demo process, compares
the window edges with the top and bottom controls as it switches tabs
and expands details, checks Settings and Activity, then closes, reopens
and quits that copy. It never clicks your other apps or records the screen.

Run `./scripts/test.zsh` for Swift Testing with temporary storage, mock
transports and synthetic child processes. No provider calls or live login
changes are part of these tests. `./Tests/legacy-migration.zsh` creates
a fake home and restricts its search path to a simulated launchctl and
the file tools needed for the test.

Run `./scripts/build-app.zsh`, then `./scripts/verify-release.zsh` in a logged-in
macOS desktop session. Verification checks both app identities, architectures,
signatures, dependencies, extracted ZIP contents and checksums. It launches
only the extracted demo to render the native views into
`dist/Screenshots/light` and `dist/Screenshots/dark`.

## Checks that require a real Mac session

After migration and with authorization to change login items, run the
regular app from its final Applications location. Leave all provider switches
off. Turn on Open at Login, approve it in System Settings if prompted, quit
and log out and back in when convenient. Confirm one paused icon appears
and preferences survive. Turn off Open at Login if it was only a test.
To check revocation, disable the item in System Settings and reopen Settings
in Window Kicker. The app should show that approval is needed.

For an end-to-end subscription test, use only an authorized account with
spare quota. Enable a single supported provider, leave the Mac awake
and wait for a verified unused window and its grace period. Inspect Activity
for one prompt and a separate activation confirmation. Stop the test
by switching the provider off. A successful prompt alone does not prove
the provider started the timer.
