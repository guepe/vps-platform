#!/usr/bin/env bash
# CouchDB plugin: install, status, backup-paths, verify-restore.
set -euo pipefail
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
log() { printf '%s\n' "$*"; }
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/settings.sh"
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/compose-check.sh"
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/outdated.sh"

KEYS="COUCHDB_USER COUCHDB_PASSWORD COUCHDB_ADDRESS COUCHDB_IMAGE"
SETTINGS="${APP_DIR}/settings.env"
PROJECT="vps-platform-couchdb"

compose() {
    COUCHDB_DIR="${APP_DIR}" COUCHDB_UID="$(id -u)" COUCHDB_GID="$(id -g)" \
        COUCHDB_NETWORK="${PROXY_NETWORK}" \
        docker compose --project-name "${PROJECT}" -f "${PLUGIN_DIR}/compose.yaml" --progress quiet "$@"
}

load_settings() {
    COUCHDB_USER="" COUCHDB_PASSWORD="" COUCHDB_ADDRESS="" COUCHDB_IMAGE=""
    settings_load "$1" "${KEYS}"
}

# The admin account lives in local.d, which CouchDB replaces with a hash on first start.
write_admin_ini() {
    local ini="${APP_DIR}/local.d/10-admin.ini"
    [[ ! -e "${ini}" ]] || return 0
    (umask 077 && printf '[couchdb]\nsingle_node = true\n\n[admins]\n%s = %s\n' \
        "${COUCHDB_USER}" "${COUCHDB_PASSWORD}" >"${ini}")
}

# curl_auth: run curl in a container with the credentials passed on stdin, never in argv.
couch_get() { # CONTAINER PATH
    printf 'user = "%s:%s"\n' "${COUCHDB_USER}" "${COUCHDB_PASSWORD}" |
        docker exec -i "$1" curl -sf -K - "http://127.0.0.1:5984$2"
}

case "${1:-}" in
    install | restore)
        # restore: the platform put the files back (settings, data, local.d); this starts them.
        command -v docker >/dev/null || die "Docker is not installed: run init first."
        mkdir -p "${APP_DIR}"
        load_settings "${SETTINGS}"
        if [[ -z "${COUCHDB_PASSWORD}" ]]; then
            COUCHDB_USER="${COUCHDB_USER:-admin}"
            COUCHDB_PASSWORD="$(head -c 32 /dev/urandom | base64 | tr -d '/+=\n')"
            log "couchdb: credentials created."
        fi
        COUCHDB_ADDRESS="${COUCHDB_ADDRESS:-127.0.0.1:5984}"
        COUCHDB_IMAGE="${COUCHDB_IMAGE:-couchdb:3}"
        settings_save "${SETTINGS}" COUCHDB_USER COUCHDB_PASSWORD COUCHDB_ADDRESS COUCHDB_IMAGE
        (umask 077 && mkdir -p "${APP_DIR}/data" "${APP_DIR}/local.d")
        write_admin_ini
        pull_missing_images "${COUCHDB_IMAGE}"
        COUCHDB_DIR="${APP_DIR}" COUCHDB_UID="$(id -u)" COUCHDB_GID="$(id -g)" \
            COUCHDB_NETWORK="${PROXY_NETWORK}" \
            compose_check_ports "${PLUGIN_DIR}/compose.yaml" "${SETTINGS}"
        compose --env-file "${SETTINGS}" up -d --wait >/dev/null
        log "couchdb: installed and ready."
        ;;
    status)
        [[ -f "${SETTINGS}" ]] || die "couchdb is not installed."
        load_settings "${SETTINGS}"
        cid="$(compose --env-file "${SETTINGS}" ps -q couchdb 2>/dev/null || true)"
        [[ -n "${cid}" ]] || die "couchdb is installed but not running."
        health="$(docker inspect --format '{{.State.Health.Status}}' "${cid}")"
        [[ "${health}" == healthy ]] || die "couchdb is ${health}."
        log "couchdb: ready"
        log "  private access: http://${COUCHDB_ADDRESS} (this server only)"
        log "  public route:   vps-platform caddy publish couchdb HOST couchdb-app:5984"
        log "  admin user:     ${COUCHDB_USER} (password: ${SETTINGS})"
        ;;
    images)
        load_settings "${SETTINGS}"
        printf '%s\n' "${COUCHDB_IMAGE:-couchdb:3}"
        ;;
    outdated)
        outdated_images vps-platform-couchdb
        ;;
    update)
        # The images were pulled: install is idempotent and recreates the container if its image changed.
        [[ -f "${SETTINGS}" ]] || die "couchdb is not installed."
        exec "$0" install
        ;;
    remove-plan)
        [[ -z "${2:-}" ]] || exit 65   # no items: only the whole application can be removed
        log "  - stop and delete the CouchDB container"
        ;;
    remove)
        [[ -z "${2:-}" ]] || exit 65   # no items: only the whole application can be removed
        [[ -n "${REMOVED_DIR:-}" ]] || die "couchdb: REMOVED_DIR is missing."
        [[ ! -f "${SETTINGS}" ]] || load_settings "${SETTINGS}"
        compose --env-file "${SETTINGS}" down >/dev/null 2>&1 || true
        mv "${APP_DIR}" "${REMOVED_DIR}/couchdb"
        log "couchdb: removed."
        ;;
    backup-paths)
        printf '%s\n' "${APP_DIR}"
        ;;
    verify-restore)
        # Start the restored data in an isolated container (no port, no network
        # to the platform), then read every database back.
        load_settings "${RESTORED_APP_DIR}/settings.env"
        [[ -n "${COUCHDB_PASSWORD}" ]] || die "couchdb: restored settings have no password."
        [[ -n "$(find "${RESTORED_APP_DIR}/data" -mindepth 1 -maxdepth 1 2>/dev/null | head -n 1)" ]] ||
            die "couchdb: the restored data directory is missing or empty."
        name="${RESTORE_PROJECT}-couchdb"
        trap 'docker rm -f "${name}" >/dev/null 2>&1 || true' EXIT
        docker rm -f "${name}" >/dev/null 2>&1 || true
        docker run -d --name "${name}" --network none --user "$(id -u):$(id -g)" \
            -v "${RESTORED_APP_DIR}/data:/opt/couchdb/data" \
            -v "${RESTORED_APP_DIR}/local.d:/opt/couchdb/etc/local.d" \
            "${COUCHDB_IMAGE:-couchdb:3}" >/dev/null
        ready=0
        for _ in $(seq 1 60); do
            if couch_get "${name}" /_all_dbs >/dev/null 2>&1; then ready=1; break; fi
            sleep 2
        done
        [[ "${ready}" -eq 1 ]] || die "couchdb: the restored instance did not answer with the saved credentials."
        dbs=0 docs=0
        while IFS= read -r db; do
            [[ -n "${db}" ]] || continue
            [[ "${db}" != _* ]] || continue
            n="$(couch_get "${name}" "/${db}" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["doc_count"])')"
            dbs=$((dbs + 1))
            docs=$((docs + n))
        done < <(couch_get "${name}" /_all_dbs | python3 -I -c 'import json,sys; print("\n".join(json.load(sys.stdin)))')
        log "       couchdb: restored instance answers; ${dbs} database(s), ${docs} document(s) read back."
        ;;
    *) printf 'unsupported command\n' >&2; exit 64 ;;
esac
