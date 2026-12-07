#!/usr/bin/env bash
# Runs inside the disposable container started by e3-rehearsal.sh.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }

apt-get update -qq
apt-get install -y -qq curl ca-certificates python3 openssh-client restic util-linux >/dev/null
ROOT=/repo
# shellcheck source=lib/common.sh
. "${ROOT}/lib/common.sh"
# shellcheck source=lib/init.sh
. "${ROOT}/lib/init.sh"
init_ensure_docker >/dev/null 2>&1   # Docker CLI and Compose only (fixture plugin checks its compose file)

WORK="$(mktemp -d)"
export VPS_PLATFORM_DIR="${WORK}/platform"
export VPS_PLATFORM_PLUGINS=hello VPS_PLATFORM_PLUGINS_DIR="${ROOT}/tests/fixtures/plugins"
P="${ROOT}/bin/vps-platform"
mkdir -p "${VPS_PLATFORM_DIR}/apps"
REPO="${WORK}/repo"
SET="${VPS_PLATFORM_DIR}/backup/backup.env"

echo "== setup"
printf 'BACKUP_REPOSITORY=%s\n' "${REPO}" >"${WORK}/in.env"
chmod 644 "${WORK}/in.env"
out="$("${P}" backup setup --from-file "${WORK}/in.env" 2>&1 || true)"
if [[ "${out}" == *"readable by other users"* ]]; then pass "a world-readable import file is refused"; else fail "import file accepted: ${out}"; fi
chmod 600 "${WORK}/in.env"
out="$("${P}" backup setup --from-file "${WORK}/in.env" 2>&1)"
if [[ "$(stat -c %a "${SET}")" == 600 ]]; then pass "settings stored 0600"; else fail "settings mode"; fi
pw="$(sed -n 's/^RESTIC_PASSWORD=//p' "${SET}")"
if [[ -n "${pw}" && "${out}" != *"${pw}"* ]]; then pass "password generated and never printed"; else fail "password missing or printed"; fi
"${P}" backup setup --from-file "${WORK}/in.env" >/dev/null
if [[ "$(sed -n 's/^RESTIC_PASSWORD=//p' "${SET}")" == "${pw}" ]]; then pass "setup again keeps the password"; else fail "password regenerated"; fi

echo "== zero applications"
out="$("${P}" backup run 2>&1)"
if [[ "${out}" == *"No applications to back up."* ]]; then pass "no application is not an error"; else fail "zero apps: ${out}"; fi

echo "== applications, including one with no plugin and no running service"
"${P}" plugin install hello >/dev/null
echo "hello data" >"${VPS_PLATFORM_DIR}/apps/hello/data.txt"
mkdir -p "${VPS_PLATFORM_DIR}/apps/orphan"
echo "orphan data" >"${VPS_PLATFORM_DIR}/apps/orphan/db.sql"
out="$("${P}" backup run 2>&1)"
if [[ "${out}" == *"[ok]   hello"* && "${out}" == *"[ok]   orphan"* ]]; then pass "both applications backed up"; else fail "run: ${out}"; fi
if [[ "${out}" == *"orphan: no backup paths from a plugin"* ]]; then pass "fallback to the whole directory is reported"; else fail "no warning for orphan"; fi
if [[ "${out}" != *"${pw}"* ]]; then pass "password absent from the run output"; else fail "password printed"; fi
export RESTIC_REPOSITORY="${REPO}" RESTIC_PASSWORD="${pw}"
snaps="$(restic snapshots --json)"
if [[ "${snaps}" == *'"app:hello"'* && "${snaps}" == *'"app:orphan"'* ]]; then pass "one tagged snapshot per application"; else fail "snapshots: ${snaps}"; fi
dumped="$(restic dump latest "${VPS_PLATFORM_DIR}/apps/orphan/db.sql" --tag app:orphan 2>/dev/null || true)"
if [[ "${dumped}" == *"orphan data"* ]]; then pass "orphan data is in the repository"; else fail "orphan data missing"; fi
unset RESTIC_REPOSITORY RESTIC_PASSWORD

echo "== status, state and lock"
out="$("${P}" backup status 2>&1)"
if [[ "${out}" == *"Last successful run:  20"* && "${out}" == *"app:hello"* ]]; then pass "status shows the last success and snapshots"; else fail "status: ${out}"; fi
ok_before="$(sed -n 's/^BACKUP_LAST_OK=//p' "${VPS_PLATFORM_DIR}/backup/state.env")"
(flock -x 9; sleep 5) 9>"${VPS_PLATFORM_DIR}/backup/lock" &
sleep 1
out="$("${P}" backup run 2>&1 || true)"
if [[ "${out}" == *"another backup is already running"* ]]; then pass "a second run is refused while one holds the lock"; else fail "lock: ${out}"; fi
wait

echo "== a failure does not erase the last success"
sed -i "s|^BACKUP_REPOSITORY=.*|BACKUP_REPOSITORY=/nonexistent/repo|" "${SET}"
if "${P}" backup run >/dev/null 2>&1; then fail "run succeeded without a repository"; else pass "run fails when the repository is unreachable"; fi
if [[ "$(sed -n 's/^BACKUP_LAST_RESULT=//p' "${VPS_PLATFORM_DIR}/backup/state.env")" == failed \
    && "$(sed -n 's/^BACKUP_LAST_OK=//p' "${VPS_PLATFORM_DIR}/backup/state.env")" == "${ok_before}" ]]; then pass "failure recorded, last success kept"; else fail "state after failure"; fi
echo "ALL CHECKS PASSED"
