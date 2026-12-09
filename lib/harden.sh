#!/usr/bin/env bash
# `harden`: optional hardening of the server's own access, one step at a time.
# Every step shows its plan and changes nothing unless --apply is given, and refuses
# whenever it could lock the operator out.
#
# Inspired by the post-installation script of MiniSh, with two fixes: the key of the
# NAMED operator is checked (not only root's), and the SSH setting goes in a file
# prefixed 00- so it wins over cloud-init's (sshd keeps the FIRST value it reads).

HARDEN_SSH_DIR="${VPS_PLATFORM_SSHD_DIR:-/etc/ssh/sshd_config.d}"
HARDEN_SSH_FILE="${HARDEN_SSH_DIR}/00-vps-platform.conf"

harden_usage() {
    cat <<USAGE
Usage: sudo vps-platform harden COMMAND [OPTIONS]

Commands:
  status                              show the SSH, firewall, Tailscale and sudo state
  ssh --user NAME                     forbid password and root logins over SSH
  sudo --user NAME                    give the operator passwordless sudo
  tailscale --hostname NAME           join your Tailscale network
  firewall [--close-public-ssh]       UFW (SSH, HTTP, HTTPS open) and Fail2ban
  COMMAND --undo                      put that step back (ssh, sudo)

Options:
  --user NAME         the operator account that must keep access
  --keep-root-key     (ssh) let root log in with a key; by default root login is forbidden,
                      which needs the operator to have sudo
  --hostname NAME     (tailscale) the machine name on the tailnet
  --auth-key-file F   (tailscale) read the auth key from this file; otherwise it is typed, hidden
  --close-public-ssh  (firewall) close port 22 to the Internet and keep it open on Tailscale only;
                      needs Tailscale connected and --confirm close-ssh
  --apply             do it; without it only the plan is shown and nothing changes

Each step refuses when it could lock you out. Keep a second terminal connected while
you apply, and check that you can log in again before closing the first.
USAGE
}

harden_sshd() {
    command -v sshd >/dev/null 2>&1 || die "sshd is not installed (package openssh-server)."
    # sshd -t and -T need this directory, which the service normally creates
    [[ -d /run/sshd ]] || install -d -m 755 /run/sshd 2>/dev/null || true
}

# The value sshd would use for a keyword, for a given user.
harden_effective() {
    local keyword="$1" user="${2:-root}" all
    # read it all first: stopping the reader early would kill sshd with SIGPIPE, which
    # `pipefail` turns into a silent exit of the whole command
    all="$(sshd -T -C "user=${user},host=localhost,addr=127.0.0.1" 2>/dev/null || true)"
    awk -v k="${keyword}" '$1 == k && !found { print $2; found = 1 }' <<<"${all}"
}

# Does the user have at least one valid authorized key (the file sshd reads)?
harden_user_has_key() {
    local user="$1" home auth
    home="$(getent passwd "${user}" | cut -d: -f6 || true)"
    [[ -n "${home}" ]] || return 1
    auth="${home}/.ssh/authorized_keys"
    [[ -s "${auth}" ]] || return 1
    local line tmp
    tmp="$(mktemp)"
    while IFS= read -r line; do
        [[ -n "${line}" && "${line}" != \#* ]] || continue
        printf '%s\n' "${line}" >"${tmp}"
        if ssh-keygen -l -f "${tmp}" >/dev/null 2>&1; then rm -f "${tmp}"; return 0; fi
    done <"${auth}"
    rm -f "${tmp}"
    return 1
}

harden_user_has_sudo() {
    local user="$1"
    local groups
    groups="$(id -nG "${user}" 2>/dev/null || true)"
    [[ " ${groups} " == *" sudo "* || " ${groups} " == *" admin "* ]] && return 0
    grep -qsE "^[[:space:]]*${user}[[:space:]]+ALL" /etc/sudoers /etc/sudoers.d/* 2>/dev/null
}

harden_reload_ssh() {
    if [[ -d /run/systemd/system ]]; then
        systemctl reload ssh 2>/dev/null || systemctl reload sshd
        log "SSH reloaded: current sessions stay open."
    else
        log "No systemd here: reload SSH yourself for the change to apply."
    fi
}

harden_ssh() {
    local user="" apply=0 undo=0 keep_root=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --user) user="${2:-}"; shift 2 ;;
            --apply) apply=1; shift ;;
            --undo) undo=1; shift ;;
            --keep-root-key) keep_root=1; shift ;;
            *) harden_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ "${apply}" -eq 0 || "$(id -u)" -eq 0 ]] || die "applying needs administrative privileges: run it with sudo."

    if [[ "${undo}" -eq 1 ]]; then
        if [[ ! -e "${HARDEN_SSH_FILE}" ]]; then log "Nothing to undo: ${HARDEN_SSH_FILE} does not exist."; return 0; fi
        if [[ "${apply}" -eq 0 ]]; then
            log "Would remove ${HARDEN_SSH_FILE} and reload SSH: password and root logins go back to the server's defaults."
            log "Dry run: nothing was changed. Add --apply to do it."
            return 0
        fi
        rm -f "${HARDEN_SSH_FILE}"
        harden_sshd
        sshd -t || die "the SSH configuration is not valid after removing the file; check ${HARDEN_SSH_DIR}."
        harden_reload_ssh
        log "SSH settings put back."
        return 0
    fi

    [[ -n "${user}" ]] || { harden_usage >&2; die "--user is required."; }
    [[ "${user}" != root ]] || die "the operator account cannot be root."
    id "${user}" >/dev/null 2>&1 || die "account '${user}' does not exist: run vps-platform init first."
    command -v ssh-keygen >/dev/null 2>&1 || die "ssh-keygen is required (package openssh-client)."
    harden_sshd
    harden_user_has_key "${user}" ||
        die "'${user}' has no valid authorized SSH key: refusing to turn passwords off, you would lock yourself out."

    local root_mode=no
    if [[ "${keep_root}" -eq 1 ]]; then
        root_mode=prohibit-password
    elif ! harden_user_has_sudo "${user}"; then
        die "'${user}' cannot use sudo, so forbidding root login would leave no administrator. Give '${user}' sudo first, or add --keep-root-key to let root in with a key only."
    fi

    local want
    want="$(printf '# Written by vps-platform harden ssh. Remove with: vps-platform harden ssh --undo\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin %s\n' "${root_mode}")"
    if [[ -f "${HARDEN_SSH_FILE}" ]] && [[ "$(cat "${HARDEN_SSH_FILE}")" == "${want}" ]]; then
        log "SSH already hardened by ${HARDEN_SSH_FILE}: kept as is."
        # a reload is harmless and makes sure an earlier, interrupted run took effect
        [[ "${apply}" -eq 0 ]] || harden_reload_ssh
        return 0
    fi

    log "Plan: key of '${user}' is authorized, so:"
    log "  - password logins forbidden"
    log "  - root login: ${root_mode}"
    log "  - written to ${HARDEN_SSH_FILE} (read before cloud-init's files)"
    if [[ "${apply}" -eq 0 ]]; then
        log "Dry run: nothing was changed. Add --apply to do it."
        return 0
    fi

    install -d -m 755 "${HARDEN_SSH_DIR}"
    local previous=""
    [[ ! -f "${HARDEN_SSH_FILE}" ]] || previous="$(cat "${HARDEN_SSH_FILE}")"
    printf '%s\n' "${want}" >"${HARDEN_SSH_FILE}"
    chmod 644 "${HARDEN_SSH_FILE}"

    harden_revert() {
        if [[ -n "${previous}" ]]; then printf '%s\n' "${previous}" >"${HARDEN_SSH_FILE}"; else rm -f "${HARDEN_SSH_FILE}"; fi
    }
    if ! sshd -t 2>/dev/null; then
        harden_revert
        die "the SSH configuration is not valid with this change: it was taken back, nothing changed."
    fi
    local got_pw got_root
    got_pw="$(harden_effective passwordauthentication "${user}")"
    got_root="$(harden_effective permitrootlogin "${user}")"
    [[ "${got_root}" != without-password ]] || got_root=prohibit-password # sshd's old name for it
    [[ -n "${got_pw}" && -n "${got_root}" ]] || { harden_revert; die "sshd could not report its settings: the change was taken back."; }
    if [[ "${got_pw}" != no || "${got_root}" != "${root_mode}" ]]; then
        harden_revert
        die "another SSH file wins over ours (passwordauthentication=${got_pw}, permitrootlogin=${got_root}): the change was taken back. Look in ${HARDEN_SSH_DIR} and /etc/ssh/sshd_config."
    fi
    harden_reload_ssh
    log "SSH hardened. Before closing this session, open a NEW one as '${user}' with your key to check it works."
}

# --- sudo -------------------------------------------------------------------
HARDEN_SUDO_DIR="${VPS_PLATFORM_SUDOERS_DIR:-/etc/sudoers.d}"

harden_sudo() {
    local user="" apply=0 undo=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --user) user="${2:-}"; shift 2 ;;
            --apply) apply=1; shift ;;
            --undo) undo=1; shift ;;
            *) harden_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ -n "${user}" ]] || { harden_usage >&2; die "--user is required."; }
    [[ "${user}" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "'${user}' is not a valid Linux account name."
    [[ "${user}" != root ]] || die "the operator account cannot be root."
    [[ "${apply}" -eq 0 || "$(id -u)" -eq 0 ]] || die "applying needs administrative privileges: run it with sudo."
    local file="${HARDEN_SUDO_DIR}/90-vps-platform-${user}"

    if [[ "${undo}" -eq 1 ]]; then
        if [[ ! -e "${file}" ]]; then log "Nothing to undo: ${file} does not exist."; return 0; fi
        if [[ "${apply}" -eq 0 ]]; then
            log "Would remove ${file}: '${user}' loses sudo."
            log "Dry run: nothing was changed. Add --apply to do it."
            return 0
        fi
        rm -f "${file}"
        log "sudo removed for '${user}'."
        return 0
    fi

    id "${user}" >/dev/null 2>&1 || die "account '${user}' does not exist: run vps-platform init first."
    local want
    want="$(printf '# Written by vps-platform harden sudo. Remove with: vps-platform harden sudo --user %s --undo\n%s ALL=(ALL) NOPASSWD:ALL' "${user}" "${user}")"
    if [[ -f "${file}" ]] && [[ "$(cat "${file}")" == "${want}" ]]; then
        log "'${user}' already has sudo through ${file}: kept as is."
        return 0
    fi
    log "Plan: '${user}' gets passwordless sudo (the account has no password), written to ${file}."
    if [[ "${apply}" -eq 0 ]]; then
        log "Dry run: nothing was changed. Add --apply to do it."
        return 0
    fi
    command -v visudo >/dev/null 2>&1 || die "visudo is not installed (package sudo)."
    install -d -m 750 "${HARDEN_SUDO_DIR}"
    local tmp
    tmp="$(mktemp)"
    printf '%s\n' "${want}" >"${tmp}"
    if ! visudo -cf "${tmp}" >/dev/null 2>&1; then
        rm -f "${tmp}"
        die "the sudoers line is not valid: nothing was changed."
    fi
    install -m 440 -o root -g root "${tmp}" "${file}"
    rm -f "${tmp}"
    log "'${user}' now has sudo."
}

# --- Tailscale --------------------------------------------------------------
harden_ts_connected() {
    command -v tailscale >/dev/null 2>&1 && tailscale ip -4 >/dev/null 2>&1
}

harden_tailscale() {
    local hostname="" keyfile="" apply=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --hostname) hostname="${2:-}"; shift 2 ;;
            --auth-key-file) keyfile="${2:-}"; shift 2 ;;
            --apply) apply=1; shift ;;
            *) harden_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ -n "${hostname}" ]] || { harden_usage >&2; die "--hostname is required."; }
    [[ "${hostname}" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] ||
        die "'${hostname}' is not a valid host name (lowercase letters, digits and hyphens, at most 63 characters)."
    [[ "${apply}" -eq 0 || "$(id -u)" -eq 0 ]] || die "applying needs administrative privileges: run it with sudo."

    if harden_ts_connected; then
        log "Tailscale is already connected ($(tailscale ip -4 | head -1)): kept as is."
        return 0
    fi
    if command -v tailscale >/dev/null 2>&1; then
        log "Plan: join the tailnet as '${hostname}'."
    else
        log "Plan: install Tailscale from its official repository, then join the tailnet as '${hostname}'."
    fi
    if [[ "${apply}" -eq 0 ]]; then
        log "The auth key is asked for hidden (or read from --auth-key-file), kept in a 0600 file and deleted after use."
        log "Dry run: nothing was changed. Add --apply to do it."
        return 0
    fi

    local tmp
    tmp="$(mktemp)"
    chmod 600 "${tmp}"
    # shellcheck disable=SC2064
    trap "rm -f '${tmp}'" RETURN
    if [[ -n "${keyfile}" ]]; then
        [[ -r "${keyfile}" ]] || die "cannot read '${keyfile}'."
        tr -d '[:space:]' <"${keyfile}" >"${tmp}"
    else
        [[ -t 0 ]] || die "no terminal to type the auth key: use --auth-key-file."
        local key
        read -rsp "Tailscale auth key (hidden): " key
        printf '\n'
        printf '%s' "${key}" >"${tmp}"
        key=""
    fi
    [[ -s "${tmp}" ]] || die "the auth key is empty."

    if ! command -v tailscale >/dev/null 2>&1; then
        log "Installing Tailscale from its official repository."
        # shellcheck disable=SC1091
        . /etc/os-release
        apt-get update -y
        apt-get install -y curl gnupg
        curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${VERSION_CODENAME}.noarmor.gpg" -o /usr/share/keyrings/tailscale-archive-keyring.gpg
        curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/${VERSION_CODENAME}.tailscale-keyring.list" -o /etc/apt/sources.list.d/tailscale.list
        apt-get update -y
        apt-get install -y tailscale
        if [[ -d /run/systemd/system ]]; then systemctl enable --now tailscaled; fi
    fi
    tailscale up --auth-key="file:${tmp}" --hostname="${hostname}" >/dev/null ||
        die "Tailscale could not join the network (is the key valid, unused and not expired?)."
    harden_ts_connected || die "Tailscale did not connect."
    log "Joined the tailnet as '${hostname}' ($(tailscale ip -4 | head -1)). The auth key file was deleted."
}

# --- firewall ---------------------------------------------------------------
harden_firewall() {
    local apply=0 close=0 confirm=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --apply) apply=1; shift ;;
            --close-public-ssh) close=1; shift ;;
            --confirm) confirm="${2:-}"; shift 2 ;;
            *) harden_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ "${apply}" -eq 0 || "$(id -u)" -eq 0 ]] || die "applying needs administrative privileges: run it with sudo."
    local port=22
    if command -v sshd >/dev/null 2>&1; then
        port="$(harden_effective port || true)"
        [[ "${port}" =~ ^[0-9]+$ ]] || port=22
    fi

    if [[ "${close}" -eq 1 ]]; then
        harden_ts_connected ||
            die "Tailscale is not connected: closing the public SSH port would lock you out. Run: vps-platform harden tailscale first."
        if [[ "${apply}" -eq 1 && "${confirm}" != close-ssh ]]; then
            die "closing the public SSH port needs --confirm close-ssh (and a second session connected over Tailscale)."
        fi
    fi

    log "Plan:"
    command -v ufw >/dev/null 2>&1 || log "  - install ufw"
    command -v fail2ban-client >/dev/null 2>&1 || log "  - install fail2ban"
    log "  - UFW: deny incoming by default, allow outgoing"
    if [[ "${close}" -eq 1 ]]; then
        log "  - SSH (port ${port}): allowed from the Tailscale interface only, closed to the Internet"
    else
        log "  - SSH (port ${port}): open (add --close-public-ssh once Tailscale works)"
    fi
    log "  - HTTP and HTTPS (80, 443) open for the applications"
    log "  - Fail2ban: ban an address for 1 hour after 5 failed SSH logins (Tailscale addresses are never banned)"
    log "  - Reminder: ports published by Docker bypass UFW; the platform publishes only Caddy's 80 and 443."
    if [[ "${apply}" -eq 0 ]]; then
        log "Dry run: nothing was changed. Add --apply to do it."
        return 0
    fi

    export DEBIAN_FRONTEND=noninteractive
    if ! command -v ufw >/dev/null 2>&1 || ! command -v fail2ban-client >/dev/null 2>&1; then
        apt-get update -y
        apt-get install -y ufw fail2ban
    fi
    # Allow what must stay reachable BEFORE the firewall is switched on.
    if [[ "${close}" -eq 1 ]]; then
        ufw allow in on tailscale0 to any port "${port}" proto tcp >/dev/null
        # the public rules (by port, by service name, and the same in IPv6) go away
        ufw --force delete allow "${port}/tcp" >/dev/null 2>&1 || true
        ufw --force delete allow OpenSSH >/dev/null 2>&1 || true
    else
        ufw allow "${port}/tcp" >/dev/null
    fi
    ufw allow 80/tcp >/dev/null
    ufw allow 443/tcp >/dev/null
    ufw default deny incoming >/dev/null
    ufw default allow outgoing >/dev/null
    ufw --force enable >/dev/null

    install -d -m 755 /etc/fail2ban/jail.d
    cat >/etc/fail2ban/jail.d/00-vps-platform.local <<'JAIL'
# Written by vps-platform harden firewall
[DEFAULT]
ignoreip = 127.0.0.1/8 ::1 100.64.0.0/10

[sshd]
enabled = true
backend = systemd
maxretry = 5
findtime = 10m
bantime = 1h
JAIL
    if [[ -d /run/systemd/system ]]; then systemctl enable --now fail2ban >/dev/null 2>&1 || true; systemctl restart fail2ban; fi
    log "Firewall enabled and Fail2ban set. Check that you can still log in from a NEW session before closing this one."
}

harden_status() {
    harden_sshd
    log "SSH, as sshd would apply it:"
    log "  passwordauthentication $(harden_effective passwordauthentication)"
    log "  permitrootlogin        $(harden_effective permitrootlogin)"
    if [[ -f "${HARDEN_SSH_FILE}" ]]; then log "  set by vps-platform:   ${HARDEN_SSH_FILE}"; else log "  not changed by vps-platform"; fi
    local f found=0
    for f in "${HARDEN_SUDO_DIR}"/90-vps-platform-*; do
        [[ -e "${f}" ]] || continue
        log "sudo: $(basename "${f}" | sed 's/^90-vps-platform-//') (through ${f})"
        found=1
    done
    [[ "${found}" -eq 1 ]] || log "sudo: nothing set by vps-platform"
    if harden_ts_connected; then log "Tailscale: connected ($(tailscale ip -4 | head -1))"; else log "Tailscale: not connected"; fi
    local ufw_state=""
    ! command -v ufw >/dev/null 2>&1 || ufw_state="$(ufw status 2>/dev/null || true)"
    if [[ "${ufw_state}" == *"Status: active"* ]]; then log "Firewall: UFW active"; else log "Firewall: UFW not active"; fi
    if command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client status sshd >/dev/null 2>&1; then log "Fail2ban: sshd jail active"; else log "Fail2ban: sshd jail not active"; fi
}

cmd_harden() {
    local sub="${1:-}"
    [[ $# -eq 0 ]] || shift
    case "${sub}" in
        ssh) harden_ssh "$@" ;;
        sudo) harden_sudo "$@" ;;
        tailscale) harden_tailscale "$@" ;;
        firewall) harden_firewall "$@" ;;
        status) harden_status ;;
        -h | --help | help | "") harden_usage ;;
        *) harden_usage >&2; die "unknown command '${sub}'." ;;
    esac
}
