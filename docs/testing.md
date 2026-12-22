# Two-minute demo

Open **Window Kicker Demo.app**. The preview window and menu-bar icon
share the same subscriptions and controls. The demo never runs a provider
CLI, prevents sleep, changes login items or writes account history.

1. Choose **Sample data → In use**. Look for three switches, local reset
   times and an Antigravity countdown with about four minutes remaining.
   Click the Gemini percentage to show **Other models**. Turn Claude off.
   The other two subscriptions should stay on. **Pause All** stops kickoffs
   while keeping your choices. Click **Resume All** and **Refresh**.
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
6. Select **Reset Demo Data**. Close the preview window and reopen the
   controls from the menu bar. Click **Quit**. Both the icon and the
   preview should disappear. Relaunching the demo starts a new session.

For a hands-free kickoff, choose **Sample data → Reset Demo Data**, then
**Skip to Next Change** twice. The first skip reaches the Antigravity
deadline. The second reaches its confirmation check.

## Local verification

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
