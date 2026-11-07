# awake

Agent-first keep-awake for macOS. A person or an agent takes a named hold. A foreground `awake serve` process turns the live holds into one IOKit assertion per type, and `awake off` lets go.

The design is [docs/PLAN.md](docs/PLAN.md). M0 is the core library and `awake serve`. M1 adds the LaunchAgent plist and `awake install` / `awake uninstall`. The menu bar (M2) and the MCP server (M3) are later. Lid-closed mode is out of v1. Nothing here writes `pmset` settings. `awake install` is the only command that can register a login item, and tests do not run it.

The repo stays private. CI, when a runner is attached, is `.github/workflows/ci.yml` with `runs-on: self-hosted` only.

## Homebrew

The cask source is [packaging/homebrew/Casks/awake.rb](packaging/homebrew/Casks/awake.rb). It is not on a public tap. `WillCraig/homebrew-tap` is private. Until that tap and this repo are public, `brew install` needs `HOMEBREW_GITHUB_API_TOKEN` with access to both. The release workflow bumps the tap only when the `HOMEBREW_TAP_TOKEN` secret is set, and skips that step when it is missing.

## Package

One SwiftPM package:

| Target | Role |
| --- | --- |
| `AwakeCore` | Holds, duration and `until` parsing, the 12-hour clamp, merge rules, leases, the file-settle machine, restart decisions, the state file. No IOKit. |
| `AwakeAssertions` | `PowerAssertionBackend`. IOKit on macOS, an in-memory backend where IOKit is absent. |
| `AwakeDaemon` | Unix socket, peer credentials, the foreground server. |
| `awake` | The CLI. |
| `awake-mcp` | stdio MCP server. It does not register a LaunchAgent. |

`~/Library/Application Support/awake/` holds `state.json` (mode `0600`) and `awake.sock` (mode `0600`). Override them with `AWAKE_STATE_DIR` and `AWAKE_SOCKET` so tests never touch that folder. The owner label defaults to `AWAKE_OWNER`, then `cli`.

On Linux the same binary runs against the in-memory assertion backend, so `swift build` and `swift test` do not need a Mac. The IOKit and AppKit sources are behind `#if canImport(IOKit)` and `#if os(macOS)`.

## Usage

```bash
swift build
```

Terminal A:

```bash
swift run awake serve
```

Terminal B:

```bash
swift run awake on --for 2h --reason "rendering"
swift run awake on --until 18:00 --reason "waiting for the build" --display
swift run awake status
swift run awake status --json
swift run awake off
swift run awake off --all
```

`--for` takes `2h`, `90m`, `1h30m`, or `45s`. A bare number is a usage error. `--until` is a local `HH:MM` (a time already passed rolls to the next day) or an ISO-8601 datetime (a past instant is an error and does not roll). `--display` also keeps the panel from idle-dimming. Non-interactive holds default to 2 hours and never run past 12.

Also accepted, matching the plan: `--indefinite`, `--while-pid`, `--while-app`, `--while-file`, `--settle`, `--owner`, `--hard-max`, `--lease`, `--watch-pid`, and `awake heartbeat --id`.

`awake off` with no selector releases holds whose owner is the default owner. It does not touch another owner's holds. `awake off --id` for an unknown id exits 3.

`awake install` and `awake uninstall` are the only commands that register or remove the LaunchAgent. They are not part of build or test. `awake serve` stays in the foreground and does not install anything. A missed `--lease` expires the hold even if the watched pid is still running. Restarting `awake serve` drops holds whose hard expiry or lease passed while it was down and keeps the rest.

Exit codes: 0 success, 1 usage, 2 `awake serve` is not running, 3 hold not found, 4 policy refusal, 5 the power assertion could not be created.

## Check it on a Mac

IOKit and AppKit are not compiled in CI here. On the Mac:

```bash
swift build
DIR=$(mktemp -d)
export AWAKE_STATE_DIR="$DIR"
export AWAKE_SOCKET="$DIR/awake.sock"
```

Terminal A:

```bash
.build/debug/awake serve
```

Terminal B:

```bash
.build/debug/awake on --for 2m --reason "m0" --json
pmset -g assertions
```

Under "Listed by owning process", the serve pid should hold `PreventUserIdleSystemSleep`, and Details should contain `cli: m0`. `SleepDisabled` in `pmset -g` stays `0`. This build never writes it.

```bash
.build/debug/awake on --until 18:00 --reason "until" --display --json
pmset -g assertions
```

Both `PreventUserIdleSystemSleep` and `PreventUserIdleDisplaySleep` should be listed for that pid.

```bash
.build/debug/awake off --all
pmset -g assertions
```

`PreventUserIdleSystemSleep`, `PreventUserIdleDisplaySleep`, and the one-shot `UserIsActive` assertion named `awake` should all be gone for the serve pid. Stop serve with Ctrl-C. `awake serve` does not call `SMAppService` and does not install a LaunchAgent.

A pid watch and a file watch, still under `$TMPDIR` rather than `~/Downloads`:

```bash
sleep 300 &
.build/debug/awake on --while-pid $! --reason "sleep" --json
kill $!
.build/debug/awake status --json

f="$TMPDIR/awake-m0.bin"
.build/debug/awake on --while-file "$f" --settle 5s --reason "file" --json
printf x >> "$f"
sleep 2
printf x >> "$f"
sleep 8
.build/debug/awake status --json
```

The file hold stays up while the file is written and drops after the quiet window. `pmset -g` should still show `SleepDisabled 0`.

## M1 without installing

These commands use a temp socket. They do not register a LaunchAgent.

```bash
swift build
DIR=$(mktemp -d)
export AWAKE_STATE_DIR="$DIR"
export AWAKE_SOCKET="$DIR/awake.sock"
```

Terminal A:

```bash
.build/debug/awake serve
```

Terminal B. The lease expires while `sleep` is still running:

```bash
sleep 300 &
SLEEP=$!
.build/debug/awake on --for 2h --lease 5s --watch-pid "$SLEEP" --reason "leased" --json
sleep 8
.build/debug/awake status --json
ps -p "$SLEEP"
kill "$SLEEP"
```

Restart keeps a live hold and drops one whose lease ended while serve was down:

```bash
.build/debug/awake on --for 2h --reason "stays" --json
.build/debug/awake on --for 2h --lease 5s --watch-pid "$$" --reason "heartbeat" --json
```

Ctrl-C serve, wait 8 seconds, start `.build/debug/awake serve` again, then:

```bash
.build/debug/awake status --json
```

Only `stays` remains. Twelve-hour ceiling:

```bash
.build/debug/awake on --for 48h --reason "long" --json
```

`clamped` is true and `hardExpiresAt` is within 12 hours. `stat -f '%Lp' "$AWAKE_SOCKET"` is `600`.

Will runs the login item himself, later:

```bash
awake install
awake uninstall
```

## Menu bar

`swift build` produces `.build/debug/AwakeMenuBar`. The menu shows as Awake (`CFBundleDisplayName`). It is a menu-bar agent (`LSUIElement`, no Dock icon) and a client of `awake serve`. Quitting it does not release holds. It does not call `awake install`. The binary is not named `Awake`, because that collides with the `awake` CLI on a case-insensitive disk.

Terminal A: `.build/debug/awake serve` with `AWAKE_STATE_DIR` and `AWAKE_SOCKET` set.

Terminal B:

```bash
.build/debug/AwakeMenuBar
```

The menu lists each hold as owner, creator process, reason, and end. "Turn all off" releases every hold. "Start" can take an interactive "until I turn it off" hold or a timed one. Display is the only toggle and starts off. Quit AwakeMenuBar and check `pmset -g assertions`: the serve pid still holds the assertion.

## MCP

`awake-mcp` speaks MCP over stdio. This repo does not write `~/.cursor/mcp.json` or any other client config. Will adds the server himself. For the app bundle, the command is the plan's path. For a `swift build` checkout, point `command` at `.build/debug/awake-mcp` and set `AWAKE_STATE_DIR` and `AWAKE_SOCKET` if serve is not using the default socket.

```json
{
  "mcpServers": {
    "awake": {
      "command": "/Applications/Awake.app/Contents/MacOS/awake-mcp"
    }
  }
}
```

The tools are `create_hold`, `release_hold`, `renew_hold`, and `get_status`. `release_hold` has no "release all" argument. The skill text is `skills/awake/SKILL.md`.
