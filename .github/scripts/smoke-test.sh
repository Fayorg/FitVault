#!/bin/bash
set -euo pipefail

APP="$1"
VERSION="$2"
BUILD="$3"
SECONDS_TO_RUN="${4:-20}"

FITVAULT_HOME="$(mktemp -d)"
export FITVAULT_HOME
LOG="$(mktemp)"

expect() {
  if [ "$2" != "$3" ]; then
    echo "$1 is '$2' instead of '$3'" >&2
    exit 1
  fi
}

PLIST="$APP/Contents/Info.plist"
expect "The app version" "$(plutil -extract CFBundleShortVersionString raw "$PLIST")" "$VERSION"
expect "The app build" "$(plutil -extract CFBundleVersion raw "$PLIST")" "$BUILD"
expect "The fitvault version" "$("$APP/Contents/MacOS/fitvault-cli" --version)" "$VERSION"
expect "The fitvault-mcp version" "$("$APP/Contents/MacOS/fitvault-mcp" --version)" "$VERSION"

"$APP/Contents/MacOS/FitVault" -dontOfferMoveToApplications YES > "$LOG" 2>&1 &
PID=$!
for ((second = 0; second < SECONDS_TO_RUN; second++)); do
  sleep 1
  if ! kill -0 "$PID" 2>/dev/null; then
    CODE=0
    wait "$PID" || CODE=$?
    echo "FitVault stopped after $second seconds with exit code $CODE" >&2
    cat "$LOG" >&2
    exit 1
  fi
done
kill "$PID"
wait "$PID" 2>/dev/null || true
if [ ! -s "$FITVAULT_HOME/fitvault.sqlite" ]; then
  echo "FitVault ran but did not create a vault" >&2
  cat "$LOG" >&2
  exit 1
fi
echo "FitVault $VERSION ($BUILD) ran for $SECONDS_TO_RUN seconds"
