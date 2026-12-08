#!/usr/bin/env bash
# Install VPS Platform on a server, from the public repository:
#   curl -fsSL https://raw.githubusercontent.com/guepe/vps-platform/main/install.sh | sudo bash
# It only downloads the platform and links the command; it does not touch Docker,
# users or SSH keys. Next step: sudo vps-platform init --user NAME --ssh-key KEY
#
# Environment (all optional):
#   VPS_PLATFORM_REF   branch or tag to install (default: main)
#   VPS_PLATFORM_URL   tarball URL, to override the GitHub one (used by the tests)
#   VPS_PLATFORM_SRC   where the platform is installed (default: /usr/local/lib/vps-platform)
#   VPS_PLATFORM_BIN   where the command is linked (default: /usr/local/bin/vps-platform)
# Running it again upgrades in place: the new copy replaces the old one only
# after it was downloaded and checked, so a failed download changes nothing.
set -euo pipefail

main() {
    local ref="${VPS_PLATFORM_REF:-main}"
    local url="${VPS_PLATFORM_URL:-https://github.com/guepe/vps-platform/archive/${ref}.tar.gz}"
    local src="${VPS_PLATFORM_SRC:-/usr/local/lib/vps-platform}"
    local bin="${VPS_PLATFORM_BIN:-/usr/local/bin/vps-platform}"
    local tmp new

    [[ "$(id -u)" -eq 0 ]] || { echo "Error: run this as root (sudo)." >&2; exit 1; }
    [[ "${ref}" =~ ^[A-Za-z0-9._/-]+$ ]] || { echo "Error: invalid VPS_PLATFORM_REF '${ref}'." >&2; exit 1; }
    for tool in curl tar; do
        command -v "${tool}" >/dev/null || { echo "Error: '${tool}' is required." >&2; exit 1; }
    done

    tmp="$(mktemp -d)"
    # Expanded now: the variable is local to main and gone when the trap fires.
    # shellcheck disable=SC2064
    trap "rm -rf '${tmp}'" EXIT
    echo "Downloading VPS Platform (${ref})..."
    curl -fsSL --retry 3 -o "${tmp}/platform.tar.gz" "${url}"
    mkdir "${tmp}/x"
    tar -xzf "${tmp}/platform.tar.gz" -C "${tmp}/x" --strip-components=1
    [[ -x "${tmp}/x/bin/vps-platform" && -d "${tmp}/x/lib" ]] || { echo "Error: the download is not a VPS Platform release." >&2; exit 1; }
    "${tmp}/x/bin/vps-platform" help >/dev/null 2>&1 || { echo "Error: the downloaded platform does not run." >&2; exit 1; }
    printf '%s %s\n' "${ref}" "$(date -u +%FT%TZ)" >"${tmp}/x/.installed"

    # Swap in the new copy: the old one is kept until the new one is in place.
    new="${src}.new"
    rm -rf "${new}"
    mkdir -p "$(dirname "${src}")"
    mv "${tmp}/x" "${new}"
    chmod -R go-w "${new}"
    chmod 755 "${new}"
    if [[ -e "${src}" ]]; then rm -rf "${src}.old"; mv "${src}" "${src}.old"; fi
    mv "${new}" "${src}"
    rm -rf "${src}.old"

    mkdir -p "$(dirname "${bin}")"
    ln -sfn "${src}/bin/vps-platform" "${bin}"
    echo "Installed in ${src}, command: ${bin}"
    echo "Next: sudo vps-platform init --user NAME --ssh-key 'ssh-ed25519 AAAA...'"
}

main "$@"
