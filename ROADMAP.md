# Roadmap

Product plan for awake, read off `main` at `6d04279` (2026-11-30). That commit includes the stale user-activity fix from [#33](https://github.com/WillCraig/awake/pull/33).

This file is current intent. [docs/PLAN.md](docs/PLAN.md) is the historical v1 plan. The [README](README.md) is the command reference. Where they disagree with the tree, the code wins.

**Shipped** means the behavior is in this tree. It does not mean a second Mac has installed a signed build. That check is the open production list, [#10](https://github.com/WillCraig/awake/issues/10) through [#16](https://github.com/WillCraig/awake/issues/16).

The version string is `0.0.0` (`Policy.productVersion` in `Sources/AwakeCore/Support.swift`, and `CFBundleShortVersionString` in `Sources/AwakeMenu/Info.plist`). `git tag` is empty. The GitHub releases list is empty.

## Distribution, as it stands

GitHub reports `WillCraig/awake` as a public repository. `WillCraig/homebrew-tap` is still private. No release is published. The Linux port is the separate private repository [WillCraig/awake-linux](https://github.com/WillCraig/awake-linux). It is not this Swift package.

The README, CONTRIBUTING, `docs/RELEASING.md`, `packaging/homebrew/README.md`, and the cask caveats say the source repo is public, the tap is private, and the cask is a placeholder. They leave the tap choice open on [#15](https://github.com/WillCraig/awake/issues/15). The GitHub description still says "private, planning". This roadmap records the split. It does not close #15.

## Two ways the Mac stays awake

A person and an agent do not share one hold list.

| | Menu session | Daemon hold |
| --- | --- | --- |
| Who starts it | The menu bar | `awake on`, or MCP `create_hold` |
| Where the assertion lives | `AwakeMenuBar` | `awake-daemon` (or foreground `awake serve`) |
| Survives quitting Awake | No. `applicationWillTerminate` ends the session | Yes. Quit releases no daemon hold |
| Written to `state.json` | No | Yes |
| Shown by `awake status` | No. Empty daemon state prints "Nothing is holding this Mac awake." | Yes |
| Shown in the menu | The session header | A disabled "Other holds" row, title only |
| Default display | On, unless `keepDisplayAwake` was saved off | Off, unless `--display` / `display: true` |
| Hard ceiling | Indefinite has none. A typed duration past 24h is refused | Non-interactive holds default to 2h and clamp at 12h |
| Reason text | Generated, `menu: …` | Required, 1–200 characters, from the caller |

The menu works when `awake serve` is down. That is why [#17](https://github.com/WillCraig/awake/pull/17) and [#19](https://github.com/WillCraig/awake/pull/19) keep the assertion IDs in `MenuSessionController` for the life of the process. Closing the menu panel does not end the session. Quitting Awake does.

## Shipped

### Menu bar

`AwakeMenuBar` is an `LSUIElement` app (`Sources/AwakeMenu/Info.plist`). No Dock icon. The status item is the template symbol `cup.and.saucer`, filled while a menu session or a daemon hold is present.

The menu (`Sources/AwakeApp/SessionMenu.swift`):

- Indefinitely
- Minutes: 5, 10, 15, 30, 45
- Hours: 1, 2, 3, 5, 8
- Other Time/Until, a For/Until form of hours and minutes (`Sources/AwakeMenu/OtherTimeForm.swift`)
- While App is Running, from `NSWorkspace` running apps, skipping Awake itself
- While File is Downloading, a file open panel (`canChooseDirectories` is false)
- Keep Display Awake
- A disabled row: "Closing the lid can still sleep this Mac"
- Settings, About, Quit

Settings is one checkbox and the same lid sentence. The display preference is `UserDefaults` key `keepDisplayAwake`, default true.

With the display held, the session creates `PreventUserIdleSystemSleep` and `PreventUserIdleDisplaySleep`, and declares user activity when the display assertion is created. With the display allowed to sleep, it keeps `PreventUserIdleSystemSleep` and adds `PreventSystemSleep`. [#19](https://github.com/WillCraig/awake/pull/19) added that second assertion so a timed session still holds after the display is allowed to sleep ([#18](https://github.com/WillCraig/awake/issues/18)). The lid row stays disabled. `PreventSystemSleep` is not a lid-close override.

Menu assertions are created with no IOKit timeout. The controller ends the session on a monotonic deadline and, on each one-second tick, recreates an assertion powerd has dropped. File sessions use `SettleTracker` and `WatchedFileProber`, including the partial-download suffixes in `Policy.partialSuffixes`.

`presentMenu` in `Sources/AwakeApp/MenuModel.swift` can build a full row (owner, creator process, reason, end) and defines `MenuCopy.turnAllOff`. The live menu does not use that row. `fetchOtherHolds` keeps the title (`owner · creatorProcess`) and the items are disabled. Nothing in the menu sends a release to the daemon.

### Daemon, CLI, and MCP

One `awake serve` process, or the LaunchAgent `com.willcraig.awake.daemon`, owns daemon holds and their IOKit assertions. The plist uses `BundleProgram` `Contents/MacOS/awake-daemon`, `RunAtLoad`, and `KeepAlive`. `awake install` is the only `SMAppService.register()` path. The cask and the app launch do not register it. There is no login item for the menu app, and the daemon does not open the menu when a hold appears.

CLI (`Sources/AwakeCLI/AwakeCLI.swift`):

```text
awake on --for 2h --reason "rendering"
awake on --until 18:00 --reason "waiting for the build" --display
awake on --while-pid PID --reason "sleep"
awake on --while-app "Google Chrome" --reason "download"
awake on --while-file /absolute/path --settle 30s --reason "dmg"
awake on --indefinite --reason "reading"
awake status [--json]
awake off [--id UUID | --owner NAME | --all]
awake heartbeat --id UUID
awake serve
awake mcp
awake setup [--dry-run] [--home dir] [--client name] [--uninstall]
awake install
awake uninstall
```

Exactly one of `--indefinite`, `--for`, `--until`, `--while-pid`, `--while-app`, `--while-file`. `--for` requires a unit. `--until` accepts local `HH:MM` (a passed clock time rolls to the next day) or an ISO-8601 instant (a past instant does not roll). `--owner` defaults to `AWAKE_OWNER`, then `cli`. `--lease` opts into a heartbeat; a bare `--lease` is 60 seconds. `--hard-max` asks for a shorter ceiling. `--watch-pid` adds pid liveness on top of the mode.

`awake off` with no selector releases holds for the default owner. `awake off --all` releases every daemon hold. Exit codes: 0 success, 1 usage, 2 daemon unavailable, 3 hold not found, 4 policy refusal, 5 assertion failed.

Non-interactive holds clamp at 12 hours (`Policy.absoluteMaxSeconds`). A request with no earlier end defaults to 2 hours. Over-ceiling responses set `clamped` and warn `clamped to 12h`. Renewal never moves `hardExpiresAt`. The protocol field `interactive` exists, and `makeMenuHold` sets it, but the live menu never sends it. CLI and MCP always create non-interactive holds.

State lives in `~/Library/Application Support/awake/`, overridable with `AWAKE_STATE_DIR` and `AWAKE_SOCKET`. A new state directory is created mode `0700`. `state.json` and `awake.sock` are mode `0600`. A corrupt state file is renamed aside and the daemon starts with no holds. The socket accepts the daemon's uid only. The owner string is a label. The menu and status also show `creatorProcess` from the peer pid.

Assertion merge keeps at most one `PreventUserIdleSystemSleep` and one `PreventUserIdleDisplaySleep`. Details are `owner: reason`, truncated to 128 characters. The IOKit timeout is the earliest hard expiry, with `TimeoutActionRelease`. [#27](https://github.com/WillCraig/awake/pull/27) drops an ID powerd no longer lists, so a timed-out assertion cannot wedge the next `awake on`. A failed create is removed instead of being stored. `status` reports the IDs powerd still lists. `keepingSystemAwake` is that daemon assertion and a non-empty keeping set. It does not see the menu process.

`endUserActivity` runs when no daemon hold still wants the display. [#33](https://github.com/WillCraig/awake/pull/33) forgets a user-activity ID powerd has already released, so a later `awake on --no-display` is not failed with `0xe00002c2`. [#32](https://github.com/WillCraig/awake/issues/32) is still open; the fix is on `main` and has not been closed out on the installed app.

`--while-file` resolves with `realpath`, refuses `/` and the home directory, and refuses a directory with more than 200 entries. Watching walks depth 2. Settle defaults to 30 seconds, minimum 5, maximum 600. Partial names `.crdownload`, `.download`, `.part`, and `.opdownload` count as the download still moving. A path that vanishes waits 10 seconds, then releases. An unreadable path becomes `degraded` and drops the assertion. The menu's file panel does not apply the directory cap because it only picks files; it does use the same settle tracker.

While-pid refuses pid 1 and a pid that is already dead. While-app refuses an ambiguous name and an app that is not running. Pid reuse is a start-time mismatch.

On restart, the daemon drops a hold whose hard expiry or lease has passed, whose watched pid or app is gone, whose until-time has passed, or whose watched file was already quiet for the whole settle window. It keeps the rest. An interactive indefinite hold has no hard expiry, so it is kept. During the gap the assertions are gone with the process.

### MCP and agent setup

`awake mcp` and `awake-mcp` are the same stdio server. Tools: `create_hold`, `release_hold`, `renew_hold`, `get_status`. `release_hold` has no all argument. An id is released when this MCP process's pid is `creatorPid`, or when `owner` matches. Otherwise `owner_mismatch`.

`detach` defaults to false, which watches the MCP server pid. `detach: true` outlives that process and is still clamped at 12 hours. Logs go to stderr.

`awake setup` merges an `awake` server into clients it finds, and leaves other servers in place. If the file already had contents, the first write keeps a `.bak` beside it and later writes leave that backup in place. A run that would write the same bytes does nothing. `--uninstall` returns the original bytes when the file has no Awake entry, so the file is left untouched ([#25](https://github.com/WillCraig/awake/pull/25)).

| Client | Config | Skill copied |
| --- | --- | --- |
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` | `~/Library/Application Support/Claude/skills/awake/SKILL.md` |
| Claude Code | `~/.claude.json` | `~/.claude/skills/awake/SKILL.md` |
| Cursor | `~/.cursor/mcp.json` | `~/.cursor/skills/awake/SKILL.md` |
| Codex | `~/.codex/config.toml` | `~/.codex/skills/awake/SKILL.md` |
| Hermes | `~/.hermes/config.yaml` | `~/.hermes/skills/awake/SKILL.md` |
| OpenClaw | `~/.openclaw/openclaw.json` | `~/.openclaw/skills/awake/SKILL.md` |

The configured command is `/Applications/Awake.app/Contents/MacOS/awake` with argument `mcp` when that binary is executable, otherwise the `awake` that is running. The skill text is [skills/awake/SKILL.md](skills/awake/SKILL.md). `awake setup` copies it for every client in the table. Cursor reads `~/.cursor/skills/awake/SKILL.md`. Claude's help center still installs a Desktop skill by uploading a zip; setup copies the file beside the Desktop config and does not upload it. The skill tells the agent to prefer the shortest hold, to leave `display` and `detach` false, and that the person at the Mac has the release-all control.

If the daemon is down and a LaunchAgent is already approved, the client kickstarts `gui/$UID/com.willcraig.awake.daemon`. The MCP server does not call `register()`.

### Packaging that exists

`scripts/release.sh` and `.github/workflows/release.yml` build a Developer ID signed, notarized, stapled app and attach `Awake-<version>.dmg`, `.zip`, and `.sha256` to a **draft** GitHub Release. A draft is not published. `docs/RELEASING.md` still says the release Mac's keychain has an Apple Development certificate only, which cannot be notarized. [#10](https://github.com/WillCraig/awake/issues/10) is that one-time step.

`packaging/Awake.entitlements` is empty. The release script refuses the file if it contains `com.apple.security.app-sandbox`.

`packaging/homebrew/Casks/awake.rb` is `version "0.0.0"` with a zero sha256. `scripts/bump-homebrew-tap.sh` updates `WillCraig/homebrew-tap` when `HOMEBREW_TAP_TOKEN` is set, and skips when it is not. `brew install --cask awake` cannot deliver a real app from this cask.

Minimum system is macOS 14. Bundle id is `com.willcraig.awake`. License is MIT.

## Limits that stay

- Closing the lid can still sleep the Mac. Nothing under `Sources` runs `pmset` or writes `SleepDisabled`.
- Low battery, the Apple menu Sleep command, and a thermal emergency still sleep the Mac.
- The socket is same-user. There is no account, token, or permission prompt to talk to awake.
- Reason text is plain text. The skill forbids secrets in it.
- MCP cannot release every hold.
- Notifications, Accessibility, Automation, Full Disk Access, and a privileged helper are unused.
- `awake install` is the only command that may raise the Login Items prompt. Tests and CI must not call it.

## Next

Items 1–3 and 5–7 follow the open production issues. Item 4 is the menu gap those checks will hit. Item 8 is a manual check of #33 before the v0.1.0 tag.

### 1. Developer ID and a draft v0.1.0

[#10](https://github.com/WillCraig/awake/issues/10), then [#11](https://github.com/WillCraig/awake/issues/11). Will creates the Developer ID Application certificate for team `R956U7L6NL` and the `awake-notary` keychain profile. An agent cannot do this.

Then tag `v0.1.0` and leave the GitHub Release as a draft. In the same change, set `Policy.productVersion` and the menu plist version to `0.1.0`. A draft named 0.1.0 that still reports `0.0.0` from `awake --version` is the wrong artifact. Run the #32 check in item 8 on that build before the tag.

Done when `xcrun stapler validate` passes, `spctl` accepts the app on the release Mac, and the draft contains the dmg, zip, and sha256. The release stays unpublished.

### 2. Cask points at that zip

[#12](https://github.com/WillCraig/awake/issues/12). Replace the `0.0.0` version and the zero sha256 in `packaging/homebrew/Casks/awake.rb`, and bump the tap with `scripts/bump-homebrew-tap.sh`.

The tap repository is still private, so a clean `brew tap WillCraig/tap && brew install --cask awake` still needs a token that can read it. Record whether that token path works. Do not treat a successful token install as a public install.

Done when a clean machine gets `/Applications/Awake.app` and an `awake` on `PATH`, `awake status` exits 2 before the daemon is installed, and `brew uninstall --cask awake` removes the app. `--zap` removes `~/Library/Application Support/awake`.

### 3. Login item, on a reboot

[#13](https://github.com/WillCraig/awake/issues/13). From the cask install, run `awake install`, approve the background item, and reboot.

The hold under test is a daemon hold: `awake on --for 10m --reason "login test"`. A menu session dies when Awake quits, so it cannot be the thing that is still there after reboot. After reboot, `awake status` should connect with nobody having opened the app. Opening Awake should then show the hold.

Done when `awake uninstall` removes the Login Items entry, and any extra prompt is written into the issue.

### 4. The menu tells the truth about daemon holds

This is the product gap the production checks will hit.

Today `awake status` with no daemon holds prints "Nothing is holding this Mac awake." A menu session can be the process holding `PreventUserIdleSystemSleep` at that moment. The menu's Other holds row drops `MenuRow.reason` and `MenuRow.end`. `MenuCopy.turnAllOff` is unused. The skill tells agents the person has that button. The button that exists is `awake off --all` in a terminal.

Change:

- Other holds show owner, creator process, reason, and the end string `menuEnd` already builds.
- One row releases that hold id.
- Turn all off ends the menu session and sends the daemon's release-all. Ending only one side leaves an assertion up, so the Mac still will not idle-sleep.
- With the daemon down, keep the "awake serve is not running" row, and End Session still ends the menu session.
- The human `awake status` empty line says it is the daemon list. A menu session in another process is outside that sentence. Leave the JSON schema alone until the two lists are one hold (Later).

Done when a CLI hold started while the menu is open appears with its reason, Turn all off clears both the menu session and the daemon holds, and `pmset -g assertions` no longer lists either process.

### 5. One real agent hold

[#14](https://github.com/WillCraig/awake/issues/14), after the login item works. `awake setup` for Hermes (Claude Code if it is installed too). Ask the agent for a short hold on real work.

Done when `pmset -g assertions` shows `PreventUserIdleSystemSleep` owned by `awake-daemon` while the hold is live and gone after release and after expiry; the menu row matches `get_status`; and the issue notes whether lid-close matters for overnight agent use. A miss stays a miss. Do not change sleep settings with `pmset`, and do not leave `caffeinate` running in its place.

### 6. Docs match the two repositories

[#15](https://github.com/WillCraig/awake/issues/15) is still open. [#30](https://github.com/WillCraig/awake/pull/30) marked `docs/PLAN.md` historical and put the lid-close limit in the README. The README now says the source repo is public, links this file, and still says the tap is private and the cask is a placeholder. It also says what this Mac app does and what the private Linux repository does. The GitHub description still says "private, planning". Changing that setting is not part of the tap decision, and this file does not change it. The remaining decision is Will's:

- Public tap and a published release, so a colleague installs with two brew commands.
- Private tap, token install, and a named pilot list.

Record the choice in the README. This file is not that decision.

### 7. A colleague, from the README alone

[#16](https://github.com/WillCraig/awake/issues/16), after 1–6. One Mac colleague, Hermes or another local agent host, gets the README and no live help. They install, run `awake install`, sign in again, run `awake setup`, and place a hold. The friction log becomes follow-up issues.

### 8. Close the user-activity bug on the installed app

[#32](https://github.com/WillCraig/awake/issues/32) was reproduced on a daemon that included [#27](https://github.com/WillCraig/awake/pull/27) and not [#33](https://github.com/WillCraig/awake/pull/33). Rebuild from current `main`, keep one hold up, and run `awake on --reason "…" --for 12h --no-display`. Done when that exits 0. Close the issue then. A failure here means `v0.1.0` is the wrong tag.

## Later

Not scheduled. Each one is a behavior change with a constraint already visible in the tree.

### One hold list

Put the menu session on the daemon as an interactive hold. Quit of the menu then leaves the session up, `awake status` lists it, and `awake off` can end it. Interactive indefinite stays uncapped. The menu's 5h and 8h items, and a typed duration up to 24h, must not inherit the CLI's 2h default or the 12h agent clamp. `applicationWillTerminate` stops calling `controller.end()` once the daemon owns the assertion.

The menu must still hold the Mac when the daemon is down, or it must start the daemon before creating the session. [#17](https://github.com/WillCraig/awake/pull/17) exists because a menu click that only sent a socket message did not retain an assertion. The unified design keeps the ID in the daemon, not in a menu view that dies when the panel closes.

### Open the menu when an agent takes a hold

The daemon never calls `NSWorkspace.openApplication` on Awake.app. After a cask install, a hold can be live with no menu icon until someone opens the app. When the app bundle is present and a non-interactive hold becomes the first one, the daemon opens `AwakeMenuBar`. Dev builds under `swift build` skip this. It is not a second login item. The first run waits until Will is at the Mac.

### A forgotten MCP session lets go

`detach: false` releases the hold when the MCP process exits. A client that stays up for hours (Cursor, Claude Code, Claude Desktop) keeps a hold until `release_hold`, the mode end, or the hard TTL. The default with no end is 2 hours, which is a long time to forget.

A later default: an MCP `indefinite` hold requires a lease (60 seconds unless the caller passes one). `duration`, `until`, `while_pid`, `while_app`, and `while_file` stay as they are. `detach: true` stays an explicit opt-in and stays clamped at 12 hours. The skill text has to change with the default. Do not shorten the 12h ceiling to get this; a long render already comes back `clamped: true`.

### The menu says when Indefinitely has been up for 12 hours

An indefinite menu session has no `hardExpiresAt` and no warning. After 12 hours the header gains a line. The session continues until End Session or Quit.

### A notification when a hold starts or ends

No `UNUserNotificationCenter` use exists. The menu is the UI. An optional notice, off until the person allows it, covers the case where the menu was not open. The authorization prompt waits for Will.

### Watch a folder from the menu

CLI `--while-file` already watches a directory to depth 2, up to 200 entries, and refuses `/` and the home directory. The menu panel sets `canChooseDirectories` to false. A later panel can pick a folder under those same rules.

### Lid closed, only with a helper that can undo itself

Still out. No CLI flag, no MCP field, no menu control. `PreventSystemSleep` in the menu is not that feature. [docs/PLAN.md](docs/PLAN.md) §9 is the bar: a privileged helper whose only writes are `pmset -a disablesleep 1` and `0`, a heartbeat that clears the flag if the daemon dies, a launch check that clears a stale `SleepDisabled` this helper left behind, and a visible warning when the flag is set and no helper is running. A kernel panic can still leave the flag set. Thermal risk with the lid shut is the reason this stays off the schedule. Any experiment is at a desk, on power, lid open first.

## Out

- App Sandbox. Agents pass arbitrary pids and paths. The entitlements file stays empty.
- An MCP `all` argument, or an HTTP MCP server. stdio only. `release_hold` stays one hold.
- `PreventDiskIdle` and `NetworkClientActive`.
- `pmset` from the CLI, the menu, or the skill.
- Publishing the v0.1.0 draft, or making `WillCraig/homebrew-tap` public, ahead of the #15 write-up.

## Issue map

| Issue | Where it sits |
| --- | --- |
| [#10](https://github.com/WillCraig/awake/issues/10) Developer ID and notary profile | Next 1. Will, at the Mac |
| [#11](https://github.com/WillCraig/awake/issues/11) Draft v0.1.0 | Next 1, after #10. Version strings move with the tag |
| [#12](https://github.com/WillCraig/awake/issues/12) Real cask | Next 2. Tap is still private |
| [#13](https://github.com/WillCraig/awake/issues/13) Login item reboot | Next 3. Test a daemon hold |
| [#14](https://github.com/WillCraig/awake/issues/14) Hermes hold | Next 5 |
| [#15](https://github.com/WillCraig/awake/issues/15) Distribution write-up | Next 6. Source repo is already public; the decision is not recorded |
| [#16](https://github.com/WillCraig/awake/issues/16) Colleague pilot | Next 7 |
| [#32](https://github.com/WillCraig/awake/issues/32) Stale user-activity ID | Fix is on `main` via #33. Next 8 confirms it on the installed app |
