#!/bin/bash
# proj.sh BASE_SHA HEAD_SHA [full|dry]: the projection gates (gates.md, "The projection gates") on burst.
# Run ON burst, outside Ripsaw, from the folder it was copied to with its helpers (cmp.py emitted.py ex.py runcmp.py projsum.py):
#   ssh burst bash ~/cpuq/worktrees/rg-proj-HEAD10/bin/proj.sh BASE HEAD full
# BASE is the last release's commit, HEAD the release commit. It clones Rig once into
# ~/cpuq/worktrees/rg-proj-HEAD10/{base,head}, builds both (rig:build, -j8), then runs, each through Ripsaw:
# Corpus (tools/proj-corpus), Traps, Join shapes, Examples and bench, Verify, zig.py, run.py. "dry" runs the
# same steps on small slices (corpus -k 3, verify every 1000th row, zig.py and run.py on what 3 slices accepted).
# Rule off (the projection off, in self-check builds) is not here: ruleoff.sh.
# Last line: "proj GREEN" or "proj RED: <gates>". Exit 0 GREEN, 1 RED, 2 setup.
set -u
BS=${1:?base sha}; HS=${2:?head sha}; MODE=${3:-full}
[[ $BS =~ ^[0-9a-f]{40}$ && $HS =~ ^[0-9a-f]{40}$ ]] || { echo "proj.sh: give full shas"; exit 2; }
case $MODE in
  full|dry) ;;
  rule-off) echo "proj.sh: rule-off is not run here, and a plain build has no off mode: ruleoff.sh runs it"; exit 2 ;;
  *) echo "proj.sh: no mode '$MODE': full or dry"; exit 2 ;;
esac
[ "${RIPSAW_ACTIVE:-}" != 1 ] || { echo "proj.sh: run outside Ripsaw"; exit 2; }
export PATH=$HOME/.bun/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin
export NEXUS=$HOME/src/nexus/bin/nexus TMPDIR=$HOME/cpuq-spill/t RIG_NO_CPUQ=1
mkdir -p "$TMPDIR"
HERE=$(cd "$(dirname "$0")" && pwd)
D=$(dirname "$HERE"); O=$D/out; mkdir -p "$O"
CORPUS_GZ=$HOME/rig-cache/projection-corpus-v0.7.4.jsonl.gz
MAX=${RIG_PROJ_MAX:-$(nproc)} # live tasks a run; the CPUs and the memory decide, unless RIG_PROJ_MAX says less
R="ripsaw run --max-job $MAX --memory-max 2G"
step() { echo "== $1 $(date +%T)"; }

# A shim so tools/proj-corpus's own `ripsaw run` gets the same caps.
mkdir -p "$HERE/shim"
cat > "$HERE/shim/ripsaw" <<EOF
#!/bin/sh
if [ "\$1" = run ]; then shift; exec $HOME/.local/bin/ripsaw run --max-job $MAX --memory-max 2G "\$@"; fi
exec $HOME/.local/bin/ripsaw "\$@"
EOF
chmod +x "$HERE/shim/ripsaw"

step setup
if [ ! -d "$D/repo" ]; then git clone -q git@github.com:shreeve/rig.git "$D/repo" || exit 2; fi
git -C "$D/repo" fetch -q origin || exit 2
for a in base head; do
  s=$BS; [ $a = head ] && s=$HS
  [ -d "$D/$a" ] || git -C "$D/repo" worktree add -q --detach "$D/$a" "$s" || exit 2
  [ "$(git -C "$D/$a" rev-parse HEAD)" = "$s" ] || { echo "proj.sh: $D/$a is not at $s"; exit 2; }
done
step build
# PLAIN, in a release, is a checkout of HEAD_SHA whose plain Rig is built (trig-unit's). With its Zig cache this build
# compiles nothing: Zig gives back the same file, if its contents, how it is built, and Zig's version are the same.
for a in base head; do
  ( if [ $a = head ] && [ -n "${PLAIN:-}" ]; then export ZIG_LOCAL_CACHE_DIR=$PLAIN/.zig-cache; fi
    [ -x "$D/$a/bin/rig" ] || ripsaw run -l rig:build -t 40m --memory-max 8G --memory-need 4G -- bash -c "cd $D/$a && zig build -j8 -Dnexus=$NEXUS > build.log 2>&1" </dev/null || { tail -20 "$D/$a/build.log"; exit 1; } ) &
done
wait
B=$D/base/bin/rig; H=$D/head/bin/rig
for b in "$B" "$H"; do [ -x "$b" ] || { echo "proj.sh: no $b"; exit 2; }; echo "$b: $($b --version), sha256 $(sha256sum <"$b" | cut -d' ' -f1)"; done
if [ -n "${PLAIN:-}" ] && [ "$(sha256sum <"$PLAIN/bin/rig")" != "$(sha256sum <"$H")" ]; then echo "proj.sh: $H is not the file $PLAIN/bin/rig is"; exit 2; fi
T=$D/head/docs/history/records/2026-12/projection/tools
AL=$O/corpus/corpus/all.jsonl; HR=$O/corpus/head.res
cd "$D/head"

if [ "$MODE" = dry ]; then CK="-k 3"; EVERY=1000; VN=2; ZN=4; RN=4; else CK=; EVERY=10; VN=100; ZN=600; RN=600; fi

step corpus
PATH=$HERE/shim:$PATH tools/proj-corpus --corpus "$CORPUS_GZ" -n 1000 $CK -t 10m "$O/corpus" "$B" "$H" > "$O/corpus.log" 2>&1
echo "exit $?" >> "$O/corpus.log"

# Traps, shapes and the examples are small: they run whole in both modes, side by side.
step "traps shapes examples"
( mkdir -p "$O/traps"
  for t in traps traps-m1; do
    for a in base head; do
      b=$B; [ $a = head ] && b=$H
      $R -l rig:proj -n 8 -t 10m -- python3 "$T/chk.py" "$T/$t.jsonl" "$O/traps/$t.$a" "$b" </dev/null >> "$O/traps/run.log" 2>&1
      cat "$O/traps/$t.$a".[0-9]* > "$O/traps/$t.$a.res"
    done
    { echo "### $t $(wc -l < "$T/$t.jsonl") rows"; python3 "$HERE/cmp.py" "$T/$t.jsonl" "$O/traps/$t.base.res" "$O/traps/$t.head.res"
      for a in base head; do echo "-- judge $a"; python3 "$T/judge.py" "$T/$t.jsonl" "$O/traps/$t.$a.res" --proj --corrections "$T/corrections.json" --share 0.99 2>&1; done
    } > "$O/traps/$t.report" 2>&1
  done ) &
( rm -rf "$O/shapes"; mkdir -p "$O/shapes"
  ripsaw run -l rig:census -n 32 -t 30m --memory-max 1G -- python3 tools/join-shapes --run "$O/shapes" "$B" "$H" </dev/null > "$O/shapes.log" 2>&1
  python3 tools/join-shapes --join "$O/shapes" >> "$O/shapes.log" 2>&1; echo "exit $?" >> "$O/shapes.log" ) &
( ripsaw run -l rig:proj -t 30m --memory-max 4G -- python3 "$HERE/ex.py" "$D/head" "$O/ex.log" "$B" "$H" named "$D/head/tools/release/proj/emitted" "$BS" "$D/base/tools/release/owner.signers" </dev/null > "$O/ex.report" 2>&1
  echo "exit $?" >> "$O/ex.report" ) &
wait

if [ "$MODE" = dry ]; then
  # zig.py needs both rows of an equivalent pair accepted: 3 corpus slices hold few. The dry run takes 150 pairs
  # (both rows) and checks them with head, and zig.py and run.py read those instead.
  step "dry pairs"
  python3 -c "
import json
R = [json.loads(l) for l in open('$AL')]; by = {r['id']: r for r in R}; out = []; seen = set()
for r in R:
    t = r.get('twin')
    if r.get('equiv') and t in by and r['id'] not in seen:
        out += [r, by[t]]; seen |= {r['id'], t}
    if len(out) >= 300: break
open('$O/dry.jsonl', 'w').writelines(json.dumps(r) + '\n' for r in out)"
  rm -rf "$O/dryres"; mkdir -p "$O/dryres"
  $R -l rig:proj -n 4 -t 10m -- python3 "$T/chk.py" "$O/dry.jsonl" "$O/dryres/h" "$H" </dev/null > "$O/dryres.log" 2>&1
  cat "$O/dryres"/h.[0-9]* > "$O/dry-head.res"; AL=$O/dry.jsonl; HR=$O/dry-head.res
fi

step "verify zig run"
( awk "NR%$EVERY==1" "$O/corpus/corpus/all.jsonl" > "$O/verify.jsonl"; rm -rf "$O/verify"; mkdir -p "$O/verify"
  $R -l rig:proj -n $VN -t 10m -- python3 "$T/vchk.py" "$O/verify.jsonl" "$O/verify/v" "$H" </dev/null > "$O/verify.log" 2>&1
  echo "exit $? rows $(wc -l < "$O/verify.jsonl") reports $(cat "$O/verify"/v.[0-9]* 2>/dev/null | wc -l)" >> "$O/verify.log" ) &
( rm -rf "$O/zig"; mkdir -p "$O/zig"
  $R -l rig:proj -n $ZN -t 60m -- python3 "$T/zig.py" "$AL" "$HR" "$O/zig/z" "$H" </dev/null > "$O/zig.log" 2>&1
  echo "exit $?" >> "$O/zig.log"
  cat "$O/zig"/z.[0-9]* > "$O/zig.res" 2>/dev/null; python3 "$T/zsum.py" "$O/zig.res" > "$O/zig.sum" 2>&1 ) &
( rm -rf "$O/run"; mkdir -p "$O/run"
  python3 -c "
import json
for l in open('$HR'):
    i, e = json.loads(l)
    if e == []: print(i)" > "$O/run/ids"
  # 105 programs a pack, so a shard is one pack a mode: a third of the CPU time of run.py's 30, the same results.
  # Each program still runs by itself, and a build error still names its row.
  $R -l rig:proj -n $RN -t 60m -- env PACK=105 python3 "$T/run.py" "$AL" "$O/run/ids" "$O/run/r" "$H" </dev/null > "$O/run.log" 2>&1
  echo "exit $?" >> "$O/run.log"
  python3 "$HERE/runcmp.py" "$AL" "$O/run/r" > "$O/run.report" 2>&1 ) &
wait
step summary
python3 "$HERE/projsum.py" "$O" "$MODE"
