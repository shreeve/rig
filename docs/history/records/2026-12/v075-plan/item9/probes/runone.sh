#!/bin/bash
# runone.sh RIG FILE: FILE.out gets `rig check` (timed), then `RIG_SANITIZE=1 rig run`
# and `rig run --release` when it checks. Run through Ripsaw:
#   ripsaw run -l rig:probe -t 10m -- ./runone.sh RIG FILE
R=$1; f=$2
export RIG_OUT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/item9-probe.XXXXXX")
{
echo "== CHECK"; s=$(date +%s.%N); $R check "$f" 2>&1; c=$?; echo "exit=$c ($(echo "$(date +%s.%N) - $s" | bc) s)"
if [ $c = 0 ]; then
  echo "== DEBUG+SAN"; RIG_SANITIZE=1 $R run "$f" 2>&1 | head -20; echo "exit=${PIPESTATUS[0]}"
  echo "== RELEASE"; $R run --release "$f" 2>&1 | head -20; echo "exit=${PIPESTATUS[0]}"
fi
} > "$f.out" 2>&1
rm -rf "$RIG_OUT_DIR"
