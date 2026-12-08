#!/bin/bash
# SessionStart hook: in Claude Code cloud sessions, use the same Node.js major
# as CI. The cloud image puts its own Node.js (/opt/node22/bin) early on PATH,
# so verification there would otherwise run on a different Node.js than CI.
#
# - Runs only in cloud sessions (CLAUDE_CODE_REMOTE=true); a no-op locally.
# - Reads the major from node-version in .github/workflows/test-deploy.yml,
#   so upgrading Node.js in CI needs no change here.
# - Installs the latest release of that major from nodejs.org into
#   /opt/node<major> (checksum-verified) if it is not there yet.
# - Prepends its bin directory to PATH for every later command through
#   CLAUDE_ENV_FILE.
# - Never fails the session: on any error it keeps the preinstalled Node.js.

[ "${CLAUDE_CODE_REMOTE:-}" = "true" ] || exit 0

log() { echo "[use-ci-node] $*" >&2; }

# Runs in its own subshell (see the bottom), so `set -e` applies and every
# failure aborts it. Do not call it from an `if`, `&&` or `||` list: bash
# disables `set -e` inside those.
main() {
  set -euo pipefail
  local project_dir="${CLAUDE_PROJECT_DIR:-$PWD}"
  local workflow="$project_dir/.github/workflows/test-deploy.yml"
  local major dest base tarball

  major=$(grep -oE 'node-version:[[:space:]]*"?[0-9]+' "$workflow" | grep -oE '[0-9]+$' | head -1)
  [ -n "$major" ] || { log "no node-version found in $workflow"; return 1; }

  dest="/opt/node${major}"
  if [ ! -x "$dest/bin/node" ]; then
    base="https://nodejs.org/dist/latest-v${major}.x"
    TMP_DIR=$(mktemp -d)
    # Expand the paths now: the trap runs after main's locals are gone.
    trap "rm -rf '$TMP_DIR' '$dest.tmp'" EXIT
    cd "$TMP_DIR"
    curl -fsSLO "$base/SHASUMS256.txt"
    tarball=$(grep -oE "node-v${major}\.[0-9]+\.[0-9]+-linux-x64\.tar\.gz" SHASUMS256.txt | head -1)
    [ -n "$tarball" ] || { log "no linux-x64 tarball listed for Node.js $major"; return 1; }
    curl -fsSLO "$base/$tarball"
    grep " ${tarball}\$" SHASUMS256.txt | sha256sum -c - >/dev/null
    rm -rf "$dest.tmp"
    mkdir -p "$dest.tmp"
    tar -xzf "$tarball" -C "$dest.tmp" --strip-components=1
    "$dest.tmp/bin/node" -v >/dev/null
    rm -rf "$dest"
    mv "$dest.tmp" "$dest"
  fi

  [ -n "${CLAUDE_ENV_FILE:-}" ] || { log "CLAUDE_ENV_FILE is not set"; return 1; }
  echo "export PATH=\"$dest/bin:\$PATH\"" >> "$CLAUDE_ENV_FILE"
  log "using Node.js $("$dest/bin/node" -v) from $dest"
}

( main )
status=$?
if [ "$status" -ne 0 ]; then
  log "could not set up the CI Node.js (exit $status); keeping $(node -v 2>/dev/null || echo 'the preinstalled Node.js')"
fi
exit 0
