#!/bin/bash
# usage: runone.sh FILE  -> writes FILE.out with check / debug-sanitize / release results
f="$1"; R=$HOME/Data/Code/worktrees/rig/scout075/bin/rig
export RIG_OUT_DIR=$(mktemp -d /private/tmp/claude-501/s/323570147689/scratchpad/s075/out.XXXXXX)
{
echo "== CHECK"; $R check "$f" 2>&1; echo "exit=$?"
if $R check "$f" >/dev/null 2>&1; then
  echo "== DEBUG+SAN"; RIG_SANITIZE=1 $R run "$f" 2>&1 | head -20; echo "exit=${PIPESTATUS[0]}"
  echo "== RELEASE"; $R run --release "$f" 2>&1 | head -20; echo "exit=${PIPESTATUS[0]}"
fi
} > "$f.out" 2>&1
rm -rf "$RIG_OUT_DIR"
