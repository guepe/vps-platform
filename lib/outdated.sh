#!/usr/bin/env bash
# Shared by the plugins: which running containers use an image older than the one now on this
# server under the same reference. Used by `vps-platform update` after the images were pulled.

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
