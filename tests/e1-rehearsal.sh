#!/usr/bin/env bash
# Rehearse milestone 1 in a disposable privileged Ubuntu 24.04 container.
# This is not a substitute for a real VM: no systemd, no real SSH login.
# Usage: tests/e1-rehearsal.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
docker run --rm --privileged --cgroupns=private \
    -v "${ROOT}:/repo:ro" \
    ubuntu:24.04 bash /repo/tests/e1-inside.sh
