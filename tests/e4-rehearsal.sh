#!/usr/bin/env bash
# Rehearse Caddy on demand in a disposable Ubuntu 24.04 container. Docker
# commands that start or stop Caddy are recorded by a stub; the real Docker
# CLI still validates the Compose file. Usage: tests/e4-rehearsal.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
docker run --rm -v "${ROOT}:/repo:ro" ubuntu:24.04 bash /repo/tests/e4-inside.sh
