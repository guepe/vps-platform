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
    images)
        printf '%s\n' "${HELLO_IMAGES:-fixture/one:1}"
        ;;
    outdated)
        # The test says what is behind by writing lines "REF OLD NEW" in this file; update clears it.
        [[ ! -f "${APP_DIR}/outdated" ]] || cat "${APP_DIR}/outdated"
        ;;
    update)
        [[ ! -f "${APP_DIR}/fail-update" ]] || die "hello: update failed."
        date +%s%N >>"${APP_DIR}/updated"
        rm -f "${APP_DIR}/outdated"
        ;;
    remove-plan)
        [[ -z "${2:-}" || "${HELLO_ITEMS:-0}" == 1 ]] || exit 65   # items only when a test asks for them
        [[ -z "${2:-}" ]] || log "  - (fixture) remove the item ${2}"
        log "  - (fixture) stop hello"
        ;;
    remove)
        if [[ -n "${2:-}" ]]; then
            [[ "${HELLO_ITEMS:-0}" == 1 ]] || exit 65   # items only when a test asks for them
            mv "${APP_DIR}/items/${2}" "${REMOVED_DIR}/${2}"
            exit 0
        fi
        [[ -n "${REMOVED_DIR:-}" ]] || die "hello: REMOVED_DIR is missing."
        date +%s >"${APP_DIR}/stopped-by-remove"
        mv "${APP_DIR}" "${REMOVED_DIR}/hello"
        ;;
    restore)
        # The platform put the files back: record that the plugin finished the job.
        [[ -f "${APP_DIR}/settings.env" ]] || die "hello: restored settings are missing."
        date +%s >"${APP_DIR}/recovered"
        log "hello: recovered."
        ;;
    prepare-backup)
        # An export written just before the backup; the flag file makes it fail.
        [[ ! -f "${APP_DIR}/fail-prepare" ]] || die "hello: cannot prepare."
        date +%s%N >"${APP_DIR}/export.txt"
        ;;
    verify-restore)
        # The platform restored a snapshot into RESTORED_APP_DIR: check the data is usable.
        HELLO_PASSWORD=""
        settings_load "${RESTORED_APP_DIR}/settings.env" "HELLO_PASSWORD"
        [[ -n "${HELLO_PASSWORD}" ]] || die "hello: restored settings have no password."
        log "       hello: restored credentials are readable."
        ;;
    *) printf 'unsupported command\n' >&2; exit 64 ;;
esac
