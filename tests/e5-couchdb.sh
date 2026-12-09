#!/usr/bin/env bash
# Rehearse the CouchDB plugin against the local Docker daemon, in a temporary
# directory with its own network and Compose project. Usage: tests/e5-couchdb.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
# has NAME TEXT PATTERN: pass when TEXT contains PATTERN
# ok NAME COMMAND...: pass when the command succeeds
ok() { local n="$1"; shift; if "$@"; then pass "${n}"; else fail "${n}"; fi; }
lacks() { if [[ "$2" == *"$3"* ]]; then fail "$1"; else pass "$1"; fi; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1 (got: $2)"; fi; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/vps-couchdb.XXXXXX")"
NET="vps-platform-test-proxy"
export PLATFORM_DIR="${WORK}/platform" APP_DIR="${WORK}/platform/apps/couchdb"
export PLUGIN_DIR="${ROOT}/plugins/couchdb" PROXY_NETWORK="${NET}" VPS_PLATFORM_LIB="${ROOT}/lib"
export RESTORE_PROJECT="vps-platform-test-restore"
PLUGIN="${PLUGIN_DIR}/plugin.sh"
mkdir -p "${PLATFORM_DIR}/apps"

cleanup() {
    COUCHDB_DIR="${APP_DIR}" COUCHDB_UID=1 COUCHDB_GID=1 COUCHDB_NETWORK="${NET}" \
        docker compose --project-name vps-platform-couchdb -f "${PLUGIN_DIR}/compose.yaml" down >/dev/null 2>&1 || true
    docker rm -f "${RESTORE_PROJECT}-couchdb" >/dev/null 2>&1 || true
    docker network rm "${NET}" >/dev/null 2>&1 || true
    rm -rf "${WORK}"
}
trap cleanup EXIT
docker network create "${NET}" >/dev/null

# Credentials from settings.env, used only here to write a sample record.
cred() { sed -n "s/^$1=//p" "${APP_DIR}/settings.env"; }
curl_couch() { # METHOD PATH [DATA]
    local cid
    cid="$(docker ps -q --filter label=com.docker.compose.project=vps-platform-couchdb)"
    printf 'user = "%s:%s"\n' "$(cred COUCHDB_USER)" "$(cred COUCHDB_PASSWORD)" |
        docker exec -i "${cid}" curl -sf -K - -X "$1" -H 'Content-Type: application/json' ${3:+-d "$3"} "http://127.0.0.1:5984$2"
}

out="$("${PLUGIN}" install)"
has "install starts CouchDB" "${out}" "installed and ready"
mode="$(stat -c %a "${APP_DIR}/settings.env" 2>/dev/null || stat -f %Lp "${APP_DIR}/settings.env")"
has "settings.env is 0600" "${mode}" 600

pw1="$(cred COUCHDB_PASSWORD)"
out="$("${PLUGIN}" status)"
has "status is ready" "${out}" "couchdb: ready"
if [[ "${out}" == *"${pw1}"* ]]; then fail "status prints the password"; else pass "status prints no password"; fi

"${PLUGIN}" install >/dev/null
has "rerun keeps the credentials" "$(cred COUCHDB_PASSWORD)" "${pw1}"

curl_couch PUT /vps_test >/dev/null
curl_couch PUT /vps_test/sample '{"note":"hello"}' >/dev/null
has "sample record written and read" "$(curl_couch GET /vps_test/sample)" hello

has "backup-paths is the app directory" "$("${PLUGIN}" backup-paths)" "${APP_DIR}"
rc=0
"${PLUGIN}" bogus 2>/dev/null || rc=$?
has "unknown command exits 64" "${rc}" 64

# Back up = copy the directory while CouchDB runs (hot copy), then restore elsewhere.
cp -a "${APP_DIR}" "${WORK}/restored"
export RESTORED_APP_DIR="${WORK}/restored"
out="$("${PLUGIN}" verify-restore)"
has "restored copy answers with the sample record" "${out}" "1 database(s), 1 document(s)"

rm -rf "${WORK}/restored/data"
mkdir "${WORK}/restored/data"
if "${PLUGIN}" verify-restore >/dev/null 2>&1; then fail "an empty restored copy was accepted"; else pass "an empty restored copy is refused"; fi

# A replacement server: the container is gone, the backed-up files are there.
docker rm -f "$(docker ps -aq --filter label=com.docker.compose.project=vps-platform-couchdb)" >/dev/null
out="$("${PLUGIN}" restore 2>&1)" || fail "restore failed: ${out}"
has "restore starts CouchDB again" "${out}" "installed and ready"
has "the sample record is back after the recovery" "$(curl_couch GET /vps_test/sample)" hello

# Updates: the image is listed, and a newer image under the same name is picked up without losing data.
has "the plugin lists its image" "$("${PLUGIN}" images)" "couchdb:3"
"${PLUGIN}" outdated >/dev/null 2>&1 || fail "outdated must succeed when nothing is behind"
ok "nothing is behind at first" test -z "$("${PLUGIN}" outdated)"
orig_id="$(docker image inspect couchdb:3 --format '{{.Id}}')"
printf 'FROM couchdb:3\nLABEL vps.test=update\n' | docker build -q -t couchdb:3 - >/dev/null
new_id="$(docker image inspect couchdb:3 --format '{{.Id}}')"
has "a newer image is reported as behind" "$("${PLUGIN}" outdated)" "couchdb:3 ${orig_id}"
out="$("${PLUGIN}" update 2>&1)" || fail "update failed: ${out}"
lacks "update prints no Compose progress lines" "${out}" " Container "
cid="$(docker ps -q --filter label=com.docker.compose.project=vps-platform-couchdb)"
has "CouchDB now runs the new image" "$(docker inspect "${cid}" --format '{{.Image}}')" "${new_id}"
has "the data survived the update" "$(curl_couch GET /vps_test/sample)" hello
ok "nothing is behind afterwards" test -z "$("${PLUGIN}" outdated)"
docker tag "${orig_id}" couchdb:3 2>/dev/null || true # the containerd image store drops the replaced image

# Removal: the container goes, the data and settings are moved, nothing is deleted.
export REMOVED_DIR="${WORK}/removed"
mkdir -p "${REMOVED_DIR}"
has "the plan says what will happen" "$("${PLUGIN}" remove-plan)" "stop and delete the CouchDB container"
"${PLUGIN}" remove >/dev/null 2>&1 || fail "remove failed"
has "no CouchDB container is left" "$(docker ps -aq --filter label=com.docker.compose.project=vps-platform-couchdb | wc -l | tr -d ' ')" 0
ok "the app directory is gone" test ! -d "${APP_DIR}"
ok "the data is in the removed folder" test -d "${REMOVED_DIR}/couchdb/data"
ok "and the settings" test -f "${REMOVED_DIR}/couchdb/settings.env"
