#!/usr/bin/env bash
# Rehearse `vps-platform update` in a disposable Ubuntu 24.04 container: a stub Docker answers
# `pull`, the fixture plugin says what is behind, a local Restic repository takes the backups.
# Usage: tests/e11-rehearsal.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
docker run --rm -v "${ROOT}:/repo:ro" ubuntu:24.04 bash /repo/tests/e11-inside.sh
