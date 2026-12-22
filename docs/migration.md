# Retiring the older schedulers

This is a separate, opt-in change. You can use **View Live Usage** before
migration. Its switches control checks for that session only. Building,
viewing live limits, opening the demo and running the release checks
leave existing jobs and login items alone.

The app checks each subscription separately. A Codex or Claude job does not block
Antigravity. If you enable a subscription that has a known local job,
Window Kicker monitors that subscription without sending. Removing the
job does not enable prompts. Switch the subscription off and back on
after retiring its old scheduler to opt in.

## Inspect first

Quit any previous menu-bar wrapper and keep the new provider switches off.
On a Mac with this checkout, run the read-only check.

```sh
./scripts/retire-legacy.zsh --status
```

A file can have `loaded=no` and still run after the next login. Check every
machine using the same subscription, including remote timers and cron jobs.
The native app checks the known local plist paths only. It cannot detect
remote timers or coordinate multiple Macs. The retirement script handles
the original Codex and Claude labels together. Do not run it just to
enable an independent Gemini subscription.

## After approving the change

1. On each Linux machine that has the older user services installed,
   record the enabled and active states for the two existing timers.
   As their owning user, use the commands below only for units present there.

   ```sh
   systemctl --user list-timers --all 'window-kicker@*'
   systemctl --user is-enabled window-kicker@codex.timer window-kicker@claude.timer
   systemctl --user disable --now window-kicker@codex.timer window-kicker@claude.timer
   systemctl --user stop window-kicker@codex.service window-kicker@claude.service
   systemctl --user show -p Id -p ActiveState -p UnitFileState \
     window-kicker@{codex,claude}.{timer,service}
   ```

   Confirm the timers are disabled and inactive and neither service is running.
   Keep the old unit files, configuration and history. The Mac app does not
   connect to the server or run these commands.
2. On the Mac, quit the regular Window Kicker app before moving files.
   Run `./scripts/retire-legacy.zsh --retire`. It validates labels, records
   the prior loaded and disabled states, disables matching jobs for future
   logins, boots out loaded jobs and checks the result before moving any plist.
   It prints the path to a private archive under
   `~/Library/Application Support/WindowKicker/Legacy`. Keep that path.
3. Run the status command again. Previously installed agents should show
   `plist=no`, `loaded=no` and `override=disabled`. An absent, unused label
   can keep its default override. If any check fails, keep automation off and
   investigate before switching over. Do not run another installer on top.
4. Copy **Window Kicker.app** into Applications. Open Settings and use
   **Check Connections** to locate the tools. Keep all switches off until
   you have reviewed the last old attempt. The old history stays in its
   original location. The new app starts a separate account-bound history.
   If an old kickoff might have been delivered, wait until that window has
   elapsed before enabling the new scheduler.

## Roll back without starting a job

Turn off all new switches and Open at Login, then quit Window Kicker.
Restore the archived files with the path printed by the retirement tool.

```sh
./scripts/retire-legacy.zsh --restore-files "/full/path/to/Legacy/jobs.example"
```

This copies the old files back, refuses to overwrite newer files and leaves
all restored labels disabled. The original archive and `before.tsv` remain.
Starting any previous scheduler is a separate decision. Keep retired integrations
disabled. Never run two schedulers for the same account.
