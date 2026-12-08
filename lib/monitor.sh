#!/usr/bin/env bash
# `monitor`: check the server and the applications, and alert only when something
# changes (a problem appears, then when it is resolved), so a long outage does not
# become a stream of messages. A daily report proves the monitor itself still runs.
# Alerts go to the terminal and, if configured, to Telegram. Run it from a systemd
# timer (`monitor schedule`) as the operator.

# shellcheck source=lib/settings.sh
. "${ROOT}/lib/settings.sh"
# shellcheck source=lib/plugins.sh
. "${ROOT}/lib/plugins.sh"
# shellcheck source=lib/caddy.sh
. "${ROOT}/lib/caddy.sh"
# shellcheck source=lib/backup.sh
. "${ROOT}/lib/backup.sh"

MONITOR_DIR="${PLATFORM_DIR}/monitor"
MONITOR_KEYS="MONITOR_DISK_THRESHOLD MONITOR_RAM_THRESHOLD MONITOR_LOAD_FACTOR MONITOR_HTTP_TIMEOUT MONITOR_BACKUP_MAX_AGE_HOURS MONITOR_RESTORE_MAX_AGE_DAYS MONITOR_DAILY_REPORT MONITOR_TIMEZONE TELEGRAM_BOT_TOKEN TELEGRAM_CHAT_ID"

monitor_usage() {
    cat <<USAGE
Usage: vps-platform monitor <command>

  run [--details]          Run every check now; alert on changes (exit 1 if a problem is open)
  status                   Show the problems currently open and when the monitor last ran
  setup --from-file FILE   Store thresholds and the Telegram token (0600 file); see the operator guide
  test                     Send a test message through the configured channel
  schedule --user NAME [--every MINUTES]
                           Install a systemd timer that runs the checks (run with sudo; default 5)
USAGE
}

monitor_load() {
    local key
    for key in ${MONITOR_KEYS}; do printf -v "${key}" '%s' ""; done
    settings_load "${MONITOR_DIR}/settings.env" "${MONITOR_KEYS}"
    MONITOR_DISK_THRESHOLD="${MONITOR_DISK_THRESHOLD:-85}"
    MONITOR_RAM_THRESHOLD="${MONITOR_RAM_THRESHOLD:-90}"
    MONITOR_LOAD_FACTOR="${MONITOR_LOAD_FACTOR:-1.0}"
    MONITOR_HTTP_TIMEOUT="${MONITOR_HTTP_TIMEOUT:-10}"
    MONITOR_BACKUP_MAX_AGE_HOURS="${MONITOR_BACKUP_MAX_AGE_HOURS:-26}"
    MONITOR_RESTORE_MAX_AGE_DAYS="${MONITOR_RESTORE_MAX_AGE_DAYS:-35}"
    MONITOR_DAILY_REPORT="${MONITOR_DAILY_REPORT:-07:30}"
    MONITOR_TIMEZONE="${MONITOR_TIMEZONE:-UTC}"
}

monitor_validate() {
    local k
    for k in MONITOR_DISK_THRESHOLD MONITOR_RAM_THRESHOLD MONITOR_HTTP_TIMEOUT MONITOR_BACKUP_MAX_AGE_HOURS MONITOR_RESTORE_MAX_AGE_DAYS; do
        [[ "${!k}" =~ ^[0-9]+$ ]] || die "${k} must be a whole number."
    done
    [[ "${MONITOR_LOAD_FACTOR}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "MONITOR_LOAD_FACTOR must be a number such as 1.0."
    [[ "${MONITOR_DAILY_REPORT}" == off || "${MONITOR_DAILY_REPORT}" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || die "MONITOR_DAILY_REPORT must look like 07:30, or be 'off'."
    [[ "${MONITOR_TIMEZONE}" =~ ^[A-Za-z0-9_+/-]+$ ]] || die "MONITOR_TIMEZONE is not a valid time zone name."
    [[ -z "${TELEGRAM_BOT_TOKEN}" || "${TELEGRAM_BOT_TOKEN}" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]] || die "TELEGRAM_BOT_TOKEN does not look like a bot token."
    [[ -z "${TELEGRAM_CHAT_ID}" || "${TELEGRAM_CHAT_ID}" =~ ^-?[0-9]+$ ]] || die "TELEGRAM_CHAT_ID must be a number."
    [[ -z "${TELEGRAM_BOT_TOKEN}${TELEGRAM_CHAT_ID}" || ( -n "${TELEGRAM_BOT_TOKEN}" && -n "${TELEGRAM_CHAT_ID}" ) ]] || die "set both TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID, or neither."
}

monitor_setup() {
    local from=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --from-file) from="${2:-}"; shift 2 ;;
            *) monitor_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ -n "${from}" ]] || die "usage: vps-platform monitor setup --from-file FILE"
    [[ -f "${from}" ]] || die "'${from}' is not a file."
    install -d -m 750 "${MONITOR_DIR}"
    local key
    for key in ${MONITOR_KEYS}; do printf -v "${key}" '%s' ""; done
    settings_load "${MONITOR_DIR}/settings.env" "${MONITOR_KEYS}"   # keep what is already stored
    settings_load "${from}" "${MONITOR_KEYS}"                       # then apply the new values
    MONITOR_DISK_THRESHOLD="${MONITOR_DISK_THRESHOLD:-85}" MONITOR_RAM_THRESHOLD="${MONITOR_RAM_THRESHOLD:-90}"
    MONITOR_LOAD_FACTOR="${MONITOR_LOAD_FACTOR:-1.0}" MONITOR_HTTP_TIMEOUT="${MONITOR_HTTP_TIMEOUT:-10}"
    MONITOR_BACKUP_MAX_AGE_HOURS="${MONITOR_BACKUP_MAX_AGE_HOURS:-26}" MONITOR_RESTORE_MAX_AGE_DAYS="${MONITOR_RESTORE_MAX_AGE_DAYS:-35}"
    MONITOR_DAILY_REPORT="${MONITOR_DAILY_REPORT:-07:30}" MONITOR_TIMEZONE="${MONITOR_TIMEZONE:-UTC}"
    monitor_validate
    # shellcheck disable=SC2086
    settings_save "${MONITOR_DIR}/settings.env" ${MONITOR_KEYS}
    log "Settings saved in ${MONITOR_DIR}/settings.env (0600)."
}

# monitor_telegram TEXT: send through Telegram, never putting the token in a command line.
# MONITOR_TELEGRAM_API overrides the API address (used by the rehearsal).
monitor_telegram() {
    [[ -n "${TELEGRAM_BOT_TOKEN}" && -n "${TELEGRAM_CHAT_ID}" ]] || return 0
    printf 'url = "%s/bot%s/sendMessage"\n' "${MONITOR_TELEGRAM_API:-https://api.telegram.org}" "${TELEGRAM_BOT_TOKEN}" |
        curl -s -o /dev/null --max-time 10 -K - --data-urlencode "chat_id=${TELEGRAM_CHAT_ID}" --data-urlencode "text=$1" ||
        log "Could not send the Telegram message." >&2
}

monitor_notify() {
    printf '%s\n' "$1"
    monitor_telegram "$1"
}

monitor_test() {
    monitor_load
    [[ -n "${TELEGRAM_BOT_TOKEN}" ]] || die "no Telegram channel is configured (see: vps-platform monitor setup)."
    monitor_notify "vps-platform $(hostname): test message from the monitor."
}

# --- the checks ---
CHECKS=0
PROBLEM_KEYS=()
PROBLEM_MSGS=()
DETAILS=0

check_ok() {
    CHECKS=$((CHECKS + 1))
    if [[ "${DETAILS}" -eq 1 ]]; then printf '  ok       %s\n' "$1"; fi
}
check_problem() { # KEY MESSAGE
    CHECKS=$((CHECKS + 1))
    PROBLEM_KEYS+=("$1")
    PROBLEM_MSGS+=("$2")
    if [[ "${DETAILS}" -eq 1 ]]; then printf '  PROBLEM  %s\n' "$2"; fi
}

# epoch_of ISO8601Z: seconds since 1970, or 0 when unreadable.
epoch_of() { date -u -d "$1" +%s 2>/dev/null || echo 0; }

monitor_check_system() {
    local disk ram load cpus
    disk="$(df -P "${PLATFORM_DIR}" | awk 'NR == 2 { gsub("%", "", $5); print $5 }')"
    if [[ "${disk}" -lt "${MONITOR_DISK_THRESHOLD}" ]]; then
        check_ok "disk ${PLATFORM_DIR}: ${disk}% (limit ${MONITOR_DISK_THRESHOLD}%)"
    else
        check_problem disk "disk of ${PLATFORM_DIR} is at ${disk}% (limit ${MONITOR_DISK_THRESHOLD}%)"
    fi
    if [[ -r /proc/meminfo ]]; then
        ram="$(awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END {printf "%d", (t-a)*100/t}' /proc/meminfo)"
        if [[ "${ram}" -lt "${MONITOR_RAM_THRESHOLD}" ]]; then
            check_ok "memory: ${ram}% used (limit ${MONITOR_RAM_THRESHOLD}%)"
        else
            check_problem ram "memory is ${ram}% used (limit ${MONITOR_RAM_THRESHOLD}%)"
        fi
    fi
    if [[ -r /proc/loadavg ]]; then
        load="$(cut -d' ' -f1 /proc/loadavg)"
        cpus="$(nproc)"
        if awk -v l="${load}" -v c="${cpus}" -v f="${MONITOR_LOAD_FACTOR}" 'BEGIN { exit !(l > c * f) }'; then
            check_problem cpu "load is ${load} on ${cpus} core(s) (limit x${MONITOR_LOAD_FACTOR})"
        else
            check_ok "load: ${load} on ${cpus} core(s)"
        fi
    fi
}

# Each installed application reports its own health through `plugin status`.
monitor_check_apps() {
    local dir name out rc last
    if ! docker info >/dev/null 2>&1; then
        check_problem docker "Docker is not reachable: the applications cannot be checked"
        return 0
    fi
    check_ok "Docker is reachable"
    for dir in "${PLATFORM_DIR}/apps"/*/; do
        [[ -d "${dir}" ]] || continue
        name="$(basename "${dir}")"
        local known=0 p
        for p in "${BUILTIN_PLUGINS[@]}"; do [[ "${p}" == "${name}" ]] && known=1; done
        [[ "${known}" -eq 1 ]] || continue
        rc=0
        out="$(plugin_run "${name}" status 2>&1 </dev/null)" || rc=$?
        if [[ "${rc}" -eq 0 ]]; then
            last="$(printf '%s\n' "${out}" | head -n 1)"
            check_ok "${name}: ${last#"${name}: "}"
        else
            last="$(printf '%s\n' "${out}" | awk 'NF' | tail -n 1 | sed 's/^Error: //')"
            check_problem "app:${name}" "${name} is not healthy: ${last:-no answer from its status}"
        fi
    done
}

# Every published route must answer; Caddy must be running while there are routes.
monitor_check_routes() {
    local f host code insecure=() routes=0
    CADDY_EMAIL="" CADDY_TLS_INTERNAL=""
    settings_load "${CADDY_DIR}/settings.env" "CADDY_EMAIL CADDY_TLS_INTERNAL"
    [[ "${CADDY_TLS_INTERNAL}" == yes ]] && insecure=(-k)
    for f in "${CADDY_DIR}/routes.d"/*.caddy; do
        [[ -e "${f}" ]] || continue
        routes=$((routes + 1))
        host="$(awk 'NR == 1 { print $1; exit }' "${f}")"
        [[ -n "${host}" ]] || continue
        code="$(curl -s -o /dev/null -w '%{http_code}' --max-time "${MONITOR_HTTP_TIMEOUT}" ${insecure[@]+"${insecure[@]}"} \
            --resolve "${host}:443:127.0.0.1" "https://${host}/" </dev/null || true)"
        if [[ "${code}" == 000 || -z "${code}" ]]; then
            check_problem "route:${host}" "https://${host} does not answer (connection refused, timeout or bad certificate)"
        elif [[ "${code}" -lt 400 || "${code}" == 401 || "${code}" == 403 ]]; then
            check_ok "https://${host} answers (HTTP ${code})"
        else
            check_problem "route:${host}" "https://${host} answers with HTTP ${code}"
        fi
    done
    [[ "${routes}" -gt 0 ]] || return 0
    if ! caddy_running; then check_problem caddy "Caddy is not running while ${routes} route(s) are published"; else check_ok "Caddy is running"; fi
}

monitor_check_backups() {
    local key apps=0 dir now hours days when
    for dir in "${PLATFORM_DIR}/apps"/*/; do [[ -d "${dir}" ]] && apps=$((apps + 1)); done
    [[ "${apps}" -gt 0 ]] || return 0
    if [[ ! -f "${PLATFORM_DIR}/backup/backup.env" ]]; then
        check_problem backup:none "backups are not set up: ${apps} application(s) are not saved"
        return 0
    fi
    for key in ${BACKUP_STATE_KEYS}; do printf -v "${key}" '%s' ""; done
    settings_load "${PLATFORM_DIR}/backup/state.env" "${BACKUP_STATE_KEYS}"
    now="$(date -u +%s)"
    if [[ -z "${BACKUP_KEY_CONFIRMED}" ]]; then
        check_problem backup:key "no copy of the Restic password is confirmed outside this server: without it the backups cannot be read after a loss (vps-platform backup export-key, then backup confirm-key)"
    else
        check_ok "a copy of the Restic password is confirmed outside the server"
    fi
    if [[ "${RETENTION_LAST_RESULT}" == failed ]]; then
        check_problem backup:retention "old snapshots could not be pruned at the last backup (${RETENTION_LAST_RUN}): the repository keeps growing (vps-platform backup retention shows why)"
    fi
    if [[ -z "${BACKUP_LAST_RUN}" ]]; then
        check_problem backup:never "no backup has run yet"
    elif [[ "${BACKUP_LAST_RESULT}" != ok ]]; then
        check_problem backup:failed "the last backup (${BACKUP_LAST_RUN}) failed"
    else
        hours=$(((now - $(epoch_of "${BACKUP_LAST_OK}")) / 3600))
        if [[ "${hours}" -le "${MONITOR_BACKUP_MAX_AGE_HOURS}" ]]; then
            check_ok "backup: last off-server copy ${hours} h ago (limit ${MONITOR_BACKUP_MAX_AGE_HOURS} h)"
        else
            check_problem backup:age "the last successful backup is ${hours} h old (limit ${MONITOR_BACKUP_MAX_AGE_HOURS} h)"
        fi
    fi
    if [[ -z "${RESTORE_LAST_RUN}" ]]; then
        # Not an alert: nothing proves a restore yet, but nothing is broken either.
        if [[ "${DETAILS}" -eq 1 ]]; then printf '  note     no restore test has run yet\n'; fi
    elif [[ "${RESTORE_LAST_RESULT}" != ok ]]; then
        check_problem restore:failed "the last restore test (${RESTORE_LAST_RUN}) failed"
    else
        when="${RESTORE_LAST_OK}"
        days=$(((now - $(epoch_of "${when}")) / 86400))
        if [[ "${days}" -le "${MONITOR_RESTORE_MAX_AGE_DAYS}" ]]; then
            check_ok "restore test: last success ${days} day(s) ago (limit ${MONITOR_RESTORE_MAX_AGE_DAYS})"
        else
            check_problem restore:age "the last successful restore test is ${days} days old (limit ${MONITOR_RESTORE_MAX_AGE_DAYS})"
        fi
    fi
    # The nightly timer, only where systemd runs and it was meant to exist.
    if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1; then
        if [[ ! -f /etc/systemd/system/vps-platform-backup.timer ]]; then
            check_problem backup:timer "no nightly backup is scheduled (run: sudo vps-platform backup schedule)"
        elif [[ "$(systemctl is-active vps-platform-backup.timer 2>/dev/null || true)" != active ]]; then
            check_problem backup:timer "the nightly backup timer is not active"
        else
            check_ok "the nightly backup timer is active"
        fi
    fi
}

# monitor_alerts: alert only on a change, using the problems of the previous run.
monitor_alerts() {
    local state="${MONITOR_DIR}/state" prev i key msg line
    prev="$(cat "${state}" 2>/dev/null || true)"
    for i in "${!PROBLEM_KEYS[@]}"; do
        key="${PROBLEM_KEYS[${i}]}" msg="${PROBLEM_MSGS[${i}]}"
        if awk -F'\t' -v k="${key}" '$1 == k { found = 1 } END { exit !found }' <<<"${prev}"; then
            [[ "${DETAILS}" -eq 1 ]] || printf 'still open: %s\n' "${msg}"
        else
            if [[ "${DETAILS}" -eq 1 ]]; then
                monitor_telegram "🔴 vps-platform $(hostname): ${msg}"   # already printed by the check
            else
                monitor_notify "🔴 vps-platform $(hostname): ${msg}"
            fi
        fi
    done
    while IFS=$'\t' read -r key msg; do
        [[ -n "${key}" ]] || continue
        local still=0
        for i in "${!PROBLEM_KEYS[@]}"; do [[ "${PROBLEM_KEYS[${i}]}" == "${key}" ]] && still=1; done
        if [[ "${still}" -eq 0 ]]; then monitor_notify "✅ vps-platform $(hostname): resolved: ${msg}"; fi
    done <<<"${prev}"
    : >"${state}.tmp"
    for i in "${!PROBLEM_KEYS[@]}"; do printf '%s\t%s\n' "${PROBLEM_KEYS[${i}]}" "${PROBLEM_MSGS[${i}]}" >>"${state}.tmp"; done
    mv "${state}.tmp" "${state}"
    line="$(date -u +%FT%TZ)"
    printf '%s\n' "${line}" >"${MONITOR_DIR}/last_run"
}

# The first run after MONITOR_DAILY_REPORT each day: a short summary. If it stops
# arriving, the monitor itself has stopped.
monitor_daily_report() {
    [[ "${MONITOR_DAILY_REPORT}" != off ]] || return 0
    local today now_hm last text
    today="$(TZ="${MONITOR_TIMEZONE}" date +%F)"
    now_hm="$(TZ="${MONITOR_TIMEZONE}" date +%H:%M)"
    last="$(cat "${MONITOR_DIR}/last_report" 2>/dev/null || true)"
    [[ "${last}" != "${today}" && ! "${now_hm}" < "${MONITOR_DAILY_REPORT}" ]] || return 0
    if [[ "${#PROBLEM_KEYS[@]}" -eq 0 ]]; then
        text="✅ vps-platform $(hostname): daily report: ${CHECKS} checks, no problem."
    else
        text="⚠️ vps-platform $(hostname): daily report: ${CHECKS} checks, ${#PROBLEM_KEYS[@]} problem(s) open:"
        local m
        for m in "${PROBLEM_MSGS[@]}"; do text="${text}"$'\n'"- ${m}"; done
    fi
    monitor_notify "${text}"
    printf '%s\n' "${today}" >"${MONITOR_DIR}/last_report"
}

monitor_run() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --details) DETAILS=1; shift ;;
            *) monitor_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    install -d -m 750 "${MONITOR_DIR}"
    exec 8>"${MONITOR_DIR}/lock"
    flock -n 8 || die "another monitor run is in progress."
    monitor_load
    monitor_check_system
    monitor_check_apps
    monitor_check_routes
    monitor_check_backups
    monitor_alerts
    monitor_daily_report
    if [[ "${DETAILS}" -eq 1 ]]; then log "${CHECKS} checks, ${#PROBLEM_KEYS[@]} problem(s)."; fi
    [[ "${#PROBLEM_KEYS[@]}" -eq 0 ]]
}

monitor_status() {
    local line
    if [[ ! -f "${MONITOR_DIR}/last_run" ]]; then
        log "The monitor has not run yet (run: vps-platform monitor run)."
        return 0
    fi
    log "Last run: $(cat "${MONITOR_DIR}/last_run")"
    if [[ -s "${MONITOR_DIR}/state" ]]; then
        log "Open problems:"
        while IFS=$'\t' read -r _ line; do log "  - ${line}"; done <"${MONITOR_DIR}/state"
    else
        log "No problem open."
    fi
}

monitor_schedule() {
    local user="" every=5
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --user) user="${2:-}"; shift 2 ;;
            --every) every="${2:-}"; shift 2 ;;
            *) monitor_usage >&2; die "unknown option '$1'." ;;
        esac
    done
    [[ "$(id -u)" -eq 0 ]] || die "schedule needs administrative privileges: run it with sudo."
    if [[ -z "${user}" ]] || ! id "${user}" >/dev/null 2>&1; then die "--user must name an existing account."; fi
    [[ "${every}" =~ ^[0-9]+$ && "${every}" -ge 1 && "${every}" -le 59 ]] || die "--every must be a number of minutes from 1 to 59."
    if ! runuser -u "${user}" -- test -x "${ROOT}/bin/vps-platform" || ! runuser -u "${user}" -- test -r "${ROOT}/lib/monitor.sh"; then
        die "'${user}' cannot run ${ROOT}/bin/vps-platform (for example because it is under /root): put the repository where that account can read it and run schedule from there."
    fi
    local unit=/etc/systemd/system/vps-platform-monitor
    cat >"${unit}.service" <<UNIT
[Unit]
Description=VPS Platform monitor
After=docker.service

[Service]
Type=oneshot
User=${user}
Environment=VPS_PLATFORM_DIR=${PLATFORM_DIR}
ExecStart=${ROOT}/bin/vps-platform monitor run
# Exit status 1 only means a problem was found and reported: it is not a failure of the monitor.
SuccessExitStatus=1
UNIT
    cat >"${unit}.timer" <<UNIT
[Unit]
Description=VPS Platform monitor

[Timer]
OnCalendar=*:0/${every}
Persistent=true

[Install]
WantedBy=timers.target
UNIT
    systemctl daemon-reload
    systemctl enable --now vps-platform-monitor.timer
    log "Monitor scheduled every ${every} minute(s) as '${user}'."
}

cmd_monitor() {
    local sub="${1:-}"
    [[ $# -eq 0 ]] || shift
    case "${sub}" in
        run) monitor_run "$@" ;;
        status) monitor_status ;;
        setup) monitor_setup "$@" ;;
        test) monitor_test ;;
        schedule) monitor_schedule "$@" ;;
        -h | --help | help | "") monitor_usage ;;
        *) monitor_usage >&2; die "unknown monitor command '${sub}'." ;;
    esac
}
