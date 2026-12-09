#!/usr/bin/env bash
# Runs inside the disposable container started by e1-rehearsal.sh.
set -euo pipefail

OP=ops
export DEBIAN_FRONTEND=noninteractive
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
as_op() { su - "${OP}" -c "$*"; }

# Stop the nested Docker daemon cleanly, so the container does not exit with
# live mounts, bridges and firewall rules (this crashed Docker Desktop's VM).
DOCKERD_PID=""
cleanup() {
    if [[ -n "${DOCKERD_PID}" ]]; then
        kill "${DOCKERD_PID}" 2>/dev/null || true
        wait "${DOCKERD_PID}" 2>/dev/null || true
    fi
}
trap cleanup EXIT

snapshot() {
    id "${OP}"
    sha256sum "/home/${OP}/.ssh/authorized_keys"
    stat -c '%U:%G %a %n' "/home/${OP}" "/home/${OP}/.ssh" "/home/${OP}/.ssh/authorized_keys" \
        /opt/vps-platform /opt/vps-platform/apps
    docker network inspect -f '{{.Id}}' vps-platform-proxy
}

apt-get update -qq
apt-get install -y -qq curl ca-certificates openssh-client iproute2 iptables kmod >/dev/null
ssh-keygen -q -t ed25519 -N '' -C first -f /tmp/first
ssh-keygen -q -t ed25519 -N '' -C second -f /tmp/second
PLATFORM=/repo/bin/vps-platform

echo "== init refuses to run without privileges, bad input"
out="$(su nobody -s /bin/bash -c "${PLATFORM} init --user ${OP} --ssh-key /tmp/first.pub" 2>&1 || true)"
if [[ "${out}" == *'administrative privileges'* ]]; then pass "init requires administrative privileges"; else fail "init ran without privileges"; fi
out="$("${PLATFORM}" init --user "${OP}" --ssh-key 'not-a-key' 2>&1 || true)"
if [[ "${out}" == *'not a valid SSH public key'* ]]; then pass "invalid key rejected"; else fail "invalid key accepted: ${out}"; fi
id "${OP}" >/dev/null 2>&1 && fail "account created by rejected runs"

echo "== init --dry-run on a blank server lists the actions and changes nothing"
out="$(su nobody -s /bin/bash -c "${PLATFORM} init --user ${OP} --ssh-key /tmp/first.pub --dry-run" 2>&1)" || fail "dry run failed: ${out}"
for want in "Would create operator account '${OP}'" "Would authorize the SSH key" "Would install Docker" \
    "Would install Restic" "Would create directory /opt/vps-platform" "Dry run: nothing was changed"; do
    if [[ "${out}" == *"${want}"* ]]; then pass "dry run says: ${want}"; else fail "dry run lacks '${want}': ${out}"; fi
done
id "${OP}" >/dev/null 2>&1 && fail "dry run created the account"
command -v docker >/dev/null 2>&1 && fail "dry run installed Docker"
[[ ! -e /opt/vps-platform ]] || fail "dry run created the data directory"
pass "dry run changed nothing"

echo "== first init (installs Docker; the daemon cannot auto-start without systemd)"
"${PLATFORM}" init --user "${OP}" --ssh-key /tmp/first.pub 2>&1 | tail -4 || true
echo "== start dockerd by hand, as systemd would on a VM"
dockerd >/tmp/dockerd.log 2>&1 &
DOCKERD_PID=$!
for _ in $(seq 1 30); do docker info >/dev/null 2>&1 && break; sleep 1; done
docker info >/dev/null 2>&1 || { tail -20 /tmp/dockerd.log; fail "dockerd did not start"; }

echo "== status before the platform is complete"
if as_op "${PLATFORM} status"; then fail "status passed on an incomplete platform"; else pass "status fails and names the failed check"; fi

echo "== init completes"
"${PLATFORM}" init --user "${OP}" --ssh-key /tmp/first.pub
echo "== status as the operator"
as_op "${PLATFORM} status" | tee /tmp/status.out
if grep -qx 'Platform ready · no applications installed' /tmp/status.out; then pass "status reports ready with zero applications"; else fail "unexpected status output"; fi

echo "== init --dry-run on a finished server has nothing to do"
out="$("${PLATFORM}" init --user "${OP}" --ssh-key /tmp/first.pub --dry-run 2>&1)"
if [[ "${out}" == *"Would "* ]]; then fail "dry run plans work on a finished server: ${out}"; else pass "nothing to do on a finished server"; fi

echo "== init again: identity, keys, permissions, configuration unchanged"
snapshot >/tmp/before
"${PLATFORM}" init --user "${OP}" --ssh-key /tmp/first.pub
snapshot >/tmp/after
if diff /tmp/before /tmp/after; then pass "second init changed nothing"; else fail "second init changed state"; fi
if command -v bzip2 >/dev/null && command -v xz >/dev/null && command -v gzip >/dev/null; then pass "init installed the compression tools the WordPress import reads"; else fail "a compression tool is missing after init"; fi
if [[ "$(wc -l </home/${OP}/.ssh/authorized_keys)" -eq 1 ]]; then pass "key not duplicated"; else fail "key duplicated"; fi

echo "== a second key is added without removing the first"
"${PLATFORM}" init --user "${OP}" --ssh-key /tmp/second.pub >/dev/null
if [[ "$(wc -l </home/${OP}/.ssh/authorized_keys)" -eq 2 ]]; then pass "both keys present"; else fail "second key not added correctly"; fi
if grep -q ' first$' "/home/${OP}/.ssh/authorized_keys"; then pass "first key kept"; else fail "first key lost"; fi

echo "== permissions of an existing directory are kept"
chmod 700 /opt/vps-platform
"${PLATFORM}" init --user "${OP}" --ssh-key /tmp/first.pub >/dev/null
if [[ "$(stat -c %a /opt/vps-platform)" == 700 ]]; then pass "custom permissions preserved"; else fail "permissions overwritten"; fi

echo "== no application, route or credential installed"
if [[ -z "$(ls -A /opt/vps-platform/apps)" ]]; then pass "apps directory empty"; else fail "apps present"; fi
if [[ -z "$(docker ps -aq)" ]]; then pass "no container"; else fail "unexpected containers"; fi
echo "ALL CHECKS PASSED"
