#!/usr/bin/env bash
# Odoo plugin: one fresh Odoo instance with its own PostgreSQL.
#   install [HOST] | status | backup-paths | prepare-backup | verify-restore
set -euo pipefail
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
log() { printf '%s\n' "$*"; }
# shellcheck disable=SC2034  # read by caddy.sh
ROOT="$(dirname "${VPS_PLATFORM_LIB}")"
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/settings.sh"
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/compose-check.sh"
# shellcheck source=/dev/null
. "${VPS_PLATFORM_LIB}/caddy.sh"

SETTINGS="${APP_DIR}/settings.env"
KEYS="POSTGRES_IMAGE ODOO_IMAGE ODOO_ADDRESS ODOO_LIST_DB ODOO_MASTER_PASSWORD ODOO_HOST"
PROJECT="vps-platform-odoo"

odoo_env() {
    export ODOO_UID ODOO_GID ODOO_APP_DIR="${APP_DIR}" ODOO_PROXY_NETWORK="${PROXY_NETWORK}" \
        POSTGRES_IMAGE ODOO_IMAGE ODOO_ADDRESS
    ODOO_UID="$(id -u)" ODOO_GID="$(id -g)"
}
compose() { odoo_env; docker compose --project-name "${PROJECT}" -f "${PLUGIN_DIR}/compose.yaml" "$@"; }
service_cid() { compose ps -q "$1" 2>/dev/null; }
rand() { head -c 32 /dev/urandom | base64 | tr -d '/+=\n'; }
load_settings() {
    POSTGRES_IMAGE="" ODOO_IMAGE="" ODOO_ADDRESS="" ODOO_LIST_DB="" ODOO_MASTER_PASSWORD="" ODOO_HOST=""
    settings_load "$1" "${KEYS}"
}
# addons_path_value: Odoo finds modules one level down in each addons path. The addons folder
# itself is one path, and so is every folder in it that holds modules (a cloned repository),
# so `git clone URL apps/odoo/addons/NAME` is enough. Hidden folders and names that could
# break the comma-separated list are left out.
addons_path_value() {
    local value="/mnt/extra-addons" d name m
    for d in "${APP_DIR}/addons"/*/; do
        [[ -d "${d}" ]] || continue
        name="$(basename "${d}")"
        [[ ! -f "${d}__manifest__.py" ]] || continue   # a module itself, found through the folder path
        if [[ ! "${name}" =~ ^[A-Za-z0-9._-]+$ ]]; then
            log "odoo: skipped the addons folder '${name}': use letters, digits, dot, dash and underscore only." >&2
            continue
        fi
        for m in "${d}"*/; do
            if [[ -f "${m}__manifest__.py" ]]; then
                value="${value},/mnt/extra-addons/${name}"
                break
            fi
        done
    done
    printf '%s' "${value}"
}

# The PostgreSQL client in the container uses the local socket, which trusts the container itself.
pg() { docker exec -i "$(service_cid postgres)" "$@"; }
list_databases() {
    pg psql -U odoo -d postgres -AtX -c \
        "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1" </dev/null
}

case "${1:-}" in
    install | restore)
        # restore: the platform put the files back (settings, filestore, addons, dumps).
        # Start a new PostgreSQL with the restored password, load each dump, then start Odoo.
        restoring=0
        if [[ "${1}" == restore ]]; then
            restoring=1
            [[ -f "${SETTINGS}" && -s "${APP_DIR}/db_password" ]] || die "odoo: the restored settings or database password are missing."
        fi
        host="${2:-}"
        [[ -z "${host}" ]] || [[ "${host}" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || die "invalid host name '${host}'."
        command -v docker >/dev/null || die "Docker is not installed: run init first."
        mkdir -p "${APP_DIR}"
        load_settings "${SETTINGS}"
        POSTGRES_IMAGE="${POSTGRES_IMAGE:-postgres:16}"
        ODOO_IMAGE="${ODOO_IMAGE:-odoo:19.0}"
        ODOO_ADDRESS="${ODOO_ADDRESS:-127.0.0.1:8069}"
        ODOO_LIST_DB="${ODOO_LIST_DB:-yes}"
        [[ -z "${host}" ]] || ODOO_HOST="${host}"
        if [[ -z "${ODOO_MASTER_PASSWORD}" ]]; then
            ODOO_MASTER_PASSWORD="$(rand)"
            log "odoo: master password created."
        fi
        settings_save "${SETTINGS}" POSTGRES_IMAGE ODOO_IMAGE ODOO_ADDRESS ODOO_LIST_DB ODOO_MASTER_PASSWORD ODOO_HOST
        (umask 077 && mkdir -p "${APP_DIR}/filestore" "${APP_DIR}/addons")
        if [[ ! -s "${APP_DIR}/db_password" ]]; then
            (umask 077 && rand >"${APP_DIR}/db_password")
            log "odoo: database credentials created."
        fi
        # odoo.conf is generated from the settings each time; edit settings.env, not this file.
        listdb="True"
        [[ "${ODOO_LIST_DB}" == yes ]] || listdb="False"
        addons_path="$(addons_path_value)"
        (umask 077 && printf '[options]\nadmin_passwd = %s\nproxy_mode = True\nlist_db = %s\ndata_dir = /var/lib/odoo\naddons_path = %s\n' \
            "${ODOO_MASTER_PASSWORD}" "${listdb}" "${addons_path}" >"${APP_DIR}/odoo.conf.tmp")
        log "odoo: addons: ${addons_path//\/mnt\/extra-addons/addons}"
        conf_changed=1
        if [[ -f "${APP_DIR}/odoo.conf" ]] && cmp -s "${APP_DIR}/odoo.conf.tmp" "${APP_DIR}/odoo.conf"; then conf_changed=0; fi
        mv "${APP_DIR}/odoo.conf.tmp" "${APP_DIR}/odoo.conf"
        odoo_env
        compose_check_ports "${PLUGIN_DIR}/compose.yaml"
        compose up -d --wait postgres >/dev/null
        if [[ "${restoring}" -eq 1 ]]; then
            n=0
            for dump in "${APP_DIR}"/dumps/*.dump; do
                [[ -s "${dump}" ]] || continue
                db="$(basename "${dump}" .dump)"
                if [[ -n "$(pg psql -U odoo -d postgres -AtX -c "SELECT 1 FROM pg_database WHERE datname='${db}'" </dev/null)" ]]; then
                    log "odoo: database ${db} already exists: its dump was not loaded."
                else
                    pg createdb -U odoo "${db}" </dev/null
                    pg pg_restore -U odoo --no-owner -d "${db}" <"${dump}"
                    log "odoo: database ${db} restored from its dump."
                fi
                n=$((n + 1))
            done
            if [[ "${n}" -eq 0 ]] && grep -q '^database=' "${APP_DIR}/inventory.txt" 2>/dev/null; then
                die "odoo: the inventory lists a database but the backup holds no dump."
            fi
        fi
        compose up -d --wait >/dev/null
        # Odoo reads its configuration only at start: restart it when the file changed.
        if [[ "${conf_changed}" -eq 1 && -n "$(service_cid odoo || true)" ]]; then compose restart odoo >/dev/null; fi
        compose up -d --wait >/dev/null
        if [[ -n "${ODOO_HOST}" ]]; then
            caddy_publish odoo "${ODOO_HOST}" odoo-app:8069 >/dev/null
            if [[ "${restoring}" -eq 1 ]]; then
                log "odoo: recovered and ready at https://${ODOO_HOST}"
            else
                log "odoo: ready at https://${ODOO_HOST} — create the database in the browser with the master password."
            fi
        else
            log "odoo: ready at http://${ODOO_ADDRESS} (this server only). Add a public route: plugin install odoo HOST"
        fi
        ;;
    status)
        [[ -f "${SETTINGS}" ]] || die "odoo is not installed."
        load_settings "${SETTINGS}"
        for svc in postgres odoo; do
            cid="$(service_cid "${svc}" || true)"
            [[ -n "${cid}" ]] || die "odoo: ${svc} is not running."
            health="$(docker inspect --format '{{.State.Health.Status}}' "${cid}")"
            [[ "${health}" == healthy ]] || die "odoo: ${svc} is ${health}."
        done
        dbs="$(list_databases | wc -l | tr -d ' ')"
        log "odoo: ready"
        log "  private access: http://${ODOO_ADDRESS} (this server only)"
        log "  public route:   ${ODOO_HOST:+https://${ODOO_HOST}}"
        log "  databases:      ${dbs} (create one in the browser if there is none)"
        log "  master password: in ${SETTINGS}"
        ;;
    backup-paths)
        printf '%s\n' "${SETTINGS}" "${APP_DIR}/db_password" "${APP_DIR}/odoo.conf" "${APP_DIR}/addons" \
            "${APP_DIR}/filestore" "${APP_DIR}/dumps" "${APP_DIR}/inventory.txt"
        ;;
    prepare-backup)
        # One consistent dump per database (custom format), written before the filestore is copied.
        [[ -f "${SETTINGS}" ]] || die "odoo is not installed."
        load_settings "${SETTINGS}"
        [[ -n "$(service_cid postgres || true)" ]] || die "PostgreSQL is not running: cannot dump the databases."
        mkdir -p "${APP_DIR}/dumps"
        inv="$(mktemp "${APP_DIR}/inventory.XXXXXX")"
        pgver="$(pg psql -U odoo -d postgres -AtX -c 'SHOW server_version' </dev/null)"
        odver="$(docker exec "$(service_cid odoo)" odoo --version 2>/dev/null | tr -d '\r' || true)"
        printf '# database, public host, Odoo, PostgreSQL, image\n' >"${inv}"
        rm -f "${APP_DIR}"/dumps/*.dump
        while IFS= read -r db; do
            [[ -n "${db}" ]] || continue
            (umask 077 && pg pg_dump -U odoo --format=custom "${db}" </dev/null >"${APP_DIR}/dumps/${db}.dump.tmp")
            [[ -s "${APP_DIR}/dumps/${db}.dump.tmp" ]] || die "the dump of ${db} is empty."
            mv "${APP_DIR}/dumps/${db}.dump.tmp" "${APP_DIR}/dumps/${db}.dump"
            printf 'database=%s host=%s odoo=%s postgres=%s image=%s\n' "${db}" "${ODOO_HOST:--}" "${odver:-unknown}" "${pgver}" "${ODOO_IMAGE}" >>"${inv}"
        done < <(list_databases)
        for a in "${APP_DIR}"/addons/*/; do
            [[ -d "${a}.git" ]] || continue
            printf 'addon=%s commit=%s\n' "$(basename "${a}")" "$(git -C "${a}" rev-parse HEAD 2>/dev/null || echo unknown)" >>"${inv}"
        done
        chmod 600 "${inv}"
        mv "${inv}" "${APP_DIR}/inventory.txt"
        ;;
    verify-restore)
        # Restore every dump into a throwaway PostgreSQL with no network, then read it back.
        rdir="${RESTORED_APP_DIR}"
        [[ -f "${rdir}/inventory.txt" ]] || die "odoo: the restored inventory is missing."
        POSTGRES_IMAGE="postgres:16"
        settings_load "${rdir}/settings.env" "${KEYS}"
        [[ -d "${rdir}/filestore" ]] || die "odoo: the restored filestore directory is missing."
        name="${RESTORE_PROJECT}-postgres"
        trap 'docker rm -f "${name}" >/dev/null 2>&1 || true' EXIT
        docker rm -f "${name}" >/dev/null 2>&1 || true
        docker run -d --name "${name}" --network none -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_USER=odoo \
            --tmpfs /var/lib/postgresql/data "${POSTGRES_IMAGE}" >/dev/null
        ready=0
        for _ in $(seq 1 60); do
            # The image starts a temporary server to initialize, then the real one: wait for the second.
            if [[ "$(docker logs "${name}" 2>&1 | grep -c 'ready to accept connections')" -ge 2 ]]; then ready=1; break; fi
            sleep 2
        done
        [[ "${ready}" -eq 1 ]] || die "odoo: the throwaway PostgreSQL did not start."
        count=0
        for dump in "${rdir}"/dumps/*.dump; do
            [[ -s "${dump}" ]] || continue
            db="$(basename "${dump}" .dump)"
            docker exec "${name}" createdb -U odoo "${db}"
            docker exec -i "${name}" pg_restore -U odoo --no-owner -d "${db}" <"${dump}"
            users="$(docker exec "${name}" psql -U odoo -d "${db}" -AtX -c 'SELECT count(*) FROM res_users')"
            modules="$(docker exec "${name}" psql -U odoo -d "${db}" -AtX -c "SELECT count(*) FROM ir_module_module WHERE state='installed'")"
            partners="$(docker exec "${name}" psql -U odoo -d "${db}" -AtX -c 'SELECT count(*) FROM res_partner')"
            company="$(docker exec "${name}" psql -U odoo -d "${db}" -AtX -c 'SELECT name FROM res_company ORDER BY id LIMIT 1')"
            log "       odoo: ${db}: ${users} user(s), ${partners} partner(s), ${modules} installed module(s), company '${company}'."
            count=$((count + 1))
        done
        if [[ "${count}" -eq 0 ]]; then
            # A fresh instance with no database yet is valid, but it must say so in its inventory.
            if grep -q '^database=' "${rdir}/inventory.txt"; then die "odoo: the inventory lists a database but no dump was restored."; fi
            log "       odoo: no database yet (nothing to restore)."
        fi
        ;;
    *) printf 'unsupported command\n' >&2; exit 64 ;;
esac
