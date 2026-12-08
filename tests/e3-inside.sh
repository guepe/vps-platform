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

echo "== retention: the newest snapshot of each of the last N days, weeks and months, per application"
export RESTIC_REPOSITORY="${REPO}" RESTIC_PASSWORD="${pw}"
snap_count() { restic snapshots --json --tag "$1" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))'; }
seed() { restic backup --quiet --tag "$1" ${3:+--tag "$3"} --host vps-platform --time "$(date -u -d "$2 days ago" '+%F 03:00:00')" "${VPS_PLATFORM_DIR}/apps/hello/data.txt"; }
for d in 1 2 3 4 5 6 7 8 9 10 11 12; do seed app:hello "${d}"; done
before="$(snap_count app:hello)"
if [[ "${before}" -ge 13 ]]; then pass "twelve older daily snapshots of hello are in the repository (${before})"; else fail "seeding: ${before}"; fi
out="$("${P}" backup retention --dry-run 2>&1)"
if [[ "${out}" == *"Dry run: nothing was removed"* && "${out}" == *"last 7 daily, 4 weekly and 12 monthly"* ]]; then pass "--dry-run shows the default policy and removes nothing"; else fail "dry run: ${out}"; fi
if [[ "$(snap_count app:hello)" == "${before}" ]]; then pass "the snapshots are all still there after a dry run"; else fail "dry run changed the repository"; fi
printf 'BACKUP_KEEP_DAILY=3\nBACKUP_KEEP_WEEKLY=0\nBACKUP_KEEP_MONTHLY=0\n' >>"${VPS_PLATFORM_DIR}/backup/backup.env"
"${P}" backup run --app hello >/dev/null 2>&1
if [[ "$(snap_count app:hello)" -gt "${before}" ]]; then pass "a partial run (--app) adds a snapshot and prunes nothing"; else fail "partial run pruned or saved nothing"; fi
touch "${VPS_PLATFORM_DIR}/apps/hello/fail-prepare"
mid="$(snap_count app:hello)"
"${P}" backup run >/dev/null 2>&1 || true
rm -f "${VPS_PLATFORM_DIR}/apps/hello/fail-prepare"
if [[ "$(snap_count app:hello)" == "${mid}" ]]; then pass "a backup that failed prunes nothing"; else fail "pruned after a failure"; fi
out="$("${P}" backup run 2>&1)"
if [[ "$(snap_count app:hello)" == 3 ]]; then pass "after a full successful run, hello keeps its 3 newest days"; else fail "hello has $(snap_count app:hello) snapshots: ${out}"; fi
if [[ "$(snap_count app:orphan)" -ge 1 ]]; then pass "the other applications keep theirs (their own policy)"; else fail "orphan lost its snapshots"; fi
out="$("${P}" backup status 2>&1)"
if [[ "${out}" == *"Retention:     keeps 3 daily, 0 weekly, 0 monthly"* && "${out}" == *"(ok)"* ]]; then pass "status shows the policy and when it last ran"; else fail "status: ${out}"; fi
# a removal marker is a group of its own: it survives even the strictest policy
for d in 3 2 1; do seed app:gone "${d}"; done
seed app:gone 0 removed
printf 'BACKUP_KEEP_DAILY=1\n' >>"${VPS_PLATFORM_DIR}/backup/backup.env"
"${P}" backup retention >/dev/null 2>&1
if [[ "$(snap_count removed)" == 1 ]]; then pass "the removal marker survives the retention"; else fail "marker pruned"; fi
if [[ "$(snap_count app:gone)" == 2 ]]; then pass "and the application's own snapshots are cut down separately (1 + the marker)"; else fail "app:gone has $(snap_count app:gone)"; fi
# a preview never writes to the repository: a stale lock (a killed backup) is still there after it
mkdir -p "${WORK}/big" && head -c 1000000000 /dev/urandom >"${WORK}/big/blob"
restic backup --quiet --tag app:big --host vps-platform "${WORK}/big" >/dev/null 2>&1 &
lp=$!
for _ in $(seq 1 40); do [[ -z "$(restic list locks --no-lock 2>/dev/null)" ]] || break; sleep 0.25; done
kill -9 "${lp}" 2>/dev/null || true
wait "${lp}" 2>/dev/null || true
rm -rf "${WORK}/big"
locks() { restic list locks --no-lock 2>/dev/null | grep -c . || true; }
if [[ "$(locks)" -ge 1 ]]; then
    stale="$(locks)"
    "${P}" backup retention --dry-run >/dev/null 2>&1
    if [[ "$(locks)" == "${stale}" ]]; then pass "--dry-run leaves a stale lock alone (read-only)"; else fail "dry run removed a lock"; fi
    "${P}" backup retention >/dev/null 2>&1
    if [[ "$(locks)" == 0 ]]; then pass "the real retention clears the stale lock before pruning"; else fail "stale lock still there"; fi
else
    fail "could not leave a stale lock behind"
fi
# the repository is checked BEFORE pruning: a damaged repository prunes nothing
for d in 20 21 22; do seed app:hello "${d}"; done
mv "${REPO}/data" "${WORK}/data.saved"
n_damaged="$(snap_count app:hello)"
out="$("${P}" backup run 2>&1 || true)"
if [[ "${out}" == *"repository check failed"* ]]; then pass "a damaged repository is reported by the check"; else fail "check did not fail: ${out}"; fi
if [[ "$(snap_count app:hello)" -ge "${n_damaged}" ]]; then pass "and nothing was pruned from it"; else fail "pruned a damaged repository"; fi
cp -a "${WORK}/data.saved/." "${REPO}/data/" && rm -rf "${WORK}/data.saved"
"${P}" backup run >/dev/null 2>&1
if [[ "$(snap_count app:hello)" == 1 ]]; then pass "once repaired, the next run prunes as usual"; else fail "not pruned after repair: $(snap_count app:hello)"; fi
for bad in "abc" "0"; do
    sed -i "s/^BACKUP_KEEP_DAILY=.*/BACKUP_KEEP_DAILY=${bad}/" "${VPS_PLATFORM_DIR}/backup/backup.env"
    out="$("${P}" backup retention 2>&1 || true)"
    if [[ "${out}" == *"BACKUP_KEEP_DAILY must be"* ]]; then pass "BACKUP_KEEP_DAILY=${bad} is refused"; else fail "accepted ${bad}: ${out}"; fi
done
sed -i '/^BACKUP_KEEP_/d' "${VPS_PLATFORM_DIR}/backup/backup.env"
unset RESTIC_REPOSITORY RESTIC_PASSWORD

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
