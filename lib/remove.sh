#!/usr/bin/env bash
# `remove`: take an application (or one of its items, such as a WordPress site) out of service.
# Nothing is deleted outright: a final backup is taken first, what runs is stopped and removed by
# the plugin, and the files are MOVED to ${PLATFORM_DIR}/removed/. Removing a whole application
# also leaves a "removed" marker in the repository, so a later `restore` does not bring it back.
# Without --confirm it only describes what it would do.

# shellcheck source=lib/backup.sh
. "${ROOT}/lib/backup.sh"

remove_usage() {
    cat <<USAGE
Usage: vps-platform remove NAME [ITEM] [--confirm WORD] [--no-backup]

  NAME            the application (see: vps-platform status)
  ITEM            one item of it, for WordPress a site name; without it the whole application goes
  --confirm WORD  do it: WORD must be the ITEM when there is one, otherwise the NAME.
                  Without --confirm nothing is changed: the plan is shown.
  --no-backup     skip the final backup (only if backups are not set up on this server)

Run as the operator. The files are moved to ${PLATFORM_DIR}/removed/, not deleted.
USAGE
}

remove_has_plugin() {
    local p
    for p in "${BUILTIN_PLUGINS[@]}"; do [[ "${p}" == "$1" ]] && return 0; done
    return 1
}

cmd_remove() {
    local name="" item="" confirm="" no_backup=0
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --confirm) confirm="${2:-}"; shift 2 ;;
            --no-backup) no_backup=1; shift ;;
            -h | --help | help) remove_usage; return 0 ;;
            -*) remove_usage >&2; die "unknown option '$1'." ;;
            *)
                if [[ -z "${name}" ]]; then name="$1"
                elif [[ -z "${item}" ]]; then item="$1"
                else remove_usage >&2; die "too many arguments."
                fi
                shift
                ;;
        esac
    done
    [[ -n "${name}" ]] || { remove_usage >&2; die "name the application to remove."; }
    [[ "${name}" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "invalid application name '${name}'."
    [[ -d "${PLATFORM_DIR}/apps/${name}" ]] || die "no application named '${name}' (see: vps-platform status)."
    local word="${item:-${name}}" has_plugin=0 stamp removed rc=0
    remove_has_plugin "${name}" && has_plugin=1
    stamp="$(date -u +%Y%m%dT%H%M%SZ)"
    removed="${PLATFORM_DIR}/removed/${name}${item:+-${item}}-${stamp}"

    if [[ "${has_plugin}" -eq 1 ]]; then
        rc=0
        plugin_run "${name}" remove-plan ${item:+"${item}"} >/dev/null 2>&1 || rc=$?
        [[ "${rc}" -ne 64 ]] || die "the '${name}' plugin cannot be removed by the platform."
        [[ "${rc}" -ne 65 ]] || die "'${name}' has no items, so '${item}' means nothing to it. To remove the whole application: vps-platform remove ${name}"
    fi

    if [[ "${confirm}" != "${word}" ]]; then
        log "This would remove '${word}'${item:+ (of ${name})}:"
        if [[ "${has_plugin}" -eq 1 ]]; then plugin_run "${name}" remove-plan ${item:+"${item}"}; else log "  - move the folder of '${name}' (no plugin handles it: nothing is running)"; fi
        log "  - move all its files to ${PLATFORM_DIR}/removed/${name}${item:+-${item}}-<time of removal>/ (nothing is deleted)"
        [[ -n "${item}" ]] || log "  - leave a marker in the backup repository, so a recovery does not bring it back"
        log "  - first take a final backup of '${name}'"
        log "Nothing was changed. To do it: vps-platform remove ${name}${item:+ ${item}} --confirm ${word}"
        return 0
    fi

    install -d -m 700 "${BACKUP_DIR}"
    exec 9>"${BACKUP_DIR}/lock"
    flock -n 9 || die "a backup or restore is running: try again when it is done."
    local backups=0
    [[ -f "${BACKUP_DIR}/backup.env" ]] && backups=1
    if [[ "${backups}" -eq 1 ]]; then
        [[ "${no_backup}" -eq 0 ]] || log "Backups are set up here: --no-backup is ignored, the final backup is taken."
        log "Final backup of '${name}' before removing it..."
        BACKUP_LOCK_HELD=1 backup_run --app "${name}" || die "the final backup failed: nothing was removed."
    elif [[ "${no_backup}" -eq 0 ]]; then
        die "backups are not set up on this server: nothing would remain of '${word}'. Run again with --no-backup to remove it anyway."
    fi

    install -d -m 700 "${PLATFORM_DIR}/removed" "${removed}"
    export REMOVED_DIR="${removed}"
    if [[ "${has_plugin}" -eq 1 ]]; then
        rc=0
        plugin_run "${name}" remove ${item:+"${item}"} || rc=$?
        [[ "${rc}" -eq 0 ]] || die "'${name}' could not be removed completely (see above). The final backup was taken; the files are where they were."
    fi
    # Whatever the plugin left of a whole application, and applications no plugin handles.
    if [[ -z "${item}" && -d "${PLATFORM_DIR}/apps/${name}" ]]; then mv "${PLATFORM_DIR}/apps/${name}" "${removed}/${name}"; fi

    if [[ -z "${item}" && "${backups}" -eq 1 ]]; then
        printf 'removed %s at %s\n' "${name}" "${stamp}" >"${removed}/REMOVED.txt"
        backup_prepare
        if restic backup --quiet --tag "app:${name}" --tag removed --host "${BACKUP_HOST}" "${removed}/REMOVED.txt"; then
            log "Marker saved in the repository: a recovery will not bring '${name}' back."
        else
            log "Warning: the removal marker could not be saved: a recovery would bring '${name}' back."
        fi
    fi
    # An item (a WordPress site) leaves no marker of its own: take a new backup of the application,
    # so that its newest snapshot no longer holds the item and a recovery does not bring it back.
    if [[ -n "${item}" && "${backups}" -eq 1 ]]; then
        if BACKUP_LOCK_HELD=1 backup_run --app "${name}"; then
            log "New backup of '${name}' taken: a recovery will not bring '${item}' back."
        else
            log "Warning: the backup taken after the removal failed: until the next backup, a recovery would bring '${item}' back. Run: vps-platform backup run"
        fi
    fi
    log "'${word}' removed. Its files are in ${removed}; delete that folder when you are sure."
    [[ "${backups}" -eq 0 ]] || log "Its earlier backups stay in the repository; the retention policy cuts them down over time (vps-platform backup retention)."
}
