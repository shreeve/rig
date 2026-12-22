# tools/release-gates runs every release gate, and says so when one did not
# run: the gate list is gates.md's own; a gate is GREEN only with status 0,
# its green line, and its floor; a dead gate, a gate by hand, and a host
# that does not answer are never a pass; a second start runs only what has
# no status; a live Rig suite or another release's lock refuses the start;
# and tools/burst-core honours the lock. Its hosts here are folders, with
# stand-ins for ssh, gh, and ripsaw.
source "$ROOT/test/cli/_lib.sh"
unset RIPSAW_ACTIVE RIG_RELEASE

# ---- The list is gates.md's: each gate of its table is in tools/release/gates, and nothing else is.
python3 -I - "$ROOT" <<'PY' || fail $? "tools/release/gates and docs/internals/process/gates.md name different gates"
import re, sys
root = sys.argv[1]
doc = open(root + "/docs/internals/process/gates.md").read()
table = re.search(r"^## The gates\n(.*?)^(?!\|)\S", doc, re.M | re.S).group(1)
want = set(re.findall(r"^\| \*\*(.+?)\*\*", table, re.M))
if "\n## The projection gates\n" in doc: want.add("The projection gates")
rows = [l.split(" | ") for l in open(root + "/tools/release/gates").read().splitlines() if l and l[0] != "#"]
have = {x.strip() for r in rows for x in r[6].split(",")}
import os
missing = [r[0] for r in rows if r[1] != "hand" and not os.access(root + "/tools/release/run/" + r[0], os.X_OK)]
print("only in gates.md:", sorted(want - have), " only in tools/release/gates:", sorted(have - want), " no run script:", missing)
sys.exit(bool(want ^ have or missing or len(want) < 10))
PY

# ---- Stand-in hosts.
T=$PWD
SHA=0123456789abcdef0123456789abcdef01234567 S10=0123456789
mkdir -p tools/release/run bin
cp "$ROOT/tools/release-gates" tools/ && cp "$ROOT/tools/release/driver" tools/release/
cat >tools/release/gates <<'G'
alpha | burst | - | ^alpha GREEN$ | ran ([0-9]+) | 10 | x
beta | burst | alpha | ^beta GREEN$ | ran ([0-9]+) | 10 | x
gamma | pup | - | ^gamma GREEN$ | ([0-9]+)$ | 10 | x
G
for g in alpha beta gamma; do
    printf '#!/bin/bash\necho %s >>"$HOME/order"\n[ -f "$HOME/%s.sh" ] && . "$HOME/%s.sh"\necho "ran 12"; echo "%s GREEN"\n' $g $g $g $g >tools/release/run/$g
done
for h in burst pup; do
    mkdir -p "$h/.local/bin"
    printf '#!/bin/bash\ncat "$HOME/ripsaw.json"\n' >"$h/.local/bin/ripsaw"
    echo '{"running": true, "jobs": [{"label": "emdb:x", "id": 7, "waiting": 0, "running": 2}]}' >"$h/ripsaw.json"
    # The suite this test is in runs a real Swarm: the list of all processes is the stand-in's.
    printf '#!/bin/bash\ncase "$*" in *-eo*) cat "$HOME/ps.txt" 2>/dev/null; exit 0 ;; esac\nexec %s "$@"\n' "$(command -v ps)" >"$h/.local/bin/ps"
    chmod +x "$h"/.local/bin/*
done
cat >bin/ssh <<'S'
#!/bin/bash
h=$1; shift
[ -f "$T/$h.down" ] && exit 255
export HOME=$T/$h; exec bash -c "$*"
S
cat >bin/gh <<'S'
#!/bin/bash
a=$*
case $a in
*"pr view"*) echo "pin-x $(cat "$T/pin-head")" ;;
*contents/tools/rig-pin*) echo "$SHA" ;;
*commits/main*) echo 89abcdef89abcdef89abcdef89abcdef89abcdef ;;
*tarball*) mkdir -p "$T/ball/top/tools"; touch "$T/ball/top/tools/x"; tar -czf - -C "$T/ball" top ;;
*burst-core*) echo '#!/bin/bash' ;;
*commits/*) x=${a#*commits/}; echo "${x%% *}" ;;
esac
S
chmod +x bin/*
export T SHA RELEASE_SSH=$T/bin/ssh RELEASE_WAIT=1 RELEASE_POLL=0.2 PATH=$T/bin:$PATH
rg() { "$T/tools/release-gates" "$@" 2>&1; }
begin() { rg start $SHA main --base v0.0.1 "$@"; }
B=$T/burst/gate-logs/release P=$T/pup/gate-logs/release

# ---- It refuses beside a Rig or Trig run, and starts nothing on any host.
echo '{"running": true, "jobs": [{"label": "trig:unit", "id": 9, "waiting": 3, "running": 0}]}' >pup/ripsaw.json
out=$(begin); expect_rc $? 2 "a live Trig suite: $out"
expect_has "$out" "pup is busy: trig:unit run 9 3" "a live Trig suite"
[ ! -e "$B/$S10" ] || fail "a refused start left a folder on burst"
echo '{"running": true, "jobs": []}' >pup/ripsaw.json
echo "  77 bash -s $SHA burst-core" >pup/ps.txt
out=$(begin); expect_rc $? 2 "a live driver: $out"
expect_has "$out" "pup is busy: driver PID 77" "a live driver"
echo "  78 bash -s $SHA views" >pup/ps.txt
out=$(begin); expect_rc $? 2 "a burst-core over ssh, before its first job: $out"
expect_has "$out" "pup is busy: driver PID 78" "a burst-core over ssh"
rm pup/ps.txt
: >pup/ripsaw.json; out=$(begin); expect_rc $? 2 "a ripsaw that prints nothing: $out"
expect_has "$out" "pup is busy: could not read ripsaw status" "a ripsaw that prints nothing"
echo '{"running": false}' >pup/ripsaw.json
touch pup.down
out=$(begin); expect_rc $? 2 "a host that is down: $out"
rm pup.down

# ---- A first run: alpha GREEN and beta after it, gamma ran too little.
echo 'echo "ran 3"; echo "gamma GREEN"; exit 0' >pup/gamma.sh
out=$(begin); expect_rc $? 0 "start: $out"
expect_has "$out" "another project's job (not in the way): emdb:x" "another project's job"
out=$(rg wait $SHA); expect_rc $? 1 "a gate under its floor: $out"
expect_has "$out" "ran 3, fewer than its floor of 10" "a gate under its floor"
expect_has "$out" "NOT A RELEASE PASS $SHA: gamma" "a gate under its floor"
expect_eq "$(tr '\n' ' ' <burst/order)" "alpha beta " "beta comes after alpha"
for i in $(seq 50); do [ -e "$B/LOCK" ] || break; sleep 0.2; done
[ ! -e "$B/LOCK" ] || fail "a finished driver left its lock"

# ---- Again: what has a status stays; --redo runs the red one, which now prints no green line, then passes.
out=$(begin); out=$(rg wait $SHA); expect_rc $? 1 "started again: $out"
expect_eq "$(tr '\n' ' ' <pup/order)" "gamma " "a second start leaves a red gate alone"
echo 'echo "ran 12"; exit 0' >pup/gamma.sh
begin --redo gamma >/dev/null; out=$(rg wait $SHA); expect_rc $? 1 "no green line: $out"
expect_has "$out" "it did not print its green line" "no green line"
rm pup/gamma.sh
begin --redo gamma >/dev/null; out=$(rg wait $SHA); expect_rc $? 0 "all green: $out"
expect_has "$out" "RELEASE GATES PASS $SHA" "all green"
expect_eq "$(tr '\n' ' ' <burst/order)" "alpha beta " "a green gate runs once"

expect_has "$out" "on: branch main; base v0.0.1 v0.0.1; pin PR none ; Trig 89abcdef" "the verdict names its inputs"
expect_has "$out" "still for a person, before the tag: Trig's sign-off" "what a pass leaves to a person"

# ---- The table decides: no row, two rows, another host's row, an unknown gate, or another table is never a pass.
D=$B/$S10/bin/driver; cp "$D" driver.keep
odd() { # WANT WHAT: burst's driver prints what stdin says
    { echo '[ "$1" = status ] || exit 2'; cat; } >"$D"
    out=$(rg status $SHA); expect_rc $? 1 "$2: $out"; expect_has "$out" "NOT A RELEASE PASS $SHA:$1" "$2"
}
odd " beta" "a gate with no row" <<<'echo "alpha|GREEN|1|12|"'
odd " alpha" "a gate with two rows" <<<'echo "alpha|GREEN|1|12|"; echo "alpha|GREEN|1|12|"; echo "beta|GREEN|1|12|"'
odd " gamma@burst" "another host's gate" <<<'echo "alpha|GREEN|1|12|"; echo "beta|GREEN|1|12|"; echo "gamma|GREEN|1|12|"'
odd " zeta@burst" "an unknown gate" <<<'echo "alpha|GREEN|1|12|"; echo "beta|GREEN|1|12|"; echo "zeta|GREEN|1|12|"'
odd " alpha beta" "a host that prints nothing" <<<':'
cp driver.keep "$D"
mv "$P/$S10" pup.aside; out=$(RELEASE_HOSTS=burst rg status $SHA); expect_rc $? 1 "a host with no results: $out"
expect_has "$out" "NOT A RELEASE PASS $SHA: gamma" "a host with no results"; mv pup.aside "$P/$S10"
sed -i.bak 's/| 10 | x/| 1 | x/' "$P/$S10/bin/gates"; out=$(rg status $SHA); expect_rc $? 1 "a host with another table: $out"
expect_has "$out" "pup ran another tools/release/gates" "a host with another table"; mv "$P/$S10/bin/gates.bak" "$P/$S10/bin/gates"
out=$(rg status $SHA); expect_rc $? 0 "all put back: $out"

# ---- Results are of their inputs: a start with others is refused, and --afresh runs every gate again.
: >burst/order
for other in "--base v0.0.2" "--base v0.0.1 --trig 77777777"; do
    out=$(rg start $SHA main $other); expect_rc $? 2 "other inputs ($other): $out"
    expect_has "$out" "there: branch main; base v0.0.1 v0.0.1; pin PR none ; Trig 89abcdef" "other inputs ($other)"
    expect_has "$out" "--afresh" "other inputs ($other)"
done
expect_has "$out" "now:   branch main; base v0.0.1 v0.0.1; pin PR none ; Trig 77777777" "both inputs are shown"
mv "$P/$S10/inputs" kept; out=$(begin); expect_rc $? 2 "results with no recorded inputs: $out"
expect_has "$out" "there: none recorded" "results with no recorded inputs"
out=$(rg status $SHA); expect_rc $? 1 "a pass on unknown inputs: $out"
sed 's/v0.0.1/v0.0.3/g' kept >"$P/$S10/inputs"; out=$(rg status $SHA); expect_rc $? 1 "hosts on different inputs: $out"
expect_has "$out" "pup ran on other inputs" "hosts on different inputs"; mv kept "$P/$S10/inputs"
expect_eq "$(cat burst/order)" "" "a refused start ran a gate"
echo aaaa1111 >pin-head
out=$(rg start $SHA main --base v0.0.2 --pin 5 --afresh); expect_rc $? 0 "--afresh: $out"
out=$(rg wait $SHA); expect_rc $? 0 "--afresh: $out"
expect_has "$out" "on: branch main; base v0.0.2 v0.0.2; pin PR 5 aaaa1111; Trig 89abcdef" "--afresh"
echo bbbb2222 >pin-head; out=$(rg start $SHA main --base v0.0.2 --pin 5); expect_rc $? 2 "a pin PR whose head moved: $out"
expect_has "$out" "now:   branch main; base v0.0.2 v0.0.2; pin PR 5 bbbb2222" "a pin PR whose head moved"
expect_eq "$(tr '\n' ' ' <burst/order)" "alpha beta " "--afresh runs every gate"
ls -d "$B/$S10".2* >/dev/null || fail "--afresh lost the old results"
for i in $(seq 50); do [ -e "$B/LOCK" ] || [ -e "$P/LOCK" ] || break; sleep 0.2; done
out=$(begin --afresh); expect_rc $? 0 "afresh again: $out"; out=$(rg wait $SHA); expect_rc $? 0 "afresh again: $out"
for i in $(seq 50); do [ -e "$B/LOCK" ] || [ -e "$P/LOCK" ] || break; sleep 0.2; done

# ---- A gate by hand, and a host that does not answer, are never a pass.
cp tools/release/gates gates.keep; echo 'delta | hand | - | - | - | - | x' >>tools/release/gates
tables() { cp tools/release/gates "$B/$S10/bin/"; cp tools/release/gates "$P/$S10/bin/"; }; tables
out=$(rg status $SHA); expect_rc $? 1 "a gate by hand: $out"
expect_has "$out" "NOT A RELEASE PASS $SHA: delta" "a gate by hand"
mv gates.keep tools/release/gates; tables
touch pup.down; out=$(rg status $SHA); expect_rc $? 1 "a dropped link: $out"
expect_has "$out" "pup does not answer: no verdict from it yet" "a dropped link"
rm pup.down

# ---- While a release runs, burst-core refuses and a second release does; killed, its gate is DIED and its lock says so.
echo 'exec sleep 60' >burst/alpha.sh
begin --redo alpha >/dev/null
out=$(HOME=$T/burst bash "$ROOT/tools/burst-core" $SHA 2>&1 </dev/null); expect_rc $? 2 "burst-core beside a release: $out"
expect_has "$out" "a release's gates hold burst: $SHA" "burst-core beside a release"
out=$(rg start "${SHA/0/f}" main --base v0.0.1); expect_rc $? 2 "a second release: $out"
expect_has "$out" "a release holds this host: $SHA" "a second release"
pid=$(cat "$B/$S10/driver.pid"); kids=$(pgrep -P "$pid"); more=$(for k in $kids; do pgrep -P "$k"; done)
kill -KILL "$pid" $kids $more
for i in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
out=$(rg status $SHA); expect_rc $? 1 "a killed driver: $out"
expect_has "$out" "alpha          burst DIED" "a killed driver"
out=$(HOME=$T/burst bash "$ROOT/tools/burst-core" $SHA 2>&1 </dev/null); expect_rc $? 2 "a dead driver's lock: $out"
expect_has "$out" "To clear it: rm $B/LOCK" "a dead driver's lock"
out=$(begin); expect_rc $? 2 "a start beside a dead driver's lock: $out"
expect_has "$out" "a release lock with a dead driver" "a start beside a dead driver's lock"
rm "$B/LOCK" burst/alpha.sh
begin >/dev/null; out=$(rg wait $SHA); expect_rc $? 0 "a died gate runs again: $out"

# ---- --private: the commit is only in this clone. GitHub is never asked for it, and every gate's git finds it under Rig's address.
(
    mkdir priv && cp -R tools priv/ && cd priv || exit 1
    g() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
    printf '#!/bin/bash\n' >tools/burst-core
    git init -q -b main . && git add . && g commit -qm public && git clone -q --bare . "$T/hub.git"
    git remote add origin "$T/hub.git" && git fetch -q origin && echo secret >secret && git add secret && g commit -qm private
)
SHA=$(git -C priv rev-parse HEAD) S10=${SHA:0:10}
cat >bin/sshp <<'S'
#!/bin/bash
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$T/hub.git.insteadOf" GIT_CONFIG_VALUE_0=git@github.com:shreeve/rig.git
exec "$T/bin/ssh" "$@"
S
printf '#!/bin/bash\necho "$*" >>"$T/gh.log"\nexec "$T/bin/gh" "$@"\n' >bin/ghlog; mkdir binp; mv bin/ghlog binp/gh; chmod +x bin/sshp binp/gh
cat >pup/gamma.sh <<'S'
d=$(mktemp -d); git clone -q git@github.com:shreeve/rig.git "$d/a" && git -C "$d/a" fetch -q origin rel && git -C "$d/a" checkout -q --detach "$SHA" && cat "$d/a/secret" || exit 1
git init -q "$d/b" && git -C "$d/b" fetch -q https://github.com/shreeve/rig.git "+refs/heads/*:refs/remotes/origin/*" && [ "$(git -C "$d/b" rev-parse origin/rel)" = "$SHA" ] || exit 1
git -C "$d/b" rev-parse -q --verify origin/main >/dev/null || exit 1
S
cp pup/gamma.sh burst/alpha.sh
prg() { RELEASE_SSH=$T/bin/sshp PATH=$T/binp:$PATH "$T/priv/tools/release-gates" "$@" 2>&1; }
out=$(prg start $SHA rel --base v0.0.1 --private); expect_rc $? 0 "a private start: $out"
out=$(prg wait $SHA); expect_rc $? 0 "private gates: $out"
expect_has "$(cat "$P/$S10/gamma.log")" secret "a gate's clone holds the private commit"
grep -q "$SHA" gh.log && fail "a private start named the commit to GitHub: $(cat gh.log)"
git -C hub.git cat-file -e "$SHA" 2>/dev/null && fail "the private commit reached GitHub's stand-in"
out=$(prg clean $SHA); [ ! -e "$P/$S10/rig.git" ] || fail "clean left the private copy: $out"
rm -f pup/gamma.sh burst/alpha.sh
SHA=0123456789abcdef0123456789abcdef01234567 S10=0123456789

# ---- The Examples gate counts every difference, an emit that starts to fail too.
mkdir -p ex/examples; echo x >ex/examples/a.rig
printf '#!/bin/sh\necho zig\n' >ex/base; printf '#!/bin/sh\n[ "$1" = check ] || exit 1\n' >ex/head; chmod +x ex/base ex/head
out=$(python3 "$ROOT/tools/release/proj/ex.py" ex ex/log "$PWD/ex/base" "$PWD/ex/base"); expect_has "$out" "programs 1; check verdict changes 0; emit diffs base/head 0" "the same rig twice"
out=$(python3 "$ROOT/tools/release/proj/ex.py" ex ex/log "$PWD/ex/base" "$PWD/ex/head"); expect_has "$out" "check verdict changes 0; emit diffs base/head 1" "an emit that starts to fail"

printf '#!/bin/sh\necho "zig $RIG_SELF_CHECK_PROJECTION"\n' >ex/both; chmod +x ex/both
out=$(RIG_SELF_CHECK_PROJECTION=0 python3 "$ROOT/tools/release/proj/ex.py" ex ex/log "$PWD/ex/both" "$PWD/ex/both" off); expect_has "$out" "check verdict changes 0; emit diffs base/head 1" "one rig, the projection on and off"

# ---- wait-rig: release-check and gate-merge start on the Rig trig-unit builds, whole and of this commit, and not on its tests' end.
W=$T/wr; mkdir -p "$W/d"; w=$W/home/cpuq/worktrees; mkdir -p "$w"
git init -q "$W/seed" && git -C "$W/seed" -c user.name=x -c user.email=x@x commit -q --allow-empty -m x
c=$(git -C "$W/seed" rev-parse HEAD)
wr() { HOME=$W/home D=$W/d SHA=$1 bash "$ROOT/tools/release/run/wait-rig"; }
(sleep 2; git clone -q "$W/seed" "$w/rig-${c:0:10}"; mkdir "$w/rig-${c:0:10}/bin"; sleep 1; touch "$W/built"
 printf '#!/bin/sh\n' >"$W/rig"; chmod +x "$W/rig"; mv "$W/rig" "$w/rig-${c:0:10}/bin/rig") &
wr "$c"; expect_rc $? 0 "wait-rig, a Rig built while it waits"
[ -f "$W/built" ] || fail 1 "wait-rig: it did not wait for bin/rig"
wait
echo 1 >"$W/d/trig-unit.rc"
out=$(wr "$SHA"); expect_rc $? 1 "wait-rig, trig-unit ended with no Rig: $out"
expect_has "$out" "left no Rig" "wait-rig"
# setup-burst takes away the Rig of an earlier start only when trig-unit is to run again.
su() { HOME=$W/home D=$W/d SHA=$c bash "$ROOT/tools/release/run/setup-burst"; }
touch "$W/d/made-rig"; su; [ -d "$w/rig-${c:0:10}" ] || fail 1 "setup-burst removed the Rig of a trig-unit that ended"
rm "$W/d/trig-unit.rc"; su; [ ! -d "$w/rig-${c:0:10}" ] || fail 1 "setup-burst left a half-built Rig"

# ---- rule-off prints each program that differs with both sides' verdicts, and is red for one, and for a row or a shard that is missing.
off=$ROOT/tools/release/proj/offcmp.py; mkdir -p off; cd off
printf '{"id": "a", "src": ""}\n{"id": "b", "src": ""}\n' >c.jsonl
printf '["a", []]\n["b", [["3:1", "`v` outlives `x`"]]]\n' >base.res; printf '["a", [["2:5", "`k` outlives `y`"]]]\n["b", [["3:1", "`v` outlives `x`"]]]\n' >head.res; head -1 base.res >short.res; : >none
out=$(python3 "$off" corpus c.jsonl base.res base.res none); expect_rc $? 0 "the same verdicts: $out"; expect_has "$out" "  corpus: 2 rows, 0 verdicts differ" "the same verdicts"
out=$(python3 "$off" corpus c.jsonl base.res head.res none); expect_rc $? 1 "a verdict that differs: $out"
expect_has "$out" "CHANGED a: OK -> OWN" "a verdict that differs"; expect_has "$out" "base: accepted" "a verdict that differs"; expect_has "$out" 'head: rejected: 2:5 `k` outlives `y`' "a verdict that differs"
out=$(python3 "$off" corpus c.jsonl base.res short.res none); expect_rc $? 1 "a row with no verdict: $out"
out=$(python3 "$off" corpus c.jsonl short.res short.res none); expect_rc $? 1 "a row with no verdict on both sides: $out"; expect_has "$out" "1 rows have no verdict on a side" "a row with no verdict on both sides"
# A row both reject with another class passes only when `changed` lists it with head's whole answer; one that either accepts never does.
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
co 1 head.res base.res 'a OWN OK a reason => ANS\n'; expect_has "$out" "CHANGED a: OWN -> OK" "newly accepted, listed"
co 1 base.res short.res 'b OWN GONE a reason => ANS\n'; expect_has "$out" "CHANGED b: OWN -> GONE" "no verdict, listed"
printf '["a", []]\n["b", [["CRASH", "x"]]]\n' >crash.res; co 1 base.res crash.res 'b OWN CRASH a reason => x\n'; expect_has "$out" "CHANGED b: OWN -> CRASH" "a crash, listed"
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
