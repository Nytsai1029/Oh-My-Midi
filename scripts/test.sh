#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/env.sh"
cd "$ROOT"
swift test "${SWIFT_FLAGS[@]}" --scratch-path .build/tests ${TEST_FLAGS[@]+"${TEST_FLAGS[@]}"} "$@"
