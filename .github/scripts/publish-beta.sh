#!/bin/bash
set -euo pipefail

VERSION="$1"
BUILD="$2"
KEPT_ZIPS=10

SCRIPTS="$(dirname "$0")"
TAG="beta"
ZIP="FitVault-$VERSION.zip"
TITLE="FitVault $VERSION"
REPO_URL="https://github.com/$GITHUB_REPOSITORY"

STABLE="$(gh release view --json tagName --jq .tagName)"
CHANGES="$(gh api "repos/$GITHUB_REPOSITORY/releases/generate-notes" \
  -f tag_name="v$VERSION" -f target_commitish="$GITHUB_SHA" -f previous_tag_name="$STABLE" --jq .body \
  | tr -d '\r' | sed -e '/^\*\*Full Changelog\*\*/d' -e "s/^## What's Changed\$/## Changes since ${STABLE#v}/")"

{
  echo "$CHANGES"
  echo
  echo "[Every commit since ${STABLE#v}]($REPO_URL/compare/$STABLE...$GITHUB_SHA)"
} > notes.md

{
  echo "Built automatically from [\`${GITHUB_SHA:0:7}\`]($REPO_URL/commit/$GITHUB_SHA). Betas are not finished versions and can have bugs."
  echo
  echo "**Get betas:** turn on **Get beta updates** in FitVault's Settings > Updates. For the regular version, use the [download page](https://fayorg.github.io/FitVault/download/)."
  echo
  cat notes.md
} > release.md

bash "$SCRIPTS/appcast.sh" "$VERSION" "$BUILD" "$REPO_URL/releases/download/$TAG/$ZIP" "$ZIP.signature" \
  "$REPO_URL/releases/tag/$TAG" "$GITHUB_SHA" notes.md > appcast.xml
python3 -c 'import sys, xml.dom.minidom; xml.dom.minidom.parse(sys.argv[1])' appcast.xml

if gh release view "$TAG" > /dev/null 2>&1; then
  gh release upload "$TAG" "$ZIP" "$ZIP.sha256" --clobber
  gh release upload "$TAG" appcast.xml --clobber
  gh release edit "$TAG" --title "$TITLE" --notes-file release.md --prerelease
  gh api -X PATCH "repos/$GITHUB_REPOSITORY/git/refs/tags/$TAG" -f sha="$GITHUB_SHA" -F force=true > /dev/null \
    || echo "::warning::The $TAG tag could not be moved to $GITHUB_SHA"
else
  gh release create "$TAG" "$ZIP" "$ZIP.sha256" appcast.xml \
    --title "$TITLE" --notes-file release.md --prerelease --latest=false --target "$GITHUB_SHA"
fi

gh release view "$TAG" --json assets --jq \
  "[.assets[] | select(.name | endswith(\".zip\"))] | sort_by(.createdAt) | reverse | .[$KEPT_ZIPS:][].name" \
  | while read -r OLD; do
    gh release delete-asset "$TAG" "$OLD" --yes < /dev/null
    gh release delete-asset "$TAG" "$OLD.sha256" --yes < /dev/null || true
  done
