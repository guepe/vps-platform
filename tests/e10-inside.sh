#!/usr/bin/env bash
# Runs inside the disposable container started by e10-rehearsal.sh.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1 (got: $2)"; fi; }
lacks() { if [[ "$2" == *"$3"* ]]; then fail "$1 (got: $2)"; else pass "$1"; fi; }
ok() { local n="$1"; shift; if "$@"; then pass "${n}"; else fail "${n}"; fi; }

apt-get update -qq
apt-get install -y -qq curl ca-certificates python3 openssh-client openssl util-linux >/dev/null
ROOT=/repo
# shellcheck source=lib/common.sh
. "${ROOT}/lib/common.sh"
# shellcheck source=lib/init.sh
. "${ROOT}/lib/init.sh"
init_ensure_docker >/dev/null 2>&1

# Docker stub: `info` works; the Caddy project is "running" while /tmp/caddy-running exists.
REAL_DOCKER="$(command -v docker)"
cat >/usr/local/bin/docker <<STUB
#!/bin/bash
[[ "\$1" == info ]] && exit 0
if [[ "\$1" == compose && "\$*" == *" ps "* ]]; then [[ -f /tmp/caddy-running ]] && echo abc123; exit 0; fi
exec ${REAL_DOCKER} "\$@"
STUB
chmod +x /usr/local/bin/docker

W="$(mktemp -d)"
# Fake Telegram: records every request body.
cat >"${W}/tg.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        open(sys.argv[1], "a").write(self.path + " " + body + "\n")
        self.send_response(200); self.end_headers(); self.wfile.write(b"{}")
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", 8099), H).serve_forever()
PY
# Fake routes: HTTPS on 443, status by Host header (bad.test answers 502).
openssl req -x509 -newkey rsa:2048 -nodes -keyout "${W}/k.pem" -out "${W}/c.pem" -days 2 -subj "/CN=site.test" >/dev/null 2>&1
cat >"${W}/https.py" <<'PY'
import http.server, ssl, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(502 if self.headers.get("Host", "").startswith("bad.test") else 200)
        self.end_headers(); self.wfile.write(b"ok")
    def log_message(self, *a): pass
srv = http.server.HTTPServer(("0.0.0.0", 443), H)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); ctx.load_cert_chain(sys.argv[1], sys.argv[2])
srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
srv.serve_forever()
PY
TG="${W}/telegram.log"; : >"${TG}"
python3 "${W}/tg.py" "${TG}" & python3 "${W}/https.py" "${W}/c.pem" "${W}/k.pem" &
sleep 2

export VPS_PLATFORM_DIR="${W}/platform" MONITOR_TELEGRAM_API="http://127.0.0.1:8099"
export VPS_PLATFORM_PLUGINS=hello VPS_PLATFORM_PLUGINS_DIR="${ROOT}/tests/fixtures/plugins"
P="${ROOT}/bin/vps-platform"
APPS="${VPS_PLATFORM_DIR}/apps"
mkdir -p "${APPS}" "${VPS_PLATFORM_DIR}/caddy/routes.d"
TOKEN="123456:ABC-secret_token"
messages() { grep -c . "${TG}" || true; }

echo "== settings"
printf 'MONITOR_LOAD_FACTOR=1000\nMONITOR_DAILY_REPORT=off\nTELEGRAM_BOT_TOKEN=%s\nTELEGRAM_CHAT_ID=42\n' "${TOKEN}" >"${W}/in.env"
chmod 644 "${W}/in.env"
out="$("${P}" monitor setup --from-file "${W}/in.env" 2>&1 || true)"
has "a world-readable settings file is refused" "${out}" "readable by other users"
chmod 600 "${W}/in.env"
out="$("${P}" monitor setup --from-file "${W}/in.env" 2>&1)"
has "settings are saved" "${out}" "Settings saved"
lacks "the token is never printed" "${out}" "${TOKEN}"
mode="$(stat -c %a "${VPS_PLATFORM_DIR}/monitor/settings.env")"
has "the settings file is 0600" "${mode}" 600
printf 'MONITOR_DISK_THRESHOLD=abc\n' >"${W}/bad.env"; chmod 600 "${W}/bad.env"
out="$("${P}" monitor setup --from-file "${W}/bad.env" 2>&1 || true)"
has "a threshold that is not a number is refused" "${out}" "must be a whole number"
printf 'TELEGRAM_BOT_TOKEN=%s\n' "${TOKEN}" >"${W}/half.env"; chmod 600 "${W}/half.env"
rm -f "${VPS_PLATFORM_DIR}/monitor/settings.env"
out="$("${P}" monitor setup --from-file "${W}/half.env" 2>&1 || true)"
has "a token without a chat id is refused" "${out}" "set both"
"${P}" monitor setup --from-file "${W}/in.env" >/dev/null
out="$("${P}" monitor test 2>&1)"
has "test sends a message" "${out}" "test message"
has "the fake Telegram received it" "$(cat "${TG}")" "test+message"
has "the token went in the request path only" "$(cat "${TG}")" "/bot${TOKEN}/sendMessage"
: >"${TG}"

echo "== a healthy platform with no application"
out="$("${P}" monitor run --details 2>&1)" && rc=0 || rc=$?
has "no problem: exit 0" "${rc}" 0
has "the system is checked" "${out}" "disk"
ok "nothing was sent" test "$(messages)" -eq 0

echo "== an application with no backup set up"
"${P}" plugin install hello >/dev/null
out="$("${P}" monitor run 2>&1 || true)"
has "applications with no backup set up are reported" "${out}" "backups are not set up"
mkdir -p "${VPS_PLATFORM_DIR}/backup"
printf 'RESTIC_PASSWORD=x\n' >"${VPS_PLATFORM_DIR}/backup/backup.env"; chmod 600 "${VPS_PLATFORM_DIR}/backup/backup.env"
state() { printf '%s\n' "$@" "BACKUP_KEY_CONFIRMED=2026-01-01T00:00:00Z" >"${VPS_PLATFORM_DIR}/backup/state.env"; chmod 600 "${VPS_PLATFORM_DIR}/backup/state.env"; }
now="$(date -u +%FT%TZ)"
state "BACKUP_LAST_RUN=${now}" "BACKUP_LAST_RESULT=ok" "BACKUP_LAST_OK=${now}"
out="$("${P}" monitor run --details 2>&1)"
has "the resolution of the backup problem is announced" "${out}" "resolved"
: >"${TG}"

echo "== an application goes down, then comes back"
out="$("${P}" monitor run --details 2>&1)"
has "the application is checked through its plugin" "${out}" "ok       hello: ready"
mv "${APPS}/hello/settings.env" "${W}/settings.hello"
out="$("${P}" monitor run 2>&1)" && rc=0 || rc=$?
has "a problem exits 1" "${rc}" 1
has "the problem is named" "${out}" "hello is not healthy"
ok "one alert was sent" test "$(messages)" -eq 1
has "the alert says what is wrong" "$(cat "${TG}")" "hello+is+not+healthy"
out="$("${P}" monitor run 2>&1)" && rc=0 || rc=$?
has "the next run reports it as still open" "${out}" "still open"
ok "and sends nothing more" test "$(messages)" -eq 1
has "status lists the open problem" "$("${P}" monitor status 2>&1)" "hello is not healthy"
mv "${W}/settings.hello" "${APPS}/hello/settings.env"
out="$("${P}" monitor run 2>&1)" && rc=0 || rc=$?
has "recovery exits 0" "${rc}" 0
has "the resolution is announced" "${out}" "resolved"
ok "one more message: the resolution" test "$(messages)" -eq 2
"${P}" monitor run >/dev/null 2>&1
ok "and then silence" test "$(messages)" -eq 2
has "status shows no open problem" "$("${P}" monitor status 2>&1)" "No problem open"

echo "== routes"
printf 'site.test {\n    reverse_proxy x:80\n}\n' >"${VPS_PLATFORM_DIR}/caddy/routes.d/site.caddy"
printf 'CADDY_TLS_INTERNAL=yes\n' >"${VPS_PLATFORM_DIR}/caddy/settings.env"; chmod 600 "${VPS_PLATFORM_DIR}/caddy/settings.env"
touch /tmp/caddy-running
out="$("${P}" monitor run --details 2>&1)"
has "a route that answers is fine" "${out}" "https://site.test answers (HTTP 200)"
has "Caddy running is checked" "${out}" "Caddy is running"
printf 'bad.test {\n    reverse_proxy x:80\n}\n' >"${VPS_PLATFORM_DIR}/caddy/routes.d/bad.caddy"
out="$("${P}" monitor run 2>&1 || true)"
has "a route answering 502 is a problem" "${out}" "https://bad.test answers with HTTP 502"
printf 'gone.test {\n    reverse_proxy x:80\n}\n' >"${VPS_PLATFORM_DIR}/caddy/routes.d/gone.caddy"
sed -i 's/^/ /;s/^ //' "${VPS_PLATFORM_DIR}/caddy/routes.d/gone.caddy"
rm -f "${VPS_PLATFORM_DIR}/caddy/routes.d/bad.caddy" "${VPS_PLATFORM_DIR}/caddy/routes.d/gone.caddy"
rm -f /tmp/caddy-running
out="$("${P}" monitor run 2>&1 || true)"
has "published routes with Caddy stopped is a problem" "${out}" "Caddy is not running while"
touch /tmp/caddy-running
rm -f "${VPS_PLATFORM_DIR}/caddy/routes.d/"*.caddy

echo "== backups"
out="$("${P}" monitor run --details 2>&1)" && rc=0 || rc=$?
has "a fresh backup is fine" "${rc}" 0
has "no restore test yet is a note, not an alert" "${out}" "no restore test has run yet"
state "BACKUP_LAST_RUN=${now}" "BACKUP_LAST_RESULT=ok" "BACKUP_LAST_OK=2020-01-01T00:00:00Z"
out="$("${P}" monitor run 2>&1 || true)"
has "an old backup is a problem" "${out}" "the last successful backup is"
state "BACKUP_LAST_RUN=${now}" "BACKUP_LAST_RESULT=failed" "BACKUP_LAST_OK=${now}"
out="$("${P}" monitor run 2>&1 || true)"
has "a failed backup is a problem" "${out}" "the last backup"
state "BACKUP_LAST_RUN=${now}" "BACKUP_LAST_RESULT=ok" "BACKUP_LAST_OK=${now}" "RESTORE_LAST_RUN=${now}" "RESTORE_LAST_RESULT=failed" "RESTORE_LAST_OK=${now}"
out="$("${P}" monitor run 2>&1 || true)"
has "a failed restore test is a problem" "${out}" "the last restore test"
state "BACKUP_LAST_RUN=${now}" "BACKUP_LAST_RESULT=ok" "BACKUP_LAST_OK=${now}" "RESTORE_LAST_RUN=${now}" "RESTORE_LAST_RESULT=ok" "RESTORE_LAST_OK=2020-01-01T00:00:00Z"
out="$("${P}" monitor run 2>&1 || true)"
has "a stale restore test is a problem" "${out}" "restore test is"
state "BACKUP_LAST_RUN=${now}" "BACKUP_LAST_RESULT=ok" "BACKUP_LAST_OK=${now}" "RESTORE_LAST_RUN=${now}" "RESTORE_LAST_RESULT=ok" "RESTORE_LAST_OK=${now}"
"${P}" monitor run >/dev/null 2>&1
pass "everything fresh: no problem"

echo "== the password copy"
printf 'BACKUP_LAST_RUN=%s\nBACKUP_LAST_RESULT=ok\nBACKUP_LAST_OK=%s\nRESTORE_LAST_RUN=%s\nRESTORE_LAST_RESULT=ok\nRESTORE_LAST_OK=%s\n' "${now}" "${now}" "${now}" "${now}" >"${VPS_PLATFORM_DIR}/backup/state.env"
out="$("${P}" monitor run 2>&1 || true)"
has "no confirmed copy of the Restic password is a problem" "${out}" "no copy of the Restic password is confirmed"
state "BACKUP_LAST_RUN=${now}" "BACKUP_LAST_RESULT=ok" "BACKUP_LAST_OK=${now}" "RESTORE_LAST_RUN=${now}" "RESTORE_LAST_RESULT=ok" "RESTORE_LAST_OK=${now}"
out="$("${P}" monitor run 2>&1)" && rc=0 || rc=$?
has "it clears once a copy is confirmed" "${rc}" 0

echo "== retention that could not prune"
state "BACKUP_LAST_RUN=${now}" "BACKUP_LAST_RESULT=ok" "BACKUP_LAST_OK=${now}" "RESTORE_LAST_RUN=${now}" "RESTORE_LAST_RESULT=ok" "RESTORE_LAST_OK=${now}" "RETENTION_LAST_RUN=${now}" "RETENTION_LAST_RESULT=failed"
out="$("${P}" monitor run 2>&1 || true)"
has "a pruning that failed is a problem of its own" "${out}" "old snapshots could not be pruned"
state "BACKUP_LAST_RUN=${now}" "BACKUP_LAST_RESULT=ok" "BACKUP_LAST_OK=${now}" "RESTORE_LAST_RUN=${now}" "RESTORE_LAST_RESULT=ok" "RESTORE_LAST_OK=${now}" "RETENTION_LAST_RUN=${now}" "RETENTION_LAST_RESULT=ok"
"${P}" monitor run >/dev/null 2>&1
pass "and it clears when the next pruning works"

echo "== system limits"
printf 'MONITOR_DISK_THRESHOLD=0\n' >"${W}/lim.env"; chmod 600 "${W}/lim.env"
"${P}" monitor setup --from-file "${W}/lim.env" >/dev/null
out="$("${P}" monitor run 2>&1 || true)"
has "a disk above the limit is a problem" "${out}" "disk of"
printf 'MONITOR_DISK_THRESHOLD=85\n' >"${W}/lim.env"
"${P}" monitor setup --from-file "${W}/lim.env" >/dev/null
has "setup keeps the settings it was not given" "$(cat "${VPS_PLATFORM_DIR}/monitor/settings.env")" "TELEGRAM_CHAT_ID=42"

echo "== daily report"
"${P}" monitor run >/dev/null 2>&1   # announces that the disk problem is resolved
before="$(messages)"
printf 'MONITOR_DAILY_REPORT=00:00\n' >"${W}/rep.env"; chmod 600 "${W}/rep.env"
"${P}" monitor setup --from-file "${W}/rep.env" >/dev/null
"${P}" monitor run >/dev/null 2>&1
ok "the daily report is sent" test "$(messages)" -eq $((before + 1))
has "it says the checks passed" "$(tail -n 1 "${TG}")" "no+problem"
"${P}" monitor run >/dev/null 2>&1
ok "and only once a day" test "$(messages)" -eq $((before + 1))

echo "== schedule"
out="$("${P}" monitor schedule --user nobody-here 2>&1 || true)"
has "an unknown account is refused" "${out}" "must name an existing account"
out="$("${P}" monitor schedule --user root --every 0 2>&1 || true)"
has "an interval of 0 is refused" "${out}" "from 1 to 59"
echo "ALL CHECKS PASSED"
