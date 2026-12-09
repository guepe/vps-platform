#!/usr/bin/env bash
# Rehearse `vps-platform harden` in a disposable Ubuntu 24.04 container (sshd -T and -t
# work without a running daemon). Usage: tests/e12-rehearsal.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
docker run --rm -v "${ROOT}:/repo:ro" ubuntu:24.04 bash /repo/tests/e12-inside.sh
