#!/usr/bin/env bash
# `restore`: rebuild applications on a (new) server from the Restic repository.
# Run it as the operator after: install.sh, init, and `backup setup` with the
# repository settings and password of the old server.
# It never overwrites: an application directory that already holds files is
# refused. Files come back from the repository (not from any local copy), then
# the application's plugin finishes the job (`plugin.sh restore`: for example
# import the database dumps and start the services).

# shellcheck source=lib/backup.sh
. "${ROOT}/lib/backup.sh"

restore_usage() {
    cat <<USAGE
Usage: vps-platform restore [--list] [--app NAME] [--snapshot ID]

  --list           Show the applications in the repository and what would be restored; change nothing
  --app NAME       Restore only this application
  --snapshot ID    Restore this snapshot of the application (needs --app); default: the latest
  --history NAME   List the snapshots of an application, including the marker of a removal

Run as the operator, after 'backup setup' with the old server's repository settings.
An application whose directory already holds files is refused, never overwritten.
USAGE
}

# restore_remote_apps: one line per application in the repository, its newest snapshot:
# "NAME SNAPSHOT FLAG TIME", FLAG being "removed" when that snapshot is the marker left by
# `vps-platform remove`. (Restic keeps the latest snapshot per set of paths, so an
# application whose paths changed can appear twice: keep only the newest.)
restore_remote_apps() {
    restic snapshots --no-lock --host "${BACKUP_HOST}" --json |
        python3 -I -c '
import json, sys
newest = {}
for snap in json.load(sys.stdin):
    for tag in snap.get("tags") or []:
        if tag.startswith("app:") and (tag[4:] not in newest or snap["time"] > newest[tag[4:]]["time"]):
            newest[tag[4:]] = snap
for name in sorted(newest):
    s = newest[name]
    print(name, s["short_id"], "removed" if "removed" in (s.get("tags") or []) else "-", s["time"][:19].replace("T", " "))
'
}

restore_has_plugin() {
    local p
    for p in "${BUILTIN_PLUGINS[@]}"; do [[ "${p}" == "$1" ]] && return 0; done
    return 1
}

# restore_one NAME SNAPSHOT: files from the repository, then the plugin's own step.
restore_one() {
    local name="$1" snap="$2" stage target rc=0
    target="${PLATFORM_DIR}/apps/${name}"
    if [[ -d "${target}" && -n "$(find "${target}" -mindepth 1 -print -quit 2>/dev/null)" ]]; then
        log "[SKIP] ${name}: ${target} already holds files; move it aside first. Nothing was overwritten."
        return 2
    fi
    stage="$(mktemp -d "${BACKUP_DIR}/recover-XXXXXX")"
    if ! restic --no-cache --no-lock restore "${snap}" --target "${stage}" --verify --quiet; then
        rm -rf "${stage}"
        log "[FAIL] ${name}: snapshot ${snap} could not be restored from the repository."
        return 1
    fi
    if [[ ! -d "${stage}${target}" ]]; then
        rm -rf "${stage}"
        log "[FAIL] ${name}: snapshot ${snap} does not hold ${target} (it came from a different platform directory)."
        return 1
    fi
    rmdir "${target}" 2>/dev/null || true
    mkdir -p "${PLATFORM_DIR}/apps"
    mv "${stage}${target}" "${target}"
    rm -rf "${stage}"
    if restore_has_plugin "${name}"; then
        (plugin_run "${name}" restore) || rc=$?
        if [[ "${rc}" -eq 64 ]]; then
            log "[WARN] ${name}: files restored, but its plugin has no restore step: finish it by hand."
            return 0
        elif [[ "${rc}" -ne 0 ]]; then
            log "[FAIL] ${name}: files restored from snapshot ${snap}, but its plugin could not finish the recovery."
            return 1
        fi
    else
        log "[WARN] ${name}: files restored, but no built-in plugin handles it: nothing was started."
        return 0
    fi
    log "[ok]   ${name}: snapshot ${snap} restored from $(backup_repo_label) and started."
}

# restore_next_steps: what a recovery does not bring back, and only what is really missing here.
restore_next_steps() {
    local who steps=() f
    who="$(id -un)"
    [[ -f /etc/systemd/system/vps-platform-backup.timer ]] ||
        steps+=("sudo vps-platform backup schedule --user ${who}     # nightly backup and monthly restore test")
    [[ -f /etc/systemd/system/vps-platform-monitor.timer ]] ||
        steps+=("sudo vps-platform monitor schedule --user ${who}    # checks every 5 minutes")
    [[ -f "${PLATFORM_DIR}/monitor/settings.env" ]] ||
        steps+=("vps-platform monitor setup --from-file FILE         # thresholds and Telegram are not in the backup")
    if [[ ! -f "${PLATFORM_DIR}/caddy/settings.env" ]]; then
        for f in "${PLATFORM_DIR}/caddy/routes.d"/*.caddy; do
            [[ -e "${f}" ]] || continue
            steps+=("create ${PLATFORM_DIR}/caddy/settings.env if you used CADDY_EMAIL or CADDY_TLS_INTERNAL (not in the backup)")
            break
        done
    fi
    for f in "${PLATFORM_DIR}/caddy/routes.d"/*.caddy; do
        [[ -e "${f}" ]] || continue
        steps+=("point the DNS of the published hosts at this server so HTTPS certificates can be issued")
        break
    done
    [[ "${#steps[@]}" -gt 0 ]] || return 0
    log "Next steps on this server:"
    for f in "${steps[@]}"; do log "  - ${f}"; done
}

cmd_restore() {
    local only="" snap_arg="" list=0 history=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --list) list=1; shift ;;
            --app) only="${2:-}"; shift 2 ;;
            --snapshot) snap_arg="${2:-}"; shift 2 ;;
            --history) history="${2:-}"; shift 2 ;;
            -h | --help | help) restore_usage; return 0 ;;
            *) restore_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ -z "${snap_arg}" || -n "${only}" ]] || die "--snapshot needs --app."
    install -d -m 700 "${BACKUP_DIR}"
    exec 9>"${BACKUP_DIR}/lock"
    flock -n 9 || die "a backup or restore is already running."
    backup_prepare
    if [[ -n "${history}" ]]; then
        restic snapshots --no-lock --host "${BACKUP_HOST}" --tag "app:${history}" --compact
        return 0
    fi
    docker info >/dev/null 2>&1 || die "Docker is not usable by this account: run init, then log in again."

    local lines name snap when failed=0 done_count=0 skipped=0 rc
    lines="$(restore_remote_apps)"
    [[ -n "${lines}" ]] || die "the repository holds no application snapshot for this platform."
    log "Repository: $(backup_repo_label)"
    # The list is read on its own descriptor: commands run for each application must not eat it.
    while read -r -u 3 name snap flag when; do
        [[ -z "${only}" || "${only}" == "${name}" ]] || continue
        if [[ "${flag}" == removed && -z "${snap_arg}" ]]; then
            # Removed on purpose: not brought back unless an older snapshot is asked for by its ID.
            if [[ "${list}" -eq 1 ]]; then
                log "  ${name}  removed on ${when} UTC: not restored (older versions: vps-platform restore --history ${name})"
            elif [[ -n "${only}" ]]; then
                die "'${name}' was removed on ${when} UTC. Pick an older snapshot: vps-platform restore --history ${name}, then vps-platform restore --app ${name} --snapshot ID."
            else
                log "[SKIP] ${name}: removed on ${when} UTC, not restored (older versions: vps-platform restore --history ${name})."
                skipped=$((skipped + 1))
            fi
            continue
        fi
        [[ -z "${snap_arg}" ]] || snap="${snap_arg}"
        if [[ "${list}" -eq 1 ]]; then
            log "  ${name}  snapshot ${snap}  (${when} UTC)  $(restore_has_plugin "${name}" && echo plugin || echo 'no plugin: files only')"
            continue
        fi
        rc=0
        restore_one "${name}" "${snap}" || rc=$?
        case "${rc}" in
            0) done_count=$((done_count + 1)) ;;
            2) skipped=$((skipped + 1)) ;;
            *) failed=$((failed + 1)) ;;
        esac
    done 3<<<"${lines}"
    [[ "${list}" -eq 1 ]] && return 0
    [[ -z "${only}" || $((done_count + skipped + failed)) -gt 0 ]] || die "'${only}' is not in the repository."
    log "Recovered ${done_count} application(s); skipped ${skipped}; failed ${failed}."
    [[ "${done_count}" -eq 0 ]] || restore_next_steps
    [[ "${failed}" -eq 0 ]] || die "${failed} application(s) could not be recovered."
}
