#!/bin/bash
# ruleoff.sh BASE_SHA HEAD_SHA [SHARDS]: the last release against this commit, both with the read-view projection off
# (gates.md, "Rule off"): the verdicts of the projection corpus, and the findings of every views-full shard. A program
# whose verdict, message place, Zig, or run changed with the rule off changed outside the rule. Run ON burst, outside
# Ripsaw, from the folder it was copied to beside cmp.py. SHARDS (a list, "3 77") runs those shards of 256 alone.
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

step build
[ -d "$D/repo" ] || git clone -q git@github.com:shreeve/rig.git "$D/repo" || exit 2
git -C "$D/repo" fetch -q origin || exit 2
for a in base head; do
  s=$BS; [ $a = head ] && s=$HS
  [ -d "$D/$a" ] || git -C "$D/repo" worktree add -q --detach "$D/$a" "$s" || exit 2
  [ "$(git -C "$D/$a" rev-parse HEAD)" = "$s" ] || { echo "ruleoff.sh: $D/$a is not at $s"; exit 2; }
  ( ripsaw run -l rig:build -t 40m --memory-max 8G -- bash -c "cd $D/$a && zig build -j8 -Dself-check=true -Dnexus=$HOME/src/nexus/bin/nexus > build.log 2>&1" </dev/null || tail -20 "$D/$a/build.log" ) &
done
wait
H=$D/head
for a in base head; do
  [ -x "$D/$a/bin/rig" ] || { echo "ruleoff.sh: $a did not build"; exit 2; }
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
  ( ripsaw run -l rig:proj -n 1000 -t 10m --max-job 48 --memory-max 2G -- python3 "$T/chk.py" "$AL" "$O/corpus.$a/c" "$D/$a/bin/rig" </dev/null >"$O/corpus.$a.log" 2>&1
    echo $? >"$O/corpus.$a.rc" ) &
done
wait
for a in base head; do
  [ "$(cat "$O/corpus.$a.rc")" = 0 ] || { echo "corpus: $a failed: $(tail -1 "$O/corpus.$a.log")"; red+=" corpus-$a"; }
  cat "$O/corpus.$a"/c.[0-9]* >"$O/corpus.$a.res"
done
python3 "$HERE/cmp.py" "$AL" "$O/corpus.base.res" "$O/corpus.head.res" >"$O/corpus.report"
n=$(sed -n 's/^rows //p' "$O/corpus.report"); c=$(sed -n 's/^changed \([0-9]*\) .*/\1/p' "$O/corpus.report")
echo "  corpus: ${n:-0} rows, ${c:-?} verdicts differ"
[ "${n:-0}" = "$(wc -l <"$AL")" ] || red+=" corpus-rows"
[ "${c:-x}" = 0 ] || { red+=" corpus"; grep '^  ' "$O/corpus.report" | head -40; }

step views-full
shards=${SOME:-$(seq 256)}
for a in base head; do for k in $shards; do echo "$a $k"; done; done >"$V/jobs"
cat >"$V/one.sh" <<'S'
#!/bin/bash
# A shard with one rig. It exits 1 for findings known.txt lacks, as every rule-off shard has: only its file says it ran.
read -r a k < <(sed -n "${RIPSAW_INDEX}p" "$V/jobs")
export RIG_VIEWS_DIR=$V/$a TMPDIR=$V/$a/tmp RIG_BUILD_STORE=
mkdir -p "$TMPDIR"
python3 "$D/head/test/views/views.py" --set full --shard "$k/256" --rig "$D/$a/bin/rig" --oracle "$D/head/bin/rig-oracle"
[ -s "$(printf '%s/out/full/0256-%04d.json.gz' "$RIG_VIEWS_DIR" "$k")" ]
S
export V D
ripsaw run -l rig:views -n "$(wc -l <"$V/jobs")" -t 60m --max-label 72 --memory-max 8G -- bash "$V/one.sh" </dev/null >"$O/views.log" 2>&1 || red+=" views-shards"
python3 - "$V" "$(wc -w <<<"$shards")" <<'P' >"$O/views.report" || red+=" views"
import glob, gzip, json, sys
V, want = sys.argv[1], int(sys.argv[2]); F = {}; P = {}
for a in ("base", "head"):
    fs = glob.glob(f"{V}/{a}/out/full/0256-*.json.gz"); F[a] = set(); P[a] = 0
    for f in fs:
        x = json.load(gzip.open(f, "rt")); F[a] |= {tuple(l) for l in x["found"]}; P[a] += len(x["domain"]["oracle"])
    print(f"  views-full {a}: {len(fs)} of {want} shards, {P[a]} programs, {len(F[a])} findings")
    if len(fs) != want: sys.exit(1)
d = sorted(F["base"] ^ F["head"])
for l in d: print("  only", "base" if l in F["base"] else "head", *l)
print(f"  views-full: {len(d)} findings differ")
sys.exit(bool(d) or P["base"] != P["head"] or P["head"] == 0)
P
grep -v "^  only" "$O/views.report"; grep "^  only" "$O/views.report" | head -40
grep -ho "CPU [0-9.]* s" "$O/views.log" | awk '{s += $2} END {printf "  views-full: %d CPU seconds\n", s}'
step end
[ -z "$red" ] && { echo "rule-off GREEN"; exit 0; }
echo "rule-off RED:$red"; exit 1
