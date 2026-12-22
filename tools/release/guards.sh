#!/bin/bash
# guards.sh RIG: the four bench guards (gates.md, "Bench guards") with RIG, the release commit's bin/rig, from the
# checkout this script is run in (a worktree at the same commit; the json data in bench/json/check/data/simd-json).
# tools/release/run/guards runs it on dude as one Ripsaw task.
# Each guard's lines, then one line each "guard NAME rc N", and "guards GREEN" or "guards RED: NAMES" last.
set -u
RIG=${1:?usage: guards.sh /path/to/bin/rig}
[ -x "$RIG" ] || { echo "guards: $RIG is not executable"; exit 2; }
export RIG PATH="$(dirname "$RIG"):$PATH" RIG_NO_CPUQ=1
echo "guards: $RIG ($("$RIG" --version)), $(git rev-parse --short=9 HEAD), $(hostname -s), load $(sysctl -n vm.loadavg)"
bad= n=0
for g in hash text json check; do
  echo "== $g $(date +%T)"
  if [ $g = check ]; then python3 bench/check/guard.py --rig "$RIG"; else python3 bench/$g/guard.py; fi
  rc=$?; n=$((n + 1)); echo "guard $g rc $rc"; [ $rc = 0 ] || bad="$bad $g"
done
echo "load at the end $(sysctl -n vm.loadavg)"
echo "guards run: $n"
[ -z "$bad" ] && { echo "guards GREEN"; exit 0; }
echo "guards RED:$bad"; exit 1
