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
    for s in alpha beta gamma; do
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
# An import cut short leaves a half-loaded database and its marker: the next restore loads it again.
count_tables() { as_site alpha "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='wp_alpha'"; }
full_tables="$(count_tables)"
as_site alpha 'DROP TABLE wp_alpha.wp_options'
: >"${APP_DIR}/.importing-alpha"
out="$("${PLUGIN}" restore 2>&1)" || fail "restore after an interrupted import failed: ${out}"
has "a cut-short import is noticed" "${out}" "an earlier import was interrupted"
ok "and the database has all its tables again" test "$(count_tables)" = "${full_tables}"
has "wp_options is back" "$(as_site alpha 'SHOW TABLES FROM wp_alpha')" wp_options
ok "the marker is gone" test ! -e "${APP_DIR}/.importing-alpha"

# A failed dump must stop the backup of this application.
docker stop vps-platform-wordpress-db-mariadb-1 >/dev/null
if "${PLUGIN}" prepare-backup >/dev/null 2>&1; then fail "prepare-backup succeeded with MariaDB down"; else pass "prepare-backup fails when MariaDB is down"; fi
rc=0
"${PLUGIN}" bogus 2>/dev/null || rc=$?
has "unknown command exits 64" "${rc}" 64

# ---------------------------------------------------------------------------
# Import: replace a site's database and files with those of an existing site.
# The "foreign" site is alpha, dressed as another host's export: other table prefix,
# its own wp-config.php, a marker file, wrapped in public_html/.
# ---------------------------------------------------------------------------
docker start vps-platform-wordpress-db-mariadb-1 >/dev/null
for _ in $(seq 1 30); do
    [[ "$(docker inspect --format '{{.State.Health.Status}}' vps-platform-wordpress-db-mariadb-1)" == healthy ]] && break
    sleep 2
done
"${PLUGIN}" install gamma >/dev/null 2>&1
has "a new site has no tables yet" "$(root_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='wp_gamma'")" 0

F="${WORK}/foreign"
mkdir -p "${F}/public_html"
cp -a "${APP_DIR}/sites/alpha/html/." "${F}/public_html/"
echo "from the old host" >"${F}/public_html/marker.txt"
printf '<?php\ndefine("DB_PASSWORD", "FOREIGN_SECRET");\n' >"${F}/public_html/wp-config.php"
tar -czf "${F}/site.tar.gz" -C "${F}" public_html
docker exec vps-platform-wordpress-db-mariadb-1 sh -c 'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb-dump -uroot --single-transaction wp_alpha' |
    sed 's/wp_/xyz_/g' >"${F}/dump.sql"
gzip -c "${F}/dump.sql" >"${F}/dump.sql.gz"
gamma_tables() { root_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='wp_gamma'"; }

echo "-- bad files are refused before anything is touched"
printf 'PK\003\004zip' >"${F}/site.zip"
out="$("${PLUGIN}" import gamma "${F}/dump.sql.gz" "${F}/site.zip" 2>&1 || true)"
has "a zip archive is refused" "${out}" "zip is not supported"
printf '\0\0\0\0binary' >"${F}/binary.sql"
out="$("${PLUGIN}" import gamma "${F}/binary.sql" "${F}/site.tar.gz" 2>&1 || true)"
has "a binary file is not taken for a dump" "${out}" "does not look like an SQL dump"
echo "just text" >"${F}/notes.txt"
out="$("${PLUGIN}" import gamma "${F}/dump.sql" "${F}/notes.txt" 2>&1 || true)"
has "a file that is not a tar is refused" "${out}" "not a tar archive"
out="$("${PLUGIN}" import nosuch "${F}/dump.sql" "${F}/site.tar.gz" 2>&1 || true)"
has "an unknown site is refused" "${out}" "no site named"
out="$("${PLUGIN}" import gamma "${F}/dump.sql" 2>&1 || true)"
has "missing arguments are explained" "${out}" "usage"
has "the site was not touched by any of them" "$(gamma_tables)" 0

echo "-- a complete import: gzip dump, gzip archive, other prefix"
out="$("${PLUGIN}" import gamma "${F}/dump.sql.gz" "${F}/site.tar.gz" 2>&1)" || fail "import failed: ${out}"
has "the table prefix of the dump is detected" "${out}" "table prefix of the dump: xyz_"
has "the archive is recognised as a complete site" "${out}" "complete site found"
has "the prefix is kept in the site's settings" "$(cat "${APP_DIR}/sites/gamma/settings.env")" "WP_TABLE_PREFIX=xyz_"
has "the tables arrived with their prefix" "$(as_site gamma 'SHOW TABLES FROM wp_gamma')" xyz_options
has "WordPress reads the imported content through the new prefix" "$("${PLUGIN}" wp gamma option get blogname 2>/dev/null)" Alpha
ok "the old host's files arrived" test -f "${APP_DIR}/sites/gamma/html/marker.txt"
if grep -q FOREIGN_SECRET "${APP_DIR}/sites/gamma/html/wp-config.php"; then fail "the old host's wp-config.php replaced the platform's"; else pass "the platform's wp-config.php was kept, not the old host's"; fi
ok "the site runs after the import" test -n "$(docker ps -q --filter name=vps-platform-wp-gamma-wordpress)"
ok "the imported database is read by the site user only (not root's)" test "$(as_site gamma 'SELECT 1')" = 1

echo "-- importing again over data needs --replace"
out="$("${PLUGIN}" import gamma "${F}/dump.sql" "${F}/site.tar.gz" 2>&1 || true)"
has "a site with data is not overwritten without --replace" "${out}" "already has data"

echo "-- a failing import puts the previous database back"
{ cat "${F}/dump.sql"; printf '\nTHIS IS NOT SQL;\n'; } >"${F}/broken.sql"
out="$("${PLUGIN}" import gamma "${F}/broken.sql" "${F}/site.tar.gz" --replace 2>&1 || true)"
has "the failure is reported" "${out}" "import failed"
has "the previous database was put back" "${out}" "previous database was put back"
has "the site still has its content" "$("${PLUGIN}" wp gamma option get blogname 2>/dev/null)" Alpha
ok "the site runs again" test -n "$(docker ps -q --filter name=vps-platform-wp-gamma-wordpress)"

echo "-- replace: bzip2 archive, plain dump; what was there is kept aside"
echo "second version" >"${F}/public_html/marker2.txt"
tar -cjf "${F}/site.tar.bz2" -C "${F}" public_html
out="$("${PLUGIN}" import gamma "${F}/dump.sql" "${F}/site.tar.bz2" --replace 2>&1)" || fail "replace failed: ${out}"
has "a bzip2 archive is read" "${out}" "bzip2"
ok "the new files are there" test -f "${APP_DIR}/sites/gamma/html/marker2.txt"
ok "the previous files were moved aside, not deleted" test -f "$(find "${APP_DIR}/import-previous" -name marker.txt -path '*/html/*' | head -n 1)"
ok "the previous database was saved" test -s "$(find "${APP_DIR}/import-previous" -name db.sql | head -n 1)"
has "the import tells where the previous copy is" "${out}" "import-previous"

echo "-- a bzip2 dump with a bzip2 archive"
bzip2 -c "${F}/dump.sql" >"${F}/dump.sql.bz2"
out="$("${PLUGIN}" import gamma "${F}/dump.sql.bz2" "${F}/site.tar.bz2" --replace 2>&1)" || fail "bz2 import failed: ${out}"
has "a bzip2 dump is read" "${out}" "1 dump(s): bzip2 -dc"
has "and imported" "$("${PLUGIN}" wp gamma option get blogname 2>/dev/null)" Alpha

echo "-- an export split in a structure file and a data file, in different formats"
mdump() { docker exec vps-platform-wordpress-db-mariadb-1 sh -c 'MYSQL_PWD="$(cat /run/secrets/mariadb_root_password)" exec mariadb-dump -uroot --single-transaction "$@"' sh "$@" wp_alpha; }
mdump --no-data | sed 's/wp_/xyz_/g' | bzip2 -c >"${F}/structure.sql.bz2"
mdump --no-create-info | sed 's/wp_/xyz_/g' | gzip -c >"${F}/data.sql.gz"
out="$("${PLUGIN}" import gamma "${F}/structure.sql.bz2" "${F}/data.sql.gz" "${F}/site.tar.bz2" --replace 2>&1)" || fail "split import failed: ${out}"
has "both dumps are recognised" "${out}" "2 dump(s): bzip2 -dc, gzip -dc"
has "the prefix is found in the structure file" "${out}" "table prefix of the dump: xyz_"
has "the data of the second file arrived" "$("${PLUGIN}" wp gamma option get blogname 2>/dev/null)" Alpha
has "the posts arrived too" "$("${PLUGIN}" wp gamma post list --field=ID 2>/dev/null)" "1"
out="$("${PLUGIN}" import gamma "${F}/structure.sql.bz2" "${F}/missing.sql" "${F}/site.tar.bz2" --replace 2>&1 || true)"
has "a missing second dump is reported before anything changes" "${out}" "dump not found"
has "and the site is intact" "$("${PLUGIN}" wp gamma option get blogname 2>/dev/null)" Alpha

echo "-- an archive with only wp-content"
mkdir -p "${F}/wpc/wp-content/uploads"
echo "uploaded" >"${F}/wpc/wp-content/uploads/hello.txt"
tar -czf "${F}/content.tar.gz" -C "${F}/wpc" wp-content
out="$("${PLUGIN}" import gamma "${F}/dump.sql" "${F}/content.tar.gz" --replace 2>&1)" || fail "content import failed: ${out}"
has "only wp-content is recognised" "${out}" "only wp-content found"
ok "the uploads arrived" test -f "${APP_DIR}/sites/gamma/html/wp-content/uploads/hello.txt"
ok "WordPress itself was kept" test -f "${APP_DIR}/sites/gamma/html/wp-includes/version.php"

echo "-- the imported site backs up and restores with its own prefix"
"${PLUGIN}" prepare-backup >/dev/null 2>&1
paths="$("${PLUGIN}" backup-paths)"
rm -rf "${WORK}/snapshot2"
mkdir -p "${WORK}/snapshot2"
while IFS= read -r p; do tar -C / -cf - "${p#/}" | tar -C "${WORK}/snapshot2" -xf -; done <<<"${paths}"
export RESTORED_APP_DIR="${WORK}/snapshot2${APP_DIR}"
out="$("${PLUGIN}" verify-restore 2>&1)" || fail "verify-restore failed: ${out}"
has "the restore check reads the imported site through its prefix" "${out}" "gamma: "
has "and finds its address" "$(grep 'gamma:' <<<"${out}")" "siteurl"
ok "import leaves no temporary directory" test -z "$(find "${APP_DIR}" -maxdepth 1 -name 'import-tmp.*' -print -quit)"

# ---------------------------------------------------------------------------
# Updates: the images are listed, and a newer MariaDB image is picked up without touching the sites.
# ---------------------------------------------------------------------------
imgs="$("${PLUGIN}" images)"
has "the plugin lists MariaDB" "${imgs}" "mariadb:11.4"
has "and WordPress" "${imgs}" "wordpress:6-apache"
has "and WP-CLI" "${imgs}" "wordpress:cli"
"${PLUGIN}" outdated >/dev/null 2>&1 || fail "outdated must succeed when nothing is behind"
ok "nothing is behind at first" test -z "$("${PLUGIN}" outdated)"
orig_id="$(docker image inspect mariadb:11.4 --format '{{.Id}}')"
printf 'FROM mariadb:11.4\nLABEL vps.test=update\n' | docker build -q -t mariadb:11.4 - >/dev/null
new_id="$(docker image inspect mariadb:11.4 --format '{{.Id}}')"
has "a newer MariaDB image is reported as behind" "$("${PLUGIN}" outdated)" "mariadb:11.4 ${orig_id}"
out="$("${PLUGIN}" update 2>&1)" || fail "update failed: ${out}"
lacks "update prints no Compose progress lines" "${out}" " Container "
has "but still says which site runs" "${out}" "wordpress: alpha: running"
out="$("${PLUGIN}" wp alpha option get blogname 2>&1)"
lacks "wp prints no Compose progress lines" "${out}" "Container"
has "and only the answer" "${out}" "Alpha"
has "MariaDB now runs the new image" "$(docker inspect vps-platform-wordpress-db-mariadb-1 --format '{{.Image}}')" "${new_id}"
has "the sites still read their data" "$("${PLUGIN}" wp alpha option get blogname 2>/dev/null)" Alpha
has "all the sites are running" "$("${PLUGIN}" status)" "3 site(s)"
ok "nothing is behind afterwards" test -z "$("${PLUGIN}" outdated)"
docker tag "${orig_id}" mariadb:11.4 2>/dev/null || true

# ---------------------------------------------------------------------------
# Removal: a site, then the whole application. Nothing is deleted, files are moved.
# ---------------------------------------------------------------------------
export REMOVED_DIR="${WORK}/removed"
mkdir -p "${REMOVED_DIR}"
has "the plan for one site names its database" "$("${PLUGIN}" remove-plan gamma)" "wp_gamma"
out="$("${PLUGIN}" remove nosuch 2>&1 || true)"
has "an unknown site is refused" "${out}" "no site named"
"${PLUGIN}" prepare-backup >/dev/null 2>&1
"${PLUGIN}" remove gamma >/dev/null 2>&1 || fail "remove of a site failed"
has "the site container is gone" "$(docker ps -aq --filter name=vps-platform-wp-gamma | wc -l | tr -d ' ')" 0
has "its database is dropped" "$(root_sql "SHOW DATABASES LIKE 'wp\\_gamma'")" ""
has "and its database user" "$(root_sql "SELECT COUNT(*) FROM mysql.user WHERE user='wp_gamma'")" 0
ok "its files are in the removed folder" test -f "${REMOVED_DIR}/gamma/site/html/wp-includes/version.php"
ok "so is its dump" test -s "${REMOVED_DIR}/gamma/dump/db.sql"
ok "and its previous copies from imports" test -d "${REMOVED_DIR}/gamma/import-previous"
ok "the site is no longer in the app directory" test ! -d "${APP_DIR}/sites/gamma"
has "the other sites are untouched" "$("${PLUGIN}" status)" "2 site(s)"
has "and still answer" "$("${PLUGIN}" wp alpha option get blogname 2>/dev/null)" Alpha
"${PLUGIN}" remove >/dev/null 2>&1 || fail "remove of the whole application failed"
has "no WordPress container is left" "$(docker ps -aq --filter name=vps-platform-wp | wc -l | tr -d ' ')" 0
has "no MariaDB container either" "$(docker ps -aq --filter name=vps-platform-wordpress-db | wc -l | tr -d ' ')" 0
ok "the app directory is gone" test ! -d "${APP_DIR}"
ok "the sites are in the removed folder" test -d "${REMOVED_DIR}/wordpress/sites/alpha"
