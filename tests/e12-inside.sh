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
st="$($H harden status)"
if grep -Eq 'permitrootlogin +(prohibit|without)-password' <<<"${st}"; then pass "root with a key only"; else fail "keep-root-key not applied"; fi
$H harden ssh --undo --apply

echo "== another file wins: the change is taken back"
printf 'PasswordAuthentication yes\n' >/etc/ssh/sshd_config.d/00-aaa.conf
out="$($H harden ssh --user ops --apply 2>&1 || true)"
if [[ "${out}" == *'taken back'* ]]; then pass "refused when not effective"; else fail "${out}"; fi
if [[ ! -e "${CONF}" ]]; then pass "our file removed again"; else fail "file left behind"; fi

echo "== a long sshd -T output does not stop the command (SIGPIPE under pipefail)"
rm -f /etc/ssh/sshd_config.d/00-aaa.conf
mkdir -p /tmp/bigsshd
cat >/tmp/bigsshd/sshd <<'F'
#!/usr/bin/env bash
for a in "$@"; do [[ "$a" == -T ]] && yes 'zzzz yyyy' | head -300000; done
exec /usr/sbin/sshd "$@"
F
chmod +x /tmp/bigsshd/sshd
set -o pipefail
out="$(PATH=/tmp/bigsshd:${PATH} $H harden ssh --user ops --apply 2>&1)" || fail "apply died silently: ${out}"
if [[ "${out}" == *'SSH hardened'* && -f "${CONF}" ]]; then pass "apply completes with a long sshd -T output"; else fail "${out}"; fi
out="$(PATH=/tmp/bigsshd:${PATH} $H harden status 2>&1)"
if [[ "${out}" == *'passwordauthentication no'* ]]; then pass "status reads it too"; else fail "${out}"; fi
$H harden ssh --undo --apply >/dev/null

echo "== sudo (US 7.4)"
useradd --create-home --shell /bin/bash dev
out="$($H harden sudo --user dev 2>&1)"
if [[ "${out}" == *'Dry run'* && ! -e /etc/sudoers.d/90-vps-platform-dev ]]; then pass "sudo dry run changes nothing"; else fail "${out}"; fi
$H harden sudo --user dev --apply >/dev/null
if [[ "$(stat -c %a /etc/sudoers.d/90-vps-platform-dev)" == 440 ]] && visudo -c >/dev/null 2>&1; then pass "sudoers file 0440 and valid"; else fail "bad sudoers file"; fi
if su dev -c 'sudo -n true' 2>/dev/null; then pass "dev can sudo without a password"; else fail "sudo does not work"; fi
out="$($H harden sudo --user dev --apply 2>&1)"
if [[ "${out}" == *'kept as is'* ]]; then pass "second run changes nothing"; else fail "${out}"; fi
out="$($H harden sudo --user 'a b' 2>&1 || true)"
if [[ "${out}" == *'not a valid'* ]]; then pass "bad name refused (no injection into sudoers)"; else fail "${out}"; fi
$H harden sudo --user dev --undo --apply >/dev/null
if [[ ! -e /etc/sudoers.d/90-vps-platform-dev ]] && ! su dev -c 'sudo -n true' 2>/dev/null; then pass "undo removes sudo"; else fail "sudo still there"; fi
out="$($H init --user newop --ssh-key /tmp/op.pub --sudo --dry-run 2>&1)"
if [[ "${out}" == *"Would give 'newop' passwordless sudo"* ]]; then pass "init --sudo --dry-run announces it"; else fail "${out}"; fi

echo "== fake tools for tailscale and the firewall"
mkdir -p /tmp/fakebin /tmp/state
cat >/tmp/fakebin/tailscale <<'F'
#!/usr/bin/env bash
case "$1" in
    ip) [[ -e /tmp/state/ts-up ]] && { echo 100.64.0.7; exit 0; } || exit 1 ;;
    up)
        for a in "$@"; do case "$a" in --auth-key=file:*) f="${a#--auth-key=file:}"; stat -c '%a' "$f" >/tmp/state/ts-keymode; cat "$f" >/tmp/state/ts-key; echo "$f" >/tmp/state/ts-keyfile ;; --hostname=*) echo "${a#--hostname=}" >/tmp/state/ts-host ;; esac; done
        [[ "$(cat /tmp/state/ts-key)" == goodkey ]] && touch /tmp/state/ts-up || exit 1 ;;
esac
F
cat >/tmp/fakebin/ufw <<'F'
#!/usr/bin/env bash
echo "$*" >>/tmp/state/ufw.log
if [[ "$1" == status ]]; then [[ -e /tmp/state/ufw-on ]] && echo "Status: active" || echo "Status: inactive"; fi
[[ "$*" == *"--force enable"* || "$*" == "--force enable" ]] && touch /tmp/state/ufw-on
exit 0
F
cat >/tmp/fakebin/fail2ban-client <<'F'
#!/usr/bin/env bash
exit 0
F
chmod +x /tmp/fakebin/*
export PATH="/tmp/fakebin:${PATH}"

echo "== tailscale (US 7.3)"
out="$($H harden tailscale --hostname 'Bad_Name' 2>&1 || true)"
if [[ "${out}" == *'not a valid host name'* ]]; then pass "bad host name refused"; else fail "${out}"; fi
out="$($H harden tailscale --hostname vps-one 2>&1)"
if [[ "${out}" == *'Dry run'* && ! -e /tmp/state/ts-up ]]; then pass "dry run changes nothing"; else fail "${out}"; fi
printf 'badkey\n' >/tmp/key
out="$($H harden tailscale --hostname vps-one --auth-key-file /tmp/key --apply 2>&1 || true)"
if [[ "${out}" == *'could not join'* ]]; then pass "a refused key is reported"; else fail "${out}"; fi
if [[ "${out}" != *badkey* ]]; then pass "the key is never printed"; else fail "key leaked"; fi
printf 'goodkey\n' >/tmp/key
out="$($H harden tailscale --hostname vps-one --auth-key-file /tmp/key --apply 2>&1)"
if [[ -e /tmp/state/ts-up && "$(cat /tmp/state/ts-host)" == vps-one ]]; then pass "joined with the chosen name"; else fail "${out}"; fi
if [[ "$(cat /tmp/state/ts-keymode)" == 600 ]]; then pass "key held in a 0600 file"; else fail "key file mode $(cat /tmp/state/ts-keymode)"; fi
if [[ ! -e "$(cat /tmp/state/ts-keyfile)" ]]; then pass "key file deleted after use"; else fail "key file left behind"; fi
if [[ "${out}" != *goodkey* ]]; then pass "the key is never printed"; else fail "key leaked"; fi
out="$($H harden tailscale --hostname vps-one 2>&1)"
if [[ "${out}" == *'kept as is'* ]]; then pass "already connected: kept"; else fail "${out}"; fi
rm -f /tmp/state/ts-up

echo "== firewall (US 7.2)"
out="$($H harden firewall 2>&1)"
if [[ "${out}" == *'Dry run'* && "${out}" == *'bypass UFW'* && ! -e /tmp/state/ufw.log ]]; then pass "plan and Docker reminder, nothing run"; else fail "${out}"; fi
out="$($H harden firewall --close-public-ssh --apply --confirm close-ssh 2>&1 || true)"
if [[ "${out}" == *'Tailscale is not connected'* && ! -e /tmp/state/ufw.log ]]; then pass "no Tailscale: closing SSH refused"; else fail "${out}"; fi
touch /tmp/state/ts-up
out="$($H harden firewall --close-public-ssh --apply 2>&1 || true)"
if [[ "${out}" == *'--confirm close-ssh'* && ! -e /tmp/state/ufw.log ]]; then pass "no typed confirmation: refused"; else fail "${out}"; fi
$H harden firewall --apply >/dev/null
if grep -qx 'allow 22/tcp' /tmp/state/ufw.log && grep -qx 'allow 443/tcp' /tmp/state/ufw.log; then pass "SSH, HTTP, HTTPS allowed"; else fail "$(cat /tmp/state/ufw.log)"; fi
allow_line="$(grep -n '^allow 22/tcp' /tmp/state/ufw.log | cut -d: -f1)"
enable_line="$(grep -n 'enable' /tmp/state/ufw.log | cut -d: -f1)"
if [[ "${allow_line}" -lt "${enable_line}" ]]; then pass "SSH allowed BEFORE the firewall is enabled"; else fail "wrong order"; fi
if grep -q '^enabled = true' /etc/fail2ban/jail.d/00-vps-platform.local && grep -q '100.64.0.0/10' /etc/fail2ban/jail.d/00-vps-platform.local; then pass "Fail2ban sshd jail, Tailscale never banned"; else fail "jail missing"; fi
rm -f /tmp/state/ufw.log
$H harden firewall --close-public-ssh --confirm close-ssh --apply >/dev/null
if grep -q '^allow in on tailscale0 to any port 22 proto tcp' /tmp/state/ufw.log && ! grep -qx 'allow 22/tcp' /tmp/state/ufw.log; then pass "SSH only on Tailscale"; else fail "$(cat /tmp/state/ufw.log)"; fi
if grep -q 'delete allow 22/tcp' /tmp/state/ufw.log; then pass "the public SSH rule is removed"; else fail "public rule kept"; fi
st="$($H harden status)"
if [[ "${st}" == *'Firewall: UFW active'* && "${st}" == *'Tailscale: connected'* ]]; then pass "status shows firewall and Tailscale"; else fail "${st}"; fi

echo "ALL CHECKS PASSED"
