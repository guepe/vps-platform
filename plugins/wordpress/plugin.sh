#!/usr/bin/env bash
# WordPress plugin: any number of sites on one shared MariaDB.
#   install SITE [HOST]   add (or update) a site; the first one starts MariaDB
#   status | backup-paths | prepare-backup | verify-restore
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
SITES_DIR="${APP_DIR}/sites"
DB_NETWORK="${WP_DB_NETWORK_NAME:-vps-platform-wordpress-db}"
KEYS="MARIADB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE"
SITE_KEYS="WP_HOST"

wp_env() {
    export WP_UID WP_GID WP_APP_DIR="${APP_DIR}" WP_DB_NETWORK="${DB_NETWORK}" \
        WP_PROXY_NETWORK="${PROXY_NETWORK}" WP_PLUGIN_DIR="${PLUGIN_DIR}" \
        MARIADB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE
    WP_UID="${WP_RUN_UID:-$(id -u)}" WP_GID="${WP_RUN_GID:-$(id -g)}"
}
db_compose() { wp_env; docker compose --project-name vps-platform-wordpress-db -f "${PLUGIN_DIR}/mariadb.yaml" "$@"; }
site_compose() { # SITE ARGS...
    local site="$1"
    shift
    wp_env
    WP_SITE="${site}" WP_SITE_DIR="${SITES_DIR}/${site}" WP_DB_NAME="$(db_name "${site}")" \
        docker compose --project-name "vps-platform-wp-${site}" -f "${PLUGIN_DIR}/site.yaml" "$@"
}
db_name() { printf 'wp_%s' "${1//-/_}"; }
db_cid() { db_compose ps -q mariadb 2>/dev/null; }
# Run the MariaDB client as root in the container; the password never leaves the container.
db_root() { docker exec -i "$(db_cid)" sh -c 'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb -uroot "$@"' sh "$@"; }
db_root_dump() { docker exec -i "$(db_cid)" sh -c 'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb-dump -uroot "$@"' sh "$@"; }

rand() { head -c 32 /dev/urandom | base64 | tr -d '/+=\n'; }
list_sites() { local d; for d in "${SITES_DIR}"/*/; do [[ -d "${d}" ]] && basename "${d}"; done; return 0; }
valid_site() { [[ "$1" =~ ^[a-z][a-z0-9-]{0,30}$ ]]; }
valid_host() { [[ "$1" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]]; }

load_main() {
    MARIADB_IMAGE="" WORDPRESS_IMAGE="" WORDPRESS_CLI_IMAGE=""
    settings_load "${SETTINGS}" "${KEYS}"
    WORDPRESS_CLI_IMAGE="${WORDPRESS_CLI_IMAGE:-wordpress:cli}"
}

ensure_db() {
    local cid
    mkdir -p "${APP_DIR}"
    load_main
    MARIADB_IMAGE="${MARIADB_IMAGE:-mariadb:11.4}"
    WORDPRESS_IMAGE="${WORDPRESS_IMAGE:-wordpress:6-apache}"
    settings_save "${SETTINGS}" MARIADB_IMAGE WORDPRESS_IMAGE WORDPRESS_CLI_IMAGE
    (umask 077 && mkdir -p "${APP_DIR}/mariadb/data" "${SITES_DIR}")
    if [[ ! -s "${APP_DIR}/mariadb/root_password" ]]; then
        (umask 077 && rand >"${APP_DIR}/mariadb/root_password")
        log "wordpress: database administrator password created."
    fi
    docker network inspect "${DB_NETWORK}" >/dev/null 2>&1 || docker network create "${DB_NETWORK}" >/dev/null
    cid="$(db_cid || true)"
    if [[ -z "${cid}" ]]; then
        wp_env
        compose_check_ports "${PLUGIN_DIR}/mariadb.yaml"
        db_compose up -d --wait >/dev/null
        log "wordpress: MariaDB started."
    fi
}

# create_db_user SITE: database, user and password limited to that database.
create_db_user() {
    local site="$1" db pw pattern
    db="$(db_name "${site}")"
    pw="$(cat "${SITES_DIR}/${site}/db_password")"
    pattern="${db//_/\\_}"   # "_" is a wildcard in GRANT: escape it so the right is for this database only
    db_root <<SQL
CREATE DATABASE IF NOT EXISTS \`${db}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${db}'@'%' IDENTIFIED BY '${pw}';
ALTER USER '${db}'@'%' IDENTIFIED BY '${pw}';
REVOKE ALL PRIVILEGES, GRANT OPTION FROM '${db}'@'%';
GRANT ALL PRIVILEGES ON \`${pattern}\`.* TO '${db}'@'%';
FLUSH PRIVILEGES;
SQL
}

# import_dump SITE: load the site's dump, but never over a database that already has data.
import_dump() {
    local site="$1" db dump tables
    db="$(db_name "${site}")"
    dump="${APP_DIR}/dumps/${site}/db.sql"
    [[ -s "${dump}" ]] || die "wordpress: ${site}: its database dump is missing from the backup."
    tables="$(db_root -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${db}'" </dev/null)"
    if [[ "${tables}" != 0 ]]; then
        log "wordpress: ${site}: database ${db} already has data: the dump was not imported."
        return 0
    fi
    db_root "${db}" <"${dump}"
    log "wordpress: ${site}: database restored from its dump."
}

# bring_up_site SITE HOST RESTORING: credentials, database user, (dump), container, route.
bring_up_site() {
    local site="$1" host="$2" restoring="$3" sdir
    sdir="${SITES_DIR}/${site}"
    (umask 077 && mkdir -p "${sdir}/html")
    if [[ ! -s "${sdir}/db_password" ]]; then
        [[ "${restoring}" -eq 0 ]] || die "wordpress: ${site}: its database password is missing from the backup."
        (umask 077 && rand >"${sdir}/db_password")
        log "wordpress: ${site}: database credentials created."
    fi
    create_db_user "${site}"
    [[ "${restoring}" -eq 0 ]] || import_dump "${site}"
    WP_HOST="${host}"
    if [[ -z "${host}" && -f "${sdir}/settings.env" ]]; then settings_load "${sdir}/settings.env" "${SITE_KEYS}"; fi
    settings_save "${sdir}/settings.env" WP_HOST
    wp_env
    WP_SITE="${site}" WP_SITE_DIR="${sdir}" WP_DB_NAME="$(db_name "${site}")" compose_check_ports "${PLUGIN_DIR}/site.yaml"
    site_compose "${site}" up -d --wait >/dev/null
    if [[ -n "${WP_HOST}" ]]; then
        caddy_publish "wp-${site}" "${WP_HOST}" "wp-${site}:80" >/dev/null
        if [[ "${restoring}" -eq 1 ]]; then
            log "wordpress: ${site}: recovered and ready at https://${WP_HOST}"
        else
            log "wordpress: ${site}: ready at https://${WP_HOST} — finish the setup in the browser."
        fi
    else
        log "wordpress: ${site}: running, with no public route yet. Add one: plugin install wordpress ${site} HOST"
    fi
}

case "${1:-}" in
    install)
        site="${2:-}" host="${3:-}"
        [[ -n "${site}" ]] || die "usage: vps-platform plugin install wordpress SITE [HOST]"
        valid_site "${site}" || die "invalid site name '${site}' (lowercase letters, digits and hyphens, starting with a letter)."
        [[ -z "${host}" ]] || valid_host "${host}" || die "invalid host name '${host}'."
        command -v docker >/dev/null || die "Docker is not installed: run init first."
        ensure_db
        bring_up_site "${site}" "${host}" 0
        ;;
    restore)
        # The platform put the files back (settings, sites, dumps). Start a new MariaDB,
        # re-create each site's database user, import its dump, start the site.
        [[ -f "${SETTINGS}" ]] || die "wordpress: the restored settings are missing."
        command -v docker >/dev/null || die "Docker is not installed: run init first."
        ensure_db
        # Read the whole list first: docker commands in the loop would swallow a piped list.
        restored_sites=()
        while IFS= read -r site; do [[ -z "${site}" ]] || restored_sites+=("${site}"); done < <(list_sites)
        [[ "${#restored_sites[@]}" -gt 0 ]] || die "wordpress: the restored files hold no site."
        for site in "${restored_sites[@]}"; do
            bring_up_site "${site}" "" 1
        done
        ;;
    status)
        [[ -f "${SETTINGS}" ]] || die "wordpress is not installed."
        load_main
        cid="$(db_cid || true)"
        [[ -n "${cid}" && "$(docker inspect --format '{{.State.Health.Status}}' "${cid}")" == healthy ]] || die "MariaDB is not healthy."
        log "wordpress: MariaDB ready"
        n=0
        status_sites=()
        while IFS= read -r site; do [[ -z "${site}" ]] || status_sites+=("${site}"); done < <(list_sites)
        for site in ${status_sites[@]+"${status_sites[@]}"}; do
            WP_HOST=""
            settings_load "${SITES_DIR}/${site}/settings.env" "${SITE_KEYS}"
            scid="$(site_compose "${site}" ps -q wordpress 2>/dev/null || true)"
            health="stopped"
            [[ -z "${scid}" ]] || health="$(docker inspect --format '{{.State.Health.Status}}' "${scid}")"
            [[ "${health}" == healthy ]] || die "site ${site} is ${health}."
            where="no public route"
            [[ -z "${WP_HOST}" ]] || where="https://${WP_HOST}"
            log "  site ${site}: ready · database $(db_name "${site}") · ${where}"
            n=$((n + 1))
        done
        log "  ${n} site(s)"
        ;;
    wp)
        # vps-platform plugin run wordpress wp SITE WP-CLI-ARGS...  (for example: wp blog plugin list)
        site="${2:-}"
        [[ -n "${site}" ]] || die "usage: vps-platform plugin run wordpress wp SITE COMMAND... (for example: wp blog plugin list)"
        valid_site "${site}" || die "invalid site name '${site}'."
        [[ -d "${SITES_DIR}/${site}/html" ]] || die "wordpress: no site named '${site}'."
        shift 2
        [[ $# -gt 0 ]] || die "usage: vps-platform plugin run wordpress wp ${site} COMMAND... (for example: option get siteurl)"
        load_main
        [[ -n "$(db_cid || true)" ]] || die "wordpress: MariaDB is not running."
        # Run as the owner of the site's files, whoever types the command: WP-CLI refuses root.
        WP_RUN_UID="$(stat -c %u "${SITES_DIR}/${site}/html" 2>/dev/null || stat -f %u "${SITES_DIR}/${site}/html")"
        WP_RUN_GID="$(stat -c %g "${SITES_DIR}/${site}/html" 2>/dev/null || stat -f %g "${SITES_DIR}/${site}/html")"
        export WP_RUN_UID WP_RUN_GID
        wp_flags=()
        [[ -t 0 ]] || wp_flags=(-T)
        site_compose "${site}" --profile cli run --rm ${wp_flags[@]+"${wp_flags[@]}"} cli wp "$@"
        ;;
    backup-paths)
        printf '%s\n' "${APP_DIR}/settings.env" "${SITES_DIR}" "${APP_DIR}/dumps" "${APP_DIR}/inventory.txt"
        ;;
    prepare-backup)
        # One consistent dump per site, written next to the files. A failure stops this
        # application's backup, so a stale dump is never saved as if it were current.
        [[ -f "${SETTINGS}" ]] || die "wordpress is not installed."
        load_main
        cid="$(db_cid || true)"
        [[ -n "${cid}" ]] || die "MariaDB is not running: cannot dump the sites."
        mkdir -p "${APP_DIR}/dumps"
        inv="$(mktemp "${APP_DIR}/inventory.XXXXXX")"
        {
            printf '# site, public host, database, WordPress version, image\n'
        } >"${inv}"
        version_of() { sed -n "s/^\$wp_version = '\(.*\)';/\1/p" "${SITES_DIR}/$1/html/wp-includes/version.php" 2>/dev/null || true; }
        while IFS= read -r site; do
            [[ -n "${site}" ]] || continue
            db="$(db_name "${site}")"
            out="${APP_DIR}/dumps/${site}"
            (umask 077 && mkdir -p "${out}")
            non_innodb="$(db_root -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${db}' AND table_type='BASE TABLE' AND engine <> 'InnoDB'" </dev/null)"
            mode=(--single-transaction)
            [[ "${non_innodb}" == 0 ]] || mode=(--lock-tables)
            (umask 077 && db_root_dump "${mode[@]}" --quick --routines --events --triggers \
                --default-character-set=utf8mb4 "${db}" </dev/null >"${out}/db.sql.tmp")
            [[ -s "${out}/db.sql.tmp" ]] || die "the dump of ${site} is empty."
            mv "${out}/db.sql.tmp" "${out}/db.sql"
            (umask 077 && db_root -N -e "SHOW CREATE USER '${db}'@'%'; SHOW GRANTS FOR '${db}'@'%'" </dev/null | sed 's/$/;/' >"${out}/grants.sql")
            WP_HOST=""
            settings_load "${SITES_DIR}/${site}/settings.env" "${SITE_KEYS}"
            printf 'site=%s host=%s database=%s wordpress=%s image=%s\n' "${site}" "${WP_HOST:--}" "${db}" \
                "$(version_of "${site}")" "${WORDPRESS_IMAGE}" >>"${inv}"
        done < <(list_sites)
        chmod 600 "${inv}"
        mv "${inv}" "${APP_DIR}/inventory.txt"
        ;;
    verify-restore)
        # Import every restored dump into a throwaway MariaDB with no network, then read it back.
        rdir="${RESTORED_APP_DIR}"
        [[ -f "${rdir}/inventory.txt" ]] || die "wordpress: the restored inventory is missing."
        MARIADB_IMAGE="mariadb:11.4"
        settings_load "${rdir}/settings.env" "${KEYS}"
        name="${RESTORE_PROJECT}-mariadb"
        tmp="$(mktemp -d "${RESTORE_DIR:-${TMPDIR:-/tmp}}/wp-verify.XXXXXX")"
        trap 'docker rm -f "${name}" >/dev/null 2>&1 || true; rm -rf "${tmp}"' EXIT
        docker rm -f "${name}" >/dev/null 2>&1 || true
        docker run -d --name "${name}" --network none --user "$(id -u):$(id -g)" \
            -e MARIADB_ALLOW_EMPTY_ROOT_PASSWORD=1 -v "${tmp}:/var/lib/mysql" "${MARIADB_IMAGE}" >/dev/null
        ready=0
        for _ in $(seq 1 60); do
            # The image starts a temporary server to initialize, then the real one: wait for the second.
            if [[ "$(docker logs "${name}" 2>&1 | grep -c 'ready for connections')" -ge 2 ]]; then ready=1; break; fi
            sleep 2
        done
        [[ "${ready}" -eq 1 ]] || die "wordpress: the throwaway MariaDB did not start."
        count=0
        for sdir in "${rdir}/sites"/*/; do
            [[ -d "${sdir}" ]] || continue
            site="$(basename "${sdir}")"
            db="$(db_name "${site}")"
            dump="${rdir}/dumps/${site}/db.sql"
            [[ -s "${dump}" ]] || die "wordpress: ${site}: its database dump is missing from the backup."
            [[ -f "${sdir}/html/wp-config.php" ]] || die "wordpress: ${site}: wp-config.php is missing from the restored files."
            docker exec -i "${name}" mariadb -uroot -e "CREATE DATABASE \`${db}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci"
            docker exec -i "${name}" mariadb -uroot "${db}" <"${dump}"
            tables="$(docker exec -i "${name}" mariadb -uroot -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${db}'")"
            url="$(docker exec -i "${name}" mariadb -uroot -N -e "SELECT option_value FROM \`${db}\`.wp_options WHERE option_name='siteurl'" 2>/dev/null || true)"
            detail="setup not completed yet"
            [[ -z "${url}" ]] || detail="siteurl ${url}"
            log "       wordpress: ${site}: ${tables} table(s) imported, ${detail}."
            count=$((count + 1))
        done
        [[ "${count}" -gt 0 ]] || die "wordpress: the backup holds no site."
        ;;
    *) printf 'unsupported command\n' >&2; exit 64 ;;
esac
