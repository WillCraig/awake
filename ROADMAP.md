# Roadmap

Product plan for awake, read off `main` at `ccd6eed` (2026-12-02). That commit includes the unified hold list (#50), the menu's daemon-hold rows (#38), the menu opening on an agent's first hold (#39), the 12-hour Indefinitely notice (#45), the docs pass (#49), and the smoke-test stray-menu-bar fix (#54).

This file is current intent. [docs/PLAN.md](docs/PLAN.md) is the historical v1 plan. The [README](README.md) is the command reference. Where they disagree with the tree, the code wins.

**Shipped** means the behavior is in this tree. It does not mean a second Mac has installed a signed build. That check is the open production list, [#10](https://github.com/WillCraig/awake/issues/10) through [#16](https://github.com/WillCraig/awake/issues/16).

The version is git-derived, never hand-bumped: `VERSION` holds `MAJOR.MINOR` and the baseline, `scripts/version.ts` computes `PATCH` and the build number, and CI tags every commit on `main` as `vX.Y.Z` (see `AGENTS.md`). `Policy.productVersion` in `Sources/AwakeCore/Support.swift` reads the stamped `Sources/AwakeCore/GeneratedVersion.swift`, and the built bundle's `Info.plist` is stamped at build/release time; the checked-in plists carry only `0.0.0`/`0` placeholders. At the `ccd6eed` snapshot the version was still the hardcoded `0.0.0`, `git tag` was empty, and the GitHub releases list was empty.

## Distribution, as it stands

GitHub reports `WillCraig/awake` as a **public** repository. `WillCraig/homebrew-tap` is still private. No release is published, so the only install that works today is `swift build -c release`. The Linux port is the separate private repository [WillCraig/awake-linux](https://github.com/WillCraig/awake-linux); it is not this Swift package.

[#15](https://github.com/WillCraig/awake/issues/15) is closed: the docs now say the source repo is public, the tap is private, and the cask is a placeholder. What is still open is execution, not a decision — a signed release, a real cask, a verified login item, and a colleague who installs without help ([#10](https://github.com/WillCraig/awake/issues/10)–[#16](https://github.com/WillCraig/awake/issues/16)).

One loose end is outside the tree: the GitHub repository description still reads "Agent-first keep-awake for macOS: menu bar app, CLI, MCP server, named holds (private, planning)". It is the first thing a stranger reads and it contradicts the public README. `gh repo view WillCraig/awake --json description` shows it. Editing it is a repo setting, not a commit.

## One hold list, two owners

Every hold lives in the daemon. The menu is a client, not a second source of truth.

| | CLI / MCP hold | Menu session |
| --- | --- | --- |
| Who starts it | `awake on`, or MCP `create_hold` | A menu item |
| Owner | `--owner`, else `AWAKE_OWNER`, else `cli`; MCP passes `owner` | `menu` |
| Where the assertion lives | `awake-daemon` | The same daemon, as an interactive hold |
| Survives quitting the app | Yes | Yes. Quit releases no daemon hold |
| Written to `state.json` | Yes | Yes |
| Shown by `awake status` | Yes | Yes, under owner `menu` |
| Shown in the menu | A row in Other holds | The session header |
| Hard ceiling | 2h default, 12h clamp | 24h typed maximum; Indefinitely uncapped |

The one exception is a menu session started while the daemon cannot be reached. That session falls back to assertions owned by `AwakeMenuBar` itself, never reaches `state.json`, and ends when the app quits. Reopening the app does not adopt it back. Create, release, and display changes kickstart an already-enabled LaunchAgent; the status poll does not, and nothing calls `SMAppService.register()` except `awake install`.

Because the two lists are one list, `awake off --all` and the menu's **Turn all off** both end a menu session and every agent hold. That is intentional for a single-user Mac, and it is why a release-all preview is on the Next list below.

## Shipped

### Menu bar

`AwakeMenuBar` is an `LSUIElement` app (`Sources/AwakeMenu/Info.plist`). No Dock icon. The status item is the template symbol `cup.and.saucer`, filled while a session or any daemon hold is present.

The menu (`Sources/AwakeApp/SessionMenu.swift`):

- Indefinitely (⌘I)
- Minutes: 5, 10, 15, 30, 45
- Hours: 1, 2, 3, 5, 8
- Other Time/Until, a For/Until form of hours and minutes (`Sources/AwakeMenu/OtherTimeForm.swift`)
- While App is Running, from `NSWorkspace` running apps, skipping Awake itself
- While File is Downloading, a file open panel (`canChooseDirectories` is false)
- Keep Display Awake
- A disabled row: "Closing the lid can still sleep this Mac"
- Settings, About, Quit (⌘Q)

With a session active the menu instead shows the header (`45m remaining`, `Until 18:00`, `Display staying on`), **End Session** (⌘E), and **Turn all off**, plus an `Indefinitely has been up for N hours` line once an indefinite session passes 12 hours ([#45](https://github.com/WillCraig/awake/pull/45)).

**Other holds** lists every daemon hold that is not the menu's own, as `owner · creatorProcess — reason — end`, and each row releases that hold id ([#38](https://github.com/WillCraig/awake/pull/38)). Ending only one side would leave an assertion up, which is why Turn all off sends the daemon's release-all. With the daemon down the menu says `awake serve is not running` instead of pretending the list is empty.

Settings is one checkbox and the same lid sentence. The display preference is `UserDefaults` key `keepDisplayAwake`, default true.

With the display held, the daemon creates `PreventUserIdleSystemSleep` and `PreventUserIdleDisplaySleep`, and declares user activity when the display assertion is created. With the display allowed to sleep, it keeps `PreventUserIdleSystemSleep` and adds `PreventSystemSleep` ([#19](https://github.com/WillCraig/awake/pull/19)). The lid row stays disabled. `PreventSystemSleep` is not a lid-close override.

Daemon assertions use an IOKit timeout of the earliest hard expiry. `AssertionSync` recreates a slot powerd has dropped, and `endUserActivity` forgets an ID powerd already released ([#27](https://github.com/WillCraig/awake/pull/27), [#33](https://github.com/WillCraig/awake/pull/33), [#46](https://github.com/WillCraig/awake/pull/46)).

The local fallback session in `Sources/AwakeApp/MenuSession.swift` still creates assertions with no IOKit timeout, ends itself on a monotonic deadline, and recreates a dropped assertion on each one-second tick.

### Daemon, CLI, and MCP

One `awake serve` process, or the LaunchAgent `com.willcraig.awake.daemon`, owns every hold and its IOKit assertions. The plist uses `BundleProgram` `Contents/MacOS/awake-daemon`, `RunAtLoad`, `KeepAlive`, and `LimitLoadToSessionType` `Aqua`. `awake install` is the only `SMAppService.register()` path. The cask and the app launch do not register it. There is no login item for the menu app. The daemon opens `AwakeMenuBar` when a non-interactive hold becomes the first hold and the daemon is running out of an app bundle ([#39](https://github.com/WillCraig/awake/pull/39)).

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

`awake off` with no selector releases holds for the default owner. `awake off --all` releases every daemon hold, including the menu session. Exit codes: 0 success, 1 usage, 2 daemon unavailable, 3 hold not found, 4 policy refusal, 5 assertion failed.

Non-interactive holds clamp at 12 hours (`Policy.absoluteMaxSeconds`). A request with no earlier end defaults to 2 hours. Interactive holds — today only the menu's own session — skip both limits and allow a typed 24 hours. Renewal never moves `hardExpiresAt`.

State lives in `~/Library/Application Support/awake/`, overridable with `AWAKE_STATE_DIR` and `AWAKE_SOCKET`. A new state directory is created mode `0700`. `state.json` and `awake.sock` are mode `0600`. A corrupt state file is renamed aside and the daemon starts with no holds. The socket accepts the daemon's uid only. The owner string is a label. The menu and status also show `creatorProcess` from the peer pid.

Assertion merge keeps at most one `PreventUserIdleSystemSleep` and one `PreventUserIdleDisplaySleep`. Details are `owner: reason`, truncated to 128 characters. A failed create is removed instead of being stored. `status` reports the IDs powerd still lists. `keepingSystemAwake` requires a live daemon assertion and a non-empty keeping set.

`--while-file` resolves with `realpath`, refuses `/` and the home directory, and refuses a directory with more than 200 entries. Watching walks depth 2. Settle defaults to 30 seconds, minimum 5, maximum 600. Partial names `.crdownload`, `.download`, `.part`, and `.opdownload` count as the download still moving. A path that vanishes waits 10 seconds, then releases. An unreadable path becomes `degraded` and drops the assertion. The menu's file panel does not apply the directory cap because it only picks files; it does use the same settle tracker.

While-pid refuses pid 1 and a pid that is already dead. While-app refuses an ambiguous name and an app that is not running. Pid reuse is a start-time mismatch.

On restart, the daemon drops a hold whose hard expiry or lease has passed, whose watched pid or app is gone, whose until-time has passed, or whose watched file was already quiet for the whole settle window. It keeps the rest. An interactive indefinite hold has no hard expiry, so it is kept. During the gap the assertions are gone with the process.

### MCP and agent setup

`awake mcp` and `awake-mcp` are the same stdio server. Tools: `create_hold`, `release_hold`, `renew_hold`, `get_status`. `release_hold` has no all argument. An id is released when this MCP process's pid is `creatorPid`, or when `owner` matches. Otherwise `owner_mismatch`. Passing `owner` alone releases every hold with that owner.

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

The configured command is `/Applications/Awake.app/Contents/MacOS/awake` with argument `mcp` when that binary is executable, otherwise the `awake` that is running. The skill text is [skills/awake/SKILL.md](skills/awake/SKILL.md). `awake setup` copies it for every client in the table. Claude's help center still installs a Desktop skill by uploading a zip; setup copies the file beside the Desktop config and does not upload it. The skill tells the agent to prefer the shortest hold, to leave `display` and `detach` false, and that the person at the Mac has the release-all control.

If the daemon is down and a LaunchAgent is already approved, the client kickstarts `gui/$UID/com.willcraig.awake.daemon`. The MCP server does not call `register()`.

### Packaging that exists

`scripts/release.sh` and `.github/workflows/release.yml` build a Developer ID signed, notarized, stapled app and attach `Awake-<version>.dmg`, `.zip`, and `.sha256` to a **draft** GitHub Release. A draft is not published. The version is git-derived (`VERSION` plus `scripts/version.ts`, see `AGENTS.md`): CI stamps it into `Sources/AwakeCore/GeneratedVersion.swift` before building, so `awake --version`, MCP `serverInfo.version`, and the assembled bundle's `CFBundleShortVersionString`/`CFBundleVersion` all report the same computed version, and `scripts/smoke-hosted-macos.sh` asserts exactly that.

`docs/RELEASING.md` still says the release Mac's keychain has an Apple Development certificate only, which cannot be notarized. [#10](https://github.com/WillCraig/awake/issues/10) is that one-time step.

`packaging/Awake.entitlements` is empty. The release script refuses the file if it contains `com.apple.security.app-sandbox`.

`packaging/homebrew/Casks/awake.rb` is a placeholder (`version "0.0.0"`, zero sha256). `scripts/bump-homebrew-tap.sh` stamps the release tag's version and sha256 into `WillCraig/homebrew-tap` when `HOMEBREW_TAP_TOKEN` is set, and skips when it is not; the checked-in cask is never hand-edited. `brew install --cask awake` cannot deliver a real app from this cask.

Minimum system is macOS 14. Bundle id is `com.willcraig.awake`. License is MIT.

### Tests and CI

`.github/workflows/ci.yml` runs on GitHub-hosted runners only: `ubuntu-latest` for the portable SwiftPM suite, `macos-latest` for that suite plus `scripts/smoke-hosted-macos.sh`. Both stamp and check the git-derived version (`AGENTS.md`), and a push to `main` is tagged `vX.Y.Z` and called through to the release workflow. The smoke test builds the same unsigned `Awake.app` layout as the release, drives the CLI and both MCP entry points against an isolated socket, and reaps the menu bar the daemon opens ([#54](https://github.com/WillCraig/awake/pull/54)). `scripts/test-all.sh` adds the XCUITest suite in `UITests/` for a Mac.

## Limits that stay

- Closing the lid can still sleep the Mac. Nothing under `Sources` runs `pmset` or writes `SleepDisabled`.
- Low battery, the Apple menu Sleep command, and a thermal emergency still sleep the Mac.
- The socket is same-user. There is no account, token, or permission prompt to talk to awake.
- Reason text is plain text. The skill forbids secrets in it.
- MCP cannot release every hold.
- Notifications, Accessibility, Automation, Full Disk Access, and a privileged helper are unused.
- `awake install` is the only command that may raise the Login Items prompt. Tests and CI must not call it.

## Next: ship v0.1.0

These are the open production issues. They need a human at a Mac, so they are not code work.

### 1. Developer ID and a draft v0.1.0

[#10](https://github.com/WillCraig/awake/issues/10), then [#11](https://github.com/WillCraig/awake/issues/11). Will creates the Developer ID Application certificate for team `R956U7L6NL` and the `awake-notary` keychain profile. An agent cannot do this.

Then let CI tag the next commit on `main` (`vX.Y.Z`, see `AGENTS.md`) and leave the draft GitHub Release as a draft. A `0.1.0` release specifically needs a deliberate `MINOR` bump first (Will changes `VERSION` with a `version-bump` label or note); version single-sourcing is shipped in [#69](https://github.com/WillCraig/awake/issues/69), so a draft now reports the same version from `awake --version`, MCP, and the bundle.

Done when `xcrun stapler validate` passes, `spctl` accepts the app on the release Mac, and the draft contains the dmg, zip, and sha256. The release stays unpublished.

### 2. Cask points at that zip

[#12](https://github.com/WillCraig/awake/issues/12). Bump the tap with `scripts/bump-homebrew-tap.sh`, which stamps the release tag's version from the tag (never hand-edit the checked-in cask).

The tap repository is still private, so a clean `brew tap WillCraig/tap && brew install --cask awake` still needs a token that can read it. Record whether that token path works. Do not treat a successful token install as a public install.

Done when a clean machine gets `/Applications/Awake.app` and an `awake` on `PATH`, `awake status` exits 2 before the daemon is installed, and `brew uninstall --cask awake` removes the app. `--zap` removes `~/Library/Application Support/awake`.

### 3. Login item, on a reboot

[#13](https://github.com/WillCraig/awake/issues/13). From the cask install, run `awake install`, approve the background item, and reboot.

The hold under test is a daemon hold: `awake on --for 10m --reason "login test"`. After reboot, `awake status` should connect with nobody having opened the app. Opening Awake should then show the hold in the header, because the menu adopts a `menu`-owned hold with `adoptedMenuHold`.

Done when `awake uninstall` removes the Login Items entry, and any extra prompt is written into the issue.

### 4. One real agent hold

[#14](https://github.com/WillCraig/awake/issues/14), after the login item works. `awake setup` for Hermes (Claude Code if it is installed too). Ask the agent for a short hold on real work.

Done when `pmset -g assertions` shows `PreventUserIdleSystemSleep` owned by `awake-daemon` while the hold is live and gone after release and after expiry; the menu row matches `get_status`; and the issue notes whether lid-close matters for overnight agent use. A miss stays a miss. Do not change sleep settings with `pmset`, and do not leave `caffeinate` running in its place.

### 5. A colleague, from the README alone

[#16](https://github.com/WillCraig/awake/issues/16), after 1–4. One Mac colleague, Hermes or another local agent host, gets the README and no live help. They install, run `awake install`, sign in again, run `awake setup`, and place a hold. The friction log becomes follow-up issues.

## Next: new work, ranked

Order is value divided by risk, highest first. Each line says why the item is worth doing. Items 2, 5, 6, and 8 are fixes for behavior that is already wrong; the rest are new surface.

1. **`awake doctor`** ([#64](https://github.com/WillCraig/awake/issues/64)) — one command that checks daemon reachability, LaunchAgent state, socket mode and owner, version agreement, and live `pmset` assertions, and prints a fix per failure. Why: it turns the manual production checks above and every future bug report into one repeatable command.
2. **Single-source the version** ([#59](https://github.com/WillCraig/awake/issues/59)) — **done by [#69](https://github.com/WillCraig/awake/issues/69)**: `VERSION` is the one checked-in input, `scripts/version.ts` computes the version, and CI stamps and checks every build so `Policy.productVersion`, the bundle plist, and `--version` agree. Why it mattered: `scripts/release.sh` used to patch only the plist, so a tagged build would still report `0.0.0` from `awake --version`.
3. **A bounded hold event log and `awake log`** ([#63](https://github.com/WillCraig/awake/issues/63)) — append create, release, expiry, clamp, and degraded transitions to a capped `events.jsonl` and read it back. Why: nothing today records why a hold ended, so "why did my Mac sleep at 3am" is unanswerable.
4. **A daemon status row in the menu** ([#67](https://github.com/WillCraig/awake/issues/67)) — show `running`, `not registered`, or `waiting for approval`, with the command that fixes it. Why: a fresh install shows only "awake serve is not running", which names the symptom and not the fix.
5. **Fix the waiting-file release** ([#58](https://github.com/WillCraig/awake/issues/58)) — a `--while-file` hold whose target does not exist yet is released after 10 seconds instead of waiting. Why: this is the main download flow, and the hold silently ends while the work is still running.
6. **Preview and confirm release-all** ([#61](https://github.com/WillCraig/awake/issues/61)) — make `awake off --all` support `--dry-run`, and have **Turn all off** name the other owners' holds first. Why: the unified list means one click ends a colleague's or an agent's long render, and it cannot be undone.
7. **`awake status --watch`** ([#66](https://github.com/WillCraig/awake/issues/66)) — repaint the hold list on an interval until interrupted. Why: `status` is one-shot, and babysitting a long build in a terminal is the second most common way to use awake.
8. **An accessibility pass over the menu** ([#65](https://github.com/WillCraig/awake/issues/65)) — label the For/Until fields and the segmented control for VoiceOver, and give the status item a label with the hold count. Why: the form's fields are unlabeled numbers, and the UI suite queries identifiers, so nothing catches the regression.

Two more are filed but not ranked above: [#62](https://github.com/WillCraig/awake/issues/62) is degraded-file recovery, which needs a decision first (see Later), and [#60](https://github.com/WillCraig/awake/issues/60) is the `awake setup` config-mangling bug, which is a correctness fix rather than a feature.

## Later

Not scheduled. Each one is a behavior change with a constraint already visible in the tree.

### A forgotten MCP session lets go

`detach: false` releases the hold when the MCP process exits. A client that stays up for hours (Cursor, Claude Code, Claude Desktop) keeps a hold until `release_hold`, the mode end, or the hard TTL. The default with no end is 2 hours, which is a long time to forget. [#55](https://github.com/WillCraig/awake/issues/55) argues the CLI should be the control surface and the MCP server opt-in, which would remove the idle `awake mcp` processes entirely.

A later default: an MCP `indefinite` hold requires a lease (60 seconds unless the caller passes one). `duration`, `until`, `while_pid`, `while_app`, and `while_file` stay as they are. `detach: true` stays an explicit opt-in and stays clamped at 12 hours. The skill text has to change with the default. Do not shorten the 12h ceiling to get this; a long render already comes back `clamped: true`.

### A notification when a hold starts or ends

[#41](https://github.com/WillCraig/awake/issues/41). No `UNUserNotificationCenter` use exists. The menu is the UI. An optional notice, off until the person allows it, covers the case where the menu was not open. The authorization prompt waits for Will.

### Watch a folder from the menu

CLI `--while-file` already watches a directory to depth 2, up to 200 entries, and refuses `/` and the home directory. The menu panel sets `canChooseDirectories` to false. A later panel can pick a folder under those same rules.

### MetricKit diagnostics

[#44](https://github.com/WillCraig/awake/issues/44). On-device `MXMetricManager` payloads, a user-initiated export, and dSYMs kept for Organizer. Apple-native only; no third-party SDK. This complements the hold event log above: MetricKit explains a hang or a crash, the event log explains a hold.

### Degraded file holds should recover

[#62](https://github.com/WillCraig/awake/issues/62). A file hold that hits `EPERM` or a TCC denial moves to `degraded` and drops its assertion, and the tick loop only expires it. Accepting a Files and Folders prompt should let the hold return to `active` on the next readable probe rather than staying degraded until its hard expiry. This is a behavior change, so it needs a decision about whether awake may re-take an assertion it deliberately gave up.

### Lid closed, only with a helper that can undo itself

Still out. No CLI flag, no MCP field, no menu control. `PreventSystemSleep` in the menu is not that feature. [docs/PLAN.md](docs/PLAN.md) §9 is the bar: a privileged helper whose only writes are `pmset -a disablesleep 1` and `0`, a heartbeat that clears the flag if the daemon dies, a launch check that clears a stale `SleepDisabled` this helper left behind, and a visible warning when the flag is set and no helper is running. A kernel panic can still leave the flag set. Thermal risk with the lid shut is the reason this stays off the schedule. Any experiment is at a desk, on power, lid open first.

## Out

- App Sandbox. Agents pass arbitrary pids and paths. The entitlements file stays empty.
- An MCP `all` argument, or an HTTP MCP server. stdio only. `release_hold` stays one hold.
- `PreventDiskIdle` and `NetworkClientActive`.
- `pmset` from the CLI, the menu, or the skill.
- Publishing the v0.1.0 draft, or making `WillCraig/homebrew-tap` public, without a recorded decision.

## Issue map

| Issue | Where it sits |
| --- | --- |
| [#10](https://github.com/WillCraig/awake/issues/10) Developer ID and notary profile | Ship 1. Will, at the Mac |
| [#11](https://github.com/WillCraig/awake/issues/11) Draft v0.1.0 | Ship 1, after #10. Version strings move with the tag |
| [#12](https://github.com/WillCraig/awake/issues/12) Real cask | Ship 2. Tap is still private |
| [#13](https://github.com/WillCraig/awake/issues/13) Login item reboot | Ship 3. Test a daemon hold |
| [#14](https://github.com/WillCraig/awake/issues/14) Hermes hold | Ship 4 |
| [#16](https://github.com/WillCraig/awake/issues/16) Colleague pilot | Ship 5 |
| [#58](https://github.com/WillCraig/awake/issues/58) Waiting file released after 10s | Next 5. Bug |
| [#59](https://github.com/WillCraig/awake/issues/59) Version drift | Next 2. Blocks #11 |
| [#60](https://github.com/WillCraig/awake/issues/60) Setup mangles neighbor configs | Unranked. Correctness |
| [#61](https://github.com/WillCraig/awake/issues/61) Release-all has no preview | Next 6 |
| [#62](https://github.com/WillCraig/awake/issues/62) Degraded file hold never recovers | Later. Needs a decision |
| [#63](https://github.com/WillCraig/awake/issues/63) Hold event log and `awake log` | Next 3 |
| [#64](https://github.com/WillCraig/awake/issues/64) `awake doctor` | Next 1 |
| [#65](https://github.com/WillCraig/awake/issues/65) Menu accessibility | Next 8 |
| [#66](https://github.com/WillCraig/awake/issues/66) `awake status --watch` | Next 7 |
| [#67](https://github.com/WillCraig/awake/issues/67) Daemon state in the menu | Next 4 |
| [#41](https://github.com/WillCraig/awake/issues/41) Notify on start and end | Later |
| [#44](https://github.com/WillCraig/awake/issues/44) MetricKit diagnostics | Later |
| [#55](https://github.com/WillCraig/awake/issues/55) CLI first, MCP opt-in | Later |
