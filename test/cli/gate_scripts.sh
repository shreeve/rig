#!/usr/bin/env bash
# The projection gate scripts (gates.md, "The projection gates") fail
# loudly when a comparison is empty or short, or an input is missing:
# decision 2, "every comparison a gate defines runs, or the gate fails".
# On 12-18 a lost fetch gave them empty input and run.py printed "0
# failed". Each script here gets empty input, and a missing or
# non-executable binary where it takes one, and must exit nonzero with
# one line saying why. No gate and no build is needed: the binary is a
# stub, Ripsaw a stub.
source "$ROOT/test/cli/_lib.sh"

T=$ROOT/docs/history/records/2026-12/projection/tools
mkdir -p bin out
printf '#!/bin/sh\nexit 0\n' >bin/rig; chmod +x bin/rig
: >empty.jsonl
echo '{"id":"a","src":"sub main()\n  print(1)\n","want_now":"OK","want_proj":"OK"}' >one.jsonl
: >ids.txt

# expect_dies WHAT WANT CMD...: CMD exits nonzero and says WANT.
expect_dies() {
    local what=$1 want=$2 out rc; shift 2
    out=$("$@" 2>&1 </dev/null); rc=$?
    ((rc != 0)) || fail "$what: exited 0, wanted a failure: $out"
    ((rc < 128)) || fail "$what: ended by a signal ($rc)"
    expect_has "$out" "$want" "$what"
}

# chk.py, vchk.py, zig.py, run.py: an empty slice, a missing binary.
expect_dies "chk.py empty corpus" "0 rows" python3 "$T/chk.py" empty.jsonl out/c bin/rig
expect_dies "chk.py missing binary" "is not an executable" python3 "$T/chk.py" one.jsonl out/c bin/none
expect_dies "chk.py directory as binary" "is not an executable" python3 "$T/chk.py" one.jsonl out/c bin
expect_dies "vchk.py empty corpus" "0 rows" python3 "$T/vchk.py" empty.jsonl out/v bin/rig
expect_dies "vchk.py missing binary" "is not an executable" python3 "$T/vchk.py" one.jsonl out/v bin/none
expect_dies "zig.py empty results" "0 pairs" python3 "$T/zig.py" one.jsonl empty.jsonl out/z bin/rig
expect_dies "zig.py missing binary" "is not an executable" python3 "$T/zig.py" one.jsonl empty.jsonl out/z bin/none
expect_dies "run.py empty ids" "0 rows" python3 "$T/run.py" one.jsonl ids.txt out/r bin/rig
expect_dies "run.py missing binary" "is not an executable" python3 "$T/run.py" one.jsonl ids.txt out/r bin/none

# A small corpus cut into more slices than it has rows: the slices past
# its end are empty and fine (Traps, 172 rows, with a big -n), and the
# run still compares every row.
printf '%s\n%s\n%s\n' "$(cat one.jsonl)" "$(cat one.jsonl)" "$(cat one.jsonl)" >three.jsonl
for k in 1 4 5; do
    RIPSAW_INDEX=$k RIPSAW_COUNT=5 python3 "$T/chk.py" three.jsonl out/t bin/rig || fail $? "chk.py slice $k of 5 of 3 rows"
    RIPSAW_INDEX=$k RIPSAW_COUNT=5 python3 "$T/vchk.py" three.jsonl out/tv bin/rig || fail $? "vchk.py slice $k of 5 of 3 rows"
done
[[ -e out/t.004 ]] || fail "chk.py wrote no file for an empty slice"
expect_eq "$(cat out/t.001)" '["a", []]' "chk.py slice 1 of 3 rows"
expect_eq "$(wc -c <out/t.004 | tr -d ' ')" 0 "chk.py empty slice"

# judge.py: a short run (1 of 2 rows) fails; 0.5 of the corpus passes with --share.
printf '%s\n%s\n' "$(cat one.jsonl)" "$(sed 's/"a"/"b"/' one.jsonl)" >two.jsonl
echo '["a", []]' >res1.jsonl
expect_dies "judge.py short run" "compared 1 of 2 rows" python3 "$T/judge.py" two.jsonl res1.jsonl
python3 "$T/judge.py" two.jsonl res1.jsonl --share 0.5 >/dev/null || fail $? "judge.py --share 0.5"

# judge.py, zsum.py: nothing to compare.
expect_dies "judge.py empty corpus" "compared 0 of" python3 "$T/judge.py" empty.jsonl empty.jsonl
expect_dies "judge.py empty results" "compared 0 of" python3 "$T/judge.py" one.jsonl empty.jsonl
expect_dies "zsum.py empty results" "0 pairs" python3 "$T/zsum.py" empty.jsonl

# proj-corpus: a missing or non-executable binary, a short corpus, and a
# run that compared nothing (a Ripsaw stub that runs no task).
P=$ROOT/tools/proj-corpus
mkdir -p ps/corpus stub
printf '#!/bin/sh\nexit 0\n' >stub/ripsaw; chmod +x stub/ripsaw
cp one.jsonl ps/corpus/all.jsonl
expect_dies "proj-corpus missing binary" "is not an executable" "$P" ps bin/none bin/rig
expect_dies "proj-corpus directory as binary" "is not an executable" "$P" ps bin bin/rig
expect_dies "proj-corpus short corpus" "under 100000" env PATH="$PWD/stub:$PATH" "$P" ps bin/rig bin/rig
expect_dies "proj-corpus compared nothing" "compared 0 rows" \
    env PATH="$PWD/stub:$PATH" PROJ_CORPUS_MIN_ROWS=1 "$P" -n 1 ps bin/rig bin/rig

# proj-corpus: a judge.py that fails (1 of 2 rows compared) fails the run
# and its line is shown, not "the same".
printf '%s\n%s\n' "$(cat one.jsonl)" "$(sed 's/"a"/"b"/' one.jsonl)" >ps/corpus/all.jsonl
cat >stub/ripsaw <<STUB
#!/bin/sh
for a in base head; do echo '["a", []]' >"$PWD/ps/\$a/r.001"; done
STUB
expect_dies "proj-corpus judge fails" "compared 1 of 2 rows" \
    env PATH="$PWD/stub:$PATH" PROJ_CORPUS_MIN_ROWS=1 "$P" -n 1 ps bin/rig bin/rig
