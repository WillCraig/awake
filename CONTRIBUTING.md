# Contributing

awake is private today. Do not make the repository public, publish a GitHub Release, or push the Homebrew tap to a public remote unless Will says so. The distribution decision is still open in [#15](https://github.com/WillCraig/awake/issues/15); this file does not record it.

- CI is `.github/workflows/ci.yml`, on GitHub-hosted runners only. Unit tests run on `ubuntu-latest`. The macOS SDK tests, including IOKit, run on `macos-latest`. Do not add a self-hosted runner to that workflow. Release signing stays on the self-hosted Mac in `.github/workflows/release.yml`, which is a tag push or a manual run and is not triggered by `pull_request`.
- Commit as `Will Craig <24501963+WillCraig@users.noreply.github.com>`.
- `awake install` is the only command that may call `SMAppService.register()`. Tests must not run it, and they must not write `~/Library/Application Support/awake`, `~/.cursor`, or `~/Downloads`.
- `swift test` on Linux covers the core, the CLI, and the MCP server. `swift test` on macOS also runs the IOKit assertion tests. Signing is checked by the release workflow on the self-hosted Mac. That workflow is not triggered by `pull_request`.
- The historical v1 plan is [docs/PLAN.md](docs/PLAN.md). Release setup is [docs/RELEASING.md](docs/RELEASING.md).
