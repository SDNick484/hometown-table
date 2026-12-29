#!/bin/sh
# Build one release for ha-deploy's release mode (deploy/app.toml names this as `build`), and the app's part of the
# one-file installer (installer/build.sh calls this too). So this is the one list of what the app needs to run: a new
# top-level module, or a file in one of the folders, reaches both install paths with no edit.
#
# ha-deploy runs it as an unprivileged user in a read-only export of the commit, with only PATH, HOME, HADEPLOY_OUT, and
# HADEPLOY_SHA set. What lands in $HADEPLOY_OUT becomes /opt/hometown/releases/<sha>, where ha-deploy adds COMMIT (what
# /healthz reports): this script must not write it.
#
# There is no venv: the service runs Alpine's own gunicorn and py3-* packages (apk_packages in deploy/app.toml).
# requirements-mcp.txt ships because the installer builds the hometown-mcp venv from the release's own pins.
set -eu
: "${HADEPLOY_OUT:?run by ha-deploy, or set HADEPLOY_OUT to an empty directory}"
cd "$(dirname "$0")/.."
cp -R ./*.py routes commands static requirements-mcp.txt "$HADEPLOY_OUT/"
# leftovers of a working checkout; an export of a commit has none
find "$HADEPLOY_OUT" -type d \( -name __pycache__ -o -name .pytest_cache -o -name .ruff_cache \) -prune -exec rm -rf {} +
