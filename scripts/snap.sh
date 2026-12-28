#!/bin/bash
# Renders several snapshots at once: scripts/snap.sh OUT_DIR "name|snapshot args" ...
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$1"; shift
mkdir -p "$OUT"
running=0
for job in "$@"; do
  name="${job%%|*}"; args="${job#*|}"
  # shellcheck disable=SC2086
  .build/debug/OhMyMidi snapshot $args --out "$OUT/$name.png" 2>&1 | grep -vE "^$" &
  running=$((running + 1))
  if (( running % 4 == 0 )); then wait; fi
done
wait
