#!/usr/bin/env bash
# Runs inside the disposable container started by e4-rehearsal.sh.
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
init_ensure_docker >/dev/null 2>&1

# Stub: record and simulate the commands that start or stop Caddy.
REAL_DOCKER="$(command -v docker)"
cat >/usr/local/bin/docker <<STUB
#!/bin/bash
if [[ "\$1" == compose ]]; then
    args=("\${@:2}")
    [[ "\${args[0]:-}" == --progress ]] && args=("\${args[@]:2}")
    sub="\${args[0]:-}"
fi
if [[ "\$1" == compose ]] && [[ "\${sub}" =~ ^(up|down|exec|ps)\$ ]]; then
    echo "\${sub}" >>/tmp/docker-calls
    case "\${sub}" in
        up) touch /tmp/caddy-running ;;
        down) rm -f /tmp/caddy-running ;;
        ps) [[ -f /tmp/caddy-running ]] && echo abc123 || true ;;
    esac
    exit 0
fi
exec ${REAL_DOCKER} "\$@"
STUB
chmod +x /usr/local/bin/docker
calls() { grep -c "^$1\$" /tmp/docker-calls 2>/dev/null || true; }

WORK="$(mktemp -d)"
export VPS_PLATFORM_DIR="${WORK}/platform"
mkdir -p "${VPS_PLATFORM_DIR}/apps"
P="${ROOT}/bin/vps-platform"
CADDY="${VPS_PLATFORM_DIR}/caddy"

echo "== no route: no Caddy at all"
out="$("${P}" caddy status)"
if [[ "${out}" == "No published route: Caddy is not needed and not running." ]]; then pass "status reports nothing is published"; else fail "status: ${out}"; fi
if [[ ! -e "${CADDY}" && ! -e /tmp/docker-calls ]]; then pass "no Caddy directory, no container started"; else fail "something exists with no route"; fi
if ! grep -rqi odoo "${ROOT}/lib/caddy.sh" "${ROOT}/lib/caddy"; then pass "no default route that assumes Odoo"; else fail "Odoo found in the Caddy code"; fi

echo "== invalid input is refused before anything is written"
for args in "Bad_Name app.example.org web:80" "app APP.example.org web:80" "app app.example.org web" "app app.example.org web:80;x"; do
    # shellcheck disable=SC2086
    if "${P}" caddy publish ${args} >/dev/null 2>&1; then fail "accepted: ${args}"; fi
done
if [[ ! -e "${CADDY}" ]]; then pass "invalid name, host and upstream refused, nothing written"; else fail "files written for invalid input"; fi

echo "== first route starts Caddy"
out="$("${P}" caddy publish shop shop.example.org web:8080)"
if [[ "${out}" == *"Caddy started"* && "$(calls up)" == 1 && -f /tmp/caddy-running ]]; then pass "first route starts Caddy once"; else fail "start: ${out}"; fi
if grep -q 'reverse_proxy web:8080' "${CADDY}/routes.d/shop.caddy" && grep -q '^shop.example.org {' "${CADDY}/routes.d/shop.caddy"; then pass "route file written"; else fail "route file"; fi
if grep -q 'import /etc/caddy/routes.d/\*.caddy' "${CADDY}/Caddyfile"; then pass "Caddyfile imports the routes"; else fail "Caddyfile"; fi
out="$("${P}" caddy status)"
if [[ "${out}" == *"Caddy: running"* && "${out}" == *"shop: shop.example.org"* ]]; then pass "status lists the route"; else fail "status: ${out}"; fi

echo "== only Caddy may publish public ports"
if (cd "${CADDY}" && PROXY_NETWORK=vps-platform-proxy "${REAL_DOCKER}" compose config -q); then pass "Caddy compose file is valid"; else fail "invalid compose"; fi
. "${ROOT}/lib/compose-check.sh"
out="$( (compose_check_ports "${CADDY}/compose.yaml") 2>&1 || true)"
if [[ "${out}" == *"caddy: port 80"* ]]; then pass "the same file is refused for any other service"; else fail "port rule: ${out}"; fi

echo "== second route reloads, settings apply"
printf 'CADDY_EMAIL=ops@example.org\nCADDY_TLS_INTERNAL=yes\n' >"${CADDY}/settings.env"; chmod 600 "${CADDY}/settings.env"
out="$("${P}" caddy publish blog blog.example.org blog:2368)"
if [[ "${out}" == *"Caddy reloaded"* && "$(calls up)" == 1 && "$(calls exec)" == 1 ]]; then pass "second route reloads, does not restart"; else fail "reload: ${out}"; fi
if grep -q 'tls internal' "${CADDY}/routes.d/blog.caddy" && grep -q 'email ops@example.org' "${CADDY}/Caddyfile"; then pass "TLS and contact settings applied"; else fail "settings not applied"; fi

echo "== removing routes"
out="$("${P}" caddy unpublish shop)"
if [[ "${out}" == *"Caddy reloaded"* && -f /tmp/caddy-running && ! -e "${CADDY}/routes.d/shop.caddy" ]]; then pass "one route removed, Caddy stays"; else fail "unpublish one: ${out}"; fi
out="$("${P}" caddy unpublish blog)"
if [[ "${out}" == *"Caddy stopped"* && ! -f /tmp/caddy-running && "$(calls down)" == 1 ]]; then pass "last route removed, Caddy stopped"; else fail "unpublish last: ${out}"; fi
out="$("${P}" caddy unpublish blog)"
if [[ "${out}" == *"is not published"* ]]; then pass "removing again is harmless"; else fail "second unpublish: ${out}"; fi
out="$("${P}" caddy status)"
if [[ "${out}" == "No published route: Caddy is not needed and not running." ]]; then pass "back to nothing published"; else fail "final status: ${out}"; fi
echo "ALL CHECKS PASSED"
