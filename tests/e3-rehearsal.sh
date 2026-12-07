#!/usr/bin/env bash
# Rehearse the backup coordination in a disposable Ubuntu 24.04 container,
# with a local Restic repository (no S3). Usage: tests/e3-rehearsal.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
docker run --rm -v "${ROOT}:/repo:ro" ubuntu:24.04 bash /repo/tests/e3-inside.sh
