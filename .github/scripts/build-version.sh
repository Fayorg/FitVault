#!/bin/bash
set -euo pipefail

CHANNEL="$1"

if [ "$(git rev-parse --is-shallow-repository)" != "false" ]; then
  echo "Build numbers count commits, so the checkout needs fetch-depth: 0" >&2
  exit 1
fi

CODE_VERSION="$(sed -n 's/.*public static let version = "\(.*\)".*/\1/p' Sources/FitVaultCore/Vault.swift)"
if ! [[ "$CODE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Vault.version is not X.Y.Z: '$CODE_VERSION'" >&2
  exit 1
fi

HEAD_COMMIT="$(git rev-parse HEAD)"
COUNT="$(git rev-list --count HEAD)"

released_earlier() {
  local commit
  commit="$(git rev-parse -q --verify "refs/tags/v$1^{commit}")" || return 1
  [ "$commit" != "$HEAD_COMMIT" ]
}

case "$CHANNEL" in
  stable)
    TAG="$2"
    if [ "v$CODE_VERSION" != "$TAG" ]; then
      echo "Tag $TAG does not match Vault.version ($CODE_VERSION)" >&2
      exit 1
    fi
    echo "version=$CODE_VERSION"
    echo "build=$COUNT.1"
    ;;
  beta)
    NEXT="$CODE_VERSION"
    while released_earlier "$NEXT"; do
      NEXT="${NEXT%.*}.$((${NEXT##*.} + 1))"
    done
    echo "version=$NEXT-beta.$COUNT"
    echo "build=$COUNT"
    ;;
  *)
    echo "Unknown channel $CHANNEL" >&2
    exit 1
    ;;
esac
