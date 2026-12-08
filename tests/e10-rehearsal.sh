#!/usr/bin/env bash
# Rehearse `vps-platform monitor` in a disposable Ubuntu 24.04 container, with a
# fake Telegram API and fake HTTPS routes. Usage: tests/e10-rehearsal.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
docker run --rm -v "${ROOT}:/repo:ro" ubuntu:24.04 bash /repo/tests/e10-inside.sh
