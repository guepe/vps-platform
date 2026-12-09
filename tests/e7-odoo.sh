#!/usr/bin/env bash
# Rehearse the Odoo plugin against the local Docker daemon, in a temporary
# directory with its own networks and Compose project. Usage: tests/e7-odoo.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1 (got: $2)"; fi; }
# ok NAME COMMAND...: pass when the command succeeds
ok() { local n="$1"; shift; if "$@"; then pass "${n}"; else fail "${n}"; fi; }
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
    docker images --format '{{.Repository}}:{{.Tag}}' | grep '^odoo-local:' | xargs docker rmi -f >/dev/null 2>&1 || true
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

# Addons: a cloned repository under addons/ is found without touching odoo.conf by hand.
mkmod() { mkdir -p "$1" && printf '{"name": "%s", "version": "19.0.1.0.0", "depends": ["base"], "installable": True}\n' "$(basename "$1")" >"$1/__manifest__.py" && : >"$1/__init__.py"; }
mkmod "${APP_DIR}/addons/repo_one/mod_alpha"
mkmod "${APP_DIR}/addons/repo_two/mod_beta"
mkmod "${APP_DIR}/addons/mod_direct"
mkmod "${APP_DIR}/addons/.hidden/mod_hidden"
mkmod "${APP_DIR}/addons/bad name/mod_bad"
mkdir -p "${APP_DIR}/addons/empty_folder"
out="$("${PLUGIN}" install 2>&1)" || fail "install with addons failed: ${out}"
conf="$(grep '^addons_path' "${APP_DIR}/odoo.conf")"
has "a cloned repository folder is added to addons_path" "${conf}" "/mnt/extra-addons/repo_one"
has "a second repository too" "${conf}" "/mnt/extra-addons/repo_two"
lacks "a module placed directly in addons/ is not added as a path" "${conf}" "mod_direct"
lacks "a hidden folder (such as .git) is left out" "${conf}" ".hidden"
lacks "a folder with no modules is left out" "${conf}" "empty_folder"
lacks "a folder name that could break the list is left out" "${conf}" "bad name"
has "the skipped folder is reported" "${out}" "skipped the addons folder 'bad name'"
login >/dev/null
rpc /web/dataset/call_kw/ir.module.module/update_list '{"jsonrpc":"2.0","params":{"model":"ir.module.module","method":"update_list","args":[],"kwargs":{}}}' >/dev/null
upd="$(rpc /web/dataset/call_kw/ir.module.module/search_read '{"jsonrpc":"2.0","params":{"model":"ir.module.module","method":"search_read","args":[[["name","in",["mod_alpha","mod_beta","mod_direct","mod_hidden","mod_bad"]]],["name"]],"kwargs":{}}}')"
has "Odoo lists the module of the first repository" "${upd}" "mod_alpha"
has "Odoo lists the module of the second repository" "${upd}" "mod_beta"
has "Odoo lists the module placed directly in addons/" "${upd}" "mod_direct"
lacks "Odoo does not list the hidden one" "${upd}" "mod_hidden"
rm -rf "${APP_DIR}/addons/repo_one" "${APP_DIR}/addons/repo_two" "${APP_DIR}/addons/mod_direct" "${APP_DIR}/addons/.hidden" "${APP_DIR}/addons/bad name" "${APP_DIR}/addons/empty_folder"
"${PLUGIN}" install >/dev/null 2>&1
has "removing them puts addons_path back" "$(grep '^addons_path' "${APP_DIR}/odoo.conf")" "addons_path = /mnt/extra-addons"

# Image recipe: built by the platform, named by its content, kept in the backup.
IMG="${APP_DIR}/image"
cur_image() { docker inspect "$(docker ps -q --filter label=com.docker.compose.project=vps-platform-odoo --filter label=com.docker.compose.service=odoo)" --format '{{.Config.Image}}'; }
has "without a recipe Odoo runs the plain image" "$(cur_image)" "odoo:19.0"
out="$("${PLUGIN}" image-init 2>&1)"
has "image-init creates a recipe" "${out}" "image recipe created"
ok "with a Dockerfile" test -f "${IMG}/Dockerfile"
ok "and a requirements file" test -f "${IMG}/addons-requirements.txt"
out="$("${PLUGIN}" image-init 2>&1 || true)"
has "image-init does not overwrite an existing recipe" "${out}" "already exists"
# A small recipe for the rehearsal: the base image is already here, no download needed.
printf 'FROM odoo:19.0\nUSER root\nRUN echo recipe-one > /etc/vps-recipe\nUSER odoo\n' >"${IMG}/Dockerfile"
out="$("${PLUGIN}" install 2>&1)" || fail "install with a recipe failed: ${out}"
has "the image is built from the recipe" "${out}" "building image odoo-local:"
has "an unpinned base image is reported" "${out}" "not pinned by digest"
img1="$(cur_image)"
has "Odoo runs the built image, named by its content" "${img1}" "odoo-local:"
has "the recipe is inside the running container" "$(docker exec "$(docker ps -q --filter label=com.docker.compose.service=odoo --filter label=com.docker.compose.project=vps-platform-odoo)" cat /etc/vps-recipe)" "recipe-one"
out="$("${PLUGIN}" install 2>&1)" || fail "second install failed: ${out}"
has "an unchanged recipe is not built again" "${out}" "already built"
has "and the image is the same" "$(cur_image)" "${img1}"
printf 'FROM odoo:19.0\nUSER root\nRUN echo recipe-two > /etc/vps-recipe\nUSER odoo\n' >"${IMG}/Dockerfile"
out="$("${PLUGIN}" install 2>&1)" || fail "install after a change failed: ${out}"
has "a changed recipe is built again" "${out}" "building image odoo-local:"
img2="$(cur_image)"
if [[ "${img2}" != "${img1}" ]]; then pass "under a new name"; else fail "the name did not change"; fi
has "and Odoo runs the new recipe" "$(docker exec "$(docker ps -q --filter label=com.docker.compose.service=odoo --filter label=com.docker.compose.project=vps-platform-odoo)" cat /etc/vps-recipe)" "recipe-two"
has "the database is still there after the image change" "$(psql_live "${DB}" "SELECT name FROM res_partner WHERE name='Persist Test'")" "Persist Test"
out="$("${PLUGIN}" image-pins 2>&1)"
has "image-pins suggests the base image digest" "${out}" "@sha256:"
printf 'requests\n# a comment\nlxml==5.0\n' >"${IMG}/addons-requirements.txt"
out="$("${PLUGIN}" install 2>&1 || true)"
has "a package without a pinned version is reported" "${out}" "1 Python package(s)"
printf '# no packages\n' >"${IMG}/addons-requirements.txt"
"${PLUGIN}" install >/dev/null 2>&1
img2="$(cur_image)"   # the recipe changed again: this is the image to expect from here on
mkmod "${APP_DIR}/addons/repo_inv/mod_inv"
printf '{"name": "mod_inv", "version": "19.0.2.3.4", "depends": ["base"], "installable": True}\n' >"${APP_DIR}/addons/repo_inv/mod_inv/__manifest__.py"
"${PLUGIN}" install >/dev/null 2>&1
"${PLUGIN}" prepare-backup
inv="$(cat "${APP_DIR}/inventory.txt")"
has "the inventory names the image Odoo runs" "${inv}" "image=${img2}"
has "the inventory records the recipe and its base" "${inv}" "recipe=${img2} base=odoo:19.0"
has "the inventory records each module version" "${inv}" "module=mod_inv version=19.0.2.3.4 in=repo_inv"
has "the recipe folder is backed up" "$("${PLUGIN}" backup-paths)" "${IMG}"
rm -rf "${APP_DIR}/addons/repo_inv"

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
mv "${RESTORED_APP_DIR}/image" "${WORK}/image-away"
if "${PLUGIN}" verify-restore >/dev/null 2>&1; then fail "a backup without the image recipe was accepted"; else pass "a backup that lost the image recipe is refused"; fi
mv "${WORK}/image-away" "${RESTORED_APP_DIR}/image"
rm "${RESTORED_APP_DIR}/dumps/${DB}.dump"
if "${PLUGIN}" verify-restore >/dev/null 2>&1; then fail "a restore with a missing dump was accepted"; else pass "a missing dump is refused"; fi

# A replacement server: no containers and no PostgreSQL volume; the backed-up files are there.
docker ps -aq --filter label=com.docker.compose.project=vps-platform-odoo | xargs docker rm -f >/dev/null
docker volume rm vps-platform-odoo_pgdata >/dev/null
export RESTORED_APP_DIR="${APP_DIR}"
docker rmi -f "${img2}" >/dev/null
out="$("${PLUGIN}" restore 2>&1)" || fail "restore failed: ${out}"
has "restore builds the image again from the restored recipe" "${out}" "building image ${img2}"
has "under the same name" "$(cur_image)" "${img2}"
has "restore loads the database from its dump" "${out}" "database ${DB} restored from its dump"
has "the recovered instance accepts the old login" "$(login)" '"uid": 2'
has "the record is back after the recovery" "$(psql_live "${DB}" "SELECT name FROM res_partner WHERE name='Persist Test'")" "Persist Test"
out="$("${PLUGIN}" restore 2>&1)" || fail "second restore failed: ${out}"
has "a second restore does not overwrite an existing database" "${out}" "already exists: its dump was not loaded"
# A load cut short leaves a half-loaded database and its marker: the next restore loads it again.
psql_live "${DB}" "DROP TABLE res_partner CASCADE" >/dev/null
: >"${APP_DIR}/.restoring-${DB}"
out="$("${PLUGIN}" restore 2>&1)" || fail "restore after an interrupted load failed: ${out}"
has "a cut-short load is noticed" "${out}" "an earlier load of ${DB} was interrupted"
has "and the data is all back" "$(psql_live "${DB}" "SELECT name FROM res_partner WHERE name='Persist Test'")" "Persist Test"
ok "the marker is gone" test ! -e "${APP_DIR}/.restoring-${DB}"

# The database manager's operations can be switched off from the settings (the page itself stays).
sed -i.bak 's/^ODOO_LIST_DB=.*/ODOO_LIST_DB=no/' "${APP_DIR}/settings.env" && rm "${APP_DIR}/settings.env.bak"
"${PLUGIN}" install >/dev/null 2>&1
curl -s -o /dev/null -m 120 -X POST "${URL}/web/database/create" -d "master_pwd=${master}" -d name=blocked \
    -d login=admin -d password=Str0ng-test-123 -d phone= -d lang=en_US -d country_code= || true
has "the instance still answers with the existing database" "$(login)" '"uid": 2'
dbs="$(psql_live postgres "SELECT datname FROM pg_database")"
lacks "no database can be created once the manager is off" "${dbs}" blocked

# Updates: PostgreSQL's image and the recipe's base image.
imgs="$("${PLUGIN}" images)"
has "the plugin lists PostgreSQL" "${imgs}" "postgres:16"
has "and the base image of the recipe, without its digest" "${imgs}" "odoo:19.0"
orig_id="$(docker image inspect postgres:16 --format '{{.Id}}')"
printf 'FROM postgres:16\nLABEL vps.test=update\n' | docker build -q -t postgres:16 - >/dev/null
new_id="$(docker image inspect postgres:16 --format '{{.Id}}')"
"${PLUGIN}" outdated >/dev/null 2>&1 || fail "outdated must succeed when nothing is behind"
has "a newer PostgreSQL image is reported as behind" "$("${PLUGIN}" outdated)" "postgres:16 ${orig_id}"
out="$("${PLUGIN}" update 2>&1)" || fail "update failed: ${out}"
lacks "update prints no Compose progress lines" "${out}" " Container "
has "PostgreSQL now runs the new image" "$(docker inspect "$(docker ps -q --filter label=com.docker.compose.project=vps-platform-odoo --filter label=com.docker.compose.service=postgres)" --format '{{.Image}}')" "${new_id}"
has "the data survived (the volume is kept)" "$(psql_live "${DB}" "SELECT name FROM res_partner WHERE name='Persist Test'")" "Persist Test"
has "Odoo still signs in" "$(login)" '"uid": 2'
docker tag "${orig_id}" postgres:16 2>/dev/null || true
has "the update itself pinned the recipe to the current base image" "$(grep -m1 '^FROM' "${APP_DIR}/image/Dockerfile")" "@sha256:"
out="$("${PLUGIN}" image-update 2>&1)" || fail "image-update failed: ${out}"
has "image-update then has nothing to do" "${out}" "already pinned to the current odoo:19.0"
# An older pin: the base moved on, image-update pins to the new one and rebuilds.
python3 -I - "${APP_DIR}/image/Dockerfile" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
s = re.sub(r"(?m)^FROM\s+\S+", "FROM odoo:19.0@sha256:" + "0" * 64, s, count=1)
open(p, "w").write(s)
PY
has "a recipe pinned to another digest is reported as behind" "$("${PLUGIN}" outdated)" "odoo:19.0 recipe:sha256:0000"
out="$("${PLUGIN}" image-update 2>&1)" || fail "image-update after an old pin failed: ${out}"
has "image-update pins it to the current base again" "${out}" "the recipe is now pinned to odoo:19.0@sha256:"
ok "and nothing is behind" test -z "$("${PLUGIN}" outdated)"
has "Odoo runs after the rebuild" "$(login)" '"uid": 2'
# The way back for a recipe: its base image pinned to the digest it had before.
cur_digest="$(grep -m1 -iE '^FROM ' "${APP_DIR}/image/Dockerfile" | sed 's/.*@//')"
out="$("${PLUGIN}" image-rollback "not-a-digest" 2>&1 || true)"
has "image-rollback refuses what is not a digest" "${out}" "usage:"
out="$("${PLUGIN}" image-rollback "${cur_digest}" 2>&1)" || fail "image-rollback failed: ${out}"
has "image-rollback puts the recipe back on that digest" "${out}" "the recipe is back on odoo:19.0@${cur_digest}"
has "and the Dockerfile says so" "$(grep -m1 -iE '^FROM ' "${APP_DIR}/image/Dockerfile")" "odoo:19.0@${cur_digest}"
has "Odoo runs after the rollback" "$(login)" '"uid": 2'

# A failed dump must stop the backup of this application.
docker stop "$(docker ps -q --filter label=com.docker.compose.project=vps-platform-odoo --filter label=com.docker.compose.service=postgres)" >/dev/null
if "${PLUGIN}" prepare-backup >/dev/null 2>&1; then fail "prepare-backup succeeded with PostgreSQL down"; else pass "prepare-backup fails when PostgreSQL is down"; fi
rc=0
"${PLUGIN}" bogus 2>/dev/null || rc=$?
has "unknown command exits 64" "${rc}" 64

# Removal: containers and the PostgreSQL volume go, the rest is moved.
export REMOVED_DIR="${WORK}/removed"
mkdir -p "${REMOVED_DIR}"
has "the plan says the databases are in the final backup" "$("${PLUGIN}" remove-plan)" "final backup"
"${PLUGIN}" remove >/dev/null 2>&1 || fail "remove failed"
has "no Odoo or PostgreSQL container is left" "$(docker ps -aq --filter label=com.docker.compose.project=vps-platform-odoo | wc -l | tr -d ' ')" 0
has "the PostgreSQL volume is deleted" "$(docker volume ls -q | grep -c vps-platform-odoo_pgdata || true)" 0
ok "the app directory is gone" test ! -d "${APP_DIR}"
ok "the filestore is in the removed folder" test -d "${REMOVED_DIR}/odoo/filestore"
ok "and the dumps" test -d "${REMOVED_DIR}/odoo/dumps"
