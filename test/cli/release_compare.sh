# tools/release/proj/offcmp.py, which compares two compilers' verdicts for
# the release gates: the corpus' and views-full's differences, the reviewed
# list that may name one, and the shards and rows that must be there. The
# rest of the release gates' tests are in release_gates.sh; this half runs
# beside it, since each check starts Python once or more.
source "$ROOT/test/cli/_lib.sh"
unset RIPSAW_ACTIVE; no_release

# ---- rule-off prints each program that differs with both sides' verdicts, and is red for one, and for a row or a shard that is missing.
off=$ROOT/tools/release/proj/offcmp.py; mkdir -p off; cd off
printf '{"id": "a", "src": ""}\n{"id": "b", "src": ""}\n' >c.jsonl
printf '["a", []]\n["b", [["3:1", "`v` outlives `x`"]]]\n' >base.res; printf '["a", [["2:5", "`k` outlives `y`"]]]\n["b", [["3:1", "`v` outlives `x`"]]]\n' >head.res; head -1 base.res >short.res; printf '["a", []]\n["b", []]\n' >none.res; : >none
out=$(python3 "$off" corpus c.jsonl base.res base.res none); expect_rc $? 0 "the same verdicts: $out"; expect_has "$out" "  corpus: 2 rows, 0 verdicts differ" "the same verdicts"
out=$(python3 "$off" corpus c.jsonl base.res head.res none); expect_rc $? 1 "a verdict that differs: $out"
expect_has "$out" "CHANGED a: OK -> OWN" "a verdict that differs"; expect_has "$out" "base: accepted" "a verdict that differs"; expect_has "$out" 'head: rejected: 2:5 `k` outlives `y`' "a verdict that differs"
out=$(python3 "$off" corpus c.jsonl base.res short.res none); expect_rc $? 1 "a row with no verdict: $out"
out=$(python3 "$off" corpus c.jsonl short.res short.res none); expect_rc $? 1 "a row with no verdict on both sides: $out"; expect_has "$out" "1 rows have no verdict on a side" "a row with no verdict on both sides"
# A row both reject with another class passes only when `changed` lists it with head's whole answer. So does one that the base
# refused for a MARK and head accepts, with the answer `accepted`; one that the base accepts never does.
printf '["a", []]\n["b", [["3:1", "keeps it, so it is written `?x`"]]]\n' >mark.res
# co RC BASE HEAD LINES: ANS in LINES is mark.res's answer.
co() { local m='3:1 keeps it, so it is written `?x`'; printf "${4//ANS/$m}" >changed; out=$(python3 "$off" corpus c.jsonl $2 $3 changed); expect_rc $? "$1" "corpus, changed '$4': $out"; }
co 1 base.res mark.res '# none\n'; expect_has "$out" "CHANGED b: OWN -> MARK" "another class, not listed"
co 0 base.res mark.res 'b OWN MARK a reason => ANS\n'; expect_has "$out" "LISTED b: OWN -> MARK" "another class, listed"
for l in 'b OWN MARK' 'b OWN MARK => ANS' 'b OWN MARK a reason' 'b OWN MARK a reason => '; do co 1 base.res mark.res "$l\n"; expect_has "$out" "BAD LINE" "no reason or no answer: '$l'"; done
# The same class with another answer: an internal, a parse and a type error are MARK too, and so is one more error after the first.
for e in '["1:1", "internal error"]' '["3:1", "unexpected keyword"]' '["3:2", "keeps it, so it is written `?x`"]' '["3:1", "keeps it, so it is written `?x`"], ["4:1", "expected `Int`"]'; do
    printf '["a", []]\n["b", [%s]]\n' "$e" >other.res; co 1 base.res other.res 'b OWN MARK a reason => ANS\n'; expect_has "$out" "CHANGED b: OWN -> MARK" "listed, with another answer: $e"
done
co 1 base.res mark.res 'b OWN MARK a reason => ANS\nb OWN MARK a reason => ANS\n'; expect_has "$out" "listed twice" "listed twice"
co 1 base.res mark.res 'b MARK OWN a reason => ANS\n'; expect_has "$out" "CHANGED b" "listed the other way round"
co 1 base.res mark.res 'b OWN MARK a reason => ANS\nz OWN MARK a reason => ANS\n'; expect_has "$out" "STALE LINE, the row did not change so: z" "a row the corpus lacks"
co 1 base.res base.res 'b OWN MARK a reason => ANS\n'; expect_has "$out" "STALE LINE" "a row that did not change"
for l in 'a OK OWN' 'a OWN MARK'; do co 1 base.res head.res "$l a reason => 2:5 \`k\` outlives \`y\`\n"; expect_has "$out" "CHANGED a: OK -> OWN" "newly rejected, listed as '$l'"; done
co 1 head.res base.res 'a OWN OK a reason => ANS\n'; expect_has "$out" "CHANGED a: OWN -> OK" "newly accepted, once OWN, listed"
co 1 mark.res none.res '# none\n'; expect_has "$out" "CHANGED b: MARK -> OK" "newly accepted, not listed"
co 0 mark.res none.res 'b MARK OK a reason => accepted\n'; expect_has "$out" "LISTED b: MARK -> OK" "newly accepted, listed"; expect_has "$out" "head: accepted" "newly accepted, listed"
# Head must accept it, the line must say so and nothing else, and it has a reason.
for l in 'b MARK OK a reason => ANS' 'b MARK OK a reason => accepted now' 'b MARK OK a reason => rejected: accepted' 'b MARK OK => accepted' 'b MARK OK a reason' 'b OK OK a reason => accepted' 'b OWN OK a reason => accepted' 'b GONE OK a reason => accepted' 'b CRASH OK a reason => accepted'; do
    co 1 mark.res none.res "$l\n"; expect_has "$out" "BAD LINE" "newly accepted, listed as '$l'"; expect_has "$out" "CHANGED b: MARK -> OK" "newly accepted, listed as '$l'"
done
# A row is MARK as soon as one of its errors is, so one refused for what it views as well, in either order, can't be listed.
own='["4:1", "`v` outlives `x`"]' mk='["3:1", "keeps it, so it is written `?x`"]'
for e in "$own, $mk" "$mk, $own" "$mk, $own, $mk"; do
    printf '["a", []]\n["b", [%s]]\n' "$e" >mixed.res; co 1 mixed.res none.res 'b MARK OK a reason => accepted\n'; expect_has "$out" "CHANGED b: MARK -> OK" "newly accepted, refused before for what it views too: $e"
done
printf '["a", []]\n["b", [%s, %s]]\n' "$mk" "$mk" >marks.res; co 0 marks.res none.res 'b MARK OK a reason => accepted\n'; expect_has "$out" "LISTED b: MARK -> OK" "newly accepted, two errors before"
co 1 mark.res none.res 'b MARK OWN a reason => accepted\n'; expect_has "$out" "CHANGED b: MARK -> OK" "newly accepted, listed as another class"
# The other way round, the base accepts and head refuses: no line of either form lists it, not even one with head's own answer.
for l in 'b OK MARK a reason => ANS' 'b OK MARK a reason => accepted' 'b MARK OK a reason => accepted' 'b MARK OK a reason => ANS' 'b OWN MARK a reason => ANS' 'b MARK MARK a reason => ANS'; do
    co 1 none.res mark.res "$l\n"; expect_has "$out" "CHANGED b: OK -> MARK" "newly rejected, listed as '$l'"; [[ $out != *LISTED\ * ]] || fail 1 "newly rejected, listed as '$l': $out"
    [[ $l != *" OK MARK "* ]] || expect_has "$out" "BAD LINE" "newly rejected, listed as '$l'"
done
# A line whose row no longer differs, was refused otherwise, crashed, has no verdict, is in no corpus, or is of views-full.
ok='b MARK OK a reason => accepted\n'
co 1 none.res none.res "$ok"; expect_has "$out" "STALE LINE, the row did not change so: b" "newly accepted, listed, and both accept it"
co 1 mark.res mark.res "$ok"; expect_has "$out" "STALE LINE, the row did not change so: b" "newly accepted, listed, and both refuse it"
co 1 base.res none.res "$ok"; expect_has "$out" "CHANGED b: OWN -> OK" "newly accepted, listed, and the base says OWN"
co 1 mark.res short.res "$ok"; expect_has "$out" "CHANGED b: MARK -> GONE" "newly accepted, listed, and head has no verdict"
co 1 mark.res none.res "${ok}z MARK OK a reason => accepted\n"; expect_has "$out" "STALE LINE, the row did not change so: z" "newly accepted, a row the corpus lacks"
co 1 mark.res none.res "$ok$ok"; expect_has "$out" "listed twice" "newly accepted, listed twice"
co 1 mark.res none.res "views $ok"; expect_has "$out" "CHANGED b: MARK -> OK" "newly accepted, listed as a program of views-full"
co 1 base.res short.res 'b OWN GONE a reason => ANS\n'; expect_has "$out" "CHANGED b: OWN -> GONE" "no verdict, listed"
printf '["a", []]\n["b", [["CRASH", "x"]]]\n' >crash.res; co 1 mark.res crash.res "$ok"; expect_has "$out" "CHANGED b: MARK -> CRASH" "newly accepted, listed, and head crashes"; co 1 crash.res none.res "$ok"; expect_has "$out" "CHANGED b: CRASH -> OK" "newly accepted, listed, and the base crashes"; co 1 base.res crash.res 'b OWN CRASH a reason => x\n'; expect_has "$out" "CHANGED b: OWN -> CRASH" "a crash, listed"
# views-full. vw BASE HEAD GONE FINDINGS...: two trees' programs (each ID=TEXT, or ID, its text its name), the list of those
# gone, and findings (ARM ID, of class 3, or ARM ID CLASS TEXT; `ARM ID ok` is a program that arm accepts); every program is checked
# in every arm. The reviewed list is $LIST's lines. It leaves the output in $out and the status in $rc.
LIST=
vw() {
    rm -rf v; python3 - "$@" <<'P'
import gzip, json, os, sys, zlib
trees = dict(zip(("base", "head"), (dict((x.split("=") * 2)[:2] for x in a.split()) for a in sys.argv[1:3])))
for t, ps in trees.items():
    os.makedirs(f"tree.{t}/test/views", exist_ok=True)
    json.dump(ps, open(f"tree.{t}/test/views/p.json", "w"))
    open(f"tree.{t}/test/views/views.py", "w").write("""import json, os
def prepare():
    w = os.environ["RIG_VIEWS_DIR"]; os.makedirs(w, exist_ok=True)
    with open(w + "/rows", "w") as f:
        for i, s in json.load(open(os.path.dirname(os.path.abspath(__file__)) + "/p.json")).items():
            fam = i.rsplit(":", 1)[0]; f.write(fam + "\\t" + json.dumps(dict(id=i, fam=fam, src=s)) + "\\n")
    return w + "/rows", None
""")
open("gone", "w").write("# a comment\n" + sys.argv[3])
found = [(x.split(" ", 3) + ["3", "safe, rejected"][len(x.split(" ", 3)) - 2:])[:4] if not x.endswith(" ok") else x.split(" ") for x in sys.argv[4:]]
took = {(x[0], x[1]) for x in found if x[2] == "ok"}
for arm in ("base", "head", "on"):
    os.makedirs(f"v/{arm}/out/full")
    for k in range(1, 257):
        ids = [i for i in trees["head"] if zlib.crc32(i.rsplit(":", 1)[0].encode()) % 256 + 1 == k]
        d = [[x[2], i, x[3]] for x in found for a, i in [x[:2]] if x[2] != "ok" and a == arm and (i in ids or i in {x.rsplit(":", 1)[0] for x in ids})]
        json.dump({"domain": {"oracle": ids, "run": [i for i in ids if (arm, i) in took]}, "details": d}, gzip.open(f"v/{arm}/out/full/0256-{k:04d}.json.gz", "wt"))
P
    for t in base head; do python3 "$off" rows "tree.$t" "v/$t" || fail $? "offcmp.py rows"; done
    out=$(python3 "$off" plan v gone $(seq 256)); rc=$?
    vw_only
}
vw_only() { local o r; printf '%s' "$LIST" >changed; o=$(python3 "$off" views v changed ${SHARDS:-$(seq 256)}); r=$?; out+=$'\n'$o; ((rc)) || rc=$r; }
vw "f:1 f:2" "f:1 f:2" "" "base f:1" "head f:1"; expect_rc $rc 0 "the same findings: $out"
expect_has "$out" "2 held base against head, 0 new" "the same findings"; expect_eq "$(cat v/on.shards)" "" "no new program, no shard to run on"
vw "f:1 f:2" "f:1 f:2" "" "head f:1"; expect_rc $rc 1 "a finding that differs: $out"
expect_has "$out" "CHANGED f:1" "a finding that differs"; expect_has "$out" "base: no finding: as wanted" "a finding that differs"; expect_has "$out" "head: 3 safe, rejected" "a finding that differs"
vw "f:1" "f:1" "" "head f"; expect_rc $rc 1 "a family's finding that differs: $out"
# A program both trees generate that stops parsing, on either side, is a difference: a rig's answer never makes it new.
vw "f:1 f:2" "f:1 f:2" "" "base f:2"; expect_rc $rc 1 "a program only the head takes, in both trees: $out"; expect_has "$out" "CHANGED f:2" "a program only the head takes"
# A new program: what the base says of it does not count; head, off against on, does.
vw "f:1" "f:1 n:1 n:2" "" "base n:1" "base n"; expect_rc $rc 0 "a new program the base cannot parse: $out"
expect_has "$out" "1 held base against head, 2 new" "a new program"; expect_has "$out" "NEW n:1" "a new program"; expect_has "$out" "NEW n:2" "a new program"
expect_eq "$(grep -c . v/on.shards)" 1 "the shards a new family is in"
vw "f:1" "f:1 n:1" "" "head n:1" "on n:1"; expect_rc $rc 0 "a new program, the same finding on and off: $out"
vw "f:1" "f:1 n:1" "" "base n:1" "head n:1"; expect_rc $rc 1 "a new program, refused with the projection off alone: $out"; expect_has "$out" "CHANGED n:1 (new" "off alone"
vw "f:1" "f:1 n:1" "" "on n:1"; expect_rc $rc 1 "a new program, refused with the projection on alone: $out"
vw "f:1" "f:1 n:1" "" "on n"; expect_rc $rc 1 "a new family's finding, on alone: $out"
# A new program in an old family: the family's findings are held both ways.
vw "f:1" "f:1 f:n" "" "on f"; expect_rc $rc 1 "an old family with a new program, its finding on alone: $out"; expect_has "$out" "CHANGED f (new" "an old family, on alone"
vw "f:1" "f:1 f:n" "" "head f" "on f"; expect_rc $rc 1 "an old family with a new program, its finding in head alone: $out"
vw "f:1" "f:1 f:n" "" "base f" "head f" "on f"; expect_rc $rc 0 "an old family with a new program, the same finding everywhere: $out"
# A renamed program is not new: its text was the base's, so it is held base against head.
vw "f:1 f:2=t" "f:1 g:2=t" "f:2 renamed g:2
"; expect_rc $rc 0 "a renamed program: $out"; expect_has "$out" "2 held base against head, 0 new" "a renamed program"; expect_has "$out" "RENAMED g:2" "a renamed program"
for x in g:2 g; do
    vw "f:1 f:2=t" "f:1 g:2=t" "f:2 renamed g:2
" "head $x" "on $x"; expect_rc $rc 1 "a renamed program that head refuses, on and off ($x): $out"; expect_has "$out" "CHANGED $x" "a renamed program that head refuses"
done
vw "f:1 f:2=t" "f:1 g:2=t" ""; expect_rc $rc 1 "a renamed program, its old name not listed: $out"
# A program gone from head's tree, or with another text.
vw "f:1 f:2" "f:1" ""; expect_rc $rc 1 "a program gone: $out"; expect_has "$out" "GONE f:2: head has no such program; NOT LISTED" "a program gone"
vw "f:1 f:2" "f:1" "f:2 its form is no longer in the language
"; expect_rc $rc 0 "a program gone, listed: $out"; expect_has "$out" "listed: its form is no longer" "a program gone, listed"
vw "f:1 f:2" "f:1" "f:2
"; expect_rc $rc 1 "a listed line with no reason: $out"; expect_has "$out" "no reason: f:2" "a listed line with no reason"
vw "f:1 f:2" "f:1 f:2" "f:2 it went
"; expect_rc $rc 1 "a stale line: $out"; expect_has "$out" "STALE LINE" "a stale line"
vw "f:1 f:2" "f:1" "f:2 it went
f:2 it went
"; expect_rc $rc 1 "a line listed twice: $out"
vw "f:1 f:2=old" "f:1 f:2=new" ""; expect_rc $rc 1 "a program with another text: $out"; expect_has "$out" "GONE f:2: its text is another in head" "a program with another text"
vw "f:1 f:2=old" "f:1 f:2=new" "f:2 respelled
" "head f:2"; expect_rc $rc 1 "another text, listed, and a finding that differs: $out"; expect_has "$out" "CHANGED f:2" "another text is still held base against head"
vw "" "f:1" ""; expect_rc $rc 1 "a base with no program: $out"
vw "f:1" "" "f:1 it went
"; expect_rc $rc 1 "a head with no program: $out"
# A shard, or a program in it, that no run checked: each arm.
for a in base head on; do
    vw "f:1" "f:1 n:1" ""; expect_rc $rc 0 "all there: $out"
    k=$(python3 -c 'import sys, zlib; print("%04d" % (zlib.crc32(sys.argv[1].encode()) % 256 + 1))' "$([ $a = on ] && echo n || echo f)")
    python3 -c 'import gzip, json, sys; json.dump({"domain": {"oracle": [], "run": []}, "details": []}, gzip.open(sys.argv[1], "wt"))' "v/$a/out/full/0256-$k.json.gz"
    out=; rc=0; vw_only; expect_rc $rc 1 "$a: a program not checked: $out"; expect_has "$out" "views-full $a: 1 programs were not checked" "$a: a program not checked"
    rm "v/$a/out/full/0256-$k.json.gz"
    out=; rc=0; vw_only; expect_rc $rc 1 "$a: a missing shard: $out"; expect_has "$out" "views-full $a: no shard" "$a: a missing shard"
done
# A program both reject with another finding passes only when `changed` lists it with head's; one that either accepts never does.
# vl RC LIST FINDINGS...: f:1 and f:2 in both trees.
vl() { local rc0=$1; LIST=$2; shift 2; vw "f:1 f:2" "f:1 f:2" "" "$@"; LIST=; expect_rc $rc "$rc0" "views, changed, findings '$*': $out"; }
new='head f:1 4 OWN: 3: ends' line='views f:1 - 4 a reason => 4 OWN: 3: ends
'
vl 1 '# none
' "$new"; expect_has "$out" "CHANGED f:1" "another finding, not listed"
vl 0 "$line" "$new"; expect_has "$out" "LISTED f:1" "another finding, listed"
vl 0 'views f:1 4 - a reason => no finding: as wanted
' 'base f:1 4 OWN: 3: ends'; expect_has "$out" "LISTED f:1" "a finding gone, listed"
vl 1 "$line" "$new" 'head f:2 4 OWN: 3: ends'; expect_has "$out" "LISTED f:1" "one of two listed"; expect_has "$out" "CHANGED f:2" "one of two listed"
for e in 'OWN: 4: ends' 'OWN: 3: ends now' 'OTHER: 3: ends'; do vl 1 "$line" "head f:1 4 $e"; expect_has "$out" "CHANGED f:1" "listed, with another message: $e"; done
vl 1 "$line" 'head f:1 5 OWN: 3: ends'; expect_has "$out" "CHANGED f:1" "listed, with another class"
vl 1 "$line" "$new" 'head f:1 ostrict fn'; expect_has "$out" "CHANGED f:1" "listed, with one more finding"
for a in base head; do vl 1 "$line" "$new" "$a f:1 ok"; expect_has "$out" "CHANGED f:1 (accepted by $a)" "listed, and $a accepts it"; done
for c in 0 1 1b 2 run out oracle place zig; do vl 1 "views f:1 - $c a reason => $c OWN: 3: ends
" "head f:1 $c OWN: 3: ends"; expect_has "$out" "BAD LINE" "class $c, listed"; expect_has "$out" "CHANGED f:1" "class $c, listed"; done
# The form for a newly accepted row is the corpus's alone.
for c in 'MARK OK' '3 OK' 'OK 3'; do vl 1 "views f:1 $c a reason => accepted
" 'base f:1' 'head f:1 ok'; expect_has "$out" "BAD LINE" "views, listed as '$c'"; expect_has "$out" "CHANGED f:1" "views, listed as '$c'"; done
vl 1 'f:1 MARK OK a reason => accepted
' 'base f:1' 'head f:1 ok'; expect_has "$out" "CHANGED f:1" "views, listed as a newly accepted corpus row"
for l in 'views f:1 - 4' 'views f:1 - 4 => 4 OWN: 3: ends' 'views f:1 - 4 a reason' 'views f:1 - 4 a reason => '; do vl 1 "$l
" "$new"; expect_has "$out" "BAD LINE" "no reason or no answer: '$l'"; done
vl 1 "$line$line" "$new"; expect_has "$out" "listed twice" "a views line listed twice"
vl 1 "$line"; expect_has "$out" "STALE LINE, the program did not change so: f:1" "a program that did not change"
vl 1 "${line}views z:1 - 4 a reason => 4 OWN: 3: ends
" "$new"; expect_has "$out" "STALE LINE, the program did not change so: z:1" "a program no tree has"
vl 1 "${line#views }" "$new"; expect_has "$out" "CHANGED f:1" "a corpus line does not list a views-full program"
vl 1 'views f - 4 a reason => 4 OWN: 3: ends
' 'head f 4 OWN: 3: ends'; expect_has "$out" "CHANGED f" "a family, listed"
LIST='views n:1 - 4 a reason => 4 OWN: 3: ends
'; vw "f:1" "f:1 n:1" "" "head n:1 4 OWN: 3: ends"; LIST=; expect_rc $rc 1 "a new program, off alone, listed: $out"; expect_has "$out" "CHANGED n:1 (new" "a new program, listed"
# A line of a program in no shard that ran says nothing; and each half leaves the other's lines alone.
k=$(python3 -c 'import zlib; print(zlib.crc32(b"f") % 256 + 1)'); SHARDS=$((k % 256 + 1)); LIST=$line; vw "f:1 n:1" "f:1 n:1" ""; [[ $out != *"STALE LINE"* ]] || fail 1 "a line of a shard that did not run: $out"; SHARDS= LIST=
co 0 base.res mark.res "${line}b OWN MARK a reason => ANS\\n"
vl 0 "${line}b OWN MARK a reason => 3:1 x
" "$new"
cd ..
