#!/bin/sh
# Sync the project to the Mac (code + captures + golden data; no node_modules/.git/docs) and run SwiftPM there.
# usage: tools/mac/sync-and-test.sh [swift subcommand and args...]   (default: test)
set -e
HOST=${X50_MAC:?set X50_MAC=user@mac-host (a Mac reachable over key-only SSH)}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
rsync -a --delete --exclude node_modules --exclude .git --exclude docs --exclude dist --exclude '.build' \
  --exclude 'macos/*/.build' -e "ssh -o BatchMode=yes" "$ROOT/" "$HOST:x50-native/korg-x50-editor/"
ssh -o BatchMode=yes "$HOST" "cd x50-native/korg-x50-editor/macos/X50Core && swift ${*:-test} 2>&1"
