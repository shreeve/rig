#!/bin/bash
# kit.sh MODE PART R0 R1 [PROJS] [TAG]: one timed part on pup, run inside `ripsaw run --solo` (MODE c1: --on 6; MODE mc: --on timing,
# P-cores 0,1,3,6). Rounds R0..R1 (round 0 is the overall warm-up, unscored); each round runs every project at the
# mode's checker counts with the arms shuffled. Compacts memory first (drop_caches too if order-9 blocks stay under
# 256), records order-9 free blocks and the CPU mask at start and end, and in mc mode samples every thread's allowed
# CPU list in one unscored check run per round. Lines go to $W/runs/runs-MODE (append).
set -u
MODE=$1 PART=$2 R0=$3 R1=$4
W=/zfs/worktrees/fix5-measure; B=$W/bin; O=$W/runs; mkdir -p $O; RUNS=$O/runs-$MODE; T=$O/tmp-$MODE; mkdir -p $T
ARMS=(B A 4 5 H)
declare -A BIN=([B]=$B/trig-base [A]=$B/trig-base-aa [4]=$B/trig-fix4 [5]=$B/trig-fix5 [H]=$B/trig-half)
C=/zfs/trig-pup/corpus
declare -A DIR=([Compiler]=$C/typescript-benchmarking/cases/solutions/Compiler [date-fns]=$C/date-fns/pkgs/core [supabase-studio]=$C/supabase-studio/apps/studio [mikro-orm]=$C/mikro-orm/tests)
PROJS=${5:-"Compiler date-fns supabase-studio mikro-orm"}; RUNS=$O/runs-$MODE${6:+-$6}
if [ $MODE = c1 ]; then CS="1"; WANT=6; else CS="4 8"; WANT=0,1,3,6; fi
o9() { awk '$4 == "Normal" || $4 == "DMA32" || $4 == "DMA" { s += $(NF-1) } END { print s }' /proc/buddyinfo; }
mask() { taskset -cp $1 2>/dev/null | sed 's/.*: //'; }
m=$(mask $$)
log() { echo "$*" >> $RUNS; }
log "# part $PART mode=$MODE rounds=$R0-$R1 start $(date +%T) mask=$m want=$WANT RIPSAW_JOB=${RIPSAW_JOB:-none} load=$(cut -d' ' -f1-3 /proc/loadavg)"
[ "$m" = "$WANT" ] || { log "# part $PART ABORT: mask $m is not $WANT"; exit 3; }
before=$(o9); sync; echo 1 | sudo -n tee /proc/sys/vm/compact_memory > /dev/null; sleep 1; after=$(o9); drop=no
if [ "$after" -lt 256 ]; then echo 3 | sudo -n tee /proc/sys/vm/drop_caches > /dev/null; echo 1 | sudo -n tee /proc/sys/vm/compact_memory > /dev/null; sleep 1; after=$(o9); drop=yes; fi
frag=ok; [ "$after" -lt 256 ] && frag=fragmented
log "# part $PART o9 before=$before after=$after drop=$drop frag=$frag"
run() { # run ARM PROJ C ROUND TAG
  local a=$1 proj=$2 c=$3 r=$4 tag=$5 d=${DIR[$2]} cfg=tsconfig.json fl
  [ -f $d/tsconfig.trig.json ] && cfg=tsconfig.trig.json
  if [ $c = 1 ]; then fl=--singleThreaded; else fl="--checkers $c"; fi
  local t0=$EPOCHREALTIME
  (cd -P $d && env -u TRIG_PREBUILT_LIBS /usr/bin/time -f "%e %U %S %M %F %R" -o $T/time ${BIN[$a]} -p $cfg --noEmit $fl > $T/out 2>&1); local rc=$?
  local t1=$EPOCHREALTIME
  echo "$proj c$c $a $tag$r rc=$rc $(tail -1 $T/time) wall_ms=$(echo "($t1 - $t0) * 1000" | bc) md5=$(md5sum < $T/out | cut -c1-8) p$PART" >> $RUNS
}
check() { # mc: one unscored run with every thread's allowed CPU list sampled until it exits
  local a=$1 r=$2 c=$3 d=${DIR[Compiler]} cfg=tsconfig.json
  [ -f $d/tsconfig.trig.json ] && cfg=tsconfig.trig.json
  (cd -P $d && exec ${BIN[$a]} -p $cfg --noEmit --checkers $c > /dev/null 2>&1) & local pid=$!
  local maxt=0 lists=""
  while kill -0 $pid 2>/dev/null; do
    local n=0
    for s in /proc/$pid/task/*/status; do
      l=$(awk '/^Cpus_allowed_list/ { print $2 }' $s 2>/dev/null) || continue; [ -n "$l" ] || continue; n=$((n+1))
      case " $lists " in *" $l "*) ;; *) lists="$lists $l" ;; esac
    done
    [ $n -gt $maxt ] && maxt=$n
  done
  wait $pid
  echo "# check r$r c$c arm=$a threads_max=$maxt allowed=[${lists# }] on $(nproc) cpus" >> $RUNS
}
for r in $(seq $R0 $R1); do
  if [ $r = $R0 ] && [ $r != 0 ]; then  # a part's warm-up after the caches were compacted or dropped: unscored
    for proj in $PROJS; do for c in $CS; do for a in "${ARMS[@]}"; do [ $proj = Compiler ] || [ $a = B ] || continue; run $a $proj $c $r w; done; done; done
  fi
  for proj in $PROJS; do
    for c in $CS; do
      for a in $(printf '%s\n' "${ARMS[@]}" | shuf); do run $a $proj $c $r r; done
    done
  done
  if [ $MODE = mc ]; then for c in $CS; do check ${ARMS[$((RANDOM % 5))]} $r $c; done; fi
done
log "# part $PART end $(date +%T) o9=$(o9) mask=$(mask $$) load=$(cut -d' ' -f1-3 /proc/loadavg)"
