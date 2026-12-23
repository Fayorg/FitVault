#!/bin/bash
set -euo pipefail

FEED="$(mktemp)"
trap 'rm -f "$FEED"' EXIT

STATUS="$(curl -sSL --retry 3 -o "$FEED" -w '%{http_code}' "$1")"
if [ "$STATUS" = "404" ]; then
  echo "0"
  exit 0
fi
if [ "$STATUS" != "200" ]; then
  echo "$1 answered $STATUS" >&2
  exit 1
fi

BUILD="$(sed -n 's/.*<sparkle:version>\(.*\)<\/sparkle:version>.*/\1/p' "$FEED" | head -n 1)"
COMMIT="$(sed -n 's/.*<link>.*\/commit\/\([0-9a-f]*\)<\/link>.*/\1/p' "$FEED" | head -n 1)"
if [ -z "$BUILD" ]; then
  echo "$1 has no build number" >&2
  exit 1
fi
echo "$BUILD $COMMIT"
