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
cp "${VPS_PLATFORM_DIR}/backup/backup.env" "${WORK}/old-backup.env"

echo "== a new server: nothing but the repository settings"
rm -rf "${VPS_PLATFORM_DIR}"
mkdir -p "${APPS}"
cp "${WORK}/old-backup.env" "${WORK}/new.env"
"${P}" backup setup --from-file "${WORK}/new.env" >/dev/null
ok "the new server has no application" test -z "$(ls -A "${APPS}")"

out="$("${P}" restore --list 2>&1)"
has "list shows hello" "${out}" "hello  snapshot"
has "list shows orphan as files only" "${out}" "orphan"
has "list says which one has no plugin" "${out}" "no plugin: files only"
ok "list changes nothing" test -z "$(ls -A "${APPS}")"

echo "== recover"
out="$("${P}" restore 2>&1)"
has "hello is recovered and started by its plugin" "${out}" "[ok]   hello"
has "its plugin step ran" "${out}" "hello: recovered."
has "orphan comes back as files, with a warning" "${out}" "[WARN] orphan"
has "the summary counts both" "${out}" "Recovered 2 application(s); skipped 0; failed 0."
has "hello data is back" "$(cat "${APPS}/hello/data.txt")" "hello data"
has "orphan data is back" "$(cat "${APPS}/orphan/db.sql")" "orphan data"
has "the credentials are the old ones" "$(cat "${APPS}/hello/settings.env")" "${SECRET_BEFORE}"
ok "the plugin's recovery step left its mark" test -s "${APPS}/hello/recovered"
mode="$(stat -c %a "${APPS}/hello/settings.env")"
has "the secret file kept its 0600 mode" "${mode}" 600
ok "no staging directory is left" test -z "$(find "${VPS_PLATFORM_DIR}/backup" -maxdepth 1 -name 'recover-*' -print -quit)"

echo "== it never overwrites"
echo "newer" >"${APPS}/hello/data.txt"
out="$("${P}" restore 2>&1 || true)"
has "an existing application is skipped" "${out}" "[SKIP] hello"
has "its newer data is untouched" "$(cat "${APPS}/hello/data.txt")" "newer"
has "the summary counts the skips" "${out}" "skipped 2"

echo "== one application, and a bad name"
rm -rf "${APPS}/hello"
out="$("${P}" restore --app hello 2>&1)"
has "--app restores only that application" "${out}" "Recovered 1 application(s)"
ok "orphan was not touched" test -f "${APPS}/orphan/db.sql"
out="$("${P}" restore --app nothere 2>&1 || true)"
has "an unknown application is reported" "${out}" "is not in the repository"
out="$("${P}" restore --snapshot abc 2>&1 || true)"
has "--snapshot needs --app" "${out}" "--snapshot needs --app"

echo "== a repository with nothing for this platform, and a wrong password"
rm -rf "${APPS:?}"/*
sed -i 's/^RESTIC_PASSWORD=.*/RESTIC_PASSWORD=wrong/' "${VPS_PLATFORM_DIR}/backup/backup.env"
out="$("${P}" restore 2>&1 || true)"
has "a wrong repository password stops the recovery" "${out}" "Fatal"
ok "and nothing was restored" test -z "$(ls -A "${APPS}")"
echo "ALL CHECKS PASSED"
