#!/bin/sh
# Build dist/setup-hometown.sh: the installer head + the app as a base64 tarball after __PAYLOAD_BELOW__.
# What the app needs to run comes from deploy/build.sh, the one list of shipped files, which ha-deploy's release mode
# runs too. This adds what only the installer uses: ops/ (the cron jobs), the two init scripts, and COMMIT.
# Works under busybox sh (CI's alpine job runs it).
set -eu
cd "$(dirname "$0")/.."
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/hometown"
mkdir -p dist "$APP/installer" "$APP/deploy"
HADEPLOY_OUT="$APP" sh deploy/build.sh
cp -R ops "$APP/"
cp installer/init-hometown-mcp "$APP/installer/"
cp deploy/hometown.initd "$APP/deploy/"

# COMMIT, as ha-deploy writes it into a release: the full SHA (what /healthz reports as `commit`), then owner/name of a
# GitHub origin (else an empty line). Only for a clean checkout: with local changes the payload is not that commit, and
# `ha-deploy adopt` would believe it. Without the file /healthz just has no `commit`.
if ! HASH=$(git rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null); then
  echo "warning: not a git checkout, so the install will report no commit on /healthz" >&2
elif [ -n "$(git status --porcelain)" ]; then
  echo "warning: uncommitted or untracked files here (git status), so the install will report no commit on /healthz" >&2
else
  REPO=$(git config --get remote.origin.url | sed -n 's#^.*github\.com[:/]\([A-Za-z0-9-]*/[A-Za-z0-9._-]*\)$#\1#p' | sed 's/\.git$//')
  printf '%s\n%s\n' "$HASH" "$REPO" > "$APP/COMMIT"
fi

# BusyBox tar has no --owner/--group; GNU tar needs them so files unpack as root.
TAR_EXTRA=""
if tar --owner=0 --group=0 --help >/dev/null 2>&1; then TAR_EXTRA="--owner=0 --group=0"; fi

OUT=dist/setup-hometown.sh
{
  cat installer/setup-head.sh
  echo "__PAYLOAD_BELOW__"
  # shellcheck disable=SC2086
  ( cd "$STAGE" && tar $TAR_EXTRA -czf - hometown ) | base64
} > "$OUT"
chmod +x "$OUT"
sh -n "$OUT"
echo "Built $OUT ($(wc -c < "$OUT" | tr -d ' ') bytes)"
