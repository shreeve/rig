#!/bin/bash
# mac-tests.sh: for each variant branch, build bin/rig and run the unit, runtime-* and concurrency-* areas at -w 4.
set -u
RG=$HOME/Data/Code/worktrees/rig/fix5-measure; O=notes:v1/r075/fix5/mac-tests; mkdir -p $O
export RIG_OUT_DIR=/private/tmp/claude-501/s/323570147689/scratchpad/fix5/rig-out
cd $RG
areas="unit $(ls test/rig | sed -n 's/\.rig\.test$//p' | grep -E '^(runtime|concurrency)-' | tr '\n' ' ')"
for b in fix5-measure fix5-measure-fix5 fix5-measure-half; do
  git checkout -q $b || exit 1
  echo "== $b $(git rev-parse --short=9 HEAD) $(date +%T) load $(uptime | sed 's/.*averages: //')"
  "$HOME/.local/bin/ripsaw" run -l rig:build -t 20m -- zig build > $O/$b.build.log 2>&1 || { echo "build FAIL"; tail -20 $O/$b.build.log; continue; }
  swarm test/rig.rip $areas -q -w 4 > $O/$b.swarm.log 2>&1; rc=$?
  echo "$b swarm rc=$rc died=$(ls .swarm/died 2>/dev/null | wc -l | tr -d ' ') done=$(ls .swarm/done 2>/dev/null | wc -l | tr -d ' ')"
  [ -s .swarm/errors.log ] && cp .swarm/errors.log $O/$b.errors.log
  cp -r .swarm/died $O/$b.died 2>/dev/null
done
