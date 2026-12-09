#!/usr/bin/env bash
# Runs inside the disposable container started by e12-rehearsal.sh.
set -euo pipefail

pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*" >&2; exit 1; }
H=/repo/bin/vps-platform
CONF=/etc/ssh/sshd_config.d/00-vps-platform.conf

apt-get update -qq
apt-get install -y -qq openssh-server openssh-client sudo >/dev/null
ssh-keygen -A >/dev/null
ssh-keygen -q -t ed25519 -N '' -C op -f /tmp/op
# like a cloud image: its own file allows passwords
printf 'PasswordAuthentication yes\n' >/etc/ssh/sshd_config.d/50-cloud-init.conf
useradd --create-home --shell /bin/bash ops

echo "== refuses when it could lock the operator out"
out="$($H harden ssh --user ops 2>&1 || true)"
if [[ "${out}" == *'no valid authorized SSH key'* ]]; then pass "no key: refused"; else fail "no key accepted: ${out}"; fi
install -d -m 700 -o ops -g ops /home/ops/.ssh
echo "not a key" >/home/ops/.ssh/authorized_keys
out="$($H harden ssh --user ops 2>&1 || true)"
if [[ "${out}" == *'no valid authorized SSH key'* ]]; then pass "garbage in authorized_keys: refused"; else fail "garbage accepted: ${out}"; fi
cat /tmp/op.pub >/home/ops/.ssh/authorized_keys
chown ops:ops /home/ops/.ssh/authorized_keys
out="$($H harden ssh --user ops 2>&1 || true)"
if [[ "${out}" == *'cannot use sudo'* ]]; then pass "no sudo: root login stays (refused)"; else fail "no sudo accepted: ${out}"; fi
out="$($H harden ssh --user root 2>&1 || true)"
if [[ "${out}" == *'cannot be root'* ]]; then pass "root as operator refused"; else fail "root accepted"; fi
out="$($H harden ssh --user ghost 2>&1 || true)"
if [[ "${out}" == *'does not exist'* ]]; then pass "unknown account refused"; else fail "ghost accepted"; fi

echo "== dry run changes nothing"
usermod -aG sudo ops
out="$($H harden ssh --user ops 2>&1)"
if [[ "${out}" == *'Dry run: nothing was changed'* ]]; then pass "plan shown"; else fail "no plan: ${out}"; fi
if [[ ! -e "${CONF}" ]]; then pass "no file written"; else fail "dry run wrote a file"; fi
if [[ "$($H harden status | grep passwordauthentication)" == *yes ]]; then pass "passwords still allowed"; else fail "status wrong"; fi

echo "== apply"
$H harden ssh --user ops --apply
if [[ -f "${CONF}" ]]; then pass "file written"; else fail "no file"; fi
sshd -t && pass "configuration valid"
st="$($H harden status)"
if [[ "${st}" == *'passwordauthentication no'* ]]; then pass "passwords off (wins over the cloud file)"; else fail "${st}"; fi
if [[ "${st}" == *'permitrootlogin        no'* ]]; then pass "root login off"; else fail "${st}"; fi
out="$($H harden ssh --user ops --apply 2>&1)"
if [[ "${out}" == *'kept as is'* ]]; then pass "second run changes nothing"; else fail "${out}"; fi

echo "== undo"
out="$($H harden ssh --undo 2>&1)"
if [[ "${out}" == *'Dry run'* && -f "${CONF}" ]]; then pass "undo dry run keeps the file"; else fail "${out}"; fi
$H harden ssh --undo --apply
if [[ ! -e "${CONF}" ]]; then pass "file removed"; else fail "file still there"; fi
if [[ "$($H harden status | grep passwordauthentication)" == *yes ]]; then pass "back to the defaults"; else fail "not restored"; fi

echo "== --keep-root-key"
$H harden ssh --user ops --keep-root-key --apply
if $H harden status | grep -Eq 'permitrootlogin +(prohibit|without)-password'; then pass "root with a key only"; else fail "keep-root-key not applied"; fi
$H harden ssh --undo --apply

echo "== another file wins: the change is taken back"
printf 'PasswordAuthentication yes\n' >/etc/ssh/sshd_config.d/00-aaa.conf
out="$($H harden ssh --user ops --apply 2>&1 || true)"
if [[ "${out}" == *'taken back'* ]]; then pass "refused when not effective"; else fail "${out}"; fi
if [[ ! -e "${CONF}" ]]; then pass "our file removed again"; else fail "file left behind"; fi

echo "ALL CHECKS PASSED"
