# awake

Agent-first keep-awake for macOS. Working name; it may change.

The design is in [docs/PLAN.md](docs/PLAN.md): a menu bar app, a CLI, an MCP server, and named holds so an agent can keep the Mac awake and a person can see who asked and why. This repository is private. The plan is the only deliverable so far; implementation has not started.

A few rules apply to every later change. CI runs on Will's self-hosted Mac runner (`runs-on: self-hosted`). Commits are authored by Will Craig (`24501963+WillCraig@users.noreply.github.com`). Anything that can raise a macOS permission prompt waits until Will is at the Mac. If JavaScript tooling is ever added, it uses Bun.
