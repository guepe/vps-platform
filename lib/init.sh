#!/usr/bin/env bash
# `init`: prepare an Ubuntu 24.04 VPS with zero applications.
# Safe to run again: existing accounts, SSH keys, permissions and
# configuration are left as they are.
#
# Adapted from the Docker installation step of odoo-vps legacy/scripts/bootstrap.sh
# (MIT, https://github.com/guepe/odoo-vps). Unlike the original, it does not
# copy root's authorized_keys, upgrade packages or configure a firewall.

# 1 = list what would be done and change nothing (set by cmd_init; 0 when a function is called on its own)
INIT_DRY="${INIT_DRY:-0}"

init_usage() {
    cat <<USAGE
Usage: sudo vps-platform init --user NAME --ssh-key KEY [--sudo] [--dry-run]

  --user NAME      Linux operator account to create or reuse
  --ssh-key KEY    SSH public key: path to a .pub file, or the key itself
  --sudo           Also give the operator passwordless sudo (off by default)
  --dry-run        List what would be done, change nothing (no sudo needed)
USAGE
}

init_read_key() {
    local source="$1" key
    if [[ -f "${source}" ]]; then
        key="$(grep -v '^[[:space:]]*#' "${source}" | grep -m1 -v '^[[:space:]]*$' || true)"
    else
        key="${source}"
    fi
    [[ -n "${key}" ]] || die "no SSH public key found in '${source}'."
    local tmp
    tmp="$(mktemp)"
    printf '%s\n' "${key}" >"${tmp}"
    if ! ssh-keygen -l -f "${tmp}" >/dev/null 2>&1; then
        rm -f "${tmp}"
        die "the value given to --ssh-key is not a valid SSH public key."
    fi
    rm -f "${tmp}"
    printf '%s\n' "${key}"
}

init_ensure_user() {
    local name="$1"
    if id "${name}" >/dev/null 2>&1; then
        log "Operator account '${name}' already exists: kept as is."
    else
        if [[ "${INIT_DRY}" -eq 1 ]]; then log "Would create operator account '${name}'."; return 0; fi
        useradd --create-home --shell /bin/bash --user-group "${name}"
        log "Operator account '${name}' created."
    fi
}

init_ensure_key() {
    local name="$1" key="$2" home ssh_dir auth type blob
    home="$(getent passwd "${name}" | cut -d: -f6 || true)"
    if [[ -z "${home}" ]]; then
        # dry run only: the account does not exist yet
        log "Would authorize the SSH key for '${name}'."
        return 0
    fi
    ssh_dir="${home}/.ssh"
    auth="${ssh_dir}/authorized_keys"
    if [[ "${INIT_DRY}" -eq 1 ]]; then
        if [[ -r "${auth}" ]] && awk -v t="${key%% *}" -v b="$(cut -d' ' -f2 <<<"${key}")" \
            '{ for (i = 1; i < NF; i++) if ($i == t && $(i + 1) == b) f = 1 } END { exit !f }' "${auth}"; then
            log "SSH key already authorized for '${name}': kept as is."
        else
            log "Would authorize the SSH key for '${name}'."
        fi
        return 0
    fi
    [[ -d "${ssh_dir}" ]] || install -d -m 700 -o "${name}" -g "${name}" "${ssh_dir}"
    [[ -e "${auth}" ]] || install -m 600 -o "${name}" -g "${name}" /dev/null "${auth}"
    read -r type blob _ <<<"${key}"
    if awk -v t="${type}" -v b="${blob}" \
        '{ for (i = 1; i < NF; i++) if ($i == t && $(i + 1) == b) f = 1 } END { exit !f }' "${auth}"; then
        log "SSH key already authorized for '${name}': kept as is."
    else
        [[ ! -s "${auth}" || -z "$(tail -c1 "${auth}")" ]] || printf '\n' >>"${auth}"
        printf '%s\n' "${key}" >>"${auth}"
        log "SSH key added for '${name}'."
    fi
}

init_ensure_docker() {
    if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        log "Docker and Compose already installed."
        return
    fi
    if [[ "${INIT_DRY}" -eq 1 ]]; then log "Would install Docker and Compose from the official repository."; return 0; fi
    log "Installing Docker and Compose from the official repository."
    apt-get update -y
    apt-get install -y ca-certificates curl gnupg
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    # shellcheck disable=SC1091
    . /etc/os-release
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu %s stable\n' \
        "$(dpkg --print-architecture)" "${VERSION_CODENAME}" >/etc/apt/sources.list.d/docker.list
    apt-get update -y
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    if [[ -d /run/systemd/system ]]; then
        systemctl enable --now docker
    fi
}

init_ensure_restic() {
    if command -v restic >/dev/null 2>&1; then
        log "Restic already installed."
    elif [[ "${INIT_DRY}" -eq 1 ]]; then
        log "Would install Restic."
    else
        apt-get update -y
        apt-get install -y restic
        log "Restic installed."
    fi
}

# Compression tools the WordPress import reads (bzip2 is not in a minimal Ubuntu).
init_ensure_tools() {
    local missing=() tool
    for tool in bzip2 xz gzip; do command -v "${tool}" >/dev/null 2>&1 || missing+=("${tool}"); done
    if [[ "${#missing[@]}" -eq 0 ]]; then
        log "Compression tools already installed."
        return 0
    fi
    if [[ "${INIT_DRY}" -eq 1 ]]; then log "Would install compression tools: ${missing[*]}."; return 0; fi
    apt-get update -y
    # xz's package is xz-utils
    apt-get install -y "${missing[@]/xz/xz-utils}"
    log "Compression tools installed: ${missing[*]}."
}

init_ensure_docker_group() {
    local name="$1"
    if ! id "${name}" >/dev/null 2>&1; then
        log "Would add '${name}' to the docker group."
    elif id -nG "${name}" | tr ' ' '\n' | grep -qx docker; then
        log "'${name}' is already in the docker group."
    elif [[ "${INIT_DRY}" -eq 1 ]]; then
        log "Would add '${name}' to the docker group."
    else
        usermod -aG docker "${name}"
        log "'${name}' added to the docker group."
    fi
}

init_ensure_dirs() {
    local name="$1" dir
    for dir in "${PLATFORM_DIR}" "${PLATFORM_DIR}/apps"; do
        if [[ -d "${dir}" ]]; then
            log "Directory ${dir} already exists: permissions kept."
        elif [[ "${INIT_DRY}" -eq 1 ]]; then
            log "Would create directory ${dir}."
        else
            install -d -m 750 -o "${name}" -g "${name}" "${dir}"
            log "Directory ${dir} created."
        fi
    done
}

init_ensure_network() {
    if docker network inspect "${PROXY_NETWORK}" >/dev/null 2>&1; then
        log "Network ${PROXY_NETWORK} already exists."
    elif [[ "${INIT_DRY}" -eq 1 ]]; then
        log "Would create network ${PROXY_NETWORK}."
    else
        docker network create "${PROXY_NETWORK}" >/dev/null
        log "Network ${PROXY_NETWORK} created."
    fi
}

cmd_init() {
    local user="" key_source="" INIT_DRY=0 want_sudo=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --user) user="${2:-}"; shift 2 ;;
            --ssh-key) key_source="${2:-}"; shift 2 ;;
            --dry-run) INIT_DRY=1; shift ;;
            --sudo) want_sudo=1; shift ;;
            -h | --help) init_usage; return 0 ;;
            *) init_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ -n "${user}" && -n "${key_source}" ]] || { init_usage >&2; die "--user and --ssh-key are required."; }
    [[ "${INIT_DRY}" -eq 1 || "$(id -u)" -eq 0 ]] || die "init needs administrative privileges: run it with sudo."
    [[ "${user}" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "'${user}' is not a valid Linux account name."
    [[ "${user}" != "root" ]] || die "the operator account cannot be root."
    export DEBIAN_FRONTEND=noninteractive
    command -v ssh-keygen >/dev/null 2>&1 || die "ssh-keygen is required (package openssh-client)."

    local key
    key="$(init_read_key "${key_source}")"

    init_ensure_user "${user}"
    init_ensure_key "${user}" "${key}"
    init_ensure_docker
    init_ensure_restic
    init_ensure_tools
    init_ensure_docker_group "${user}"
    [[ "${INIT_DRY}" -eq 1 ]] || docker info >/dev/null 2>&1 || die "the Docker daemon is not running."
    init_ensure_dirs "${user}"
    init_ensure_network
    if [[ "${want_sudo}" -eq 1 ]]; then
        # shellcheck source=lib/harden.sh
        . "${ROOT}/lib/harden.sh"
        if [[ "${INIT_DRY}" -eq 0 ]]; then
            harden_sudo --user "${user}" --apply
        elif id "${user}" >/dev/null 2>&1; then
            harden_sudo --user "${user}"
        else
            log "Would give '${user}' passwordless sudo."
        fi
    fi

    log ""
    if [[ "${INIT_DRY}" -eq 1 ]]; then
        log "Dry run: nothing was changed. Run the same command without --dry-run (as root) to apply it."
        return 0
    fi
    log "Initialization done. Reconnect over SSH as '${user}', then run: vps-platform status"
}
