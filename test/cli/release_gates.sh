# tools/release-gates runs every release gate, and says so when one did not
# run: the gate list is gates.md's own; a gate is GREEN only with status 0,
# its green line, and its floor; a dead gate, a gate by hand, and a host
# that does not answer are never a pass; a second start runs only what has
# no status; a live Rig suite or another release's lock refuses the start;
# and tools/burst-core honours the lock. Its hosts here are folders, with
# stand-ins for ssh, gh, and ripsaw.
source "$ROOT/test/cli/_lib.sh"
unset RIPSAW_ACTIVE; no_release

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
expect_has "$out" "still for an independent reviewer who did not write the change, before the tag: Trig's sign-off" "what a pass leaves to a reviewer"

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

BASE_PIN=1111111111111111111111111111111111111111
# ---- --private: the commit is only in this clone. GitHub is never asked for it, and every gate's git finds it under Rig's address.
(
    mkdir priv && cp -R tools priv/ && cd priv || exit 1
    g() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
    printf '#!/bin/bash\n' >tools/burst-core
    git init -q -b main . && git add . && g commit -qm public && git clone -q --bare . "$T/hub.git"
    git remote add origin "$T/hub.git" && git fetch -q origin && echo secret >secret && git add secret && g commit -qm private
)
SHA=$(git -C priv rev-parse HEAD) S10=${SHA:0:10}
# Trig's pin of it is a commit of a clone too, and has no PR.
(
    g() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
    git init -q -b main trigc && cd trigc && mkdir tools && echo "$BASE_PIN" >tools/rig-pin && git add . && g commit -qm public || exit 1
    git clone -q --bare . "$T/trighub.git" && git remote add origin "$T/trighub.git" && git fetch -q origin
    echo "$SHA" >tools/rig-pin && g commit -qam pin
)
PINC=$(git -C trigc rev-parse HEAD)
cat >bin/sshp <<'S'
#!/bin/bash
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0="url.$T/hub.git.insteadOf" GIT_CONFIG_VALUE_0=git@github.com:shreeve/rig.git
export GIT_CONFIG_KEY_1="url.$T/trighub.git.insteadOf" GIT_CONFIG_VALUE_1=git@github.com:shreeve/trig.git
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
# A pin that is a commit: the gates find it as PR 0 and as a branch of Trig, as Trig's tools/gate-merge and setup-pup look for it.
cat >>pup/gamma.sh <<'S'
[ "$PIN" = 0 ] || exit 1
git clone -q git@github.com:shreeve/trig.git "$d/t" && git -C "$d/t" fetch -q --no-prune origin "+pull/$PIN/head:refs/remotes/pr/$PIN" || exit 1
for r in "refs/remotes/pr/$PIN" "origin/$PIN_BRANCH"; do [ "$(git -C "$d/t" rev-parse "$r")" = "$PIN_SHA" ] || exit 1; done
[ "$(git -C "$d/t" ls-remote origin "refs/pull/$PIN/head" | cut -f1)" = "$PIN_SHA" ] && git -C "$d/b" fetch -q https://github.com/shreeve/trig.git "$PIN_SHA" || exit 1
echo "pinned $(git -C "$d/t" show "$PIN_SHA:tools/rig-pin")"
S
cp gh.log gh.before
# Ten characters: nine of a commit may all be digits, which is a PR's number.
for odd in "--pin $PINC" "--pin ${PINC:0:10}" "--private --pin ${PINC:0:10}" "--private --pin 5"; do
    out=$(TRIG_CLONE=$T/trigc prg start $SHA rel --base v0.0.1 $odd --afresh); expect_rc $? 2 "$odd: $out"
    expect_has "$out" "--pin is" "$odd"
done
cmp gh.log gh.before || fail "a refused pin was asked of GitHub: $(cat gh.log)"
out=$(TRIG_CLONE=$T/trigc prg start $SHA rel --base v0.0.1 --private --pin "$(git -C trigc rev-parse HEAD~)" --afresh); expect_rc $? 2 "a pin commit of another Rig: $out"
expect_has "$out" "pins $BASE_PIN, not $SHA" "a pin commit of another Rig"
for i in $(seq 50); do [ -e "$B/LOCK" ] || [ -e "$P/LOCK" ] || break; sleep 0.2; done
out=$(TRIG_CLONE=$T/trigc prg start $SHA rel --base v0.0.1 --private --pin $PINC --afresh); expect_rc $? 0 "a private pin: $out"
out=$(prg wait $SHA); expect_rc $? 0 "gates with a private pin: $out $(cat "$P/$S10/gamma.log")"
expect_has "$out" "pin PR 0 $PINC" "a private pin is among the inputs"
expect_has "$(cat "$P/$S10/gamma.log")" "pinned $SHA" "a private pin"
grep -qE "$SHA|$PINC" gh.log && fail "a private pin was named to GitHub: $(cat gh.log)"
for r in hub:$SHA trighub:$PINC; do git -C "${r%%:*}.git" cat-file -e "${r#*:}" 2>/dev/null && fail "a private commit reached GitHub's stand-in ${r%%:*}"; done
out=$(prg clean $SHA); for r in rig trig; do [ ! -e "$P/$S10/$r.git" ] || fail "clean left the private copy of $r: $out"; done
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

# ---- same-rigs: the gates that build this commit's self-check Rig hold their files against the first build's.
mkdir -p "$W/one" "$W/two" "$W/c"; echo r | tee "$W/one/rig" >"$W/two/rig"; echo o | tee "$W/one/rig-oracle" >"$W/two/rig-oracle"
sr() { bash "$ROOT/tools/release/run/same-rigs" "$W/c" "$W/$1" 2>&1; }
command -v sha256sum >/dev/null || { mkdir -p "$W/bin"; printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' >"$W/bin/sha256sum"; chmod +x "$W/bin/sha256sum"; PATH=$W/bin:$PATH; }
out=$(sr one); expect_rc $? 0 "same-rigs, the first build: $out"
out=$(sr two); expect_rc $? 0 "same-rigs, the same files: $out"
echo x >"$W/two/rig-oracle"
out=$(sr two); expect_rc $? 1 "same-rigs, another rig-oracle: $out"
expect_has "$out" "has other files than the first build" "same-rigs"
out=$(sr one); expect_rc $? 0 "same-rigs, a refusal keeps the first build's sums: $out"
rm "$W/two/rig"; out=$(sr two); expect_rc $? 1 "same-rigs, no rig: $out"

# ---- proofs-ran: the gate `proofs` counts the programs compared, never the jobs.
mkdir -p "$W/co/bin"; cp "$W/one/rig" "$W/one/rig-oracle" "$W/co/bin/"
pr() { bash "$ROOT/tools/release/run/proofs-ran" "$W/c" "$W/co/bin" 2>&1; }
out=$(pr); expect_rc $? 0 "proofs-ran, nothing compared: $out"; expect_has "$out" "proofs compared: 0 programs" "proofs-ran, nothing compared"
mkdir -p "$W/co/.zig-cache/rig-tests/proofs-ran"; touch "$W/co/.zig-cache/rig-tests/proofs-ran/a" "$W/co/.zig-cache/rig-tests/proofs-ran/b"
out=$(pr); expect_rc $? 0 "proofs-ran, two compared: $out"; expect_has "$out" "proofs compared: 2 programs" "proofs-ran, two compared"
echo x >"$W/co/bin/rig"; out=$(pr); expect_rc $? 1 "proofs-ran, another rig: $out"

# ---- A limit given to start reaches the gates; with none, the gates are given none.
echo 'echo "max ${RIG_VIEWS_MAX:-none} ${RIG_PROJ_MAX:-none}" >>"$HOME/max"' >burst/alpha.sh
for want in "none none" "7 9"; do
    [ "$want" = "7 9" ] && export RIG_VIEWS_MAX=7 RIG_PROJ_MAX=9 || unset RIG_VIEWS_MAX RIG_PROJ_MAX
    out=$(begin --afresh); expect_rc $? 0 "a start with the limits $want: $out"; out=$(rg wait $SHA); expect_rc $? 0 "the limits $want: $out"
    expect_eq "$(tail -1 burst/max)" "max $want" "the limits a gate sees"
    for i in $(seq 50); do [ -e "$B/LOCK" ] || [ -e "$P/LOCK" ] || break; sleep 0.2; done
done
