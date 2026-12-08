#!/usr/bin/env bash
# Runs inside the disposable container started by e2-rehearsal.sh.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }

apt-get update -qq
apt-get install -y -qq curl ca-certificates python3 openssh-client >/dev/null
ROOT=/repo
# shellcheck source=lib/common.sh
. "${ROOT}/lib/common.sh"
# shellcheck source=lib/init.sh
. "${ROOT}/lib/init.sh"
init_ensure_docker >/dev/null 2>&1   # Docker CLI and Compose only; no daemon is needed here
# shellcheck source=lib/settings.sh
. "${ROOT}/lib/settings.sh"
# shellcheck source=lib/compose-check.sh
. "${ROOT}/lib/compose-check.sh"
FIX="${ROOT}/tests/fixtures"
WORK="$(mktemp -d)"

echo "== settings: save, load, permissions, atomic write"
# shellcheck disable=SC2016  # the value must stay literal
DB_PASSWORD='p@ss $(touch /tmp/pwned) `touch /tmp/pwned2`; x'
DB_USER="admin"
settings_save "${WORK}/s.env" DB_USER DB_PASSWORD
if [[ "$(stat -c %a "${WORK}/s.env")" == 600 ]]; then pass "file is 0600"; else fail "file mode is not 0600"; fi
if [[ -z "$(find "${WORK}" -mindepth 1 ! -name s.env)" ]]; then pass "no temporary file left"; else fail "temporary file left"; fi
unset DB_USER DB_PASSWORD
settings_load "${WORK}/s.env" "DB_USER DB_PASSWORD"
# shellcheck disable=SC2016
if [[ "${DB_USER}" == admin && "${DB_PASSWORD}" == 'p@ss $(touch /tmp/pwned) `touch /tmp/pwned2`; x' ]]; then pass "values round-trip unchanged"; else fail "values changed"; fi
if [[ ! -e /tmp/pwned && ! -e /tmp/pwned2 ]]; then pass "a value is never executed"; else fail "a value was executed"; fi

echo "== settings: unknown keys and unsafe files"
printf 'DB_USER=other\nEVIL=secret-value\nnot a line\n' >"${WORK}/u.env"; chmod 600 "${WORK}/u.env"
out="$(settings_load "${WORK}/u.env" "DB_USER" 2>&1)"
if [[ "${out}" == *"unknown key 'EVIL'"* && "${out}" != *secret-value* ]]; then pass "unknown key named, value never shown"; else fail "unknown key handling: ${out}"; fi
if [[ -z "${EVIL:-}" ]]; then pass "unknown key not loaded"; else fail "unknown key was loaded"; fi
chmod 644 "${WORK}/u.env"
out="$( (settings_load "${WORK}/u.env" "DB_USER") 2>&1 || true)"
if [[ "${out}" == *"readable by other users"* ]]; then pass "world-readable file refused"; else fail "world-readable file accepted"; fi
# shellcheck disable=SC2034  # read indirectly by settings_save
BAD=$'a\nb'
out="$( (settings_save "${WORK}/n.env" BAD) 2>&1 || true)"
if [[ "${out}" == *"line break"* && ! -e "${WORK}/n.env" ]]; then pass "value with a line break refused"; else fail "line break accepted"; fi

echo "== published ports"
if compose_check_ports "${FIX}/plugins/hello/compose.yaml"; then pass "127.0.0.1 binding accepted"; else fail "loopback binding refused"; fi
out="$( (compose_check_ports "${FIX}/compose-public.yaml") 2>&1 || true)"
if [[ "${out}" == *"db: port 5984"* ]]; then pass "public port refused and named"; else fail "public port accepted: ${out}"; fi
out="$( (compose_check_ports "${FIX}/compose-mixed.yaml") 2>&1 || true)"
if [[ "${out}" == *"other: port 8443"* && "${out}" != *"private:"* ]]; then pass "only the public binding is reported"; else fail "mixed file: ${out}"; fi

echo "== root is refused where the platform belongs to an operator"
OWNED="${WORK}/owned"
mkdir -p "${OWNED}/apps"
chown -R nobody "${OWNED}"
for cmd in "plugin install hello" "backup run" "restore" "monitor run" "remove hello" "backup confirm-key"; do
    # shellcheck disable=SC2086
    out="$(VPS_PLATFORM_DIR="${OWNED}" "${ROOT}/bin/vps-platform" ${cmd} 2>&1 || true)"
    if [[ "${out}" == *"run this as 'nobody'"* && "${out}" == *"sudo -u nobody vps-platform ${cmd}"* ]]; then pass "'${cmd}' as root is refused, with the right command"; else fail "'${cmd}' as root: ${out}"; fi
done
out="$(VPS_PLATFORM_DIR="${OWNED}" "${ROOT}/bin/vps-platform" plugin list 2>&1)"
if [[ "${out}" != *"run this as"* ]]; then pass "reading (plugin list) is still allowed as root"; else fail "plugin list refused"; fi

echo "== plugin contract"
PLATFORM="${ROOT}/bin/vps-platform"
export VPS_PLATFORM_DIR="${WORK}/platform"
out="$("${PLATFORM}" plugin list)"
if [[ "${out}" == $'couchdb\nwordpress\nodoo' ]]; then pass "couchdb, wordpress and odoo are the built-in plugins"; else fail "unexpected plugin list: ${out}"; fi
out="$("${PLATFORM}" plugin install hello 2>&1 || true)"
if [[ "${out}" == *"not a built-in plugin"* ]]; then pass "a plugin outside the explicit list is refused"; else fail "unknown plugin accepted"; fi
export VPS_PLATFORM_PLUGINS=hello VPS_PLATFORM_PLUGINS_DIR="${FIX}/plugins"
out="$("${PLATFORM}" plugin install hello 2>&1)"
APP="${VPS_PLATFORM_DIR}/apps/hello/settings.env"
if [[ -f "${APP}" && "$(stat -c %a "${APP}")" == 600 ]]; then pass "plugin created its own 0600 settings"; else fail "plugin settings missing or not 0600"; fi
pw="$(sed -n 's/^HELLO_PASSWORD=//p' "${APP}")"
if [[ -n "${pw}" && "${out}" != *"${pw}"* ]]; then pass "secret absent from command output"; else fail "secret printed or missing"; fi
sum1="$(sha256sum "${APP}")"
"${PLATFORM}" plugin install hello >/dev/null
if [[ "$(sha256sum "${APP}")" == "${sum1}" ]]; then pass "second install keeps existing credentials"; else fail "credentials regenerated"; fi
out="$("${PLATFORM}" plugin status hello)"
if [[ "${out}" == "hello: ready" ]]; then pass "plugin status reports ready"; else fail "plugin status: ${out}"; fi
echo "ALL CHECKS PASSED"
