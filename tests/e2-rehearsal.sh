#!/usr/bin/env bash
# Rehearse the settings, port rule and plugin contract in a disposable Ubuntu
# 24.04 container. Usage: tests/e2-rehearsal.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
docker run --rm -v "${ROOT}:/repo:ro" ubuntu:24.04 bash /repo/tests/e2-inside.sh
