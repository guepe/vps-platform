#!/usr/bin/env bash
# `backup`: coordinate Restic backups for every application on the platform.
# The foundation owns scheduling, locking and the repository; each plugin says
# what to save (plugin.sh backup-paths). An application that is stopped but
# still has data in apps/ is still backed up.

# shellcheck source=lib/settings.sh
. "${ROOT}/lib/settings.sh"
# shellcheck source=lib/plugins.sh
. "${ROOT}/lib/plugins.sh"

BACKUP_DIR="${PLATFORM_DIR}/backup"
BACKUP_HOST="vps-platform"   # fixed, so snapshots keep one identity after a VPS replacement
BACKUP_KEYS="RESTIC_PASSWORD S3_ENDPOINT S3_BUCKET S3_REGION S3_PREFIX S3_ACCESS_KEY_ID S3_SECRET_ACCESS_KEY BACKUP_REPOSITORY"
BACKUP_STATE_KEYS="BACKUP_LAST_RUN BACKUP_LAST_RESULT BACKUP_LAST_OK"

backup_usage() {
    cat <<USAGE
Usage: vps-platform backup <command>

  setup --from-file FILE   Store the repository settings (S3 keys, 0600 file), create the
                           repository password and the repository (run as the operator)
  run                      Back up every application now (run as the operator)
  status                   Show the last backup and the latest snapshot per application
  schedule --user NAME [--time HH:MM]
                           Install a daily systemd timer (run with sudo; default 03:00)
USAGE
}

backup_prepare() {
    local key
    for key in ${BACKUP_KEYS}; do printf -v "${key}" '%s' ""; done
    settings_load "${BACKUP_DIR}/backup.env" "${BACKUP_KEYS}"
    [[ -n "${RESTIC_PASSWORD}" ]] || die "backup is not set up: run 'vps-platform backup setup --from-file FILE'."
    command -v restic >/dev/null 2>&1 || die "restic is not installed: run init again."
    if [[ -n "${BACKUP_REPOSITORY}" ]]; then
        RESTIC_REPOSITORY="${BACKUP_REPOSITORY}"
    else
        [[ -n "${S3_ENDPOINT}" && -n "${S3_BUCKET}" && -n "${S3_ACCESS_KEY_ID}" && -n "${S3_SECRET_ACCESS_KEY}" ]] \
            || die "S3 settings are incomplete in ${BACKUP_DIR}/backup.env."
        RESTIC_REPOSITORY="s3:${S3_ENDPOINT%/}/${S3_BUCKET}/${S3_PREFIX:-restic}"
        export AWS_ACCESS_KEY_ID="${S3_ACCESS_KEY_ID}" AWS_SECRET_ACCESS_KEY="${S3_SECRET_ACCESS_KEY}"
        export AWS_DEFAULT_REGION="${S3_REGION:-eu-west-1}"
    fi
    export RESTIC_REPOSITORY RESTIC_PASSWORD
}

backup_setup() {
    local from=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --from-file) from="${2:-}"; shift 2 ;;
            *) backup_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ -n "${from}" ]] || { backup_usage >&2; die "--from-file is required."; }
    [[ -f "${from}" ]] || die "'${from}' is not a file."
    command -v restic >/dev/null 2>&1 || die "restic is not installed: run init again."
    install -d -m 700 "${BACKUP_DIR}"
    local key
    for key in ${BACKUP_KEYS}; do printf -v "${key}" '%s' ""; done
    settings_load "${BACKUP_DIR}/backup.env" "${BACKUP_KEYS}"   # keep what is already stored
    settings_load "${from}" "${BACKUP_KEYS}"                    # then apply the new values
    if [[ -z "${RESTIC_PASSWORD}" ]]; then
        RESTIC_PASSWORD="$(head -c 32 /dev/urandom | base64 | tr -d '/+=\n')"
        log "Repository password created."
    fi
    # shellcheck disable=SC2086
    settings_save "${BACKUP_DIR}/backup.env" ${BACKUP_KEYS}
    backup_prepare
    if restic cat config >/dev/null 2>&1; then
        log "Backup repository already initialized."
    else
        restic init --quiet >/dev/null
        log "Backup repository initialized."
    fi
    log "Settings saved in ${BACKUP_DIR}/backup.env (0600)."
    log "Keep a copy of RESTIC_PASSWORD from that file outside this server: without it, no backup can be restored."
}

# backup_app_paths NAME: the paths to save for one application, one per line.
backup_app_paths() {
    local name="$1" out="" known=0 p
    for p in "${BUILTIN_PLUGINS[@]}"; do [[ "${p}" == "${name}" ]] && known=1; done
    if [[ "${known}" -eq 1 ]]; then
        out="$(plugin_run "${name}" backup-paths)" || out=""
    fi
    if [[ -z "${out}" ]]; then
        log "Warning: ${name}: no backup paths from a plugin, saving its whole directory." >&2
        out="${PLATFORM_DIR}/apps/${name}"
    fi
    printf '%s\n' "${out}"
}

backup_save_state() {
    # shellcheck disable=SC2086
    settings_save "${BACKUP_DIR}/state.env" ${BACKUP_STATE_KEYS}
}

backup_run() {
    install -d -m 700 "${BACKUP_DIR}"
    exec 9>"${BACKUP_DIR}/lock"
    flock -n 9 || die "another backup is already running."
    backup_prepare
    local key
    for key in ${BACKUP_STATE_KEYS}; do printf -v "${key}" '%s' ""; done
    settings_load "${BACKUP_DIR}/state.env" "${BACKUP_STATE_KEYS}"

    local dir name failed=0 apps=0 paths=()
    for dir in "${PLATFORM_DIR}/apps"/*/; do
        [[ -d "${dir}" ]] || continue
        name="$(basename "${dir}")"
        apps=$((apps + 1))
        mapfile -t paths < <(backup_app_paths "${name}")
        if restic backup --quiet --tag "app:${name}" --host "${BACKUP_HOST}" "${paths[@]}"; then
            log "[ok]   ${name}"
        else
            log "[FAIL] ${name}: restic could not save it."
            failed=$((failed + 1))
        fi
    done
    if [[ "${apps}" -eq 0 ]]; then
        log "No applications to back up."
    elif ! restic check --quiet; then
        log "[FAIL] repository check failed."
        failed=$((failed + 1))
    fi

    BACKUP_LAST_RUN="$(date -u +%FT%TZ)"
    if [[ "${failed}" -eq 0 ]]; then
        BACKUP_LAST_RESULT="ok"
        BACKUP_LAST_OK="${BACKUP_LAST_RUN}"
    else
        BACKUP_LAST_RESULT="failed"
    fi
    backup_save_state
    [[ "${failed}" -eq 0 ]] || die "${failed} backup step(s) failed."
}

backup_status() {
    local key
    for key in ${BACKUP_STATE_KEYS}; do printf -v "${key}" '%s' ""; done
    settings_load "${BACKUP_DIR}/state.env" "${BACKUP_STATE_KEYS}"
    if [[ -z "${BACKUP_LAST_RUN}" ]]; then
        log "No backup has run yet."
    else
        log "Last run:             ${BACKUP_LAST_RUN} (${BACKUP_LAST_RESULT})"
        log "Last successful run:  ${BACKUP_LAST_OK:-never}"
    fi
    backup_prepare
    log "Latest snapshot per application:"
    restic snapshots --latest 1 --group-by tags --compact
}

backup_schedule() {
    local user="" at="03:00"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --user) user="${2:-}"; shift 2 ;;
            --time) at="${2:-}"; shift 2 ;;
            *) backup_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ "$(id -u)" -eq 0 ]] || die "schedule needs administrative privileges: run it with sudo."
    if [[ -z "${user}" ]] || ! id "${user}" >/dev/null 2>&1; then die "--user must name an existing account."; fi
    [[ "${at}" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || die "--time must look like 03:00."
    if ! runuser -u "${user}" -- test -x "${ROOT}/bin/vps-platform" || ! runuser -u "${user}" -- test -r "${ROOT}/lib/backup.sh"; then
        die "'${user}' cannot run ${ROOT}/bin/vps-platform (for example because it is under /root): put the repository where that account can read it, such as its home directory, and run schedule from there."
    fi
    local unit=/etc/systemd/system/vps-platform-backup
    cat >"${unit}.service" <<UNIT
[Unit]
Description=VPS Platform backup
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=${user}
Environment=VPS_PLATFORM_DIR=${PLATFORM_DIR}
ExecStart=${ROOT}/bin/vps-platform backup run
UNIT
    cat >"${unit}.timer" <<UNIT
[Unit]
Description=Daily VPS Platform backup

[Timer]
OnCalendar=*-*-* ${at}:00
RandomizedDelaySec=15min
Persistent=true

[Install]
WantedBy=timers.target
UNIT
    systemctl daemon-reload
    systemctl enable --now vps-platform-backup.timer
    log "Daily backup scheduled at ${at} as '${user}'."
}

cmd_backup() {
    local sub="${1:-}"
    [[ $# -eq 0 ]] || shift
    case "${sub}" in
        setup) backup_setup "$@" ;;
        run) backup_run ;;
        status) backup_status ;;
        schedule) backup_schedule "$@" ;;
        -h | --help | help | "") backup_usage ;;
        *) backup_usage >&2; die "unknown backup command '${sub}'." ;;
    esac
}
