#!/bin/bash
# guards.sh RIG: the four bench guards (gates.md, "Bench guards") with RIG, the release commit's bin/rig, from the
# checkout this script is run in (a worktree at the same commit; the json data in bench/json/check/data/simd-json).
# tools/release/run/guards runs it on dude as one Ripsaw task.
# Each guard's lines, then one line each "guard NAME rc N", and "guards GREEN" or "guards RED: NAMES" last.
# The check guard times the passes only on a quiet machine: it waits 15 minutes for one. It is green only when it says
# that every pass was measured and compared, whatever its exit status; else the last line says why not, too.
set -u
RIG=${1:?usage: guards.sh /path/to/bin/rig}
[ -x "$RIG" ] || { echo "guards: $RIG is not executable"; exit 2; }
export RIG PATH="$(dirname "$RIG"):$PATH" RIG_NO_CPUQ=1
echo "guards: $RIG ($("$RIG" --version)), $(git rev-parse --short=9 HEAD), $(hostname -s), load $(sysctl -n vm.loadavg)"
log=$(mktemp); trap 'rm -f -- "$log"' EXIT
bad= n=0 why=
for g in hash text json check; do
  echo "== $g $(date +%T)"
  if [ $g = check ]; then python3 bench/check/guard.py --rig "$RIG" --wait 15; else python3 bench/$g/guard.py; fi | tee "$log"
  rc=${PIPESTATUS[0]}
  if [ $g = check ] && ! grep -qE '^passes: all [1-9][0-9]* measured and compared$' "$log"; then
    [ $rc != 0 ] || rc=1
    why="; $(grep -m1 '^passes: NOT' "$log" || echo "passes: not said to be measured and compared")"
  fi
  n=$((n + 1)); echo "guard $g rc $rc"; [ $rc = 0 ] || bad="$bad $g"
done
echo "load at the end $(sysctl -n vm.loadavg)"
echo "guards run: $n"
[ -z "$bad" ] && { echo "guards GREEN"; exit 0; }
echo "guards RED:$bad$why"; exit 1
