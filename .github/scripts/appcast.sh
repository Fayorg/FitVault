#!/bin/bash
set -euo pipefail

VERSION="$1"
BUILD="$2"
ZIP_URL="$3"
SIGNATURE="$4"
RELEASE_URL="$5"
COMMIT="${6:-}"
NOTES="${7:-}"

REPO_URL="https://github.com/$GITHUB_REPOSITORY"
PUB_DATE="$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")"

escape() {
  sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' "$1"
}

echo '<?xml version="1.0" encoding="utf-8"?>'
echo '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
echo '  <channel>'
echo '    <title>FitVault</title>'
echo "    <link>$REPO_URL</link>"
echo '    <item>'
echo "      <title>FitVault $VERSION</title>"
if [ -n "$COMMIT" ]; then
  echo "      <link>$REPO_URL/commit/$COMMIT</link>"
fi
echo "      <pubDate>$PUB_DATE</pubDate>"
echo "      <sparkle:version>$BUILD</sparkle:version>"
echo "      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>"
echo '      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>'
echo "      <sparkle:fullReleaseNotesLink>$RELEASE_URL</sparkle:fullReleaseNotesLink>"
if [ -n "$NOTES" ]; then
  echo "      <description sparkle:format=\"markdown\">$(escape "$NOTES")</description>"
fi
echo "      <enclosure url=\"$ZIP_URL\" type=\"application/octet-stream\" $(cat "$SIGNATURE") />"
echo '    </item>'
echo '  </channel>'
echo '</rss>'
