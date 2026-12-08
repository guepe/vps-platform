#!/usr/bin/env bash
# Shared settings and helpers. Sourced by the commands, never run directly.

# shellcheck disable=SC2034  # used by the command libraries
PLATFORM_DIR="${VPS_PLATFORM_DIR:-/opt/vps-platform}"
# shellcheck disable=SC2034
PROXY_NETWORK="${VPS_PLATFORM_NETWORK:-vps-platform-proxy}"

log() { printf '%s\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

# require_operator: commands that write under the platform directory must run as its
# owner (the operator), not as root: files and containers would end up owned by root
# and the operator could no longer change them. Where the directory belongs to root
# itself (a test, a root-only setup) there is nothing to protect.
require_operator() {
    local owner
    [[ "$(id -u)" -eq 0 ]] || return 0
    owner="$(stat -c %U "${PLATFORM_DIR}" 2>/dev/null || true)"
    [[ -n "${owner}" && "${owner}" != root && "${owner}" != UNKNOWN ]] || return 0
    die "run this as '${owner}' (the owner of ${PLATFORM_DIR}), not as root: sudo -u ${owner} vps-platform ${INVOKED_ARGS:-...}"
}
