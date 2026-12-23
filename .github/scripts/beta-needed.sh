#!/bin/bash
set -euo pipefail

BUILD="$1"
FEED_URL="$2"

LIVE="$(bash "$(dirname "$0")/live-build.sh" "$FEED_URL")"
read -r LIVE_BUILD LIVE_COMMIT <<< "$LIVE"

if [ "${LIVE_BUILD%%.*}" -ge "${BUILD%%.*}" ]; then
  echo "Beta build $LIVE_BUILD is already out, so build $BUILD is not needed" >&2
  echo "needed=false"
elif [ -n "$LIVE_COMMIT" ] && git cat-file -e "$LIVE_COMMIT^{commit}" 2>/dev/null \
  && git diff --quiet "$LIVE_COMMIT" HEAD -- App Sources Package.swift Package.resolved; then
  echo "The app has not changed since beta build $LIVE_BUILD" >&2
  echo "needed=false"
else
  echo "needed=true"
fi
