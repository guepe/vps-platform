#!/usr/bin/env bash
# Caddy on demand. A plugin publishes a route with `caddy_publish`; the first
# route starts Caddy, and removing the last one stops it. With no route there
# is no Caddy, no open port 80/443 and nothing public.

# shellcheck source=lib/settings.sh
. "${ROOT}/lib/settings.sh"
# shellcheck source=lib/compose-check.sh
. "${ROOT}/lib/compose-check.sh"

CADDY_DIR="${PLATFORM_DIR}/caddy"

caddy_usage() {
    cat <<USAGE
Usage: vps-platform caddy <command>

  publish NAME HOST UPSTREAM   Publish HOST (for example app.example.org), proxied to UPSTREAM
                               (a container name and port on the proxy network, for example web:8080)
  unpublish NAME               Remove a route; Caddy stops when the last route is gone
  status                       Show the published routes
USAGE
}

caddy_compose() {
    (cd "${CADDY_DIR}" && PROXY_NETWORK="${PROXY_NETWORK}" docker compose --progress quiet "$@")
}

caddy_running() {
    [[ -n "$(caddy_compose ps --status running -q 2>/dev/null)" ]]
}

caddy_routes() {
    local f
    for f in "${CADDY_DIR}/routes.d"/*.caddy; do
        [[ -e "${f}" ]] && printf '%s\n' "$(basename "${f}" .caddy)"
    done
}

# caddy_reload: Caddy logs the reload as JSON on its error output; show that only if it fails.
caddy_reload() {
    local out
    if ! out="$(caddy_compose exec -T caddy caddy reload --config /etc/caddy/Caddyfile 2>&1 </dev/null)"; then
        printf '%s\n' "${out}" >&2
        die "Caddy could not reload its configuration (see above)."
    fi
}

# Optional settings in caddy/settings.env: CADDY_EMAIL (Let's Encrypt contact),
# CADDY_TLS_INTERNAL=yes (Caddy's own CA, for tests and private networks).
caddy_write_files() {
    CADDY_EMAIL="" CADDY_TLS_INTERNAL=""
    settings_load "${CADDY_DIR}/settings.env" "CADDY_EMAIL CADDY_TLS_INTERNAL"
    install -d -m 750 "${CADDY_DIR}" "${CADDY_DIR}/routes.d"
    cp "${ROOT}/lib/caddy/compose.yaml" "${CADDY_DIR}/compose.yaml"
    {
        if [[ -n "${CADDY_EMAIL}" ]]; then printf '{\n    email %s\n}\n\n' "${CADDY_EMAIL}"; fi
        printf 'import /etc/caddy/routes.d/*.caddy\n'
    } >"${CADDY_DIR}/Caddyfile"
}

# caddy_publish NAME HOST UPSTREAM
caddy_publish() {
    local name="${1:-}" host="${2:-}" upstream="${3:-}"
    [[ "${name}" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "invalid route name '${name}'."
    [[ "${host}" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || die "invalid host name '${host}'."
    [[ "${upstream}" =~ ^[A-Za-z0-9_.-]+:[0-9]{1,5}$ ]] || die "invalid upstream '${upstream}': use NAME:PORT."
    caddy_write_files
    compose_check_ports "${CADDY_DIR}/compose.yaml" "" caddy
    {
        printf '%s {\n' "${host}"
        if [[ "${CADDY_TLS_INTERNAL}" == yes ]]; then printf '    tls internal\n'; fi
        printf '    reverse_proxy %s\n}\n' "${upstream}"
    } >"${CADDY_DIR}/routes.d/${name}.caddy"
    if caddy_running; then
        caddy_reload
        log "Route '${name}' published (${host} -> ${upstream}); Caddy reloaded."
    else
        caddy_compose up -d >/dev/null
        log "Route '${name}' published (${host} -> ${upstream}); Caddy started."
    fi
}

caddy_unpublish() {
    local name="${1:-}"
    [[ -n "${name}" ]] || die "unpublish needs a route name."
    if [[ ! -f "${CADDY_DIR}/routes.d/${name}.caddy" ]]; then
        log "Route '${name}' is not published."
        return 0
    fi
    rm -f "${CADDY_DIR}/routes.d/${name}.caddy"
    if [[ -z "$(caddy_routes)" ]]; then
        caddy_compose down >/dev/null
        log "Route '${name}' removed; no route left, Caddy stopped."
    else
        caddy_reload
        log "Route '${name}' removed; Caddy reloaded."
    fi
}

caddy_status() {
    if [[ ! -d "${CADDY_DIR}/routes.d" || -z "$(caddy_routes)" ]]; then
        log "No published route: Caddy is not needed and not running."
        return 0
    fi
    if caddy_running; then log "Caddy: running"; else log "Caddy: NOT running although routes exist"; fi
    local f
    for f in "${CADDY_DIR}/routes.d"/*.caddy; do
        printf '  %s: %s\n' "$(basename "${f}" .caddy)" "$(head -1 "${f}" | tr -d ' {')"
    done
}

cmd_caddy() {
    local sub="${1:-}"
    [[ $# -eq 0 ]] || shift
    case "${sub}" in
        publish) caddy_publish "$@" ;;
        unpublish) caddy_unpublish "$@" ;;
        status) caddy_status ;;
        -h | --help | help | "") caddy_usage ;;
        *) caddy_usage >&2; die "unknown caddy command '${sub}'." ;;
    esac
}
