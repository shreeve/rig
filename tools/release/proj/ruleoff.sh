#!/bin/bash
# ruleoff.sh BASE_SHA HEAD_SHA [SHARDS]: the last release against this commit, both with the read-view projection off
# (gates.md, "Rule off"): the verdicts of the projection corpus, and the findings of every views-full shard. It prints
# each program that differs with both sides' verdicts, for an independent reviewer to read: any difference is RED, unless both sides reject the
# program and `changed`, beside this, lists it with this commit's answer and a reason. A views-full program
# that the last release's own tree does not generate is new: it is named, and held with the projection off against on, both
# this commit. One that only the last release's tree generates is RED unless `gone`, beside this, lists it with a reason. Run
# ON burst, outside Ripsaw, from the folder it was copied to, beside offcmp.py. SHARDS (a list, "3 77") runs those of 256 alone.
#
# Only a self-check build has the off mode, so it builds one of each (rig-oracle is this commit's for both, so a
# finding that differs is the compiler's), and stops unless tools/no-projection-switch refuses both.
# Last line: "rule-off GREEN" or "rule-off RED: ...". Exit 0 GREEN, 1 RED, 2 setup.
set -u
BS=${1:?base sha}; HS=${2:?head sha}; SOME=${3:-}
[[ $BS =~ ^[0-9a-f]{40}$ && $HS =~ ^[0-9a-f]{40}$ ]] || { echo "ruleoff.sh: give full shas"; exit 2; }
[ "${RIPSAW_ACTIVE:-}" != 1 ] || { echo "ruleoff.sh: run outside Ripsaw"; exit 2; }
export PATH=$HOME/.bun/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin
HERE=$(cd "$(dirname "$0")" && pwd); D=$(dirname "$HERE"); O=$D/out; mkdir -p "$O"
CORPUS_GZ=$HOME/rig-cache/projection-corpus-v0.7.4.jsonl.gz
V=/tmp/rig-ruleoff-${HS:0:10}; mkdir -p "$V"; trap 'rm -rf -- "${V:?}"' EXIT # a tmpfs, as burst-core's RIG_VIEWS_DIR
step() { echo "== $1 $(date +%T)"; }

MAX=${RIG_PROJ_MAX:-$(nproc)} VMAX=${RIG_VIEWS_MAX:-$(nproc)} # live tasks; the CPUs and the memory decide, unless these say less

step build
# SHARED, in a release, holds the Zig cache that burst-all builds the same self-check rig with (run/same-rigs).
[ -d "$D/repo" ] || git clone -q git@github.com:shreeve/rig.git "$D/repo" || exit 2
git -C "$D/repo" fetch -q origin || exit 2
for a in base head; do
  s=$BS; [ $a = head ] && s=$HS
  [ -d "$D/$a" ] || git -C "$D/repo" worktree add -q --detach "$D/$a" "$s" || exit 2
  [ "$(git -C "$D/$a" rev-parse HEAD)" = "$s" ] || { echo "ruleoff.sh: $D/$a is not at $s"; exit 2; }
  ( if [ $a = head ] && [ -n "${SHARED:-}" ]; then export ZIG_LOCAL_CACHE_DIR=$SHARED/zig; fi
    ripsaw run -l rig:build -t 40m --memory-max 16G --memory-need 10G -- bash -c "cd $D/$a && zig build install oracle -j8 -Dself-check=true -Dnexus=$HOME/src/nexus/bin/nexus > build.log 2>&1" </dev/null || tail -20 "$D/$a/build.log" ) &
done
wait
H=$D/head
[ -z "${SHARED:-}" ] || bash "$HERE/same-rigs" "$SHARED" "$H/bin" || exit 2
for a in base head; do
  [ -x "$D/$a/bin/rig" ] && [ -x "$D/$a/bin/rig-oracle" ] || { echo "ruleoff.sh: $a did not build"; exit 2; }
  said=$(bash "$H/tools/no-projection-switch" "$D/$a/bin/rig"); rc=$?
  [ $rc = 1 ] && [[ $said == *" reads RIG_"* ]] || { echo "ruleoff.sh: $a has no off mode, so nothing would be compared: $said"; exit 2; }
done
# The name since 0.7.7, and the one 0.7.4 to 0.7.6 read.
export RIG_SELF_CHECK_PROJECTION=0 RIG_PROJECTION=0 RIG_NO_CPUQ=1
red=

step corpus
T=$H/docs/history/records/2026-12/projection/tools; AL=$O/all.jsonl
gunzip -c "$CORPUS_GZ" >"$AL" || exit 2
for a in base head; do
  rm -rf "$O/corpus.$a"; mkdir -p "$O/corpus.$a"
  ( ripsaw run -l rig:proj -n 1000 -t 10m --max-job "$MAX" --memory-max 2G -- python3 "$T/chk.py" "$AL" "$O/corpus.$a/c" "$D/$a/bin/rig" </dev/null >"$O/corpus.$a.log" 2>&1
    echo $? >"$O/corpus.$a.rc" ) &
done
wait
for a in base head; do
  [ "$(cat "$O/corpus.$a.rc")" = 0 ] || { echo "corpus: $a failed: $(tail -1 "$O/corpus.$a.log")"; red+=" corpus-$a"; }
  cat "$O/corpus.$a"/c.[0-9]* >"$O/corpus.$a.res"
done
python3 "$HERE/offcmp.py" corpus "$AL" "$O/corpus.base.res" "$O/corpus.head.res" "$HERE/changed" | tee "$O/corpus.report"
[ "${PIPESTATUS[0]}" = 0 ] || red+=" corpus"

step "examples and bench, on against off"
# One rig, the projection on and off: the check's exit status, and `rig emit`'s status and text, byte for byte.
ripsaw run -l rig:proj -t 30m --memory-max 4G --memory-need 1G -- python3 "$HERE/ex.py" "$H" "$O/ex.log" "$H/bin/rig" "$H/bin/rig" off </dev/null >"$O/ex.report" 2>&1
sed 's/^/  /' "$O/ex.report" | tail -45
n=$(sed -n 's/^programs \([0-9]*\); check verdict changes 0; emit diffs base\/head 0$/\1/p' "$O/ex.report")
[ "${n:-0}" -ge 30 ] || red+=" examples"

step views-full
shards=${SOME:-$(seq 256)}
for a in base head; do
  python3 "$HERE/offcmp.py" rows "$D/$a" "$V/$a" </dev/null || { echo "ruleoff.sh: no list of $a's programs"; exit 2; }
done
python3 "$HERE/offcmp.py" plan "$V" "$HERE/gone" $shards | tee "$O/programs.report"
[ "${PIPESTATUS[0]}" = 0 ] || red+=" programs"
[ -f "$V/on.shards" ] || { echo "ruleoff.sh: the programs were not compared"; exit 2; }
{ for a in base head; do for k in $shards; do echo "$a $k"; done; done; sed 's/^/on /' "$V/on.shards"; } >"$V/jobs"
cat >"$V/one.sh" <<'S'
#!/bin/bash
# A shard with one rig. It exits 1 for findings known.txt lacks, as every rule-off shard has: only its file says it ran.
read -r a k < <(sed -n "${RIPSAW_INDEX}p" "$V/jobs")
export RIG_VIEWS_DIR=$V/$a TMPDIR=$V/$a/tmp RIG_BUILD_STORE=
mkdir -p "$TMPDIR"
r=$a; if [ "$a" = on ]; then r=head; unset RIG_SELF_CHECK_PROJECTION RIG_PROJECTION; fi
python3 "$D/head/test/views/views.py" --set full --shard "$k/256" --rig "$D/$r/bin/rig" --oracle "$D/head/bin/rig-oracle"
[ -s "$(printf '%s/out/full/0256-%04d.json.gz' "$RIG_VIEWS_DIR" "$k")" ]
S
export V D
ripsaw run -l rig:views -n "$(wc -l <"$V/jobs")" -t 60m --max-label "$VMAX" --memory-max 8G --memory-need 1280M -- bash "$V/one.sh" </dev/null >"$O/views.log" 2>&1 || red+=" views-shards"
python3 "$HERE/offcmp.py" views "$V" "$HERE/changed" $shards | tee "$O/views.report"
[ "${PIPESTATUS[0]}" = 0 ] || red+=" views"
grep -ho "CPU [0-9.]* s" "$O/views.log" | awk '{s += $2} END {printf "  views-full: %d CPU seconds\n", s}'
step end
[ -z "$red" ] && { echo "rule-off GREEN"; exit 0; }
echo "rule-off RED:$red"; exit 1
