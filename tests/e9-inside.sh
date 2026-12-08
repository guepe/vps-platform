#!/usr/bin/env bash
# Runs inside the disposable container started by e9-rehearsal.sh.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1 (got: $2)"; fi; }
lacks() { if [[ "$2" == *"$3"* ]]; then fail "$1 (got: $2)"; else pass "$1"; fi; }
ok() { local n="$1"; shift; if "$@"; then pass "${n}"; else fail "${n}"; fi; }

apt-get update -qq
apt-get install -y -qq curl ca-certificates python3 openssh-client restic util-linux >/dev/null
ROOT=/repo
# shellcheck source=lib/common.sh
. "${ROOT}/lib/common.sh"
# shellcheck source=lib/init.sh
. "${ROOT}/lib/init.sh"
init_ensure_docker >/dev/null 2>&1
# The container has no Docker daemon: let `docker info` succeed, run the rest for real.
REAL_DOCKER="$(command -v docker)"
cat >/usr/local/bin/docker <<STUB
#!/bin/bash
[[ "\$1" == info ]] && exit 0
exec ${REAL_DOCKER} "\$@"
STUB
chmod +x /usr/local/bin/docker

WORK="$(mktemp -d)"
export VPS_PLATFORM_DIR="${WORK}/platform"
export VPS_PLATFORM_PLUGINS=hello VPS_PLATFORM_PLUGINS_DIR="${ROOT}/tests/fixtures/plugins"
P="${ROOT}/bin/vps-platform"
APPS="${VPS_PLATFORM_DIR}/apps"
mkdir -p "${APPS}"
printf 'BACKUP_REPOSITORY=%s\n' "${WORK}/repo" >"${WORK}/in.env"
chmod 600 "${WORK}/in.env"

echo "== an old server: two applications, one backup"
"${P}" backup setup --from-file "${WORK}/in.env" >/dev/null
"${P}" plugin install hello >/dev/null
echo "hello data" >"${APPS}/hello/data.txt"
mkdir -p "${APPS}/orphan"
echo "orphan data" >"${APPS}/orphan/db.sql"
SECRET_BEFORE="$(cat "${APPS}/hello/settings.env")"
"${P}" backup run >/dev/null 2>&1

# The same application saved twice with different paths (as when its plugin changes):
# Restic keeps both as "latest", the list must show only the newest.
mkdir -p "${APPS}/twice"
echo one >"${APPS}/twice/a.txt"
"${P}" backup run >/dev/null 2>&1
echo two >"${APPS}/twice/b.txt"
rm "${APPS}/twice/a.txt"
"${P}" backup run >/dev/null 2>&1
RESTIC_PASSWORD="$(sed -n 's/^RESTIC_PASSWORD=//p' "${VPS_PLATFORM_DIR}/backup/backup.env")"
export RESTIC_REPOSITORY="${WORK}/repo" RESTIC_PASSWORD
restic backup --quiet --tag app:twice --host vps-platform "${APPS}/twice/b.txt"
unset RESTIC_REPOSITORY RESTIC_PASSWORD
rm -rf "${APPS}/twice"
cp "${VPS_PLATFORM_DIR}/backup/backup.env" "${WORK}/old-backup.env"

echo "== a new server: nothing but the repository settings"
rm -rf "${VPS_PLATFORM_DIR}"
mkdir -p "${APPS}"
cp "${WORK}/old-backup.env" "${WORK}/new.env"
"${P}" backup setup --from-file "${WORK}/new.env" >/dev/null
out="$("${P}" backup status 2>&1 || true)"
has "a server set up from the old settings file has a confirmed copy" "${out}" "Password copy: confirmed"
ok "the new server has no application" test -z "$(ls -A "${APPS}")"

out="$("${P}" restore --list 2>&1)"
has "list shows hello" "${out}" "hello  snapshot"
has "list shows orphan as files only" "${out}" "orphan"
has "list says which one has no plugin" "${out}" "no plugin: files only"
if [[ "$(grep -c '^  twice ' <<<"${out}")" == 1 ]]; then pass "an application saved under different paths is listed once"; else fail "twice listed: ${out}"; fi
ok "list changes nothing" test -z "$(ls -A "${APPS}")"

echo "== recover"
out="$("${P}" restore 2>&1)"
has "hello is recovered and started by its plugin" "${out}" "[ok]   hello"
has "its plugin step ran" "${out}" "hello: recovered."
has "orphan comes back as files, with a warning" "${out}" "[WARN] orphan"
has "the summary counts all three" "${out}" "Recovered 3 application(s); skipped 0; failed 0."
has "the recovery says what is left to do" "${out}" "Next steps on this server:"
has "it reminds to schedule the nightly backup" "${out}" "sudo vps-platform backup schedule --user"
has "it reminds to schedule the monitor" "${out}" "sudo vps-platform monitor schedule --user"
has "it reminds that the monitor settings are not in the backup" "${out}" "monitor setup --from-file"
lacks "it does not mention Caddy or DNS when there is no route" "${out}" "DNS"
has "hello data is back" "$(cat "${APPS}/hello/data.txt")" "hello data"
has "orphan data is back" "$(cat "${APPS}/orphan/db.sql")" "orphan data"
has "the credentials are the old ones" "$(cat "${APPS}/hello/settings.env")" "${SECRET_BEFORE}"
ok "the plugin's recovery step left its mark" test -s "${APPS}/hello/recovered"
mode="$(stat -c %a "${APPS}/hello/settings.env")"
has "the secret file kept its 0600 mode" "${mode}" 600
ok "no staging directory is left" test -z "$(find "${VPS_PLATFORM_DIR}/backup" -maxdepth 1 -name 'recover-*' -print -quit)"

echo "== the reminder lists only what is missing"
mkdir -p /etc/systemd/system "${VPS_PLATFORM_DIR}/monitor" "${VPS_PLATFORM_DIR}/caddy/routes.d"
: >/etc/systemd/system/vps-platform-backup.timer
: >/etc/systemd/system/vps-platform-monitor.timer
: >"${VPS_PLATFORM_DIR}/monitor/settings.env"
printf 'site.test {\n    reverse_proxy x:80\n}\n' >"${VPS_PLATFORM_DIR}/caddy/routes.d/site.caddy"
rm -rf "${APPS}/hello"
out="$("${P}" restore --app hello 2>&1)"
lacks "no reminder for timers that exist" "${out}" "schedule --user"
lacks "no reminder for monitor settings that exist" "${out}" "monitor setup"
has "published routes bring a DNS reminder" "${out}" "point the DNS"
has "and a Caddy settings reminder" "${out}" "caddy/settings.env"
rm -f /etc/systemd/system/vps-platform-*.timer "${VPS_PLATFORM_DIR}/caddy/routes.d/site.caddy"

echo "== it never overwrites"
echo "newer" >"${APPS}/hello/data.txt"
out="$("${P}" restore 2>&1 || true)"
has "an existing application is skipped" "${out}" "[SKIP] hello"
has "its newer data is untouched" "$(cat "${APPS}/hello/data.txt")" "newer"
has "the summary counts the skips" "${out}" "skipped 3"

echo "== one application, and a bad name"
rm -rf "${APPS}/hello"
out="$("${P}" restore --app hello 2>&1)"
has "--app restores only that application" "${out}" "Recovered 1 application(s)"
ok "orphan was not touched" test -f "${APPS}/orphan/db.sql"
out="$("${P}" restore --app nothere 2>&1 || true)"
has "an unknown application is reported" "${out}" "is not in the repository"
out="$("${P}" restore --snapshot abc 2>&1 || true)"
has "--snapshot needs --app" "${out}" "--snapshot needs --app"

echo "== remove: a plan first, then a confirmed removal with a final backup"
RESTIC_PASSWORD="$(sed -n 's/^RESTIC_PASSWORD=//p' "${VPS_PLATFORM_DIR}/backup/backup.env")"
export RESTIC_REPOSITORY="${WORK}/repo" RESTIC_PASSWORD
"${P}" restore --app hello >/dev/null 2>&1 || true
echo "last words" >"${APPS}/hello/data.txt"
out="$("${P}" remove hello 2>&1)"
has "without --confirm the plan is shown" "${out}" "Nothing was changed"
has "with the exact command to run" "${out}" "vps-platform remove hello --confirm hello"
if [[ "$(grep -c 'nothing is deleted' <<<"${out}")" == 1 ]]; then pass "the plan says once where the files go"; else fail "plan repeats itself: ${out}"; fi
ok "and nothing moved" test -d "${APPS}/hello"
out="$("${P}" remove hello --confirm nope 2>&1)"
has "a wrong confirmation word changes nothing" "${out}" "Nothing was changed"
ok "the application is still there" test -f "${APPS}/hello/data.txt"
out="$("${P}" remove nosuch --confirm nosuch 2>&1 || true)"
has "an unknown application is refused" "${out}" "no application named"
# An item of an application (like a WordPress site): removed alone, and not brought back by a recovery
mkdir -p "${APPS}/hello/items"
echo "site one" >"${APPS}/hello/items/one"; echo "site two" >"${APPS}/hello/items/two"
"${P}" backup run >/dev/null 2>&1
out="$(HELLO_ITEMS=1 "${P}" remove hello one --confirm one 2>&1)" || fail "removing an item failed: ${out}"
has "a new backup is taken after removing an item" "${out}" "a recovery will not bring 'one' back"
ok "the item is gone" test ! -e "${APPS}/hello/items/one"
ok "the other item stays" test -f "${APPS}/hello/items/two"
ok "the application itself stays" test -f "${APPS}/hello/data.txt"
newest="$(restic snapshots --json --tag app:hello --latest 1 | python3 -I -c 'import json,sys; print(max(json.load(sys.stdin), key=lambda x: x["time"])["short_id"])')"
files="$(restic ls "${newest}")"
has "the newest snapshot still holds the other item" "${files}" "items/two"
lacks "but no longer the removed one" "${files}" "items/one"
lacks "and no application marker was left" "$(restic snapshots --tag removed 2>&1)" "app:hello"
out="$("${P}" remove hello foo --confirm foo 2>&1 || true)"
has "an item an application does not have is refused" "${out}" "has no items"
ok "and the whole application is still there" test -f "${APPS}/hello/data.txt"
out="$("${P}" remove hello foo 2>&1 || true)"
has "also when only the plan is asked" "${out}" "vps-platform remove hello"
ok "and no marker or move happened" test -f "${APPS}/hello/data.txt"
out="$("${P}" remove hello --confirm hello 2>&1)" || fail "remove failed: ${out}"
has "a final backup is taken first" "${out}" "[ok]   hello"
has "the files are moved, not deleted" "${out}" "Its files are in"
has "the repository gets a removal marker" "${out}" "Marker saved in the repository"
ok "the application is gone from apps/" test ! -d "${APPS}/hello"
ok "its files are in removed/" test -f "$(find "${VPS_PLATFORM_DIR}/removed" -path '*/hello/data.txt' | head -n 1)"
ok "the plugin ran its remove step" test -f "$(find "${VPS_PLATFORM_DIR}/removed" -name stopped-by-remove | head -n 1)"
snaps="$(restic snapshots --json --tag app:hello)"
has "the repository has a snapshot tagged removed" "${snaps}" '"removed"'
last_ok="$(python3 -I -c 'import json,sys; s=[x for x in json.load(sys.stdin) if "removed" not in (x.get("tags") or [])]; print(max(s, key=lambda x: x["time"])["short_id"])' <<<"${snaps}")"
has "and the last real snapshot holds the final data" "$(restic dump "${last_ok}" "${APPS}/hello/data.txt" 2>/dev/null)" "last words"
out="$("${P}" restore --list 2>&1)"
has "restore --list shows it as removed" "${out}" "hello  removed on"
out="$("${P}" restore 2>&1 || true)"
has "a full restore does not bring it back" "${out}" "[SKIP] hello: removed on"
ok "and the folder stays absent" test ! -d "${APPS}/hello"
out="$("${P}" restore --app hello 2>&1 || true)"
has "asking for it by name explains why not" "${out}" "was removed on"
out="$("${P}" restore --history hello 2>&1)"
has "restore --history lists its snapshots" "${out}" "app:hello"
has "including the removal marker" "${out}" "removed"
out="$("${P}" restore --app hello --snapshot "${last_ok}" 2>&1)" || fail "restore of an older snapshot failed: ${out}"
has "an older snapshot can still be restored by its ID" "${out}" "[ok]   hello"
has "with the data it had" "$(cat "${APPS}/hello/data.txt")" "last words"
out="$("${P}" remove orphan --confirm orphan 2>&1)" || fail "remove of an application with no plugin failed: ${out}"
ok "an application no plugin handles is moved too" test -f "$(find "${VPS_PLATFORM_DIR}/removed" -path '*/orphan/db.sql' | head -n 1)"
has "and gets its marker" "${out}" "Marker saved"
# no backups on this server: removal refuses unless told
W2="$(mktemp -d)"
mkdir -p "${W2}/apps"
VPS_PLATFORM_DIR="${W2}" "${P}" plugin install hello >/dev/null
out="$(VPS_PLATFORM_DIR="${W2}" "${P}" remove hello --confirm hello 2>&1 || true)"
has "with no backups set up, removal is refused" "${out}" "backups are not set up"
ok "and nothing moved" test -d "${W2}/apps/hello"
VPS_PLATFORM_DIR="${W2}" "${P}" remove hello --confirm hello --no-backup >/dev/null 2>&1
ok "--no-backup lets it go" test ! -d "${W2}/apps/hello"
unset RESTIC_REPOSITORY RESTIC_PASSWORD

echo "== a repository with nothing for this platform, and a wrong password"
rm -rf "${APPS:?}"/*
sed -i 's/^RESTIC_PASSWORD=.*/RESTIC_PASSWORD=wrong/' "${VPS_PLATFORM_DIR}/backup/backup.env"
out="$("${P}" restore 2>&1 || true)"
has "a wrong repository password stops the recovery" "${out}" "Fatal"
ok "and nothing was restored" test -z "$(ls -A "${APPS}")"
echo "ALL CHECKS PASSED"
