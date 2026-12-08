#!/usr/bin/env bash
# Shared by the plugins: which running containers use an image older than the one now on this
# server under the same reference. Used by `vps-platform update` after the images were pulled.

# pull_missing_images REF...: download the images that are not on this server yet, saying so (the
# Compose progress lines are off, and a first download can take minutes). Needs log and die.
pull_missing_images() {
    local ref
    for ref in "$@"; do
        [[ -n "${ref}" ]] || continue
        if docker image inspect "${ref}" >/dev/null 2>&1 </dev/null; then continue; fi
        log "downloading ${ref} (the first time this can take a few minutes)..."
        docker pull -q "${ref}" >/dev/null 2>&1 </dev/null || die "could not download ${ref}: check the name and the connection."
    done
}

# outdated_images PROJECT_PREFIX: lines "REFERENCE RUNNING_IMAGE_ID LOCAL_IMAGE_ID", one per
# reference whose running containers (Compose projects whose name starts with the prefix) are behind.
outdated_images() {
    local prefix="$1" cid project ref running tag
    for cid in $(docker ps -q --filter label=com.docker.compose.project </dev/null); do
        project="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "${cid}" </dev/null)"
        [[ "${project}" == "${prefix}"* ]] || continue
        ref="$(docker inspect -f '{{.Config.Image}}' "${cid}" </dev/null)"
        running="$(docker inspect -f '{{.Image}}' "${cid}" </dev/null)"
        tag="$(docker image inspect "${ref}" --format '{{.Id}}' 2>/dev/null </dev/null || true)"
        # An if, not "[[ ]] && printf": a false condition must not make the loop, and under pipefail the
        # whole plugin, end with a failure and no output.
        if [[ -n "${tag}" && "${running}" != "${tag}" ]]; then printf '%s %s %s\n' "${ref}" "${running}" "${tag}"; fi
    done | sort -u
    return 0
}
