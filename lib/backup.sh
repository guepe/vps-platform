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
BACKUP_KEYS="RESTIC_PASSWORD S3_ENDPOINT S3_BUCKET S3_REGION S3_PREFIX S3_ACCESS_KEY_ID S3_SECRET_ACCESS_KEY BACKUP_REPOSITORY BACKUP_KEEP_DAILY BACKUP_KEEP_WEEKLY BACKUP_KEEP_MONTHLY"
BACKUP_STATE_KEYS="BACKUP_LAST_RUN BACKUP_LAST_RESULT BACKUP_LAST_OK RESTORE_LAST_RUN RESTORE_LAST_RESULT RESTORE_LAST_OK RESTORE_LAST_SNAPSHOTS BACKUP_KEY_CONFIRMED RETENTION_LAST_RUN RETENTION_LAST_RESULT"

backup_usage() {
    cat <<USAGE
Usage: vps-platform backup <command>

  setup --from-file FILE   Store the repository settings (S3 keys, 0600 file), create the
                           repository password and the repository (run as the operator)
  run [--app NAME]         Back up every application now, or only one (run as the operator)
  restore-test [--app NAME] [--snapshot ID] [--keep]
                           Fetch the latest snapshot of each application from the repository, restore it
                           in an isolated directory and verify it (run as the operator)
  export-key --to FILE     Write a recovery copy of the repository settings (password and keys, 0600) to take off this server
  confirm-key [--file FILE]
                           Check a copy of the Restic password you kept (read from the input, or from a
                           recovery file) against the real one, and record that a copy exists
  retention [--dry-run]    Apply the retention policy now: keep the last 7 daily, 4 weekly and 12 monthly
                           snapshots of each application (BACKUP_KEEP_DAILY/_WEEKLY/_MONTHLY in the settings);
                           with --dry-run, show what would be removed and change nothing
  inventory NAME           Show what the latest snapshot of an application holds (read from the repository)
  status                   Show the last backup, the last restore test and the latest snapshots
  schedule --user NAME [--time HH:MM]
                           Install a daily backup timer and a monthly restore-test timer (run with sudo; default 03:00)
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
    local from_outside=0
    # The file given to setup already held a password: it came from a copy kept elsewhere.
    if grep -qE '^RESTIC_PASSWORD=.+' "${from}"; then from_outside=1; fi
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
    if [[ "${from_outside}" -eq 1 ]]; then
        backup_record_key_confirmed
        log "The repository password came from a copy kept outside this server."
    else
        log "Keep a copy of the repository password outside this server: without it, no backup can be restored."
        log "  vps-platform backup export-key --to FILE    then, once the copy is safe:    vps-platform backup confirm-key"
    fi
}

# backup_record_key_confirmed: remember when a copy of the password outside the server was confirmed.
backup_record_key_confirmed() {
    local key
    for key in ${BACKUP_STATE_KEYS}; do printf -v "${key}" '%s' ""; done
    settings_load "${BACKUP_DIR}/state.env" "${BACKUP_STATE_KEYS}"
    BACKUP_KEY_CONFIRMED="$(date -u +%FT%TZ)"
    backup_save_state
}

# backup_export_key --to FILE: a recovery copy of backup.env, never over an existing file.
backup_export_key() {
    local to=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --to) to="${2:-}"; shift 2 ;;
            *) backup_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ -n "${to}" ]] || die "usage: vps-platform backup export-key --to FILE"
    [[ -f "${BACKUP_DIR}/backup.env" ]] || die "backup is not set up: nothing to export."
    [[ ! -e "${to}" ]] || die "'${to}' already exists: choose a new file name (nothing is overwritten)."
    case "${to}" in "${PLATFORM_DIR}"/*) die "'${to}' is inside ${PLATFORM_DIR}, which a server loss would take with it: write it elsewhere and move it off the server." ;; esac
    (umask 077 && cp "${BACKUP_DIR}/backup.env" "${to}")
    chmod 600 "${to}"
    log "Recovery copy written to ${to} (0600). It holds the repository password and the S3 keys."
    log "Move it off this server (a password manager, an encrypted drive), delete it here, then run: vps-platform backup confirm-key"
}

# backup_confirm_key [--file FILE]: compare a copy kept elsewhere with the real password; the
# password is read from the input (hidden on a terminal) or from a recovery file, never printed.
backup_confirm_key() {
    local file="" candidate="" real
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --file) file="${2:-}"; shift 2 ;;
            *) backup_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ -f "${BACKUP_DIR}/backup.env" ]] || die "backup is not set up."
    real="$(sed -n 's/^RESTIC_PASSWORD=//p' "${BACKUP_DIR}/backup.env")"
    [[ -n "${real}" ]] || die "no repository password is stored on this server."
    if [[ -n "${file}" ]]; then
        [[ -f "${file}" ]] || die "'${file}' is not a file."
        candidate="$(sed -n 's/^RESTIC_PASSWORD=//p' "${file}")"
    elif [[ -t 0 ]]; then
        read -rsp "Paste the copy of the repository password you kept (hidden): " candidate
        printf '\n'
    else
        IFS= read -r candidate || true
    fi
    [[ -n "${candidate}" ]] || die "no password given."
    if [[ "${candidate}" != "${real}" ]]; then
        die "that is NOT the repository password of this server: the copy you hold would not open the backups."
    fi
    backup_record_key_confirmed
    log "The copy matches. Recorded: a copy of the repository password exists outside this server."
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

# backup_prepare_app NAME: a plugin may write consistent exports (for example a
# database dump) before its files are saved: `plugin.sh prepare-backup`.
# Exit 64 = nothing to prepare. Any other failure stops this application's
# backup, so an old export is never saved as if it were current.
backup_prepare_app() {
    local name="$1" known=0 p rc=0 out
    for p in "${BUILTIN_PLUGINS[@]}"; do [[ "${p}" == "${name}" ]] && known=1; done
    [[ "${known}" -eq 1 ]] || return 0
    out="$(plugin_run "${name}" prepare-backup 2>&1)" || rc=$?
    [[ "${rc}" -eq 64 ]] && return 0   # nothing to prepare: stay quiet
    [[ -z "${out}" ]] || printf '%s\n' "${out}" >&2
    [[ "${rc}" -eq 0 ]]
}

# backup_inventory NAME: print the inventory file of the latest snapshot of NAME,
# read from the repository (the sites, hosts and databases it holds).
backup_inventory() {
    local name="${1:-}" snap
    [[ -n "${name}" ]] || die "usage: vps-platform backup inventory NAME"
    backup_prepare
    snap="$(backup_latest_snapshot "${name}")"
    [[ -n "${snap}" ]] || die "no snapshot of '${name}' in the repository."
    log "Inventory of ${name} from snapshot ${snap} in $(backup_repo_label):"
    restic --no-cache --no-lock dump "${snap}" "${PLATFORM_DIR}/apps/${name}/inventory.txt" \
        || die "snapshot ${snap} has no inventory for '${name}'."
}

# --- retention -----------------------------------------------------------------------------
# After a backup that fully succeeded, old snapshots are forgotten and the repository pruned: per
# application, the newest snapshot of each of the last N days, weeks and months is kept
# (defaults 7, 4 and 12, like odoo-vps). Nothing is pruned after a failed backup or a partial run.
# The removal markers `vps-platform remove` leaves are a group of their own, so they stay.

# backup_retention_values: validate the three numbers and set BACKUP_KEEP_* to their defaults.
backup_retention_values() {
    BACKUP_KEEP_DAILY="${BACKUP_KEEP_DAILY:-7}" BACKUP_KEEP_WEEKLY="${BACKUP_KEEP_WEEKLY:-4}" BACKUP_KEEP_MONTHLY="${BACKUP_KEEP_MONTHLY:-12}"
    local k
    for k in BACKUP_KEEP_DAILY BACKUP_KEEP_WEEKLY BACKUP_KEEP_MONTHLY; do
        [[ "${!k}" =~ ^[0-9]{1,4}$ ]] || die "${k} must be a whole number (it is '${!k}')."
    done
    [[ "${BACKUP_KEEP_DAILY}" -ge 1 ]] || die "BACKUP_KEEP_DAILY must be at least 1: the newest snapshot of each application is always kept."
}

# backup_unlock_stale: pruning needs the repository to itself, and a crashed backup can leave a lock
# behind. `restic unlock` removes only locks that are stale (not refreshed for 30 minutes); the lock
# of a backup that is really running, here or elsewhere, is left alone.
backup_unlock_stale() { restic unlock --quiet 2>/dev/null || true; }

# backup_retention [--dry-run]: forget what the policy no longer keeps, then prune.
backup_retention() {
    local dry=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run) dry=1; shift ;;
            *) backup_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    install -d -m 700 "${BACKUP_DIR}"
    if [[ "${BACKUP_LOCK_HELD:-0}" != 1 ]]; then
        exec 9>"${BACKUP_DIR}/lock"
        flock -n 9 || die "a backup, restore or update is already running."
    fi
    backup_prepare
    backup_retention_values
    local args=(--host "${BACKUP_HOST}" --group-by tags --keep-daily "${BACKUP_KEEP_DAILY}" --keep-weekly "${BACKUP_KEEP_WEEKLY}" --keep-monthly "${BACKUP_KEEP_MONTHLY}")
    [[ "${dry}" -eq 1 ]] || backup_unlock_stale   # a preview never writes to the repository
    log "Retention: the last ${BACKUP_KEEP_DAILY} daily, ${BACKUP_KEEP_WEEKLY} weekly and ${BACKUP_KEEP_MONTHLY} monthly snapshots of each application."
    if [[ "${dry}" -eq 1 ]]; then
        restic forget --dry-run --no-lock "${args[@]}"
        log "Dry run: nothing was removed."
        return 0
    fi
    restic forget --prune --quiet "${args[@]}"
    log "Old snapshots removed and the repository pruned."
}

backup_save_state() {
    # shellcheck disable=SC2086
    settings_save "${BACKUP_DIR}/state.env" ${BACKUP_STATE_KEYS}
}

# backup_run [--app NAME]: every application, or one. A run of one application is a partial
# copy: it does not change "the last successful backup" that the status and the monitor read.
# BACKUP_LOCK_HELD=1 means the caller (remove, update) already holds the lock.
backup_run() {
    local only=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --app) only="${2:-}"; shift 2 ;;
            *) backup_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    install -d -m 700 "${BACKUP_DIR}"
    if [[ "${BACKUP_LOCK_HELD:-0}" != 1 ]]; then
        exec 9>"${BACKUP_DIR}/lock"
        flock -n 9 || die "another backup is already running."
    fi
    [[ -z "${only}" || -d "${PLATFORM_DIR}/apps/${only}" ]] || die "no application named '${only}'."
    backup_prepare
    local key
    for key in ${BACKUP_STATE_KEYS}; do printf -v "${key}" '%s' ""; done
    settings_load "${BACKUP_DIR}/state.env" "${BACKUP_STATE_KEYS}"

    local dir name failed=0 apps=0 paths=()
    for dir in "${PLATFORM_DIR}/apps"/*/; do
        [[ -d "${dir}" ]] || continue
        name="$(basename "${dir}")"
        [[ -z "${only}" || "${only}" == "${name}" ]] || continue
        apps=$((apps + 1))
        if ! backup_prepare_app "${name}"; then
            log "[FAIL] ${name}: its plugin could not prepare the backup (nothing was saved for it)."
            failed=$((failed + 1))
            continue
        fi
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
    else
        # The repository is checked first: nothing is pruned from a repository that is not sound.
        local check_ok=1
        if ! restic check --quiet --no-lock; then
            log "[FAIL] repository check failed."
            failed=$((failed + 1))
            check_ok=0
        fi
        # Retention only after a full run that succeeded: a failure or a partial run prunes nothing.
        if [[ "${failed}" -eq 0 && "${check_ok}" -eq 1 && -z "${only}" ]]; then
            RETENTION_LAST_RUN="$(date -u +%FT%TZ)"
            backup_unlock_stale
            if (backup_retention_values && restic forget --prune --quiet --host "${BACKUP_HOST}" --group-by tags \
                --keep-daily "${BACKUP_KEEP_DAILY}" --keep-weekly "${BACKUP_KEEP_WEEKLY}" --keep-monthly "${BACKUP_KEEP_MONTHLY}"); then
                RETENTION_LAST_RESULT="ok"
            else
                RETENTION_LAST_RESULT="failed"
                log "[WARN] retention: the backups were saved, but the old snapshots could not be pruned (vps-platform backup retention shows why)."
            fi
        fi
    fi

    if [[ -z "${only}" ]]; then
        BACKUP_LAST_RUN="$(date -u +%FT%TZ)"
        if [[ "${failed}" -eq 0 ]]; then
            BACKUP_LAST_RESULT="ok"
            BACKUP_LAST_OK="${BACKUP_LAST_RUN}"
        else
            BACKUP_LAST_RESULT="failed"
        fi
        backup_save_state
    fi
    [[ "${failed}" -eq 0 ]] || die "${failed} backup step(s) failed."
}

backup_status() {
    local key
    for key in ${BACKUP_STATE_KEYS}; do printf -v "${key}" '%s' ""; done
    settings_load "${BACKUP_DIR}/state.env" "${BACKUP_STATE_KEYS}"
    if [[ -z "${BACKUP_LAST_RUN}" ]]; then
        log "Backup:        no backup has run yet."
    else
        log "Backup:        last run ${BACKUP_LAST_RUN} (${BACKUP_LAST_RESULT}); last successful off-server copy ${BACKUP_LAST_OK:-never}"
    fi
    if [[ -z "${RESTORE_LAST_RUN}" ]]; then
        log "Restore test:  none yet."
    else
        log "Restore test:  last run ${RESTORE_LAST_RUN} (${RESTORE_LAST_RESULT}); last successful restore from the repository ${RESTORE_LAST_OK:-never}${RESTORE_LAST_SNAPSHOTS:+ (${RESTORE_LAST_SNAPSHOTS})}"
    fi
    if [[ -n "${BACKUP_KEY_CONFIRMED}" ]]; then
        log "Password copy: confirmed ${BACKUP_KEY_CONFIRMED}"
    else
        log "Password copy: NOT confirmed. Without a copy kept outside this server the backups cannot be read after a loss: vps-platform backup export-key --to FILE, then backup confirm-key."
    fi
    backup_prepare
    local policy="keeps ${BACKUP_KEEP_DAILY:-7} daily, ${BACKUP_KEEP_WEEKLY:-4} weekly, ${BACKUP_KEEP_MONTHLY:-12} monthly snapshots per application"
    if [[ -z "${RETENTION_LAST_RUN}" ]]; then
        log "Retention:     ${policy}; not applied yet."
    else
        log "Retention:     ${policy}; last applied ${RETENTION_LAST_RUN} (${RETENTION_LAST_RESULT})."
    fi
    log "Latest snapshot per application:"
    restic snapshots --no-lock --latest 1 --group-by tags --compact
}

# backup_repo_label: where backups live, with no secret in it.
backup_repo_label() {
    if [[ -n "${BACKUP_REPOSITORY}" ]]; then
        printf '%s' "${BACKUP_REPOSITORY}"
    else
        printf 's3://%s/%s (%s)' "${S3_BUCKET}" "${S3_PREFIX:-restic}" "${S3_REGION:-eu-west-1}"
    fi
}

# backup_latest_snapshot NAME: id of the newest snapshot tagged app:NAME, or nothing.
backup_latest_snapshot() {
    restic snapshots --no-lock --host "${BACKUP_HOST}" --tag "app:$1" --latest 1 --json \
        | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d[-1]["short_id"] if d else "")'
}

# backup_verify_restored NAME: the plugin checks its own restored data; with no
# plugin (or none that supports it), at least one file must have come back.
backup_verify_restored() {
    local name="$1" known=0 p rc=0
    for p in "${BUILTIN_PLUGINS[@]}"; do [[ "${p}" == "${name}" ]] && known=1; done
    if [[ "${known}" -eq 1 ]]; then
        (plugin_run "${name}" verify-restore) || rc=$?
        [[ "${rc}" -ne 64 ]] && return "${rc}"
    fi
    log "       ${name}: no plugin verification, checking that files were restored." >&2
    [[ -n "$(find "${RESTORED_APP_DIR}" -type f -print -quit 2>/dev/null)" ]]
}

# backup_missing_paths NAME RESTORED_DIR: the paths the application is expected to
# have (what its plugin would save today) that are absent from the restored
# snapshot. The expectation comes from the platform, never from the snapshot's
# own manifest, so an omitted component cannot pass silently.
backup_missing_paths() {
    local name="$1" base="$2" p
    while IFS= read -r p; do
        [[ -e "${base}${p}" ]] || printf '%s\n' "${p}"
    done < <(backup_app_paths "${name}" 2>/dev/null)
}

backup_restore_test() {
    local only="" snap_arg="" keep=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --app) only="${2:-}"; shift 2 ;;
            --snapshot) snap_arg="${2:-}"; shift 2 ;;
            --keep) keep=1; shift ;;
            *) backup_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ -z "${snap_arg}" || -n "${only}" ]] || die "--snapshot needs --app."
    install -d -m 700 "${BACKUP_DIR}"
    exec 9>"${BACKUP_DIR}/lock"
    flock -n 9 || die "a backup or restore test is already running."
    backup_prepare
    local key
    for key in ${BACKUP_STATE_KEYS}; do printf -v "${key}" '%s' ""; done
    settings_load "${BACKUP_DIR}/state.env" "${BACKUP_STATE_KEYS}"

    local rdir dir name snap missing failed=0 tested=0 ok_list="" label
    label="$(backup_repo_label)"
    rdir="$(mktemp -d "${BACKUP_DIR}/restore-XXXXXX")"
    log "Restoring into ${rdir} (isolated: live applications are not touched)."
    for dir in "${PLATFORM_DIR}/apps"/*/; do
        [[ -d "${dir}" ]] || continue
        name="$(basename "${dir}")"
        [[ -z "${only}" || "${only}" == "${name}" ]] || continue
        tested=$((tested + 1))
        snap="${snap_arg:-$(backup_latest_snapshot "${name}")}"
        if [[ -z "${snap}" ]]; then
            log "[FAIL] ${name}: no snapshot in the repository."
            failed=$((failed + 1))
            continue
        fi
        # --no-cache: everything is fetched from the repository, never from a local copy.
        # --no-lock: reading needs no lock, so an interrupted read can never leave one behind.
        if ! restic --no-cache --no-lock restore "${snap}" --target "${rdir}/${name}" --verify --quiet; then
            log "[FAIL] ${name}: snapshot ${snap} could not be restored."
            failed=$((failed + 1))
            continue
        fi
        missing="$(backup_missing_paths "${name}" "${rdir}/${name}")"
        if [[ -n "${missing}" ]]; then
            log "[FAIL] ${name}: snapshot ${snap} is missing expected path(s): $(printf '%s' "${missing}" | tr '\n' ' ')"
            failed=$((failed + 1))
            continue
        fi
        if RESTORE_DIR="${rdir}/${name}" RESTORED_APP_DIR="${rdir}/${name}${PLATFORM_DIR}/apps/${name}" \
            RESTORE_PROJECT="vps-platform-restore-${name}" backup_verify_restored "${name}"; then
            log "[ok]   ${name}: snapshot ${snap} restored from ${label} and verified."
            ok_list="${ok_list:+${ok_list}, }${name}@${snap}"
        else
            log "[FAIL] ${name}: snapshot ${snap} restored but its data did not verify."
            failed=$((failed + 1))
        fi
    done
    if [[ "${tested}" -eq 0 ]]; then
        log "No applications to test."
    fi
    if [[ "${keep}" -eq 1 ]]; then
        log "Restored data kept in ${rdir}"
    elif [[ "${rdir}" == "${BACKUP_DIR}"/restore-* ]]; then
        rm -rf -- "${rdir}"
    fi

    RESTORE_LAST_RUN="$(date -u +%FT%TZ)"
    if [[ "${failed}" -eq 0 ]]; then
        RESTORE_LAST_RESULT="ok"
        if [[ "${tested}" -gt 0 ]]; then
            RESTORE_LAST_OK="${RESTORE_LAST_RUN}"
            RESTORE_LAST_SNAPSHOTS="${ok_list}"
        fi
    else
        RESTORE_LAST_RESULT="failed"
    fi
    backup_save_state
    [[ "${failed}" -eq 0 ]] || die "${failed} restore check(s) failed."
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
    # A restore test each month: it keeps "the last restore test" fresh and proves the backups still restore.
    local rt=/etc/systemd/system/vps-platform-restore-test
    cat >"${rt}.service" <<UNIT
[Unit]
Description=VPS Platform restore test
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=${user}
Environment=VPS_PLATFORM_DIR=${PLATFORM_DIR}
ExecStart=${ROOT}/bin/vps-platform backup restore-test
UNIT
    cat >"${rt}.timer" <<UNIT
[Unit]
Description=Monthly VPS Platform restore test

[Timer]
OnCalendar=*-*-01 04:30:00
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
UNIT
    systemctl daemon-reload
    systemctl enable --now vps-platform-backup.timer vps-platform-restore-test.timer
    log "Daily backup scheduled at ${at} and a restore test on the 1st of each month, as '${user}'."
}

cmd_backup() {
    local sub="${1:-}"
    [[ $# -eq 0 ]] || shift
    case "${sub}" in
        setup) backup_setup "$@" ;;
        run) backup_run "$@" ;;
        restore-test) backup_restore_test "$@" ;;
        status) backup_status ;;
        inventory) backup_inventory "$@" ;;
        export-key) backup_export_key "$@" ;;
        retention) backup_retention "$@" ;;
        confirm-key) backup_confirm_key "$@" ;;
        schedule) backup_schedule "$@" ;;
        -h | --help | help | "") backup_usage ;;
        *) backup_usage >&2; die "unknown backup command '${sub}'." ;;
    esac
}
