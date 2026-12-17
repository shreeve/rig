#!/bin/zsh
# run.sh RIG SHAPE MAXDEPTH: rig check time per depth, stops past 3 s
RIG=$1; S=$2; MAX=$3; P=/private/tmp/claude-501/s/323570147689/scratchpad/p
export RIG_OUT_DIR=/private/tmp/claude-501/s/323570147689/scratchpad/out
for d in $(seq 1 $MAX); do
  ./gen.py $S $d $P/$S-$d
  s=$(perl -MTime::HiRes=time -e 'print time')
  out=$(timeout 20 $RIG check $P/$S-$d/main.rig 2>&1); rc=$?
  e=$(perl -MTime::HiRes=time -e 'print time')
  t=$(perl -e "printf '%.3f', $e-$s")
  echo "$S d=$d rc=$rc t=$t $(echo $out | head -c 150 | tr '\n' ' ')"
  perl -e "exit($t > 3 ? 1 : 0)" || break
done
