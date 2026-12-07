#!/usr/bin/env bash
# Shared settings and helpers. Sourced by the commands, never run directly.

# shellcheck disable=SC2034  # used by the command libraries
PLATFORM_DIR="${VPS_PLATFORM_DIR:-/opt/vps-platform}"
# shellcheck disable=SC2034
PROXY_NETWORK="${VPS_PLATFORM_NETWORK:-vps-platform-proxy}"

log() { printf '%s\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
