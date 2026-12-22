# Two-minute demo

Use **Window Kicker Demo.app**. You can run it without the provider CLIs.
Its preview window and menu-bar icon use the same engine and controls.
The **Demo** menu resets the synthetic account data and preferences when
you select a different scenario.

1. **First launch**. Choose it from **Demo**. Verify that both switches
   are off and the header says “Monitoring only”. The Claude row points
   to Settings. No kickoff can run.
2. **In use**. Look for the bolt icon, two enabled switches, local reset
   times and countdowns. Turn off Codex and confirm Gemini stays on.
   **Pause All** should show the pause icon. **Resume All** should
   preserve the provider choices. Click **Refresh** to update the rows.
3. **Unused window**. Look for “Grace period” on Gemini. Choose **Dry Check**,
   inspect the result and go **Back**. There should be no new kickoff in
   **Activity**. The Gemini grace period should still be counting down.
4. **Settings**. Click the gear and set the grace period to **0 min**.
   Close Settings. Within a few seconds the app should show a simulated
   prompt was accepted. In **Activity**, look for a separate activation
   confirmation after the next usage check, about 15 seconds later.
   Open at Login stays disabled throughout the demo.
5. **Usage limits**. Codex shows a weekly quota. Gemini shows 0% remaining.
   Neither should send a prompt. Switch to **Connection errors** and
   look for a warning icon and individual issues. Settings gives guidance
   for expired sign-in, a timeout and a missing CLI.
6. **Quit**. Close the preview window first. Reopen the controls from the
   menu-bar icon, then choose **Quit**. The icon and any open app windows
   should disappear. Relaunching the demo resets its in-memory data.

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
