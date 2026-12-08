#!/usr/bin/env bash
# Rehearse the WordPress plugin (two sites, one MariaDB) against the local Docker
# daemon, in a temporary directory with its own networks and Compose projects.
# Usage: tests/e6-wordpress.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
# has NAME TEXT PATTERN: pass when TEXT contains PATTERN; lacks: when it does not.
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1 (got: $2)"; fi; }
# ok NAME CONDITION...: pass when the command succeeds
ok() { local n="$1"; shift; if "$@"; then pass "${n}"; else fail "${n}"; fi; }
lacks() { if [[ "$2" == *"$3"* ]]; then fail "$1"; else pass "$1"; fi; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/vps-wordpress.XXXXXX")"
export PLATFORM_DIR="${WORK}/platform" APP_DIR="${WORK}/platform/apps/wordpress"
export PLUGIN_DIR="${ROOT}/plugins/wordpress" VPS_PLATFORM_LIB="${ROOT}/lib"
export PROXY_NETWORK="vps-platform-test-proxy" WP_DB_NETWORK_NAME="vps-platform-test-wpdb"
export RESTORE_PROJECT="vps-platform-test-wprestore" RESTORE_DIR="${WORK}/restore"
PLUGIN="${PLUGIN_DIR}/plugin.sh"
mkdir -p "${PLATFORM_DIR}/apps" "${RESTORE_DIR}"

cleanup() {
    local s
    for s in alpha beta; do
        docker rm -f "vps-platform-wp-${s}-wordpress-1" >/dev/null 2>&1 || true
    done
    docker rm -f vps-platform-wordpress-db-mariadb-1 "${RESTORE_PROJECT}-mariadb" >/dev/null 2>&1 || true
    docker network rm "${PROXY_NETWORK}" "${WP_DB_NETWORK_NAME}" >/dev/null 2>&1 || true
    rm -rf "${WORK}"
}
trap cleanup EXIT
docker network create "${PROXY_NETWORK}" >/dev/null

# MariaDB client as a site's own database user (password from its file, env inside the container).
as_site() { # SITE SQL
    docker exec -e MYSQL_PWD="$(cat "${APP_DIR}/sites/$1/db_password")" vps-platform-wordpress-db-mariadb-1 \
        mariadb -u"wp_$1" -N -e "$2"
}
root_sql() { # SQL: the root password is read inside the container
    docker exec vps-platform-wordpress-db-mariadb-1 sh -c 'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb -uroot -N -e "$1"' sh "$1"
}
wp_curl() { docker exec "vps-platform-wp-$1-wordpress-1" curl -s "${@:2}"; }

out="$("${PLUGIN}" install alpha 2>&1)"
has "first site starts MariaDB and runs" "${out}" "wordpress: alpha: running"
out="$("${PLUGIN}" install beta 2>&1)"
has "second site added on the same MariaDB" "${out}" "wordpress: beta: running"
has "one MariaDB for both sites" "$(docker ps -q --filter name=vps-platform-wordpress-db-mariadb | wc -l | tr -d ' ')" 1

dbs="$(root_sql "SHOW DATABASES LIKE 'wp\\_%'")"
has "site alpha has its own database" "${dbs}" wp_alpha
has "site beta has its own database" "${dbs}" wp_beta
ok "each site has its own password" test "$(cat "${APP_DIR}/sites/alpha/db_password")" != "$(cat "${APP_DIR}/sites/beta/db_password")"
has "a site user can use its database" "$(as_site alpha 'SELECT 1')" 1
if as_site alpha 'SHOW TABLES FROM wp_beta' >/dev/null 2>&1; then fail "alpha can read beta's database"; else pass "alpha cannot read beta's database"; fi
if as_site alpha 'CREATE USER x@"%"' >/dev/null 2>&1; then fail "a site user can create users"; else pass "a site user has no administrator rights"; fi
for s in alpha beta; do
    mode="$(stat -c %a "${APP_DIR}/sites/${s}/db_password" 2>/dev/null || stat -f %Lp "${APP_DIR}/sites/${s}/db_password")"
    has "${s}: password file is 0600" "${mode}" 600
done

pw="$(cat "${APP_DIR}/sites/alpha/db_password")"
"${PLUGIN}" install alpha >/dev/null 2>&1
has "rerun keeps the site credentials" "$(cat "${APP_DIR}/sites/alpha/db_password")" "${pw}"

out="$("${PLUGIN}" status)"
has "status lists both sites" "${out}" "2 site(s)"
lacks "status prints no password" "${out}" "${pw}"

# Browser setup, done by script for site alpha only: beta stays uninstalled.
wp_curl alpha -o /dev/null -X POST "http://127.0.0.1/wp-admin/install.php?step=2" \
    -d "weblog_title=Alpha&user_name=admin&admin_password=Str0ng-test-pass-123&admin_password2=Str0ng-test-pass-123&pw_weak=1&admin_email=a@example.org&Submit=Install"
has "alpha setup created its tables" "$(as_site alpha 'SHOW TABLES FROM wp_alpha')" wp_options

# WP-CLI: one command at a time, on one site.
has "wp reads the site's title" "$("${PLUGIN}" wp alpha option get blogname 2>/dev/null)" Alpha
has "wp lists the site's users" "$("${PLUGIN}" wp alpha user list --field=user_login 2>/dev/null)" admin
"${PLUGIN}" wp alpha option update blogdescription "Changed by wp" >/dev/null 2>&1
has "a change made with wp is in the site's database" "$(as_site alpha 'SELECT option_value FROM wp_alpha.wp_options WHERE option_name="blogdescription"')" "Changed by wp"
if "${PLUGIN}" wp beta core is-installed >/dev/null 2>&1; then fail "wp reported an uninstalled site as installed"; else pass "wp passes the command's failure on (beta is not set up)"; fi
if "${PLUGIN}" wp alpha db query 'SHOW TABLES FROM wp_beta' >/dev/null 2>&1; then fail "wp on alpha can read beta's database"; else pass "wp on alpha cannot read beta's database"; fi
out="$("${PLUGIN}" wp nosuch core version 2>&1 || true)"
has "an unknown site is refused" "${out}" "no site named"
out="$("${PLUGIN}" wp alpha 2>&1 || true)"
has "a missing command is explained" "${out}" "usage"
ok "wp left no container running" test -z "$(docker ps -q --filter label=com.docker.compose.service=cli)"

out="$("${PLUGIN}" prepare-backup 2>&1)"
ok "a dump per site" test -s "${APP_DIR}/dumps/alpha/db.sql" -a -s "${APP_DIR}/dumps/beta/db.sql"
inv="$(cat "${APP_DIR}/inventory.txt")"
has "inventory names alpha" "${inv}" "site=alpha"
has "inventory names beta and its database" "${inv}" "database=wp_beta"
paths="$("${PLUGIN}" backup-paths)"
lacks "the live database files are not backed up" "${paths}" mariadb
has "dumps are backed up" "${paths}" "${APP_DIR}/dumps"

# Restore: copy only the backed-up paths, as a snapshot would hold them.
mkdir -p "${WORK}/snapshot"
while IFS= read -r p; do tar -C / -cf - "${p#/}" | tar -C "${WORK}/snapshot" -xf -; done <<<"${paths}"
export RESTORED_APP_DIR="${WORK}/snapshot${APP_DIR}"
out="$("${PLUGIN}" verify-restore)"
has "restored alpha has its tables and address" "${out}" "alpha:"
has "restored alpha reads its siteurl" "${out}" "siteurl http://127.0.0.1"
lacks "the address is printed once" "${out}" "127.0.0.1http"
has "restored beta is an empty, valid site" "${out}" "beta: 0 table(s) imported, setup not completed yet"

rm "${RESTORED_APP_DIR}/dumps/beta/db.sql"
if "${PLUGIN}" verify-restore >/dev/null 2>&1; then fail "a restore with a missing dump was accepted"; else pass "a missing dump is refused"; fi

# A replacement server: no containers, no MariaDB data. Only the backed-up files are there.
for s in alpha beta; do docker rm -f "vps-platform-wp-${s}-wordpress-1" >/dev/null; done
docker rm -f vps-platform-wordpress-db-mariadb-1 >/dev/null
# Emptied, not removed: Docker Desktop on a Mac misses a bind directory recreated at once.
find "${APP_DIR}/mariadb/data" -mindepth 1 -delete
rm -f "${APP_DIR}/mariadb/root_password"
export RESTORED_APP_DIR="${APP_DIR}"
out="$("${PLUGIN}" restore 2>&1)" || fail "restore failed: ${out}"
has "restore brings the first site back" "${out}" "wordpress: alpha: database restored from its dump"
has "restore brings the second site back" "${out}" "wordpress: beta: database restored from its dump"
has "both sites run again" "$("${PLUGIN}" status)" "2 site(s)"
has "alpha has its tables again" "$(as_site alpha 'SHOW TABLES FROM wp_alpha')" wp_options
out="$("${PLUGIN}" restore 2>&1)" || fail "second restore failed: ${out}"
has "a second restore does not overwrite a database that has data" "${out}" "already has data: the dump was not imported"

# A failed dump must stop the backup of this application.
docker stop vps-platform-wordpress-db-mariadb-1 >/dev/null
if "${PLUGIN}" prepare-backup >/dev/null 2>&1; then fail "prepare-backup succeeded with MariaDB down"; else pass "prepare-backup fails when MariaDB is down"; fi
rc=0
"${PLUGIN}" bogus 2>/dev/null || rc=$?
has "unknown command exits 64" "${rc}" 64
