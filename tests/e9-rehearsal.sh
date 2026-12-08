#!/usr/bin/env bash
# Rehearse `vps-platform restore` (rebuild applications from the repository) in a
# disposable Ubuntu 24.04 container with a local Restic repository.
# Usage: tests/e9-rehearsal.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
docker run --rm -v "${ROOT}:/repo:ro" ubuntu:24.04 bash /repo/tests/e9-inside.sh
