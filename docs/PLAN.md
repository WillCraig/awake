# awake — historical v1 plan

> **Historical v1 plan.** This is not the current status. M0–M3 shipped in November 2026. The dates below are the merges onto `main`, from `git log`, not a guess. There is no release tag: `git tag -l` and `git for-each-ref refs/tags` print nothing.
>
> - M0, core and CLI: [#2](https://github.com/WillCraig/awake/pull/2) `ddb1fc0`, 2026-11-04 22:23:33 -0500
> - M1, daemon: [#3](https://github.com/WillCraig/awake/pull/3) `de0a881`, 2026-11-04 22:23:50 -0500
> - M2, menu bar: [#4](https://github.com/WillCraig/awake/pull/4) `cb3c11a`, 2026-11-04 22:24:02 -0500
> - M3, MCP and skill: [#5](https://github.com/WillCraig/awake/pull/5) `3e09d4b`, 2026-11-04 22:24:14 -0500
>
> Current status is the [README](../README.md) and issues [#10](https://github.com/WillCraig/awake/issues/10) through [#16](https://github.com/WillCraig/awake/issues/16). The sections below are the plan as it was written. Where they disagree with the tree, the code and the README win.
>
> One install drift: this plan says the app's first launch calls `SMAppService.register()`. In the tree, only `awake install` does (`Sources/AwakeCLI/AwakeCLI.swift`).
>
> The original opening said implementation had not started: "Planning only. This document does not add an Xcode project, `Package.swift`, source, or CI. Implementation starts at M0 after Will reviews the open questions."

**Goal:** An agent-first remake of [Amphetamine](https://github.com/x74353/Amphetamine): keep this Mac from idle-sleeping, show who asked and why, and always let go.

**Working name:** awake. Bundle id proposal: `com.willcraig.awake`. Will may rename both.

**Sibling:** [WillCraig/pome](https://github.com/WillCraig/pome), which gives agents access to Mac apps. This environment got a GitHub 404 for that repo, so this plan does not copy pome's layout. See open questions.

**Architecture:** A per-user daemon owns every hold and every IOKit power assertion. The menu bar app, the `awake` CLI, and the MCP server are clients of that daemon. They keep working when the menu bar app is quit.

**Tech stack:** Swift 6 on macOS 14+, IOKit Power Management (`IOPMAssertionCreateWithProperties` / `IOPMAssertionCreateWithDescription`), a Unix-domain socket, Swift Testing, and the official Swift MCP SDK over stdio. Bun, never Node, if any JavaScript tooling is ever added.

## Global constraints

- CI runs on GitHub-hosted runners: `ubuntu-latest` for the portable tests and `macos-latest` for the IOKit tests plus a smoke test of the unsigned app, CLI, and MCP server (`.github/workflows/ci.yml`). The smoke test always releases its holds. Release signing runs on a GitHub-hosted Mac (`runs-on: macos-15` in `.github/workflows/release.yml`). That workflow is a `v*` tag push or a manual dry run. It is not triggered by `pull_request`.
- Commits are authored by Will Craig, `24501963+WillCraig@users.noreply.github.com`.
- Anything that can raise a macOS permission prompt waits until Will is at the Mac. CI and unattended agents do not register a login item, request notifications, or touch `~/Desktop`, `~/Documents`, or `~/Downloads`.
- Whether the repo stays private is pending the distribution decision in [#15](https://github.com/WillCraig/awake/issues/15). This plan does not record that decision. It does not change visibility or publish anything.
- JavaScript tooling, if it ever exists, runs on Bun.

## Contents

1. [What it does](#1-what-it-does)
2. [Modes, toggles, and assertion types](#2-modes-toggles-and-assertion-types)
3. [Named holds](#3-named-holds)
4. [Architecture](#4-architecture)
5. [CLI](#5-cli)
6. [MCP server](#6-mcp-server)
7. [Skill draft](#7-skill-draft)
8. [Packaging and signing](#8-packaging-and-signing)
9. [Possible later features](#9-possible-later-features)
10. [Permission prompts](#10-permission-prompts)
11. [Testing](#11-testing)
12. [Milestones](#12-milestones)
13. [Intended tree](#13-intended-tree)
14. [Open questions](#14-open-questions)
15. [Sources](#15-sources)

---

## 1. What it does

A person or an agent asks awake to hold the Mac awake. Each request is a **hold** with an owner, a reason, an end condition, and a hard time limit. The menu bar lists every live hold. The daemon turns the set of holds into the smallest set of IOKit power assertions that covers them.

End conditions:

| Mode | The hold ends when |
| --- | --- |
| Indefinite | The human turns it off. Agent and CLI indefinite holds still hit the hard ceiling in [§3](#3-named-holds). |
| Duration | The requested interval elapses (`--for 2h`). |
| Until | The local clock reaches a time (`--until 18:00`). |
| While a process is running | That pid exits, or its pid is reused. |
| While an app is running | No running app has that bundle id. |
| While a download or file is changing | The path has been quiet for the settle window. Defined in [§3.8](#38-while-a-file-is-still-changing). |

One toggle, off unless asked:

- **Display.** Also keep the panel from idle-dimming.

awake does not change `pmset` settings in v1. `SleepDisabled` stays `0`. Keeping the Mac awake with the lid closed is not a v1 mode; see [§9](#9-possible-later-features).

---

## 2. Modes, toggles, and assertion types

### 2.1 API to call

Use `IOPMAssertionCreateWithProperties` or `IOPMAssertionCreateWithDescription`, then `IOPMAssertionRelease`. The current `IOPMLib.h` calls `IOPMAssertionCreateWithDescription` the preferred API, because it sets name, details, and timeout in one call.

`IOPMAssertionCreateWithName` still asks for a level. In the older `opensource-apple` copy of `IOPMAssertions.c` that level argument is `__unused` and is not copied into the property dictionary. Prefer the properties API so type, level, name, details, and timeout are explicit on the OS Will is running. M0 confirms the result with `pmset -g assertions`.

No special privilege is required. Apple documents that any process may create these assertions.

Properties we set:

| Key | Value |
| --- | --- |
| `kIOPMAssertionTypeKey` | One of the type strings below. |
| `kIOPMAssertionLevelKey` | `kIOPMAssertionLevelOn` (255). |
| `kIOPMAssertionNameKey` | `awake`. The header limits this string to 128 characters. |
| `kIOPMAssertionDetailsKey` | Compact `owner: reason` list for the holds that need this type, truncated to 128 characters so it still fits if we have to move it into the name. The menu bar shows the full reason. |
| `kIOPMAssertionTimeoutKey` | Seconds until the earliest hard expiry among holds that need this type. Omitted for an interactive hold with no hard expiry. |
| `kIOPMAssertionTimeoutActionKey` | `kIOPMAssertionTimeoutActionRelease`. |

Skip `kIOPMAssertionHumanReadableReasonKey` in v1. Setting it requires a localization bundle path.

Do **not** set `kIOPMAssertionOnBehalfOfPID`. `caffeinate -w` uses that so powerd drops the assertion when one pid exits. One daemon assertion covers many holds, so the daemon's own pid watch is the stand-in for `-w`.

### 2.2 Types we use

| Toggle or mode | Assertion type string | What Apple says it does |
| --- | --- | --- |
| Every active hold | `PreventUserIdleSystemSleep` (`kIOPMAssertPreventUserIdleSystemSleep`) | The system will not idle-sleep from lack of user activity. The display may dim. Lid close, Apple menu sleep, low battery, and thermal emergency can still sleep the Mac. No effect in Dark Wake. Same type as `caffeinate -i`, and as `caffeinate` with no flags. |
| `--display` | `PreventUserIdleDisplaySleep` (`kIOPMAssertPreventUserIdleDisplaySleep`) | The display will not dim from idle. While it is held, the system also cannot idle-sleep. It does not turn a dark panel back on, and it does not survive lid close. Same type as `caffeinate -d`. |
| `--display` at the moment a hold is created, once | `IOPMAssertionDeclareUserActivity` with `kIOPMUserActiveLocal` | Turns the panel on and postpones display sleep only up to the user's display-sleep setting. A one-shot, not a standing hold. The standing assertion above is what keeps the panel up. Same family as `caffeinate -u`, which times out in 5 seconds unless told otherwise. |

`PreventUserIdleDisplaySleep` already implies no idle system sleep. We still take `PreventUserIdleSystemSleep` for any hold that needs the system held, so dropping the display toggle leaves a system assertion whose Details name the remaining holders.

### 2.3 Types we do not use

| Type | Why it is out |
| --- | --- |
| `PreventSystemSleep` | Current `IOPMLib.h` marks `kIOPMAssertionTypePreventSystemSleep` deprecated since 10.9 and says it is not supported. `caffeinate -s` still requests that string, and its man page says the assertion is valid only on AC power. It is not a lid-close override. See [§9](#9-possible-later-features). |
| `NoIdleSleepAssertion`, `NoDisplaySleepAssertion` | Deprecated since 10.7. Aliases of the PreventUserIdle types. |
| `PreventDiskIdle` (`caffeinate -m`) | Keeps disks from spinning down. A download does not need it, and it costs battery. Out of v1. |
| `NetworkClientActive` | For serving remote network clients, AC-oriented. We are not a network server. |

### 2.4 Mode to assertion map

The end condition and the display toggle are orthogonal. Every mode in the left column, while the hold is active, requests `PreventUserIdleSystemSleep`. `--display` adds `PreventUserIdleDisplaySleep` plus one `IOPMAssertionDeclareUserActivity`.

| Mode | End condition | Hard ceiling |
| --- | --- | --- |
| Indefinite, interactive (menu bar) | Human turns it off | None, until Will picks one. Soft warning after 12 hours. |
| Indefinite, CLI or MCP | Human or `release_hold` | Clamped to 12 hours. |
| `--for` | `now + duration` | Clamped to 12 hours. |
| `--until` | That clock time | Clamped to 12 hours from now. |
| `--while-pid` | Pid exit or pid reuse | Clamped to 12 hours. |
| `--while-app` | App not running | Clamped to 12 hours. |
| `--while-file` | Settled or disappeared | Clamped to 12 hours. |

Default hard max when the client does not name an earlier end: **2 hours** for CLI and MCP, **none** for a menu-bar indefinite hold.

---

## 3. Named holds

This is the part Amphetamine does not give agents: several clients can hold the machine at once, the menu shows who and why, and a dead client lets go.

### 3.1 Data model

One JSON document, versioned, at:

`~/Library/Application Support/awake/state.json`

Directory mode `0700`, file mode `0600`. Write to a temp file in the same directory, `fsync`, then rename.

```json
{
  "version": 1,
  "holds": [
    {
      "id": "6c1e0c3e-9b24-4e0a-9a1a-0b1c2d3e4f50",
      "owner": "cursor",
      "reason": "running UI tests",
      "state": "active",
      "interactive": false,
      "mode": { "type": "duration", "seconds": 7200, "until": "2026-11-04T16:22:00-05:00" },
      "display": false,
      "createdAt": "2026-11-04T14:22:00-05:00",
      "hardExpiresAt": "2026-11-04T16:22:00-05:00",
      "lease": { "required": false, "seconds": 0, "expiresAt": null },
      "liveness": ["hard_ttl"],
      "watchPid": null,
      "watchPidStart": null,
      "creatorPid": 8801,
      "creatorPidStart": "1730740000.120000",
      "creatorProcess": "awake-mcp",
      "clamped": false
    }
  ]
}
```

| Field | Rule |
| --- | --- |
| `id` | UUID, generated by the daemon. |
| `owner` | 1–64 characters, `[A-Za-z0-9._@:-]+`. A label, not an identity. Examples: `will`, `cursor`, `hermes`, `openclaw`, `grok-bot`. |
| `reason` | Required, 1–200 characters, plain text. Shown in the menu and, truncated, in assertion Details. |
| `state` | `active`, `waiting` (file does not exist yet), `degraded` (we cannot watch the thing we were asked to watch), `released`, `expired`. Only `active` and `waiting` keep an assertion. |
| `interactive` | True only for holds the menu bar creates. False for CLI and MCP. |
| `mode` | One of the objects in [§5.4](#54-json-schema). |
| `display` | Boolean. |
| `createdAt` | Wall time, ISO-8601 with offset. |
| `hardExpiresAt` | Wall time. Null only when `interactive` is true. The monotonic deadline is stored beside it in memory (`createdMonotonic + cap`) so setting the clock back cannot extend a hold. The JSON field is what humans read. |
| `lease` | Heartbeat. `required: false` means a missed heartbeat does not release the hold. |
| `liveness` | Subset of `hard_ttl`, `pid`, `heartbeat`, `app`, `file`. The hold ends when **any** applicable condition fires. |
| `watchPid`, `watchPidStart` | Pid and its `PROC_PIDTBSDINFO` start time. Start time catches pid reuse. |
| `creatorPid`, `creatorPidStart`, `creatorProcess` | From `LOCAL_PEERPID` and `proc_pidpath` at create time. The kernel supplies these. The client-supplied `owner` string is not trusted. The menu shows both: `cursor · awake-mcp`. |

Corrupt `state.json` is renamed to `state.json.broken-<timestamp>` and the daemon starts with no holds. A bad file must not keep the Mac awake.

### 3.2 Lease and heartbeat

Two clocks:

- **Hard TTL.** Monotonic. The daemon clamps every non-interactive hold to at most 12 hours from creation, and applies a 2-hour default when the client does not ask for a shorter end. A client may pass `--hard-max` / `hard_max` to ask for less. A request above 12 hours is clamped; the response sets `clamped: true` and the applied `hardExpiresAt`. Renewal cannot move `hardExpiresAt`.
- **Heartbeat lease.** Optional. Off unless the client passes `--lease` / `lease`. Default length when they ask for a lease and omit the value: 60 seconds. The client renews before `lease.expiresAt`. Each renew sets `expiresAt = min(now + lease.seconds, hardExpiresAt)`. A miss releases the hold even if the watched pid is still alive. The daemon checks expirations on a 1-second timer, not only when a client calls.

Liveness attached at create time:

| Client | Default liveness | What that means |
| --- | --- | --- |
| Menu bar, indefinite | None beyond the human | Stays until they turn it off. Survives daemon restart. |
| Menu bar, timed | `hard_ttl` | Ends at the time they picked. |
| CLI `--for`, `--until`, `--indefinite` | `hard_ttl` | The CLI process exits immediately, so it is not the watch pid. |
| CLI `--while-pid`, `--while-app`, `--while-file` | `hard_ttl` plus that condition | |
| CLI `--watch-pid PID` | Also `pid` | For a script that should let go when the script's shell exits (`--watch-pid $$`). |
| MCP `create_hold` with `detach: false` (the default) | `hard_ttl` + `pid` of the MCP server process | Cursor, Hermes, OpenClaw, or Grok Bot quitting kills the stdio server, which releases holds that server created. |
| MCP `detach: true` | `hard_ttl` plus the mode's own end | Outlives the MCP process. The skill allows this only when the user asked for a hold that survives the agent session. Still clamped to 12 hours. |
| Any client that passes `lease` | Also `heartbeat` | A hung agent loop releases even if its process is still up. |

Pid watch implementation: `DISPATCH_SOURCE_TYPE_PROC` with `NOTE_EXIT`, plus a start-time check on each timer tick. If `kill(pid, 0)` fails or the start time differs, the pid is dead. Watching pid `1` or a non-positive pid is a usage error. If the pid is already dead at create time, refuse with `pid_not_running`.

App watch: `NSWorkspace.shared.runningApplications` filtered by bundle id, plus `NSWorkspace.didTerminateApplicationNotification`. If the name is ambiguous or the app is not running at create time, refuse (`app_ambiguous`, `app_not_running`). Resolution order: treat a string containing a `.` that Launch Services knows as a bundle id; otherwise match `localizedName` case-insensitively against running apps.

### 3.3 Who releases a hold

| Event | Result |
| --- | --- |
| `hardExpiresAt` reached | `expired` |
| Heartbeat required and `lease.expiresAt` reached | `expired` |
| Watched pid exits or is reused | `released` |
| Watched app quits | `released` |
| File settles or disappears (after the grace in [§3.8](#38-while-a-file-is-still-changing)) | `released` |
| MCP process exits, hold was not detached | `released` |
| `awake off --id`, menu "release", or MCP `release_hold` | `released` |
| Daemon process dies | IOKit assertions die with it. See [§3.6](#36-when-the-daemon-or-the-app-dies). Holds are reconciled when it comes back. |

### 3.4 Several holds at once

Holds do not stack IOKit assertions. The daemon keeps **at most one** assertion per type and refcounts it from the set of holds.

```
needSystem  = any hold in state active or waiting
needDisplay = any such hold with display == true
```

- Empty → `IOPMAssertionRelease` for that type.
- Newly non-empty → create the assertion.
- Still non-empty and the owner list changed → `IOPMAssertionSetProperty` on `kIOPMAssertionDetailsKey`.
- Earliest timeout changed → set `TimeoutSeconds`, and if `pmset` shows the live timeout did not move, release and recreate. M0 tests which one powerd actually does.

A failed `IOPMAssertionCreate*` drops the request that needed it, returns exit code 5 / error `assertion_failed` with the IOKit return code, and does not claim the Mac is being held.

powerd releases a timed assertion itself when its timeout fires, then answers `kIOReturnBadArgument` to every call on that ID. Before touching a remembered assertion, and on every tick, the daemon checks it is still listed (`IOPMAssertionCopyProperties`) and forgets it if not, recreating it while holds still need it. `status` reports what powerd lists, not what the daemon remembers.

The menu bar:

- No holds: template icon in the idle state. First line: "Nothing is holding this Mac awake."
- One or more: active icon. Each row is `owner · creatorProcess`, the reason, and the end ("1h 12m", "until 18:00", "until Google Chrome quits", "until video.dmg stops changing", "until you turn it off").
- A footer count when there is more than one row ("3 holds").
- "Turn all off" sends the release-all op.
- The display assertion, when up, is a status line ("Display staying on"), not a separate hold.

Tooltip for a single hold: `cursor — running UI tests — 1h 12m`.

### 3.5 Restart

On daemon start, for each stored hold:

| Condition | Action |
| --- | --- |
| `hardExpiresAt` in the past | Drop |
| Heartbeat required and `lease.expiresAt` in the past | Drop. The client could not renew while we were down. |
| Pid liveness and the pid is dead or the start time mismatches | Drop |
| `until` already passed | Drop |
| App mode and the app is not running | Drop |
| File mode and the path is already quiet for the whole settle window | Drop |
| File mode and the path is missing | Keep as `waiting` and watch again |
| Interactive indefinite | Keep |
| Otherwise | Keep and recreate assertions |

A `--for 2h` hold with an hour left is restored. During the crash the Mac was allowed to sleep; after restart the remainder of the hold is honored.

### 3.6 When the daemon or the app dies

IOKit assertions are owned by the creating process. Apple's IOKit Power Management release notes:

> Assertions should be released with `IOPMAssertionRelease`. However, even if not properly released, assertions will be automatically released when the process exits, dies, or crashes. A crashed process will not prevent idle sleep indefinitely.

That is the behavior we want. `SIGKILL` on the daemon drops `PreventUserIdleSystemSleep` immediately. `pmset -g assertions` no longer lists that pid. LaunchAgent `KeepAlive` starts the daemon again and [§3.5](#35-restart) decides which holds return. The gap is a few seconds in the safe direction: the Mac may idle-sleep, it will not stay awake with no process left to explain why.

v1 does not call `pmset`. A global sleep switch would survive the crash and would have to be put back on purpose. That difference is why lid-closed mode stays out of this release ([§9](#9-possible-later-features)).

The menu bar app dying does nothing to assertions. It is a client. See [§4](#4-architecture).

### 3.7 Security

Local, same user, nothing else.

- Socket path: `~/Library/Application Support/awake/awake.sock`, mode `0600`. Unlink a stale socket at startup when its former peer is dead.
- On each connection, read the peer uid with `getpeereid` and the peer pid with `LOCAL_PEERPID`. Close the connection when the uid is not the daemon's uid.
- No TCP port, no Bonjour, no HTTP listener in v1.
- The threat model is "another process running as Will." Any such process can create a hold and can release a hold through the socket. We do not build accounts, tokens, or a permission to talk to awake. The defense is the user boundary macOS already has.
- The owner string is a label the client picks. A local process can pass `owner: will`. The menu therefore shows `creatorProcess` from `proc_pidpath` of the peer pid, which the client does not get to choose.
- MCP is stricter than the raw socket, as a guard against a confused agent, not against malware. `release_hold` has no `all` argument. It releases an id only when that hold's `creatorPid` is this MCP server's pid, or when the caller also passes the matching `owner`. `awake off --all` and the menu are the human paths.
- Reason text is rendered as plain text, truncated, never as HTML or a URL to open.
- `--while-file` paths are made absolute and `realpath`'d. Refuse empty paths, relative paths that do not resolve, pid `1`, and a path equal to `/` or the user's home directory.

### 3.8 While a file is still changing

"Still changing" means a recent write, not a growing size alone. Some downloaders preallocate the file, so size stays put while bytes change, and some update size without a timely mtime.

**A change** is any of:

1. `st_size` differs from the last sample.
2. `st_mtimespec` differs from the last sample.
3. A vnode event on the path: `NOTE_WRITE`, `NOTE_EXTEND`, `NOTE_ATTRIB`, `NOTE_RENAME`, `NOTE_DELETE`, `NOTE_LINK`, `NOTE_REVOKE` (`DISPATCH_SOURCE_TYPE_VNODE`).

The vnode source is the primary signal. A 2-second `stat` poll is the backup for network volumes that deliver vnode events poorly. Either one resets the settle timer.

**Done** when all of these are true:

- The path exists.
- No change has been observed for the settle window. Default **30 seconds**, minimum 5, maximum 600, set with `--settle`.
- A confirming `stat` at the end of the window matches the size and mtime captured at the start of the quiet window.

**Waiting.** If the path does not exist at create time, the hold is `waiting` and the system assertion **is** taken. The download may not have created the file yet. Watch the parent directory with FSEvents for that filename. The hard TTL still applies, so a file that never appears cannot hold the Mac past the ceiling.

**Partial-download names.** If the user points at `report.pdf` and the sibling `report.pdf.crdownload`, `.download`, `.part`, or `.opdownload` exists, watch the partial and the final name. Chrome, Safari, Firefox, and Opera use those suffixes. Done when the partial is gone, the final path exists, and the final path has been quiet for the settle window.

**Disappear.** If the path is deleted and no partial or final sibling exists, wait 10 seconds in case the writer is renaming, then release with reason `path_disappeared`. A cancelled download must not hold the machine overnight.

**Directories.** `--while-file` on a directory watches children up to depth 2, and refuses the directory when it contains more than 200 files or is `$HOME` or `/`. Point it at the download, or at the specific folder being written, not at `~/Downloads` as a whole. A whole-folder watch is a later flag if Will wants it.

**Unreadable.** `EPERM` or a TCC denial moves the hold to `degraded`, releases the assertion, and returns `file_unreadable`. We do not keep the Mac awake when we cannot see the file we were asked to watch. The first touch of `~/Downloads` may raise a Files and Folders prompt; that run waits for Will ([§10](#10-permission-prompts)). Tests use `$TMPDIR`.

---

## 4. Architecture

### 4.1 The two options

**(a) Shared core, daemon owns the assertions.** A Swift library holds the model, the merge rules, the lease math, and the file-settle state machine. A background process (LaunchAgent via `SMAppService`) is the only thing that calls IOKit. The menu bar app, `awake`, and `awake-mcp` speak a small socket protocol to it.

**(b) The menu bar app owns the state.** CLI and MCP talk to the app. Assertions live inside the app process.

A variant of (a) worth naming: **(a2)** one `LSUIElement` process that is both the daemon and the menu bar. Fewer processes, and "Quit" is easy to confuse with "drop every hold."

### 4.2 Recommendation

Use **(a)**: a headless daemon, with the app, CLI, and MCP as clients.

Reasons:

- Agents run when the menu bar app is quit. A hold that dies because nobody had the GUI open misses the reason this project exists.
- Quitting the GUI, or the GUI crashing, is then a different event from releasing assertions. `pmset -g assertions` stays put across an app quit. M2's done criteria include that check.
- The core and the daemon link AppKit only for `NSWorkspace` in the app-watch path. Unit tests of merge, lease, clamp, and settle run without a window server. The assertion integration tests spawn `awake serve` and read `pmset`.
- M0 can ship the CLI and a foreground `awake serve` before any login item exists, so we learn the protocol before we ask macOS to start us at login.
- One writer creates assertions. Clients cannot leak a second `PreventUserIdleSystemSleep` that the menu does not know about.

(b) is the Amphetamine shape, and it is a good shape for a utility a person launches. It is a poor shape for Hermes, OpenClaw, Cursor, and Grok Bot, which need `awake status` at 2am. Launching the GUI on demand from MCP ties every agent to a GUI session and makes app lifetime equal assertion lifetime.

(a2) is acceptable later if the socket ends up being more machinery than the product. It is not the v1 structure, because the headless test path and the "quit the menu" path both get harder.

### 4.3 When the app is not running

The daemon is `com.willcraig.awake.daemon`, a user-domain LaunchAgent:

- `RunAtLoad` true, `KeepAlive` true, `ThrottleInterval` 10
- `BundleProgram` is `Contents/MacOS/awake-daemon`, relative to the app bundle and resolved by `SMAppService`
- Registered with `SMAppService.agent(plistName:)`, plist embedded at `Awake.app/Contents/Library/LaunchAgents/`
- Limit load to the console user. It is not a LaunchDaemon and it is not root.

Then:

| Situation | Behavior |
| --- | --- |
| App quit, daemon up | Holds and assertions remain. CLI and MCP work. No menu icon until the app is open. |
| App never opened, `awake install` already approved | Same. The daemon starts at login. |
| Nothing installed yet (M0) | The human runs `awake serve` in a terminal. Clients connect to that process. No login item, no prompt. |
| Daemon not running, agent already installed | The client runs `launchctl kickstart gui/$UID/com.willcraig.awake.daemon` and retries the socket for a few seconds. On failure, exit 2 with `daemon_unavailable`. |
| First `awake install` or first app launch that calls `register()` | macOS raises the login-item / background-item prompt. That step waits for Will. CI never calls it. `SMAppService` status `requiresApproval` is a normal, visible state in `awake status`. |

Default: opening the app at login is a separate switch, **on** after a GUI install and **off** after a headless `awake install`. When the app bundle is present and `showMenuBarWhenActive` is true (default true), the daemon opens the menu bar app as the first hold becomes active, so a human can see who is holding the machine. That is `NSWorkspace.openApplication` of our own bundle, not Accessibility, not AppleEvents to other apps. CLI-only installs skip it.

### 4.4 Process layout

```
menu bar app ──┐
awake CLI ─────┼── Unix socket, one JSON object per line ──▶ awake-daemon ──▶ IOKit / powerd
awake-mcp ─────┘                                                              ▲
                                                                              │
                                                         state.json ──────────┘
```

Internal ops: `create`, `release`, `heartbeat`, `status`. Bodies are the JSON in [§5.4](#54-json-schema). Protocol `version` is `1`. Unknown `version` or unknown `op` is an error, not a best effort.

The socket is the only IPC in v1. XPC with a same-team code-signing requirement is a possible later tightening. It does not change the threat model much, because the caller we cannot exclude is another process of the same user.

### 4.5 Intended modules

Created in later milestones, not in this change:

| Module | Responsibility |
| --- | --- |
| `AwakeCore` | Hold model, duration and `until` parsing, clamp, merge, lease decisions, settle state machine, state-file codec. No IOKit, no socket, no AppKit. |
| `AwakeAssertions` | The thin IOKit wrapper. Create, update details, release. Called only from the daemon. |
| `AwakeDaemon` | Socket server, peer credentials, timer, pid and file watchers, persistence, assertion diff. |
| `AwakeCLI` | Argument parsing and a socket client. |
| `AwakeMCP` | stdio MCP server. Socket client. No assertions of its own. |
| `AwakeApp` | `MenuBarExtra`. Socket client. |

`AwakeCore` is the unit-test surface. The daemon is the integration-test surface.

---

## 5. CLI

Binary name: `awake`. Human-readable stdout by default. `--json` switches stdout to the schema below. Diagnostics go to stderr either way.

### 5.1 Commands

```
awake on --reason <text> <mode> [options]
awake off [--id <uuid> | --owner <name> | --all]
awake status [--json]
awake heartbeat --id <uuid>
awake serve
awake install
awake uninstall
```

`awake serve` is the foreground daemon for M0 and for tests. `install` / `uninstall` register or remove the LaunchAgent. They are Will-present commands ([§10](#10-permission-prompts)).

Global options: `--json`, `--socket <path>`, `-h`.

### 5.2 `awake on`

`--reason` is required. Exactly one mode is required.

| Flag | Meaning |
| --- | --- |
| `--indefinite` | No mode end besides release. CLI path still clamps to 12 hours. |
| `--for <duration>` | `2h`, `90m`, `1h30m`, `45s`. At least one unit. Bare numbers are a usage error, so `2` cannot mean either seconds or hours. `0s` is a usage error. |
| `--until <when>` | `HH:MM` or `HH:MM:SS` in the Mac's local zone, or an ISO-8601 datetime. A clock time that is not strictly in the future rolls to the next day and sets `rolledToNextDay: true`. An ISO-8601 time in the past is a usage error and does not roll. |
| `--while-pid <pid>` | That process. |
| `--while-app <bundle-id-or-name>` | That app. Bundle id is the unambiguous form. |
| `--while-file <path>` | That file or small directory. |
| `--settle <duration>` | File mode. Default `30s`. |
| `--display` / `--no-display` | Default is no display assertion. |
| `--owner <name>` | Default `$AWAKE_OWNER`, else `cli`. |
| `--hard-max <duration>` | Asked ceiling, still subject to the 12-hour clamp. |
| `--lease <duration>` | Opt into heartbeat. |
| `--watch-pid <pid>` | Also release when this pid exits. |

Examples:

```
awake on --for 2h --reason "rendering"
awake on --until 18:00 --reason "waiting for the build" --display
awake on --while-pid 4242 --reason "ffmpeg"
awake on --while-app com.google.Chrome --reason "download in Chrome"
awake on --while-file ~/Downloads/video.dmg --settle 30s --reason "dmg download"
awake status --json
awake off
awake off --id 6c1e0c3e-9b24-4e0a-9a1a-0b1c2d3e4f50
awake off --all
```

`awake off` with no selector releases holds whose `owner` equals the default owner (`$AWAKE_OWNER` or `cli`). It does not touch `cursor` or `hermes`. `awake off --id` releases that hold. `awake off --all` releases every hold; the menu's "Turn all off" uses it. `awake off --id` for an unknown id exits 3. `awake off` that matches nothing exits 0 and returns `released: []`.

### 5.3 Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Success |
| 1 | Usage |
| 2 | `daemon_unavailable` |
| 3 | `hold_not_found` |
| 4 | `policy_refused` (empty reason, bad path, app not running, pid not running, cap of zero) |
| 5 | `assertion_failed` |

### 5.4 JSON schema

`version` is `1` on every document. Times are ISO-8601 with a numeric offset.

Create (`awake on --json`):

```json
{
  "ok": true,
  "version": 1,
  "hold": {},
  "warnings": []
}
```

`hold` fields are the object in [§3.1](#31-data-model). `mode` is one of:

```json
{ "type": "indefinite" }
{ "type": "duration", "seconds": 7200, "until": "2026-11-04T16:22:00-05:00" }
{ "type": "until", "until": "2026-11-04T18:00:00-05:00", "rolledToNextDay": false }
{ "type": "while_pid", "pid": 4242, "pidAlive": true, "processStart": "1730740000.120000" }
{ "type": "while_app", "bundleId": "com.google.Chrome", "appName": "Google Chrome", "running": true }
{ "type": "while_file", "path": "/Users/will/Downloads/video.dmg", "settleSeconds": 30, "phase": "watching", "lastChangeAt": null }
```

`while_file.phase` is `waiting`, `watching`, or `settling`.

Status (`awake status --json`):

```json
{
  "ok": true,
  "version": 1,
  "daemon": {
    "pid": 1200,
    "version": "0.0.0",
    "startedAt": "2026-11-04T14:00:00-05:00",
    "socketPath": "/Users/will/Library/Application Support/awake/awake.sock",
    "launchAgent": "not_registered"
  },
  "assertions": {
    "preventUserIdleSystemSleep": { "active": true, "id": 12345 },
    "preventUserIdleDisplaySleep": { "active": false, "id": null }
  },
  "effective": {
    "keepingSystemAwake": true,
    "keepingDisplayAwake": false,
    "holdCount": 1,
    "earliestHardExpiry": "2026-11-04T16:22:00-05:00"
  },
  "holds": []
}
```

`launchAgent` is `not_registered`, `requires_approval`, `enabled`, or `not_found`, mapped from `SMAppService.Status`.

Release:

```json
{ "ok": true, "version": 1, "released": ["6c1e0c3e-9b24-4e0a-9a1a-0b1c2d3e4f50"] }
```

Error:

```json
{
  "ok": false,
  "version": 1,
  "error": { "code": "policy_refused", "message": "reason is empty" }
}
```

Error `code` values: `usage`, `daemon_unavailable`, `hold_not_found`, `policy_refused`, `assertion_failed`, `owner_mismatch`, `file_unreadable`, `app_not_running`, `app_ambiguous`, `pid_not_running`.

---

## 6. MCP server

### 6.1 Transport

**stdio only.** The server is a subprocess of the agent client. It reads and writes newline-delimited JSON-RPC on stdin and stdout, which is what `StdioTransport` in [modelcontextprotocol/swift-sdk](https://github.com/modelcontextprotocol/swift-sdk) implements. Logs go to stderr. A `print` to stdout is a protocol bug.

No local HTTP server in v1. stdio is the transport Cursor, and the usual MCP configs for other agents, already spawn. There is no port and no bearer token. The process exits when the client exits, and that exit is the default liveness signal for holds created with `detach: false`.

HTTP, if it ever exists, binds `127.0.0.1` only and requires a token from a `0600` file. It is not a milestone.

### 6.2 SDK

Depend on `https://github.com/modelcontextprotocol/swift-sdk`, product `MCP`. Public writeups around October 2026 were on the 0.12.x line and protocol version `2025-11-25`. Pin the exact version when M3 starts, and keep SDK types inside `AwakeMCP` so a breaking SDK release does not leak into `AwakeCore`.

Swift tools version 6.0 or newer, macOS deployment target 14.0 (the SDK supports 13; we pick 14 for `MenuBarExtra`).

### 6.3 Tools

Four tools. Names are stable; the skill and the tests use these strings.

#### `create_hold`

Hold this Mac awake. Release it with `release_hold` when the work is done. The daemon's default hard max is 2 hours. Anything above 12 hours is clamped.

| Input | Required | Notes |
| --- | --- | --- |
| `owner` | yes | string |
| `reason` | yes | string |
| `mode` | yes | `indefinite`, `duration`, `until`, `while_pid`, `while_app`, `while_file` |
| `duration` | when `mode=duration` | `2h`, `90m`, `1h30m`, `45s` |
| `until` | when `mode=until` | `HH:MM` or ISO-8601 |
| `pid` | when `mode=while_pid` | integer |
| `app` | when `mode=while_app` | bundle id or app name |
| `path` | when `mode=while_file` | absolute, or `~` |
| `settle` | no | default `30s` |
| `display` | no | default false |
| `hard_max` | no | duration, clamped |
| `lease` | no | duration; turns on heartbeat |
| `detach` | no | default false |

Output: the create document from [§5.4](#54-json-schema).

#### `release_hold`

| Input | Required | Notes |
| --- | --- | --- |
| `id` | one of `id`, `owner` | UUID |
| `owner` | one of `id`, `owner` | When both are set, the hold's owner must match or the error is `owner_mismatch`. |

There is no `all` input. Releasing every hold is a human action.

A call with `id` succeeds when this MCP process's pid is the hold's `creatorPid`, or when `owner` matches the hold. Otherwise `owner_mismatch`.

Output: `{ "ok": true, "version": 1, "released": ["..."] }`.

#### `renew_hold`

| Input | Required |
| --- | --- |
| `id` | yes |

Refreshes the heartbeat lease. If the hold does not require a lease, the call succeeds and returns the hold unchanged.

Output: `{ "ok": true, "version": 1, "hold": { } }`.

#### `get_status`

No inputs. Output: the status document from [§5.4](#54-json-schema).

Tool errors use MCP `isError: true` and the same `error.code` strings as the CLI, so an agent can branch on `policy_refused` or `daemon_unavailable` without parsing prose.

### 6.4 Install

The binary ships at `Awake.app/Contents/MacOS/awake-mcp`. It talks to the user-domain socket. If the daemon is not running and a LaunchAgent is already approved, it kickstarts it. If nothing is installed, the tool error tells the agent to ask Will to run `awake serve` or open Awake. The MCP server does not call `SMAppService.register()`.

Cursor, user-level `~/.cursor/mcp.json` (or a project `.cursor/mcp.json` if a repo wants it):

```json
{
  "mcpServers": {
    "awake": {
      "command": "/Applications/Awake.app/Contents/MacOS/awake-mcp"
    }
  }
}
```

Hermes Agent, OpenClaw, and Grok Bot get the same command string in whatever stdio-server map they use. There is no auth env var and no URL. After a Homebrew install exists, `command` can be `awake-mcp` on `PATH`. Publishing that formula is a Will decision ([§8](#8-packaging-and-signing)).

---

## 7. Skill draft

Ship this text at `skills/awake/SKILL.md` in M3. It is a draft until the tools exist; the tool names below match [§6.3](#63-tools).

```markdown
---
name: awake
description: Hold a Mac awake for a bounded reason, then release the hold. Use when a task on this Mac must finish even if the user walks away (a long build, a download, a UI test, a render). Do not use it for ordinary short commands, and do not leave a hold behind.
---

# awake

awake keeps this Mac from idle-sleeping. Each request is a named hold: an owner, a reason, and a time limit. The menu bar shows the owner and the reason. You release the hold when the work is done. The daemon also releases it if your process exits, if the hard limit hits, or if you asked for a heartbeat and stopped renewing.

## When to take a hold

Take a hold only when the machine sleeping would lose real work:

- A build, test run, render, download, or transfer that can run longer than the user's sleep timer.
- A UI or simulator session that must stay up while you drive it.
- The user explicitly asked you to keep the Mac awake.

Do not take a hold for a command that should finish in a minute or two. Do not take one "just in case." If `get_status` already shows a hold whose reason covers your task, do not add another.

## How to take one

Call `create_hold`.

- `owner`: your agent name (`cursor`, `hermes`, `openclaw`, `grok-bot`).
- `reason`: one short sentence a human can read in the menu bar. Say what is running. "running UI tests", "waiting on video.dmg". No secrets, no tokens, no full logs.
- `mode`: pick the tightest end.
  - `duration` with `duration: "30m"` or `"2h"` when you know the budget.
  - `until` with a clock time when the user named one ("until 18:00").
  - `while_pid` or `while_app` when a specific process is the work.
  - `while_file` when a download or render output is still being written. Default settle time is 30 seconds of quiet.
- `display`: leave false. Set true only when a person must see the screen (a demo, a UI test you are watching). A dark display is fine while a build runs.
- `detach`: leave false. The hold dies when your MCP server exits, which is what should happen when the session ends.
- `hard_max`: set it when you know the work is shorter than the 2-hour default. The daemon will not keep a non-interactive hold past 12 hours.

If the tool returns `clamped: true`, tell the user the hold is shorter than what was asked. If it returns `daemon_unavailable`, ask the user to start awake. Do not retry in a loop.

## How long

Prefer the shortest hold that covers the work.

- Under 30 minutes for a build or a test pass you are actively watching.
- Up to 2 hours for a long job you will check on.
- Past 2 hours only when the user was explicit, and still under the 12-hour ceiling.
- `indefinite` is for the human at the menu bar. Do not use it.

A duration is `30s`, `15m`, `2h`, or `1h30m`. Always include the unit.

## While the hold is live

If you passed `lease`, call `renew_hold` before `lease.expiresAt`. If you did not pass `lease`, you do not need to renew; you do need to release.

Check `get_status` before assuming you are the only holder. Leave other owners' holds alone.

## Always release

When the build finishes, the download settles, the test run ends, or you are about to stop:

1. Call `release_hold` with the `id` you created and your `owner`.
2. Call it again on failure, cancellation, and timeout. Releasing an already-released id is fine; leaving a live one is not.
3. Do not release holds whose owner is not you. There is no "release all" tool. The person at the Mac has that button on purpose.

`detach: true` is rare. Use it only after the user asks for a hold that keeps going after your session, and say when it will end.

## What you cannot do

- Closing the lid can still sleep the Mac. v1 has no lid-closed mode. Do not shell out to `pmset` or `caffeinate -s` to invent one.
- You cannot override low battery, the Apple menu Sleep command, or a thermal emergency.
- You are a process running as the user. So is every other local process. Do not put secrets in `reason`.
```

---

## 8. Packaging and signing

Direct distribution. Not the Mac App Store.

| Item | Plan |
| --- | --- |
| Bundle id | `com.willcraig.awake` |
| Min OS | macOS 14. Open question if Ventura matters. |
| Certificate | Developer ID Application, on Will's team. |
| Runtime | Hardened runtime, which notarization requires. |
| Notarization | `notarytool` submit, then staple the ticket. |
| Sandbox | Off. The entitlement `com.apple.security.app-sandbox` is absent. |
| Login item | `SMAppService.agent` for the daemon. The menu bar app is a second, optional login item. |
| Layout | `Awake.app/Contents/MacOS/awake-daemon`, `awake`, `awake-mcp`, and `AwakeMenuBar`. The bundle display name stays Awake (`CFBundleName` / `CFBundleDisplayName`). Plist at `Contents/Library/LaunchAgents/com.willcraig.awake.daemon.plist`. |
| CLI on PATH | Symlinks from the app bundle. A cask `binary` stanza can do this later. |
| Homebrew | A cask can be drafted in-repo at M4. It is not published to a public tap, and no bottle is built on GitHub infrastructure, unless Will says so. A public tap would publish a private repo. |
| Install location | `/Applications/Awake.app` for daily use. `SMAppService` follows the bundle if it is moved; dev builds from a `swift build` directory are for `awake serve`, not for the login item. |

### Why it is not sandboxed

Amphetamine ships in the App Store, sandboxed, because a person clicks its triggers. awake's clients are agents and a CLI.

- `--while-pid` and `--while-file` name arbitrary pids and paths. App Sandbox would allow those only through security-scoped bookmarks a person produces. An agent cannot click that panel for every path.
- `proc_pidinfo` and a proc dispatch source on other processes of this user sit outside the sandbox's file and network model.
- The CLI and MCP binary are separate executables, often symlinked onto `PATH` and launched from any directory. Sharing an app-group container with a sandboxed app means every client is sandboxed too, which breaks that launch style.
- Distribution is Developer ID plus notarization, so the sandbox is not required for delivery.

Hardened runtime stays on. We do not need the JIT entitlement, unsigned-memory entitlement, or a disabled-library-validation exception unless a dependency forces it. M4 checks `codesign -d --entitlements` and expects no sandbox entitlement and no surprise exceptions.

`awake install` from a headless checkout and the app's first-run `register()` are the two places the login-item prompt can appear. Both wait for Will. The plist can live in the tree before that; calling `register()` is the prompt.

---

## 9. Possible later features

**Decided (Will, 2026-11-04):** lid-closed mode is out of v1. No CLI flag, no MCP field, no menu control, no hold field, and no `pmset` writes in M0–M4.

### 9.1 Lid closed, via `pmset disablesleep`

An optional later feature, not a milestone. It would be a root-level switch, separate from named holds and from IOKit assertions.

Apple's supported closed-display mode already keeps a MacBook awake with the lid shut **while an external display is in use**, with a keyboard and mouse or trackpad, and with power from an adapter or from the display. Current guides: [MacBook Air](https://support.apple.com/guide/macbook-air/connect-an-external-display-apd8cdd74f57/mac), [MacBook Pro](https://support.apple.com/guide/macbook-pro/connect-an-external-display-apd8cdd74f57/mac). M3 dual-display requirements add power via USB-C or a power adapter ([Use dual monitors, M3](https://support.apple.com/en-us/117373), July 30, 2024). On Apple silicon the display, mouse, and keyboard have to be allowed to connect first ([Allow accessories to connect](https://support.apple.com/en-us/102282), April 30, 2026). The 2017 article HT201834 listed an AC adapter, an external keyboard and pointing device, and an external display. That setup does not need awake.

IOKit cannot cover the case with no external display. The power-management release notes say:

> Neither this API nor any other API allow an application to prevent forced system sleep (e.g. lid close sleep, Apple Menu sleep, thermal emergency sleep, or low battery sleep).

`PreventUserIdleSystemSleep` and `PreventUserIdleDisplaySleep` repeat that limit in the current header. `PreventSystemSleep`, the string `caffeinate -s` sends, is deprecated in that header and the man page limits it to AC power. Neither document describes it as a lid override. There is no documented Intel-only assertion that behaves differently. Amphetamine's notes say Apple-silicon power-source changes break their closed-display workaround unless a privileged helper is installed.

The mechanism that workaround actually uses is `pmset disablesleep`. `man pmset` requires root to change settings. The documented list includes `sleep`, `displaysleep`, and `lidwake` (`lidwake` is wake-on-open). `disablesleep` is **not** in that man page. Amphetamine's Power Protect install is a sudoers rule for `pmset -a disablesleep 1` and `pmset -a disablesleep 0`, because the project says Apple provides no other way and will not let the App Store app install the helper. [x74353/Amphetamine](https://github.com/x74353/Amphetamine). Third-party writeups treat `SleepDisabled` as surviving reboot until something sets it back to `0`, and as blocking lid-close sleep on battery and on AC. Kill the process that set it, and the flag stays. That is the opposite of an IOKit assertion ([§3.6](#36-when-the-daemon-or-the-app-dies)).

If this is ever built, it has to meet all of these:

- **Root or a privileged helper.** A user-level daemon cannot flip the setting. The helper's only job is `pmset -a disablesleep 1` and `pmset -a disablesleep 0`. An admin password or a one-time `SMAppService` daemon approval is required. That prompt waits for Will.
- **Thermal risk.** Sleep disabled, lid shut, in a bag or on soft bedding, traps heat. Fans and the keyboard deck are part of cooling. Thermal-emergency sleep is a last resort in Apple's release notes, not a promise the machine sleeps before it throttles or shuts down. Any experiment is at a desk, on AC power, lid open first, never in a bag.
- **The global setting has to be restored on crash.** The daemon heartbeats the helper. Missed heartbeats clear the flag. Every launch of awake checks `pmset -g` and clears a stale `SleepDisabled` that this Mac's helper left behind. A kernel panic can still leave the flag set, because the setting is global and has no process owner. Status and the menu must say so until a person clears it. Plugging or unplugging power has also broken Amphetamine's session on Apple silicon, which is why their helper exists.

v1 does not schedule that helper, does not add the flag to the protocol, and does not verify lid behavior on Will's hardware. The skip does not depend on a private test. It depends on the assertion documentation above.

---

## 10. Permission prompts

| Prompt | Cause | v1 |
| --- | --- | --- |
| Login Items / Background Items | `SMAppService.agent.register()` from `awake install` or the app's first run | Will-present. CI never registers. Status `requiresApproval` is shown in `awake status`. |
| Notifications | `UNUserNotificationCenter` authorization | Not requested. The menu bar is the UI. |
| Files and Folders (Desktop, Documents, Downloads, removable volumes) | The daemon's bundle id first reads a protected folder for `--while-file` | Possible. Tests use `$TMPDIR`. A Downloads watch waits for Will. On denial the hold is `degraded` and the assertion comes down. |
| Full Disk Access | Reading another app's protected data | Not requested. Those paths fail and we report `file_unreadable`. |
| Accessibility | Driving other apps' UI | Not used. |
| Automation (AppleEvents) | Scripting other apps | Not used. We do not send events to Chrome to detect a download; we watch the file. |
| Local Network | Non-loopback bind or Bonjour | Not used. The socket is a filesystem path. |
| Screen Recording, Input Monitoring, Camera, Microphone, Bluetooth | | Not used. |
| App Management | Updating other people's apps | Not used. |
| Admin password | Not used in v1. A later lid-closed helper would need root. See [§9](#9-possible-later-features). |
| USB accessory allow (Apple silicon) | A new dock or display | An OS prompt when Will plugs the device in. awake does not cause it. [support article](https://support.apple.com/en-us/102282). |

`pmset -g assertions` does not prompt. `NSWorkspace.runningApplications` does not prompt. `proc_pidinfo` on another same-user process has no TCC category of its own; if it fails, that hold degrades.

---

## 11. Testing

CI runs on GitHub-hosted `ubuntu-latest` and `macos-latest`. See `.github/workflows/ci.yml`. The macOS job also builds an unsigned `Awake.app` and smoke-tests `awake`, `awake-daemon`, `awake mcp`, and `awake-mcp` against a private socket. Holds are capped at 45 seconds. The script releases them and kills those processes on the way out, including when a command fails, then checks `pmset -g assertions`. It does not call `awake install`. Launching `AwakeMenuBar` only checks that the process stays up without a sleep assertion; it does not click the status item. Release signing runs on a GitHub-hosted Mac (`release.yml`, `macos-15`) with a temporary keychain, and that workflow is not triggered by `pull_request`.

### 11.1 Unit tests

Swift Testing, against `AwakeCore`, with a fake clock and a fake process table. No IOKit and no socket.

- Duration grammar accepts `2h`, `1h30m`, `45s` and rejects `2`, `0s`, and empty.
- `--until 18:00` rolls to tomorrow when that time has passed, and an ISO-8601 past time does not roll.
- Clamp: a 48-hour request becomes 12 hours and `clamped: true`. A 30-minute request stays 30 minutes.
- Merge: zero holds, one system hold, one display hold, display hold released while a system hold remains.
- Heartbeat miss releases; a renew moves `expiresAt` and never moves `hardExpiresAt`.
- Pid reuse (same pid, different start time) releases.
- Settle state machine: scripted size, mtime, and vnode events; done only after a quiet window plus a matching confirm stat; delete-then-rename within 10 seconds does not finish; delete with no sibling does.
- Restart reconciliation table from [§3.5](#35-restart).
- MCP release rule: other owner's id is `owner_mismatch`; own creator pid is allowed. Tested as a pure function of the hold and the caller identity.

### 11.2 Integration tests on the Mac runner

Each test sets `AWAKE_STATE_DIR` and `AWAKE_SOCKET` to a temp directory. Tests do not read or write `~/Library/Application Support/awake`. They spawn `awake serve` as a child and kill it in teardown.

How to see assertions:

```
pmset -g assertions
```

Under "Assertion status system-wide", the counters for `PreventUserIdleSystemSleep` and `PreventUserIdleDisplaySleep`. Under "Listed by owning process", a block for the serve pid whose command contains `awake`, with type `PreventUserIdleSystemSleep` or `PreventUserIdleDisplaySleep`, and Details containing `awake` and the reason. Parse those English identifiers; they are API strings, not localized sentences.

Also:

```
pmset -g
```

`SleepDisabled` must be `0` before and after the suite. A test that finds it set fails immediately and does not try to clear it.

Cases:

| Case | Expect |
| --- | --- |
| `awake on --for 2m --reason m0` | That pid holds `PreventUserIdleSystemSleep`. After `awake off` or expiry, it does not. |
| `--display` | Both `PreventUserIdleDisplaySleep` and `PreventUserIdleSystemSleep`. |
| Two holds, only one with `--display`; release the display hold | Display assertion gone, system assertion still listed. |
| `kill -9` the serve pid | That pid is absent from `pmset -g assertions`. Restart reconciles per [§3.5](#35-restart). |
| `--while-pid` of `sleep 60`, then kill the sleep | Hold is gone within a second. |
| `--while-file` in `$TMPDIR`, append, pause, stay quiet past settle | Held while bytes are written; released after settle. |
| `--hard-max` of `48h` | `clamped: true`, expiry within 12 hours. |
| Socket mode | `0600`. |

The suite never calls `SMAppService.register()`, never sets `disablesleep`, and never watches `~/Downloads`.

### 11.3 Will present

- Run `awake install` once, approve the background item, log out and back in, confirm the daemon is up with the menu app quit.
- Look at the menu bar and accept the icon and the wording.
- First `--while-file` against `~/Downloads`, in case Files and Folders prompts.

---

## 12. Milestones

Each milestone is done only when its checks pass on GitHub-hosted CI. Permission prompts are a separate checkpoint, not something the agent triggers to "finish" the milestone.

### M0 — Core and CLI

Foreground `awake serve`. No login item, no menu bar, no MCP.

Done when:

- Unit tests in [§11.1](#111-unit-tests) pass.
- `awake on --for 2m --reason "m0" --json`, `--until`, `--while-pid`, `--while-file` (under `$TMPDIR`), and `--display` behave as in [§11.2](#112-integration-tests-on-the-mac-runner).
- `awake status --json` matches [§5.4](#54-json-schema).
- `awake off` removes the assertion.
- `SleepDisabled` is `0`.
- No `SMAppService.register()` call exists on this path, or it is behind `awake install` and tests do not invoke it.

### M1 — Daemon

Done when:

- The LaunchAgent plist and `awake install` / `awake uninstall` exist.
- Kill and restart of `awake serve` reconciles state as in [§3.5](#35-restart).
- Socket is `0600` and a different-uid peer is rejected (unit-tested with a fake peer credential if the runner cannot switch users).
- A heartbeat hold expires while its watched pid is still alive, if `lease` was set.
- The 12-hour ceiling is enforced.
- **Will-present checkpoint:** `awake install`, approve the background item, confirm it comes back at login with the menu app not running.

### M2 — Menu bar

Done when:

- `MenuBarExtra` lists owner, creator process, reason, and end condition for each hold.
- "Turn all off" releases every hold and the assertions follow.
- A person can start an interactive indefinite hold and a timed hold. Display is the only toggle on that form, default off.
- Quitting the menu app leaves `pmset` assertions in place while the daemon is up.
- `LSUIElement` is set, so there is no Dock icon.
- **Will-present checkpoint:** Will looks at the menu on his machine.

### M3 — MCP and skill

Done when:

- `awake-mcp` exposes `create_hold`, `release_hold`, `renew_hold`, and `get_status` over stdio.
- A test launches the binary, completes MCP `initialize`, calls the tools, and sees the daemon's assertions change.
- `release_hold` has no all-flag and returns `owner_mismatch` for another owner's hold.
- Killing the MCP process releases holds created with `detach: false`.
- `skills/awake/SKILL.md` is the draft in [§7](#7-skill-draft), updated only if a tool name changed.
- The README has the Cursor `mcp.json` snippet.
- The MCP server does not call `register()` and does not read `~/Downloads` in tests.

### M4 — Packaging

Done when:

- The `.app` is Developer ID signed, hardened runtime, notarized, and stapled, using Will's credentials.
- `awake`, `awake-mcp`, and `awake-daemon` are inside the bundle and run from there.
- `codesign -d --entitlements` shows no app-sandbox entitlement.
- A cask file may exist in the repo. It is not pushed to a public tap.
- The repo is still private. That sentence is historical milestone text. Visibility is pending the distribution decision in [#15](https://github.com/WillCraig/awake/issues/15); this line does not decide it.
- Install notes mention the login-item prompt.

---

## 13. Intended tree

Not created by this change.

```
Package.swift
Sources/AwakeCore/
Sources/AwakeAssertions/
Sources/AwakeDaemon/
Sources/AwakeCLI/
Sources/AwakeMCP/
App/Awake/                          # menu bar
App/Awake/Library/LaunchAgents/com.willcraig.awake.daemon.plist
skills/awake/SKILL.md
packaging/awake.rb                  # cask draft, M4, not published
docs/PLAN.md
```

---

## 14. Open questions

**Decided:** Lid-closed mode is out of v1 (Will, 2026-11-04). It is not a flag, a tool input, or a menu control. Notes on a later root-level `pmset disablesleep` helper are in [§9](#9-possible-later-features).

1. **Name.** Keep awake and `com.willcraig.awake`, or rename before M0 freezes the bundle id and the socket directory?
2. **pome.** This environment could not read WillCraig/pome (GitHub 404). Are there conventions to copy: Swift tools version, test layout, bundle-id prefix, logging, commit style beyond the author email?
3. **Interactive indefinite.** No hard cap, with a menu warning after 12 hours, is the proposal. Should a menu-bar "until I turn it off" hold also die at 12 hours unless extended?
4. **Ceilings.** Default 2 hours and a 12-hour clamp for agents. Too short for overnight renders, or too long for a forgotten agent?
5. **Menu auto-open.** Open the menu bar app when the first hold appears, so a human sees the reason without having launched the app?
6. **macOS 14.** Is dropping Ventura acceptable?
7. **`awake off` with no flags.** Proposal: release only the default owner's holds. Should a bare `awake off` be a usage error so a script must pass `--id` or `--all`?
8. **Owner names.** Free string, or a short list (`will`, `cursor`, `hermes`, `openclaw`, `grok-bot`) so the menu stays predictable?
9. **Runner.** CI is GitHub-hosted. Release signing runs on a GitHub-hosted Mac and is not triggered by `pull_request`. Menu checks stay a manual session on Will's laptop.
10. **M4 timing.** Are signing and notarization in the first implementation pass, or only after M0–M3 are useful on Will's machine?
11. **Icon and copy.** Any preference over a template menu-bar symbol and the wording "Nothing is holding this Mac awake"?

---

## 15. Sources

- IOKit assertion types, name length, level, and timeout keys: [IOPMLib.h](https://github.com/apple-oss-distributions/IOKitUser/blob/main/pwr_mgt.subproj/IOPMLib.h) in apple-oss-distributions/IOKitUser.
- Older `IOPMAssertionCreateWithName` wrapper leaving the level unused: [IOPMAssertions.c](https://github.com/opensource-apple/IOKitUser/blob/master/pwr_mgt.subproj/IOPMAssertions.c) (`opensource-apple`, not the current distribution tree).
- Assertions die with the process, and no API prevents lid-close, Apple-menu, thermal, or low-battery sleep: [IOKit Power Management Release Notes](https://developer.apple.com/library/archive/releasenotes/Darwin/RN-IOKitPowerManagment/index.html).
- `caffeinate` flags and types: [caffeinate.c](https://github.com/apple-oss-distributions/PowerManagement/blob/main/caffeinate/caffeinate.c) and [caffeinate.8](https://github.com/apple-oss-distributions/PowerManagement/blob/main/caffeinate/caffeinate.8). `-i` / default is `PreventUserIdleSystemSleep`, `-d` is `PreventUserIdleDisplaySleep`, `-m` is `PreventDiskIdle`, `-s` is `PreventSystemSleep` and "valid only when system is running on AC power."
- `pmset` must be root to change settings; `disablesleep` is not in the documented settings list: [pmset.1](https://github.com/apple-oss-distributions/PowerManagement/blob/main/pmset/pmset.1).
- Closed-display mode: [MacBook Air external display](https://support.apple.com/guide/macbook-air/connect-an-external-display-apd8cdd74f57/mac), [MacBook Pro external display](https://support.apple.com/guide/macbook-pro/connect-an-external-display-apd8cdd74f57/mac), [M3 dual monitors](https://support.apple.com/en-us/117373) (July 30, 2024), [Allow USB and other accessories](https://support.apple.com/en-us/102282) (April 30, 2026). Older requirements list: HT201834 (June 6, 2017).
- Amphetamine's Apple-silicon closed-display helper running `pmset -a disablesleep 1` and `0`: [x74353/Amphetamine](https://github.com/x74353/Amphetamine).
- MCP stdio in Swift: [modelcontextprotocol/swift-sdk](https://github.com/modelcontextprotocol/swift-sdk) (`StdioTransport`, macOS 13+, Swift 6).
