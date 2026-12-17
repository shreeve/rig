#!/bin/zsh
# run2.sh RIG SHAPE MAXDEPTH [GEN]: rig check time per depth, stops past 3 s; also LAMBDA/SYNTHQUIET counts with the probe binary
RIG=$1; S=$2; MAX=$3; G=${4:-gen2.py}; D=/private/tmp/claude-501/s/323570147689/scratchpad/sites
P=$D/p; PROBE=$HOME/Data/Code/worktrees/rig/closures-probe/bin/rig
export RIG_OUT_DIR=/private/tmp/claude-501/s/323570147689/scratchpad/out3
for d in $(seq 1 $MAX); do
  $D/$G $S $d $P/$S-$d
  s=$(perl -MTime::HiRes=time -e 'print time')
  out=$(timeout 20 $RIG check $P/$S-$d/main.rig 2>&1); rc=$?
  e=$(perl -MTime::HiRes=time -e 'print time')
  t=$(perl -e "printf '%.3f', $e-$s")
  cnt=""
  if perl -e "exit($t < 1.0 ? 0 : 1)"; then
    pr=$(RIG_LAMBDA_PROBE=1 timeout 20 $PROBE check $P/$S-$d/main.rig 2>&1)
    cnt="L=$(echo $pr | grep -c '^LAMBDA') SQ=$(echo $pr | grep -c '^SYNTHQUIET')"
  fi
  echo "$S d=$d rc=$rc t=$t $cnt $(echo $out | grep -v '^LAMBDA\|^SYNTHQUIET' | head -c 160 | tr '\n' ' ')"
  perl -e "exit($t > 3 ? 1 : 0)" || break
done
