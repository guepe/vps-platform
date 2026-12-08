#!/usr/bin/env bash
# Runs inside the disposable container started by e8-install.sh.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
ok() { local n="$1"; shift; if "$@"; then pass "${n}"; else fail "${n}"; fi; }
has() { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1 (got: $2)"; fi; }

apt-get update -qq
apt-get install -y -qq curl ca-certificates >/dev/null
W="$(mktemp -d)"
cp -a /repo "${W}/vps-platform-main"
rm -rf "${W}/vps-platform-main/.git"
tar -C "${W}" -czf "${W}/p.tar.gz" vps-platform-main
export VPS_PLATFORM_URL="file://${W}/p.tar.gz"

echo "== refuses a non-root user"
out="$(runuser -u nobody -- bash /repo/install.sh 2>&1 || true)"
has "run as root only" "${out}" "run this as root"

echo "== install"
out="$(bash /repo/install.sh 2>&1)"
has "installs" "${out}" "Installed in /usr/local/lib/vps-platform"
has "the command runs" "$(vps-platform help)" "Usage: vps-platform"
ok "the command is a link" test -L /usr/local/bin/vps-platform
has "the install is recorded" "$(cat /usr/local/lib/vps-platform/.installed)" "main "
if [[ -n "$(find /usr/local/lib/vps-platform -perm /022 -not -type l | head -n 1)" ]]; then fail "world or group writable files"; else pass "nothing is group or world writable"; fi
has "an unprivileged user can run it" "$(runuser -u nobody -- vps-platform help 2>&1)" "Usage: vps-platform"

echo "== through a pipe, as the documented one-liner does"
out="$(cat /repo/install.sh | bash 2>&1)"
has "works when piped to bash" "${out}" "Installed in"

echo "== upgrade"
echo "marker" >"${W}/vps-platform-main/NEWFILE"
tar -C "${W}" -czf "${W}/p.tar.gz" vps-platform-main
bash /repo/install.sh >/dev/null 2>&1
ok "a rerun upgrades in place" test -f /usr/local/lib/vps-platform/NEWFILE
ok "no leftover copy" test ! -e /usr/local/lib/vps-platform.old -a ! -e /usr/local/lib/vps-platform.new

echo "== failures change nothing"
out="$(VPS_PLATFORM_URL="file://${W}/missing.tar.gz" bash /repo/install.sh 2>&1 || true)"
ok "a failed download keeps the installed copy" test -f /usr/local/lib/vps-platform/NEWFILE
mkdir "${W}/bad" && echo x >"${W}/bad/file" && tar -C "${W}" -czf "${W}/bad.tar.gz" bad
out="$(VPS_PLATFORM_URL="file://${W}/bad.tar.gz" bash /repo/install.sh 2>&1 || true)"
has "a tarball that is not the platform is refused" "${out}" "not a VPS Platform release"
ok "the installed copy is intact" test -f /usr/local/lib/vps-platform/NEWFILE
out="$(VPS_PLATFORM_REF='main;rm -rf /' bash /repo/install.sh 2>&1 || true)"
has "an unsafe ref is refused" "${out}" "invalid VPS_PLATFORM_REF"

echo "ALL CHECKS PASSED"
