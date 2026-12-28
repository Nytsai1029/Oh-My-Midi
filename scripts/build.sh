#!/bin/bash
# Debug build by default; pass "release" for an optimised one.
set -euo pipefail
source "$(dirname "$0")/env.sh"
cd "$ROOT"
swift build "${SWIFT_FLAGS[@]}" -c "${1:-debug}" 2>&1 | grep -E "error:|warning: (var|unused|imm|init|will|un)|Build complete" | cut -c1-260 | sort -u
