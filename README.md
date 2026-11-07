# awake

awake keeps a Mac from idle-sleeping for a named reason, then lets go. A person or an agent takes a hold. One `awake serve` process turns the live holds into IOKit power assertions. The menu bar shows the owner and the reason.

Closing the lid can still sleep the Mac. v1 does not change `pmset` and does not set `SleepDisabled`.

The repository is private. Installing from the private Homebrew tap needs a GitHub token until both repositories are public.

## Install with Homebrew

```bash
export HOMEBREW_GITHUB_API_TOKEN="a token that can read WillCraig/awake and WillCraig/homebrew-tap"
brew tap WillCraig/tap
brew install --cask awake
```

`WillCraig/tap` is the private repo `WillCraig/homebrew-tap`. The cask source in this repo is [packaging/homebrew/Casks/awake.rb](packaging/homebrew/Casks/awake.rb). It copies `Awake.app` to `/Applications` and links the `awake` command from `Awake.app/Contents/MacOS/awake`.

The cask does not register a login item. When you want the daemon at login:

```bash
awake install
```

macOS may ask you to approve a background item. `awake uninstall` removes that registration.

## Build from source

Swift 6 on macOS 14 or later:

```bash
swift build -c release
```

Binaries land in `.build/release/`: `awake`, `awake-mcp`, `awake-daemon`, and `AwakeMenuBar`. `swift test` also runs on Linux against an in-memory power backend. Signing and notarization are [docs/RELEASING.md](docs/RELEASING.md).

## Set up agents

`awake setup` finds installed agent clients and merges an `awake` MCP server into each config. Other servers are left in place. The first change keeps a `.bak` beside the file. A second run that would write the same bytes does nothing.

```bash
awake setup --dry-run
awake setup
awake setup --home "$HOME" --client cursor
awake setup --uninstall
```

`$HOME` is used when it is an absolute path to a directory that exists. `FileManager.homeDirectoryForCurrentUser` is only the fallback. `--home` overrides both.

Clients it knows:

| Client | Config | Skill |
| --- | --- | --- |
| Claude Desktop | `~/Library/Application Support/Claude/claude_desktop_config.json` | not installed; Desktop has no documented skills directory |
| Claude Code | `~/.claude.json` | `~/.claude/skills/awake/SKILL.md` |
| Cursor | `~/.cursor/mcp.json` | not installed |
| Codex | `~/.codex/config.toml` | `~/.codex/skills/awake/SKILL.md` |
| Hermes Agent | `~/.hermes/config.yaml` | `~/.hermes/skills/awake/SKILL.md` |
| OpenClaw | `~/.openclaw/openclaw.json` | `~/.openclaw/skills/awake/SKILL.md` |

The server command is `/Applications/Awake.app/Contents/MacOS/awake` with argument `mcp`. `awake-mcp` is the same server if you already point a client at that binary.

OpenClaw's file is JSON5. `awake setup` rewrites it as JSON and keeps the previous file as `.bak`. Hermes comments stay put.

## MCP config by hand

Claude Desktop, Claude Code (`~/.claude.json`), and Cursor share this shape. Quit Claude Desktop after editing. Cursor reloads from Settings.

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

Claude Code can also take the user-scoped CLI:

```bash
claude mcp add --scope user awake -- /Applications/Awake.app/Contents/MacOS/awake mcp
```

Codex, in `~/.codex/config.toml` (the same file the Codex CLI and IDE share):

```toml
[mcp_servers.awake]
command = "/Applications/Awake.app/Contents/MacOS/awake"
args = ["mcp"]
```

Hermes, in `~/.hermes/config.yaml`:

```yaml
mcp_servers:
  awake:
    command: "/Applications/Awake.app/Contents/MacOS/awake"
    args:
      - mcp
```

OpenClaw, in `~/.openclaw/openclaw.json`:

```json
{
  "mcp": {
    "servers": {
      "awake": {
        "command": "/Applications/Awake.app/Contents/MacOS/awake",
        "args": ["mcp"]
      }
    }
  }
}
```

The tools are `create_hold`, `release_hold`, `renew_hold`, and `get_status`. `release_hold` has no "release all" argument.

## Skill

The text is [skills/awake/SKILL.md](skills/awake/SKILL.md). `awake setup` copies it for Claude Code, Codex, Hermes, and OpenClaw. To install it by hand:

```bash
mkdir -p ~/.claude/skills/awake ~/.codex/skills/awake ~/.hermes/skills/awake ~/.openclaw/skills/awake
cp skills/awake/SKILL.md ~/.claude/skills/awake/SKILL.md
cp skills/awake/SKILL.md ~/.codex/skills/awake/SKILL.md
cp skills/awake/SKILL.md ~/.hermes/skills/awake/SKILL.md
cp skills/awake/SKILL.md ~/.openclaw/skills/awake/SKILL.md
```

## CLI

```text
awake on --for 2h --reason "rendering"
awake on --until 18:00 --reason "waiting for the build" --display
awake on --while-pid PID --reason "sleep"
awake on --while-app "Google Chrome" --reason "download"
awake on --while-file /absolute/path --settle 30s --reason "dmg"
awake on --indefinite --reason "reading"
awake status
awake status --json
awake off
awake off --id UUID
awake off --owner cursor
awake off --all
awake heartbeat --id UUID
awake serve
awake mcp
awake setup [--dry-run] [--home dir] [--client name] [--uninstall]
awake install
awake uninstall
```

`--for` takes `2h`, `90m`, `1h30m`, or `45s`. A bare number is an error. `--until` is a local `HH:MM` (a time already passed rolls to the next day) or an ISO-8601 datetime (a past instant does not roll). `--display` also keeps the display from idle-dimming. Non-interactive holds default to 2 hours and never run past 12.

`awake off` with no selector releases holds for the default owner (`AWAKE_OWNER`, or `cli`). It does not touch another owner's holds. `awake off --all` is the human escape hatch.

`awake serve` stays in the foreground and does not register a login item. `awake mcp` speaks MCP on stdin and stdout. Logs go to stderr.

State lives in `~/Library/Application Support/awake/` (`state.json` and `awake.sock`, both mode `0600`). Override them with `AWAKE_STATE_DIR` and `AWAKE_SOCKET`.

Exit codes: 0 success, 1 usage, 2 `awake serve` is not running, 3 hold not found, 4 policy refusal, 5 the power assertion could not be created.

The design is [docs/PLAN.md](docs/PLAN.md).
