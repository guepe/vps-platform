#!/usr/bin/env bash
# Runs inside the disposable container started by e11-rehearsal.sh.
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
# Docker stub: `info` works, `pull` succeeds unless the reference says "broken" and is logged;
# everything else is the real Docker CLI.
REAL_DOCKER="$(command -v docker)"
cat >/usr/local/bin/docker <<STUB
#!/bin/bash
[[ "\$1" == info ]] && exit 0
if [[ "\$1" == pull ]]; then
    ref="\${@: -1}"
    echo "\${ref}" >>/tmp/pulled
    [[ "\${ref}" == *broken* ]] && exit 1
    exit 0
fi
if [[ "\$1" == tag ]]; then echo "\$2 \$3" >>/tmp/tagged; exit 0; fi
if [[ "\$1 \$2" == "image inspect" ]]; then grep -q " \$3\\$" /tmp/tagged 2>/dev/null; exit \$?; fi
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
"${P}" backup setup --from-file "${WORK}/in.env" >/dev/null
"${P}" plugin install hello >/dev/null
export HELLO_IMAGES=$'fixture/one:1\nfixture/two:2'
count_snaps() { RESTIC_PASSWORD="$(sed -n 's/^RESTIC_PASSWORD=//p' "${VPS_PLATFORM_DIR}/backup/backup.env")" RESTIC_REPOSITORY="${WORK}/repo" restic snapshots --json --tag app:hello | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))'; }

echo "== nothing is behind"
: >/tmp/pulled
out="$("${P}" update 2>&1)"
has "an up-to-date application is reported so" "${out}" "[ok]   hello: running with the current images"
has "every image of the plugin was pulled" "$(cat /tmp/pulled)" "fixture/two:2"
ok "no update ran" test ! -f "${APPS}/hello/updated"
has "the summary counts it" "${out}" "Up to date: 1; updated: 0"
ok "no backup was taken for nothing" test "$(count_snaps)" -eq 0

echo "== something is behind: check first"
printf 'fixture/one:1 sha256:aaaa sha256:bbbb\n' >"${APPS}/hello/outdated"
out="$("${P}" update --check 2>&1)"
has "--check reports the update" "${out}" "[update available] hello: fixture/one:1"
ok "and changes nothing" test ! -f "${APPS}/hello/updated"
ok "and takes no backup" test "$(count_snaps)" -eq 0
out="$("${P}" update --check 2>&1)"
has "asking again still reports it (the pull did not hide it)" "${out}" "[update available]"

echo "== apply"
out="$("${P}" update 2>&1)" || fail "update failed: ${out}"
has "a backup is taken first" "${out}" "Backing up hello before the update"
ok "the backup exists" test "$(count_snaps)" -eq 1
ok "the plugin recreated its services" test -s "${APPS}/hello/updated"
has "the result is reported" "${out}" "[ok]   hello: updated (fixture/one:1); healthy"
has "the previous image is named" "${out}" "was: fixture/one:1 sha256:aaaa"
has "and logged" "$(cat "${VPS_PLATFORM_DIR}/updates.log")" "hello fixture/one:1 sha256:aaaa -> sha256:bbbb"
out="$("${P}" update 2>&1)"
has "run again, nothing is left to do" "${out}" "running with the current images"
ok "and no second backup" test "$(count_snaps)" -eq 1

echo "== a failing update says how to go back"
printf 'fixture/two:2 sha256:cccc sha256:dddd\n' >"${APPS}/hello/outdated"
touch "${APPS}/hello/fail-update"
out="$("${P}" update 2>&1 || true)"
has "the failure is reported" "${out}" "[FAIL] hello: it is not healthy after the update"
has "with the way back" "${out}" "docker tag vps-platform-previous:fixture-two-2 fixture/two:2"
has "the old image was kept under that tag before the update" "$(cat /tmp/tagged)" "sha256:cccc vps-platform-previous:fixture-two-2"
rm -f "${APPS}/hello/fail-update" "${APPS}/hello/outdated"

echo "== an image recipe: the way back is the base image it was pinned to"
D1="sha256:$(printf '1%.0s' $(seq 64))"; D2="sha256:$(printf '2%.0s' $(seq 64))"
printf 'odoo:19.0 recipe:%s current:%s\n' "${D1}" "${D2}" >"${APPS}/hello/outdated"
out="$("${P}" update 2>&1)" || fail "update failed: ${out}"
has "a successful update of a recipe prints the way back" "${out}" "to go back: vps-platform plugin run hello image-rollback ${D1}"
printf 'odoo:19.0 recipe:%s current:%s\n' "${D1}" "${D2}" >"${APPS}/hello/outdated"
touch "${APPS}/hello/fail-update"
out="$("${P}" update 2>&1 || true)"
has "and so does a failed one" "${out}" "to go back: vps-platform plugin run hello image-rollback ${D1}"

echo "== an application that is not healthy is not updated"
printf 'fixture/one:1 sha256:eeee sha256:ffff\n' >"${APPS}/hello/outdated"
mv "${APPS}/hello/settings.env" "${WORK}/settings.hello"
before="$(count_snaps)"
out="$("${P}" update 2>&1 || true)"
has "it is skipped" "${out}" "[SKIP] hello: it is not healthy right now"
ok "and not backed up" test "$(count_snaps)" -eq "${before}"
mv "${WORK}/settings.hello" "${APPS}/hello/settings.env"

echo "== a pull that fails"
out="$(HELLO_IMAGES="fixture/broken:1" "${P}" update 2>&1 || true)"
has "a failed pull is reported" "${out}" "could not pull fixture/broken:1"
rm -f "${APPS}/hello/outdated"

echo "== no backups on this server"
W2="$(mktemp -d)"
mkdir -p "${W2}/apps"
VPS_PLATFORM_DIR="${W2}" "${P}" plugin install hello >/dev/null
printf 'fixture/one:1 sha256:1 sha256:2\n' >"${W2}/apps/hello/outdated"
out="$(VPS_PLATFORM_DIR="${W2}" "${P}" update 2>&1 || true)"
has "without backups the update is refused" "${out}" "backups are not set up"
ok "and nothing ran" test ! -f "${W2}/apps/hello/updated"
VPS_PLATFORM_DIR="${W2}" "${P}" update --no-backup >/dev/null 2>&1
ok "--no-backup lets it through" test -s "${W2}/apps/hello/updated"

echo "== arguments"
out="$("${P}" update nosuch 2>&1 || true)"
has "an unknown application is refused" "${out}" "no application named"
echo "ALL CHECKS PASSED"
