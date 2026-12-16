#!/bin/bash
# wait-builds.sh MAXMIN: poll pup until the four rigs are built (or a failure), at most MAXMIN minutes.
end=$(( $(date +%s) + ${1:-40} * 60 ))
while [ $(date +%s) -lt $end ]; do
  s=$(ssh pup 'cat /zfs/worktrees/fix5-measure/logs/build-all.out 2>/dev/null')
  n=$(printf '%s\n' "$s" | grep -c ' rig .*rc=')
  if printf '%s\n' "$s" | grep -q "${2:-all done}\|rc=[1-9]"; then break; fi
  [ "${2:-}" = rigs ] && [ $n -ge 4 ] && break
  sleep 30
done
printf '%s\n' "$s"
