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

echo "== a copy of the repository password kept outside the server"
out="$("${P}" backup status 2>&1 || true)"
if [[ "${out}" == *"Password copy: NOT confirmed"* ]]; then pass "status says no copy is confirmed yet"; else fail "status: ${out}"; fi
out="$("${P}" backup export-key --to "${WORK}/recovery.env" 2>&1)"
if [[ "${out}" == *"Recovery copy written"* && "${out}" != *"${pw}"* ]]; then pass "export-key writes a copy and never prints the password"; else fail "export-key: ${out}"; fi
if [[ "$(stat -c %a "${WORK}/recovery.env")" == 600 ]]; then pass "the recovery copy is 0600"; else fail "recovery copy mode"; fi
out="$("${P}" backup export-key --to "${WORK}/recovery.env" 2>&1 || true)"
if [[ "${out}" == *"already exists"* ]]; then pass "export-key never overwrites"; else fail "overwrote: ${out}"; fi
out="$("${P}" backup export-key --to "${VPS_PLATFORM_DIR}/inside.env" 2>&1 || true)"
if [[ "${out}" == *"is inside"* ]]; then pass "export-key refuses to write inside the platform directory"; else fail "inside: ${out}"; fi
out="$(printf '%s\n' "not-the-password" | "${P}" backup confirm-key 2>&1 || true)"
if [[ "${out}" == *"NOT the repository password"* && "${out}" != *"not-the-password"* ]]; then pass "a wrong copy is refused and not echoed"; else fail "wrong copy: ${out}"; fi
out="$("${P}" backup status 2>&1 || true)"
if [[ "${out}" == *"NOT confirmed"* ]]; then pass "and nothing was recorded"; else fail "recorded a wrong copy"; fi
out="$(printf '%s\n' "${pw}" | "${P}" backup confirm-key 2>&1)"
if [[ "${out}" == *"The copy matches"* && "${out}" != *"${pw}"* ]]; then pass "the right copy, from the input, is confirmed"; else fail "confirm: ${out}"; fi
out="$("${P}" backup status 2>&1 || true)"
if [[ "${out}" == *"Password copy: confirmed 20"* ]]; then pass "status shows the confirmation"; else fail "status: ${out}"; fi
rm -f "${VPS_PLATFORM_DIR}/backup/state.env"
out="$("${P}" backup confirm-key --file "${WORK}/recovery.env" 2>&1)"
if [[ "${out}" == *"The copy matches"* ]]; then pass "a recovery file is accepted as the copy"; else fail "confirm --file: ${out}"; fi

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

echo "== a plugin prepares its export before the backup"
if [[ -s "${VPS_PLATFORM_DIR}/apps/hello/export.txt" ]]; then pass "prepare-backup ran before the snapshot"; else fail "no export written"; fi
export RESTIC_REPOSITORY="${REPO}" RESTIC_PASSWORD="${pw}"
if [[ "$(restic dump latest "${VPS_PLATFORM_DIR}/apps/hello/export.txt" --tag app:hello)" == "$(cat "${VPS_PLATFORM_DIR}/apps/hello/export.txt")" ]]; then pass "the snapshot holds the fresh export"; else fail "snapshot export differs"; fi
touch "${VPS_PLATFORM_DIR}/apps/hello/fail-prepare"
before="$(restic snapshots --tag app:hello --json | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))')"
out="$("${P}" backup run 2>&1 || true)"
after="$(restic snapshots --tag app:hello --json | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))')"
if [[ "${out}" == *"[FAIL] hello: its plugin could not prepare"* && "${before}" == "${after}" ]]; then pass "a failed export stops that application's backup, no stale snapshot"; else fail "prepare failure: ${out}"; fi
if [[ "${out}" == *"[ok]   orphan"* ]]; then pass "the other applications are still backed up"; else fail "orphan skipped: ${out}"; fi
rm "${VPS_PLATFORM_DIR}/apps/hello/fail-prepare"
unset RESTIC_REPOSITORY RESTIC_PASSWORD

echo "== backing up one application"
out_before="$("${P}" backup status 2>&1 | grep '^Backup:')"
echo "newer hello data" >"${VPS_PLATFORM_DIR}/apps/hello/data.txt"
out="$("${P}" backup run --app hello 2>&1)"
if [[ "${out}" == *"[ok]   hello"* && "${out}" != *"orphan"* ]]; then pass "run --app saves only that application"; else fail "run --app: ${out}"; fi
export RESTIC_REPOSITORY="${REPO}" RESTIC_PASSWORD="${pw}"
if [[ "$(restic dump latest "${VPS_PLATFORM_DIR}/apps/hello/data.txt" --tag app:hello)" == *"newer hello data"* ]]; then pass "and its new data is in the repository"; else fail "new data missing"; fi
unset RESTIC_REPOSITORY RESTIC_PASSWORD
if [[ "$("${P}" backup status 2>&1 | grep '^Backup:')" == "${out_before}" ]]; then pass "a partial run does not change the last backup of everything"; else fail "partial run changed the global state"; fi
out="$("${P}" backup run --app nothere 2>&1 || true)"
if [[ "${out}" == *"no application named"* ]]; then pass "an unknown application is refused"; else fail "unknown app: ${out}"; fi

echo "== status, state and lock"
out="$("${P}" backup status 2>&1)"
if [[ "${out}" == *"last successful off-server copy 20"* && "${out}" == *"Restore test:  none yet."* && "${out}" == *"app:hello"* ]]; then pass "status shows the last success and snapshots"; else fail "status: ${out}"; fi
(flock -x 9; sleep 5) 9>"${VPS_PLATFORM_DIR}/backup/lock" &
sleep 1
out="$("${P}" backup run 2>&1 || true)"
if [[ "${out}" == *"another backup is already running"* ]]; then pass "a second run is refused while one holds the lock"; else fail "lock: ${out}"; fi
wait

echo "== restore test (US 3.3)"
out="$("${P}" backup restore-test 2>&1)"
if [[ "${out}" == *"[ok]   hello: snapshot "* && "${out}" == *"[ok]   orphan: snapshot "* ]]; then pass "every application restored and verified"; else fail "restore-test: ${out}"; fi
if [[ "${out}" == *"restored credentials are readable"* ]]; then pass "the plugin verified its own restored data"; else fail "plugin verification missing"; fi
if [[ "${out}" == *"orphan: no plugin verification"* ]]; then pass "no plugin: generic file check, and it says so"; else fail "no generic check notice"; fi
if [[ "${out}" == *"from ${REPO}"* && "${out}" != *"${pw}"* ]]; then pass "source reported, password never printed"; else fail "source or secret: ${out}"; fi
if [[ -z "$(find "${VPS_PLATFORM_DIR}/backup" -maxdepth 1 -name 'restore-*')" ]]; then pass "isolated restore directory removed"; else fail "restore directory left behind"; fi
if [[ "$(cat "${VPS_PLATFORM_DIR}/apps/orphan/db.sql")" == "orphan data" ]]; then pass "live data untouched"; else fail "live data changed"; fi
out="$("${P}" backup status 2>&1)"
if [[ "${out}" == *"last successful off-server copy 20"* && "${out}" == *"last successful restore from the repository 20"* ]]; then pass "status shows backup and restore as separate results"; else fail "status: ${out}"; fi

echo "== an application with no snapshot cannot pass silently"
mkdir -p "${VPS_PLATFORM_DIR}/apps/forgotten" && echo x >"${VPS_PLATFORM_DIR}/apps/forgotten/f"
out="$("${P}" backup restore-test 2>&1 || true)"
if [[ "${out}" == *"[FAIL] forgotten: no snapshot in the repository."* ]]; then pass "missing snapshot named and failed"; else fail "forgotten app: ${out}"; fi
rm -rf "${VPS_PLATFORM_DIR}/apps/forgotten"

echo "== a snapshot that exists but omits an expected component fails (US 3.4)"
export RESTIC_REPOSITORY="${REPO}" RESTIC_PASSWORD="${pw}"
echo other >"${WORK}/other.txt"
restic backup --quiet --tag app:orphan --host vps-platform "${WORK}/other.txt"
out="$("${P}" backup restore-test --app orphan 2>&1 || true)"
if [[ "${out}" == *"[FAIL] orphan"* && "${out}" == *"missing expected path(s): ${VPS_PLATFORM_DIR}/apps/orphan"* ]]; then pass "a tagged snapshot without the component is refused"; else fail "omitted component accepted: ${out}"; fi
"${P}" backup run >/dev/null 2>&1
out="$("${P}" backup restore-test --app orphan 2>&1)"
if [[ "${out}" == *"[ok]   orphan"* ]]; then pass "a complete snapshot passes again"; else fail "recovery: ${out}"; fi
unset RESTIC_REPOSITORY RESTIC_PASSWORD

echo "== a snapshot that does not verify fails, and keeps the last success"
: >"${VPS_PLATFORM_DIR}/apps/hello/settings.env"
"${P}" backup run >/dev/null 2>&1
restore_ok="$(sed -n 's/^RESTORE_LAST_OK=//p' "${VPS_PLATFORM_DIR}/backup/state.env")"
out="$("${P}" backup restore-test --app hello 2>&1 || true)"
if [[ "${out}" == *"[FAIL] hello"* && "${out}" == *"restored settings have no password"* ]]; then pass "unusable restored data is detected"; else fail "bad data accepted: ${out}"; fi
if [[ "$(sed -n 's/^RESTORE_LAST_RESULT=//p' "${VPS_PLATFORM_DIR}/backup/state.env")" == failed \
    && "$(sed -n 's/^RESTORE_LAST_OK=//p' "${VPS_PLATFORM_DIR}/backup/state.env")" == "${restore_ok}" ]]; then pass "failure recorded, last restore success kept"; else fail "restore state after failure"; fi

echo "== a failure does not erase the last success"
ok_before="$(sed -n 's/^BACKUP_LAST_OK=//p' "${VPS_PLATFORM_DIR}/backup/state.env")"
sed -i "s|^BACKUP_REPOSITORY=.*|BACKUP_REPOSITORY=/nonexistent/repo|" "${SET}"
if "${P}" backup run >/dev/null 2>&1; then fail "run succeeded without a repository"; else pass "run fails when the repository is unreachable"; fi
if [[ "$(sed -n 's/^BACKUP_LAST_RESULT=//p' "${VPS_PLATFORM_DIR}/backup/state.env")" == failed \
    && "$(sed -n 's/^BACKUP_LAST_OK=//p' "${VPS_PLATFORM_DIR}/backup/state.env")" == "${ok_before}" ]]; then pass "failure recorded, last success kept"; else fail "state after failure"; fi
echo "ALL CHECKS PASSED"
