# Contributing

awake is private today. Do not make the repository public, publish a GitHub Release, or push the Homebrew tap to a public remote unless Will says so. The distribution decision is still open in [#15](https://github.com/WillCraig/awake/issues/15); this file does not record it.

- CI is `.github/workflows/ci.yml` and `.github/workflows/release.yml`. Both use the self-hosted Mac runner only. Do not add `ubuntu-latest` or `macos-latest`.
- Commit as `Will Craig <24501963+WillCraig@users.noreply.github.com>`.
- `awake install` is the only command that may call `SMAppService.register()`. Tests must not run it, and they must not write `~/Library/Application Support/awake`, `~/.cursor`, or `~/Downloads`.
- `swift test` on Linux covers the core, the CLI, and the MCP server. SwiftUI, IOKit, and signing are checked on the Mac.
- The historical v1 plan is [docs/PLAN.md](docs/PLAN.md). Release setup is [docs/RELEASING.md](docs/RELEASING.md).
