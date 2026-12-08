#!/usr/bin/env bash
# Rehearse install.sh in a disposable Ubuntu 24.04 container, from a local
# tarball instead of GitHub. Usage: tests/e8-install.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
docker run --rm -v "${ROOT}:/repo:ro" ubuntu:24.04 bash /repo/tests/e8-inside.sh
