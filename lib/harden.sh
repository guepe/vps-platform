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
  status                          show the effective SSH settings and what this tool changed
  ssh --user NAME [--apply]       forbid password and root logins over SSH
  ssh --undo [--apply]            put the SSH settings back as they were

Options for ssh:
  --user NAME     the operator account that must keep access (needs an authorized key)
  --keep-root-key allow root to log in with a key (default: root login is forbidden,
                  which needs the operator to have sudo)
  --apply         do it; without it only the plan is shown and nothing changes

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
    local keyword="$1" user="${2:-root}"
    sshd -T -C "user=${user},host=localhost,addr=127.0.0.1" 2>/dev/null | awk -v k="${keyword}" '$1 == k { print $2; exit }'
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
    id -nG "${user}" 2>/dev/null | tr ' ' '\n' | grep -qx -e sudo -e admin && return 0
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

harden_status() {
    harden_sshd
    log "SSH, as sshd would apply it:"
    log "  passwordauthentication $(harden_effective passwordauthentication)"
    log "  permitrootlogin        $(harden_effective permitrootlogin)"
    if [[ -f "${HARDEN_SSH_FILE}" ]]; then log "  set by vps-platform:   ${HARDEN_SSH_FILE}"; else log "  not changed by vps-platform"; fi
}

cmd_harden() {
    local sub="${1:-}"
    [[ $# -eq 0 ]] || shift
    case "${sub}" in
        ssh) harden_ssh "$@" ;;
        status) harden_status ;;
        -h | --help | help | "") harden_usage ;;
        *) harden_usage >&2; die "unknown command '${sub}'." ;;
    esac
}
