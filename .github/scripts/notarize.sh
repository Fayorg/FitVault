#!/bin/bash
set -euo pipefail

TARGET="$1"
SUBMISSION="$TARGET"
if [ -d "$TARGET" ]; then
  SUBMISSION="$RUNNER_TEMP/notarize-$(basename "$TARGET").zip"
  ditto -c -k --sequesterRsrc --keepParent "$TARGET" "$SUBMISSION"
fi

AUTH=(--key "$NOTARY_KEY" --key-id "$API_KEY_ID" --issuer "$API_ISSUER_ID")
RESULT="$(xcrun notarytool submit "$SUBMISSION" "${AUTH[@]}" --wait --timeout 1h --output-format json)" || true
echo "$RESULT"
STATUS="$(echo "$RESULT" | plutil -extract status raw - 2>/dev/null || true)"
if [ "$STATUS" != "Accepted" ]; then
  ID="$(echo "$RESULT" | plutil -extract id raw - 2>/dev/null || true)"
  if [ -n "$ID" ]; then
    xcrun notarytool log "$ID" "${AUTH[@]}" || true
  fi
  exit 1
fi

xcrun stapler staple "$TARGET"
