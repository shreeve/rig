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
gamma | pup | - | ^gamma GREEN$ | ran ([0-9]+) | 10 | x
G
for g in alpha beta gamma; do
    printf '#!/bin/bash\necho %s >>"$HOME/order"\n[ -f "$HOME/%s.sh" ] && . "$HOME/%s.sh"\necho "ran 12"; echo "%s GREEN"\n' $g $g $g $g >tools/release/run/$g
done
for h in burst pup; do
    mkdir -p "$h/.local/bin"
    printf '#!/bin/bash\ncat "$HOME/ripsaw.json"\n' >"$h/.local/bin/ripsaw"
    echo '{"jobs": [{"label": "emdb:x", "id": 7, "waiting": 0, "running": 2}]}' >"$h/ripsaw.json"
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
*commits/main*) echo 89abcdef89abcdef89abcdef89abcdef89abcdef ;;
*tarball*) mkdir -p "$T/ball/top/tools"; touch "$T/ball/top/tools/x"; tar -czf - -C "$T/ball" top ;;
*burst-core*) echo '#!/bin/bash' ;;
*commits/*) x=${a#*commits/}; echo "${x%% *}" ;;
esac
S
chmod +x bin/*
export T RELEASE_SSH=$T/bin/ssh RELEASE_HOSTS="burst pup" RELEASE_WAIT=1 RELEASE_POLL=0.2 PATH=$T/bin:$PATH
rg() { "$T/tools/release-gates" "$@" 2>&1; }
begin() { rg start $SHA main --base v0.0.1 "$@"; }
B=$T/burst/gate-logs/release P=$T/pup/gate-logs/release

# ---- It refuses beside a Rig or Trig run, and starts nothing on any host.
echo '{"jobs": [{"label": "trig:unit", "id": 9, "waiting": 3, "running": 0}]}' >pup/ripsaw.json
out=$(begin); expect_rc $? 2 "a live Trig suite: $out"
expect_has "$out" "pup is busy: trig:unit run 9 3" "a live Trig suite"
[ ! -e "$B/$S10" ] || fail "a refused start left a folder on burst"
echo '{"jobs": []}' >pup/ripsaw.json
echo "  77 bash -s $SHA burst-core" >pup/ps.txt
out=$(begin); expect_rc $? 2 "a live driver: $out"
expect_has "$out" "pup is busy: driver PID 77" "a live driver"
rm pup/ps.txt; touch pup.down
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

# ---- A gate by hand, and a host that does not answer, are never a pass.
echo 'delta | hand | - | - | - | - | x' >>tools/release/gates
out=$(rg status $SHA); expect_rc $? 1 "a gate by hand: $out"
expect_has "$out" "NOT A RELEASE PASS $SHA: delta" "a gate by hand"
sed -i.bak '/^delta/d' tools/release/gates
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
