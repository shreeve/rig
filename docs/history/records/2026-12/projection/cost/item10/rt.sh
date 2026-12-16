#!/bin/bash
# rt.sh: Trig release built by rig-cut5 rule on and off, then 5 alternating date-fns checks on P-core 6 (instructions, task-clock), stdout compared.
D=/tmp/proj-cost; if [ "$1" = build ]; then cd $D/emit || exit 1
for f in ${2:-1 0}; do
  rm -rf $D/tb$f; RIG_PROJECTION=$f RIG_OUT_DIR=$D/tb$f/out RIG_NO_CPUQ=1 $D/rig-${BIN:-na} build --release --units=1 -o $D/trig$f src/main.rig > $D/tb$f.log 2>&1 || { echo "build $f failed"; tail -5 $D/tb$f.log; exit 1; }
done; exit 0; fi
cd /zfs/trig-pup/corpus/typescript-benchmarking/cases/solutions/Compiler || exit 1; cfg=tsconfig.json; [ -f tsconfig.trig.json ] && cfg=tsconfig.trig.json
: > $D/rt.rows
for r in 0 1 2 3 4 5; do for f in 1 0; do
  taskset -c 6 perf stat -x, -e cpu_core/instructions/u,task-clock -o $D/rt.stat $D/trig$f --singleThreaded -p $cfg --noEmit > $D/rt$f.out 2>&1
  [ $r = 0 ] && continue
  echo "$f $(awk -F, '/instructions/{i=$1} /task-clock/{c=$1} END{print i, c}' $D/rt.stat)" >> $D/rt.rows
done; done
cmp -s $D/rt1.out $D/rt0.out && echo "stdout SAME" || echo "stdout DIFFERS"
python3 -I - $D/rt.rows <<'PY'
import sys, statistics as s
rows=[l.split() for l in open(sys.argv[1])]
for f in "01":
  i=[int(r[1]) for r in rows if r[0]==f]; c=[float(r[2]) for r in rows if r[0]==f]
  print(f"rule {'on' if f=='1' else 'off'}: instr median {s.median(i)/1e9:.4f}G (min {min(i)/1e9:.4f}G), task-clock median {s.median(c):.0f} ms")
PY
