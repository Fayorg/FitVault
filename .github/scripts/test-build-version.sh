#!/bin/bash
set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/build-version.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

git init -q "$WORK/repo"
cd "$WORK/repo"
git config user.name Test
git config user.email test@example.com
git config commit.gpgsign false
git config tag.gpgsign false
mkdir -p Sources/FitVaultCore

commit() {
  echo "    public static let version = \"$1\"" > Sources/FitVaultCore/Vault.swift
  git add -A
  git commit -q --allow-empty -m "$1"
}

expect() {
  local name="$1" expected="$2" actual
  shift 2
  actual="$(bash "$SCRIPT" "$@" 2>/dev/null | tr '\n' ' ')" || actual="failed "
  if [ "$actual" != "$expected " ]; then
    echo "$name: expected '$expected', got '${actual% }'" >&2
    exit 1
  fi
  echo "ok: $name"
}

commit 0.4.0
expect "a version that isn't released yet" "version=0.4.0-beta.1 build=1" beta
git tag v0.4.0
expect "a beta of the released commit" "version=0.4.0-beta.1 build=1" beta
expect "a release" "version=0.4.0 build=1.1" stable v0.4.0
expect "a tag that doesn't match the code" "failed" stable v0.5.0
commit 0.4.0
expect "a beta after the release" "version=0.4.1-beta.2 build=2" beta
git tag v0.4.1
commit 0.4.0
expect "a beta after a hotfix release" "version=0.4.2-beta.3 build=3" beta
commit 0.5.0
expect "a beta of the next version" "version=0.5.0-beta.4 build=4" beta
expect "an unknown channel" "failed" nightly
commit 0.5
expect "a malformed version" "failed" beta
git clone -q --depth 1 "file://$WORK/repo" "$WORK/shallow"
cd "$WORK/shallow"
expect "a shallow checkout" "failed" beta
