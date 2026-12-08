#!/usr/bin/env bash
# Rehearse the Odoo plugin against the local Docker daemon, in a temporary
# directory with its own networks and Compose project. Usage: tests/e7-odoo.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1 (got: $2)"; fi; }
lacks() { if [[ "$2" == *"$3"* ]]; then fail "$1"; else pass "$1"; fi; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/vps-odoo.XXXXXX")"
export PLATFORM_DIR="${WORK}/platform" APP_DIR="${WORK}/platform/apps/odoo"
export PLUGIN_DIR="${ROOT}/plugins/odoo" VPS_PLATFORM_LIB="${ROOT}/lib" PROXY_NETWORK="vps-platform-test-proxy"
export RESTORE_PROJECT="vps-platform-test-odoorestore"
PLUGIN="${PLUGIN_DIR}/plugin.sh"
URL="http://127.0.0.1:18069"
DB="odootest"
mkdir -p "${APP_DIR}"
(umask 077 && printf 'ODOO_ADDRESS=127.0.0.1:18069\n' >"${APP_DIR}/settings.env")

cleanup() {
    # Remove by label: `compose down` would need the variables the plugin exports.
    docker ps -aq --filter label=com.docker.compose.project=vps-platform-odoo | xargs docker rm -f >/dev/null 2>&1 || true
    docker network rm vps-platform-odoo_database >/dev/null 2>&1 || true
    docker volume rm vps-platform-odoo_pgdata >/dev/null 2>&1 || true
    docker rm -f "${RESTORE_PROJECT}-postgres" >/dev/null 2>&1 || true
    docker network rm "${PROXY_NETWORK}" >/dev/null 2>&1 || true
    rm -rf "${WORK}"
}
trap cleanup EXIT
docker network create "${PROXY_NETWORK}" >/dev/null

setting() { sed -n "s/^$1=//p" "${APP_DIR}/settings.env"; }
rpc() { # PATH JSON
    curl -s -b "${WORK}/cookies" -c "${WORK}/cookies" -X POST "${URL}$1" -H 'Content-Type: application/json' -d "$2"
}
login() { rpc /web/session/authenticate "{\"jsonrpc\":\"2.0\",\"params\":{\"db\":\"${DB}\",\"login\":\"admin\",\"password\":\"Str0ng-test-123\"}}"; }
psql_live() { docker exec "$(docker ps -q --filter label=com.docker.compose.project=vps-platform-odoo --filter label=com.docker.compose.service=postgres)" psql -U odoo -d "$1" -AtX -c "$2"; }

out="$("${PLUGIN}" install 2>&1)"
has "install starts Odoo and PostgreSQL" "${out}" "odoo: ready at http://127.0.0.1:18069"
has "status is ready" "$("${PLUGIN}" status)" "databases:      0"
master="$(setting ODOO_MASTER_PASSWORD)"
lacks "status prints no password" "$("${PLUGIN}" status)" "${master}"
mode="$(stat -c %a "${APP_DIR}/db_password" 2>/dev/null || stat -f %Lp "${APP_DIR}/db_password")"
has "database password file is 0600" "${mode}" 600
mode="$(stat -c %a "${APP_DIR}/odoo.conf" 2>/dev/null || stat -f %Lp "${APP_DIR}/odoo.conf")"
has "odoo.conf is 0600" "${mode}" 600

# A fresh instance with no database is valid and backs up and restores as empty.
"${PLUGIN}" prepare-backup
export RESTORED_APP_DIR="${WORK}/empty"
mkdir -p "${RESTORED_APP_DIR}"
cp -a "${APP_DIR}/settings.env" "${APP_DIR}/inventory.txt" "${RESTORED_APP_DIR}/"
mkdir -p "${RESTORED_APP_DIR}/filestore" "${RESTORED_APP_DIR}/dumps"
has "an instance with no database restores as empty" "$("${PLUGIN}" verify-restore)" "no database yet"

# The browser step, by script: create the database with the master password.
code="$(curl -s -o /dev/null -w '%{http_code}' -m 600 -X POST "${URL}/web/database/create" -d "master_pwd=${master}" -d "name=${DB}" \
    -d login=admin -d password=Str0ng-test-123 -d phone= -d lang=en_US -d country_code=)"
has "the database is created in the browser flow" "${code}" 303
has "sign in to the fresh instance" "$(login)" '"uid": 2'
rpc /web/dataset/call_kw/res.partner/create '{"jsonrpc":"2.0","params":{"model":"res.partner","method":"create","args":[{"name":"Persist Test"}],"kwargs":{}}}' >/dev/null
has "a record is saved" "$(psql_live "${DB}" "SELECT name FROM res_partner WHERE name='Persist Test'")" "Persist Test"

# Data survives a restart, and a rerun keeps the credentials.
dbpw="$(cat "${APP_DIR}/db_password")"
docker ps -q --filter label=com.docker.compose.project=vps-platform-odoo | xargs docker stop >/dev/null
"${PLUGIN}" install >/dev/null 2>&1
has "rerun keeps the database password" "$(cat "${APP_DIR}/db_password")" "${dbpw}"
has "rerun keeps the master password" "$(setting ODOO_MASTER_PASSWORD)" "${master}"
has "sign in again after the restart" "$(login)" '"uid": 2'
has "the record survived the restart" "$(psql_live "${DB}" "SELECT name FROM res_partner WHERE name='Persist Test'")" "Persist Test"
if [[ -d "${APP_DIR}/filestore/filestore" ]]; then pass "the filestore is in the app directory"; else fail "no filestore"; fi

# Backup and restore.
"${PLUGIN}" prepare-backup
has "inventory names the database" "$(cat "${APP_DIR}/inventory.txt")" "database=${DB}"
if [[ -s "${APP_DIR}/dumps/${DB}.dump" ]]; then pass "a dump per database"; else fail "no dump"; fi
paths="$("${PLUGIN}" backup-paths)"
has "the filestore is backed up" "${paths}" "${APP_DIR}/filestore"
has "the dumps are backed up" "${paths}" "${APP_DIR}/dumps"
mkdir -p "${WORK}/snapshot"
while IFS= read -r p; do tar -C / -cf - "${p#/}" | tar -C "${WORK}/snapshot" -xf -; done <<<"${paths}"
export RESTORED_APP_DIR="${WORK}/snapshot${APP_DIR}"
live_partners="$(psql_live "${DB}" 'SELECT count(*) FROM res_partner')"
out="$("${PLUGIN}" verify-restore)"
has "the restored database answers with the same records" "${out}" "${live_partners} partner(s)"
has "the restored database has its users and company" "${out}" "user(s)"
rm "${RESTORED_APP_DIR}/dumps/${DB}.dump"
if "${PLUGIN}" verify-restore >/dev/null 2>&1; then fail "a restore with a missing dump was accepted"; else pass "a missing dump is refused"; fi

# A replacement server: no containers and no PostgreSQL volume; the backed-up files are there.
docker ps -aq --filter label=com.docker.compose.project=vps-platform-odoo | xargs docker rm -f >/dev/null
docker volume rm vps-platform-odoo_pgdata >/dev/null
export RESTORED_APP_DIR="${APP_DIR}"
out="$("${PLUGIN}" restore 2>&1)" || fail "restore failed: ${out}"
has "restore loads the database from its dump" "${out}" "database ${DB} restored from its dump"
has "the recovered instance accepts the old login" "$(login)" '"uid": 2'
has "the record is back after the recovery" "$(psql_live "${DB}" "SELECT name FROM res_partner WHERE name='Persist Test'")" "Persist Test"
out="$("${PLUGIN}" restore 2>&1)" || fail "second restore failed: ${out}"
has "a second restore does not overwrite an existing database" "${out}" "already exists: its dump was not loaded"

# The database manager's operations can be switched off from the settings (the page itself stays).
sed -i.bak 's/^ODOO_LIST_DB=.*/ODOO_LIST_DB=no/' "${APP_DIR}/settings.env" && rm "${APP_DIR}/settings.env.bak"
"${PLUGIN}" install >/dev/null 2>&1
curl -s -o /dev/null -m 120 -X POST "${URL}/web/database/create" -d "master_pwd=${master}" -d name=blocked \
    -d login=admin -d password=Str0ng-test-123 -d phone= -d lang=en_US -d country_code= || true
has "the instance still answers with the existing database" "$(login)" '"uid": 2'
dbs="$(psql_live postgres "SELECT datname FROM pg_database")"
lacks "no database can be created once the manager is off" "${dbs}" blocked

# A failed dump must stop the backup of this application.
docker stop "$(docker ps -q --filter label=com.docker.compose.project=vps-platform-odoo --filter label=com.docker.compose.service=postgres)" >/dev/null
if "${PLUGIN}" prepare-backup >/dev/null 2>&1; then fail "prepare-backup succeeded with PostgreSQL down"; else pass "prepare-backup fails when PostgreSQL is down"; fi
rc=0
"${PLUGIN}" bogus 2>/dev/null || rc=$?
has "unknown command exits 64" "${rc}" 64
