#!/usr/bin/env bash
# Fixture plugin used only by the tests: it follows the plugin contract.
set -euo pipefail
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
log() { printf '%s\n' "$*"; }
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/settings.sh"
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/compose-check.sh"

case "${1:-}" in
    install)
        mkdir -p "${APP_DIR}"
        HELLO_PASSWORD=""
        settings_load "${APP_DIR}/settings.env" "HELLO_PASSWORD"
        if [[ -z "${HELLO_PASSWORD}" ]]; then
            HELLO_PASSWORD="$(head -c 24 /dev/urandom | base64)"
            settings_save "${APP_DIR}/settings.env" HELLO_PASSWORD
            log "hello: credentials created."
        fi
        compose_check_ports "${PLUGIN_DIR}/compose.yaml"
        log "hello: installed."
        ;;
    status)
        [[ -f "${APP_DIR}/settings.env" ]] || die "hello is not installed."
        log "hello: ready"
        ;;
    backup-paths)
        printf '%s\n' "${APP_DIR}"
        ;;
    *) die "usage: plugin.sh install|status|backup-paths" ;;
esac
