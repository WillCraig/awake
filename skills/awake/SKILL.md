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
