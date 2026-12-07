#!/usr/bin/env bash
# `status`: report whether the foundation is ready. Run it as the operator.

status_check() {
    local label="$1" hint="$2"
    shift 2
    if "$@" >/dev/null 2>&1; then
        log "[ok]   ${label}"
    else
        log "[FAIL] ${label} - ${hint}"
        STATUS_FAILED=$((STATUS_FAILED + 1))
    fi
}

status_dir_writable() { [[ -d "$1" && -w "$1" ]]; }

cmd_status() {
    STATUS_FAILED=0
    status_check "Docker is reachable" \
        "is Docker running, and is your account in the docker group? Log in again after init." \
        docker info
    status_check "Docker Compose is available" \
        "install the docker-compose-plugin package, or run init again." \
        docker compose version
    status_check "Platform directory ${PLATFORM_DIR}" \
        "missing or not writable by this account; run init again." \
        status_dir_writable "${PLATFORM_DIR}"
    status_check "Proxy network ${PROXY_NETWORK}" \
        "missing; run init again." \
        docker network inspect "${PROXY_NETWORK}"

    if [[ "${STATUS_FAILED}" -gt 0 ]]; then
        log ""
        log "Platform incomplete: ${STATUS_FAILED} check(s) failed."
        return 1
    fi

    local apps=0 entry
    for entry in "${PLATFORM_DIR}/apps"/*/; do
        [[ -d "${entry}" ]] && apps=$((apps + 1))
    done
    log ""
    if [[ "${apps}" -eq 0 ]]; then
        log "Platform ready · no applications installed"
    else
        log "Platform ready · ${apps} application(s) installed"
    fi
}
