#!/usr/bin/env bash
# Plugin contract. A built-in plugin is a directory plugins/NAME containing:
#   plugin.sh     entry point, run as `plugin.sh install` or `plugin.sh status`
#   compose.yaml  its explicit Docker Compose configuration (optional)
# The platform exports PLATFORM_DIR, APP_DIR (the plugin's own directory under
# apps/), PROXY_NETWORK, PLUGIN_DIR and VPS_PLATFORM_LIB (this directory, so a
# plugin can source settings.sh and compose-check.sh). A plugin owns its
# secrets, database networks and initialization; the platform owns none.

# The explicit list of built-in plugins. Each name must exist under plugins/.
# shellcheck disable=SC2206
BUILTIN_PLUGINS=(${VPS_PLATFORM_PLUGINS-couchdb wordpress odoo})
PLUGINS_DIR="${VPS_PLATFORM_PLUGINS_DIR:-${ROOT}/plugins}"

plugin_list() {
    if [[ ${#BUILTIN_PLUGINS[@]} -eq 0 ]]; then
        log "No built-in plugins yet."
    else
        printf '%s\n' "${BUILTIN_PLUGINS[@]}"
    fi
}

plugin_run() {
    local name="${1:-}" cmd="${2:-}" entry known=0 p
    shift 2 2>/dev/null || true
    [[ -n "${name}" && -n "${cmd}" ]] || die "usage: vps-platform plugin install|status NAME"
    for p in "${BUILTIN_PLUGINS[@]}"; do [[ "${p}" == "${name}" ]] && known=1; done
    [[ "${known}" -eq 1 ]] || die "'${name}' is not a built-in plugin (see: vps-platform plugin list)."
    entry="${PLUGINS_DIR}/${name}/plugin.sh"
    [[ -x "${entry}" ]] || die "plugin '${name}' has no executable plugin.sh."
    env PLATFORM_DIR="${PLATFORM_DIR}" APP_DIR="${PLATFORM_DIR}/apps/${name}" \
        PROXY_NETWORK="${PROXY_NETWORK}" PLUGIN_DIR="${PLUGINS_DIR}/${name}" \
        VPS_PLATFORM_LIB="${ROOT}/lib" "${entry}" "${cmd}" "$@"
}

cmd_plugin() {
    local sub="${1:-}"
    [[ $# -eq 0 ]] || shift
    case "${sub}" in
        list) plugin_list ;;
        install | status)
            [[ $# -ge 1 ]] || die "usage: vps-platform plugin ${sub} NAME [ARGS...]"
            plugin_run "$1" "${sub}" "${@:2}"
            ;;
        run)
            [[ $# -ge 2 ]] || die "usage: vps-platform plugin run NAME COMMAND [ARGS...]"
            plugin_run "$1" "$2" "${@:3}"
            ;;
        *) die "usage: vps-platform plugin list | install NAME [ARGS...] | status NAME | run NAME COMMAND [ARGS...]" ;;
    esac
}
