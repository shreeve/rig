#!/bin/zsh
# usage: runall.sh files...  (runs each with the projection build)
R=$HOME/Data/Code/worktrees/rig/ux075/bin/rig
export RIG_PROJECTION=1 RIG_SANITIZE=1 RIG_OUT_DIR=/private/tmp/claude-501/s/323570147689/scratchpad/ux/out
mkdir -p $RIG_OUT_DIR
for f in "$@"; do
  echo "=== $f"
  (cd ${f:h}; $R run ${f:t} 2>&1 | head -14); echo "[exit $pipestatus[1]]"
done
