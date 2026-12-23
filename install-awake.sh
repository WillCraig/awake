#!/bin/bash
# Installs the Awake build from main (ed9bc8e, includes the #27 fix). No sudo, no power-setting changes.
set -e
STAMP=$(date +%Y%m%d-%H%M%S)
pkill -x AwakeMenuBar || true
launchctl bootout gui/$(id -u)/com.willcraig.awake.daemon 2>/dev/null || true
sleep 1
mv /Applications/Awake.app ~/Developer/Awake-backup-$STAMP.app
ditto /Users/willy/Developer/awake-main-build/stage/Awake.app /Applications/Awake.app
open /Applications/Awake.app
sleep 3
~/.local/bin/awake install || true
sleep 2
~/.local/bin/awake on --for 1m --reason "install check" && ~/.local/bin/awake status
echo "Old app saved at ~/Developer/Awake-backup-$STAMP.app"
