#!/bin/bash
# Lässt die Tests optimiert und parallel laufen. Das geht rund dreimal so schnell wie "swift test".
#   ./scripts/test.sh                 alle Tests
#   ./scripts/test.sh HueLinkTests    nur passende Tests
# Umgebungsvariablen:
#   TAKTLICHT_TEST_SCRATCH  anderer Bauordner (Standard .build-test)
#   TAKTLICHT_WORKERS       Tests gleichzeitig (Standard: halbe Kernzahl)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
case "${1:-}" in -h|--help) sed -n '2,7p' scripts/test.sh; exit 0 ;; esac

CORES="$(sysctl -n hw.ncpu)"
WORKERS="${TAKTLICHT_WORKERS:-$(( CORES > 3 ? CORES / 2 : 1 ))}"
ARGS=(-c release -Xswiftc -enable-testing --scratch-path "${TAKTLICHT_TEST_SCRATCH:-.build-test}"
      --disable-swift-testing --parallel --num-workers "$WORKERS")
[ -z "${1:-}" ] || ARGS+=(--filter "$1")
exec swift test "${ARGS[@]}"
