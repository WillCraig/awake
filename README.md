# awake

awake keeps a Mac from idle-sleeping for a named reason, then lets go. A person clicks a menu item or an agent calls a tool, one background process turns the live holds into IOKit power assertions, and the menu bar shows who is holding the Mac awake and why.

macOS 14 or later, Swift 6. Install by building from source with `swift build -c release`, or from the private Homebrew tap (the checked-in cask is still a placeholder). **Status: in development**, version `0.0.0`. No release is published.

**Closing the lid can still sleep the Mac.** awake does not run `pmset` and does not write `SleepDisabled`. Low battery, the Apple menu Sleep command, and a thermal emergency still sleep the Mac.

## Features

### Menu bar app

`AwakeMenuBar` is an accessory app (`LSUIElement`), so there is no Dock icon. The status item is `cup.and.saucer`, filled while a menu session or any daemon hold is live.

- Start a session: **Indefinitely** (⌘I), **Minutes** (5, 10, 15, 30, 45), **Hours** (1, 2, 3, 5, 8), **Other Time/Until** (a For/Until form taking hours and minutes), **While App is Running** (a submenu of the apps running now), and **While File is Downloading…** (⌘F, an open panel).
- End the current session with **End Session** (⌘E); **Quit Awake** (⌘Q) also ends it.
- A header shows the time left (`45m remaining`) or `Until 18:00`, plus `Display staying on` when the display assertion is held.
- **Quick Settings → Keep Display Awake** toggles the display assertion for the session. The setting is remembered in `UserDefaults` and repeated as a checkbox in **Settings…** (⌘,).
- **Other holds** lists daemon holds by owner · process, so a CLI or agent hold is visible in the menu. If the daemon is not running the menu says `awake serve is not running` instead of pretending there are no holds.
- The session outlives the menu closing: the assertion IDs live in the status item's controller for the life of the process, and a one-second tick recreates any assertion powerd dropped and ends the session on its own deadline.
- A disabled row, **Closing the lid can still sleep this Mac**, states the limit where people look for it.

### Command line

`awake` takes a hold, lists holds, and releases them. Exactly one mode is required.

- `awake on --for 2h`, `--until 18:00`, or `--indefinite`.
- `awake on --while-pid PID`, `--while-app "Google Chrome"`, or `--while-file PATH --settle 30s`: release the hold when the process exits, the app quits, or the file or folder stops changing.
- `--display` / `--no-display`, `--owner NAME`, `--hard-max 90m`, `--lease 60s` (heartbeat), and `--watch-pid PID` as an extra liveness check.
- `awake status` prints a plain summary, or the JSON document with `--json`. `awake off` releases the caller's owner, and `--id`, `--owner`, or `--all` narrows it.
- `awake heartbeat --id UUID` renews a lease.
- `awake serve` runs the daemon in the foreground; `awake install` / `awake uninstall` register or remove the LaunchAgent; `awake mcp` runs the stdio MCP server.

### Background daemon

One `awake serve` process (or the LaunchAgent `com.willcraig.awake.daemon`) owns daemon holds and their IOKit assertions.

- Merges holds into at most one `PreventUserIdleSystemSleep` and one `PreventUserIdleDisplaySleep`, with `owner: reason` as the assertion details.
- Non-interactive holds default to 2 hours and are clamped at 12; a clamped response says so.
- Drops a hold when its timer or lease expires, its watched pid exits or is reused, its app quits, or its watched file settles, disappears, or becomes unreadable. A file that vanishes gets a 10-second grace period, and `.crdownload`, `.download`, `.part`, and `.opdownload` count as still downloading.
- Restores surviving holds from `state.json` after a restart and drops the rest.
- Refuses `/` and your home directory as watch paths, a directory with more than 200 entries, pid 1, a dead pid, and an app name that is not running or is ambiguous.
- Socket and state live in `~/Library/Application Support/awake/` (`awake.sock`, `state.json`, both mode `0600`). Only processes with the daemon's uid can talk to the socket. A corrupt state file is renamed aside and the daemon starts empty.

### Agents (MCP)

`awake mcp` and `awake-mcp` are the same stdio server, with four tools:

- `create_hold` — `owner`, `reason`, and `mode` (`indefinite`, `duration`, `until`, `while_pid`, `while_app`, `while_file`), plus optional `display`, `hard_max`, `lease`, and `detach`. Without `detach` the hold dies with the MCP process.
- `release_hold` — by `id` or `owner`; there is no "release all" argument, and an id is only released by its creator or its owner.
- `renew_hold` — refresh a heartbeat lease.
- `get_status` — who is holding the Mac awake.

`awake setup` merges an `awake` server into the configs it finds for Claude Desktop, Claude Code, Cursor, Codex, Hermes Agent, and OpenClaw, copies the `awake` skill beside each config, and leaves other servers untouched. It is idempotent and keeps a `.bak` beside a config on the first write. The skill text is [skills/awake/SKILL.md](skills/awake/SKILL.md).

## Quick user guide

### 1. Get the binaries

```bash
swift build -c release
```

The four binaries land in `.build/release/`: `awake`, `awake-daemon`, `AwakeMenuBar`, and `awake-mcp`.

To install from the private tap instead:

```bash
export HOMEBREW_GITHUB_API_TOKEN="a token that can read WillCraig/homebrew-tap"
brew tap WillCraig/tap
brew install --cask awake
```

The checked-in cask is a placeholder (`version "0.0.0"`, zero sha256), so this path does not install a real app yet. See [packaging/homebrew/README.md](packaging/homebrew/README.md).

### 2. Start the daemon for the first time

Either run it in a terminal for the session:

```bash
awake serve
```

Or register the login item once, then approve the background item macOS asks about:

```bash
awake install
```

Installing the app does not register a login item by itself. `awake uninstall` removes it. Tests and CI never call `awake install`.

### 3. Hold the Mac awake from the menu

Open `AwakeMenuBar` (from `Awake.app`, or `.build/release/AwakeMenuBar` directly). Click the cup icon, then pick **Indefinitely**, a **Minutes** or **Hours** entry, **Other Time/Until**, **While App is Running**, or **While File is Downloading…**. The icon fills and the header shows how long is left. **End Session** stops it; **Quit Awake** does too.

**Keep Display Awake** is on by default; turn it off when only the system needs to stay up.

### 4. Hold the Mac awake from the terminal

```bash
awake on --for 2h --reason "rendering"
awake on --until 18:00 --reason "waiting for the build" --display
awake on --while-app "Google Chrome" --reason "download"
awake on --while-file ~/Downloads/video.dmg --settle 30s --reason "dmg"
awake status
awake off
```

`--for` takes `2h`, `90m`, `1h30m`, or `45s`; a bare number is an error. `--until` takes a local `HH:MM` (a time already past rolls to the next day) or an ISO-8601 instant (a past instant is refused). Non-interactive holds default to 2 hours and never run past 12.

`awake off` with no selector releases the default owner's holds (`AWAKE_OWNER`, else `cli`). `awake off --all` releases everything.

Exit codes: 0 success, 1 usage, 2 `awake serve` is not running, 3 hold not found, 4 policy refusal, 5 the power assertion could not be created.

### 5. Let an agent hold the Mac

```bash
awake setup --dry-run
awake setup
awake setup --client cursor
awake setup --uninstall
```

It only writes under `$HOME` (or the directory given by `--home DIR`), and `--client` accepts `claude-desktop`, `claude-code`, `cursor`, `codex`, `hermes`, or `openclaw`.

Point a client at the server by hand if you prefer: command `/Applications/Awake.app/Contents/MacOS/awake` with argument `mcp`.

```json
{
  "mcpServers": {
    "awake": {
      "command": "/Applications/Awake.app/Contents/MacOS/awake",
      "args": ["mcp"]
    }
  }
}
```

Claude Code, Cursor, and Claude Desktop share that `mcpServers` shape; Codex uses `~/.codex/config.toml`, Hermes `~/.hermes/config.yaml`, and OpenClaw `~/.openclaw/openclaw.json` (OpenClaw's file is JSON5, and setup rewrites it as JSON with a `.bak`). The skill lands at `<client>/skills/awake/SKILL.md`; run `awake setup --dry-run` to see every path before anything is written.

## Building and testing

Swift 6 on macOS 14 or later:

```bash
swift build            # debug
swift build -c release # what the app bundle and cask use
swift test             # core, CLI, daemon, MCP, and app-model tests
```

`swift test` also runs on Linux, against an in-memory power backend; the menu bar and IOKit tests only exist on macOS. The package is plain SwiftPM, so there is no Xcode scheme — build the products named in `Package.swift` (`awake`, `awake-daemon`, `AwakeMenuBar`, `awake-mcp`) directly.

On a Mac, the CI smoke test builds an unsigned `Awake.app` and exercises the CLI, the MCP server, and the menu binary without touching `/Applications` or the login item:

```bash
bash scripts/smoke-hosted-macos.sh
```

CI is [`.github/workflows/ci.yml`](.github/workflows/ci.yml): a portable run on `ubuntu-latest` and a macOS run with the smoke test. Signing, notarization, and the draft release are [docs/RELEASING.md](docs/RELEASING.md) and `.github/workflows/release.yml`, which only runs on a tag push or by hand.

## More

- Planned work: see [ROADMAP.md](ROADMAP.md).
- Historical v1 plan: [docs/PLAN.md](docs/PLAN.md).
- Release and signing setup: [docs/RELEASING.md](docs/RELEASING.md).
- Contributing rules, including what CI and tests must not touch: [CONTRIBUTING.md](CONTRIBUTING.md).
- The Linux port is a separate private C++ repository, [WillCraig/awake-linux](https://github.com/WillCraig/awake-linux), not this Swift package.

MIT licensed. See [LICENSE](LICENSE).
