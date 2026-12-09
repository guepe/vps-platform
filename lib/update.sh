#!/usr/bin/env bash
# `update`: bring the images of the applications up to date, safely.
# For each application the plugin lists its images (`plugin.sh images`); they are pulled, and the
# plugin says which running services are behind them (`plugin.sh outdated`). For those: a backup is
# taken, the plugin recreates its services (`plugin.sh update`) and its status is checked. The previous image IDs are printed and logged so a step back is possible.
# A tag such as postgres:16 or mariadb:11.4 only moves within a minor series: a major version is
# never crossed by this command. `--check` pulls and reports, and changes nothing that runs.

# shellcheck source=lib/backup.sh
. "${ROOT}/lib/backup.sh"

update_usage() {
    cat <<USAGE
Usage: vps-platform update [NAME] [--check] [--no-backup]

  NAME          one application; default: every application whose plugin lists images
  --check       pull the images and say what is out of date; recreate nothing
  --no-backup   skip the backup taken before an update (only if backups are not set up here)

Run as the operator. A backup of the application is taken before it is recreated.
USAGE
}

update_has_plugin() {
    local p
    for p in "${BUILTIN_PLUGINS[@]}"; do [[ "${p}" == "$1" ]] && return 0; done
    return 1
}


# update_previous_tag REF: where the image an update replaces is kept. Docker's containerd image
# store deletes an image as soon as nothing uses it and no tag points to it, so the ID alone is
# not a way back: the old image is tagged vps-platform-previous:REF (one per image, the latest).
update_previous_tag() {
    printf 'vps-platform-previous:%s' "$(printf '%s' "$1" | tr -c 'A-Za-z0-9_.-' '-')"
}

# update_way_back APP REF OLD: the command that puts the previous image back. OLD is an image ID
# or, for an image recipe, "recipe:sha256:DIGEST" (the base image the recipe was pinned to).
# Restore the final backup too if the data was changed.
update_way_back() {
    local app="$1" ref="$2" old="$3" keep
    case "${old}" in
        sha256:*)
            keep="$(update_previous_tag "${ref}")"
            if docker image inspect "${keep}" >/dev/null 2>&1 </dev/null; then
                log "       to go back: docker tag ${keep} ${ref} && vps-platform plugin run ${app} update"
            else
                log "       the previous image of ${ref} is no longer on this server: pin an older version of it instead."
            fi
            ;;
        recipe:sha256:*) log "       to go back: vps-platform plugin run ${app} image-rollback ${old#recipe:}" ;;
    esac
}

cmd_update() {
    local name="" check=0 no_backup=0 failed=0 updated=0 current=0 available=0 dir app
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --check) check=1; shift ;;
            --no-backup) no_backup=1; shift ;;
            -h | --help | help) update_usage; return 0 ;;
            -*) update_usage >&2; die "unknown option '$1'." ;;
            *) [[ -z "${name}" ]] || die "too many arguments."; name="$1"; shift ;;
        esac
    done
    docker info >/dev/null 2>&1 || die "Docker is not usable by this account."
    install -d -m 700 "${BACKUP_DIR}"
    exec 9>"${BACKUP_DIR}/lock"
    flock -n 9 || die "a backup, restore or update is already running."

    local apps=()
    if [[ -n "${name}" ]]; then
        [[ -d "${PLATFORM_DIR}/apps/${name}" ]] || die "no application named '${name}' (see: vps-platform status)."
        apps=("${name}")
    else
        for dir in "${PLATFORM_DIR}/apps"/*/; do [[ -d "${dir}" ]] && apps+=("$(basename "${dir}")"); done
    fi
    [[ "${#apps[@]}" -gt 0 ]] || { log "No applications installed."; return 0; }

    for app in "${apps[@]}"; do
        update_has_plugin "${app}" || continue
        local rc=0 images ref old new changed=() summary="" line c
        images="$(plugin_run "${app}" images 2>/dev/null </dev/null)" || rc=$?
        if [[ "${rc}" -ne 0 ]]; then
            [[ "${rc}" -eq 64 ]] || { log "[FAIL] ${app}: its plugin could not list its images."; failed=$((failed + 1)); }
            continue
        fi
        # Pull every image; what matters afterwards is what the running services are behind.
        local pull_failed=0
        while IFS= read -r ref; do
            [[ -n "${ref}" ]] || continue
            if ! docker pull -q "${ref}" >/dev/null 2>&1 </dev/null; then
                log "[FAIL] ${app}: could not pull ${ref}."
                pull_failed=1
            fi
        done <<<"${images}"
        if [[ "${pull_failed}" -eq 1 ]]; then failed=$((failed + 1)); continue; fi
        while read -r ref old new; do
            [[ -n "${ref}" ]] || continue
            changed+=("${ref}|${old}|${new}")
            summary="${summary}${summary:+, }${ref}"
        done < <(plugin_run "${app}" outdated 2>/dev/null </dev/null || true)
        if [[ "${#changed[@]}" -eq 0 ]]; then
            log "[ok]   ${app}: running with the current images."
            current=$((current + 1))
            continue
        fi
        if [[ "${check}" -eq 1 ]]; then
            log "[update available] ${app}: ${summary}. Apply with: vps-platform update ${app}"
            available=$((available + 1))
            continue
        fi
        rc=0
        plugin_run "${app}" status >/dev/null 2>&1 </dev/null || rc=$?
        if [[ "${rc}" -ne 0 ]]; then
            log "[SKIP] ${app}: it is not healthy right now (vps-platform plugin status ${app}); fix it before updating."
            failed=$((failed + 1))
            continue
        fi
        if [[ -f "${BACKUP_DIR}/backup.env" ]]; then
            log "Backing up ${app} before the update..."
            if ! BACKUP_LOCK_HELD=1 backup_run --app "${app}"; then
                log "[FAIL] ${app}: the backup failed, so it was not updated."
                failed=$((failed + 1))
                continue
            fi
        elif [[ "${no_backup}" -eq 0 ]]; then
            log "[SKIP] ${app}: backups are not set up, so there would be no way back. Run again with --no-backup to update anyway."
            failed=$((failed + 1))
            continue
        fi
        for c in "${changed[@]}"; do
            IFS='|' read -r ref old new <<<"${c}"
            # keep the image about to be replaced, so there is something to go back to
            case "${old}" in sha256:*) docker tag "${old}" "$(update_previous_tag "${ref}")" >/dev/null 2>&1 </dev/null || true ;; esac
            printf '%s %s %s %s -> %s\n' "$(date -u +%FT%TZ)" "${app}" "${ref}" "${old}" "${new}" >>"${PLATFORM_DIR}/updates.log"
        done
        rc=0
        plugin_run "${app}" update </dev/null || rc=$?
        if [[ "${rc}" -eq 0 ]]; then plugin_run "${app}" status >/dev/null 2>&1 </dev/null || rc=$?; fi
        if [[ "${rc}" -ne 0 ]]; then
            log "[FAIL] ${app}: it is not healthy after the update."
            for c in "${changed[@]}"; do
                IFS='|' read -r ref old new <<<"${c}"
                update_way_back "${app}" "${ref}" "${old}"
            done
            failed=$((failed + 1))
            continue
        fi
        log "[ok]   ${app}: updated (${summary}); healthy."
        for c in "${changed[@]}"; do
            IFS='|' read -r ref old new <<<"${c}"
            log "       was: ${ref} ${old} (recorded in ${PLATFORM_DIR}/updates.log)"
            update_way_back "${app}" "${ref}" "${old}"
        done
        updated=$((updated + 1))
    done
    log "Up to date: ${current}; updated: ${updated}; updates available: ${available}; problems: ${failed}."
    [[ "${failed}" -eq 0 ]] || die "${failed} application(s) could not be updated."
}
