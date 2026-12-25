# The check-speed guard in a release (bench/check/guard.py --wait) never
# passes with the pass times skipped: it takes them on a quiet machine alone,
# waits a bounded time for one, and else fails and says what was in the way,
# which tools/release/guards.sh puts on its last line, the one a red gate
# shows. The machine's state here is stand-ins'; nothing is built or timed.
source "$ROOT/test/cli/_lib.sh"
no_release
unset RIPSAW_RUN

mkdir bin
printf '#!/bin/bash\ncat ripsaw.json\n' >bin/ripsaw
# The list of processes, with this one and its parent the busiest of all.
cat >bin/ps <<'S'
#!/bin/bash
echo "$PPID 77 99.0 /usr/bin/python3"
echo "77 1 88.0 /bin/bash"
cat ps.txt
S
chmod +x bin/*
cat >guard.py <<'P'
import os, sys
sys.path.insert(0, os.environ["ROOT"] + "/bench/check")
sys.dont_write_bytecode = True
import guard
sys.platform = "darwin"
base = guard.read_base()
def count(rig, d, n):
    name = os.path.basename(d)
    return int(base["instructions"]) if name == "workload" else 10**6 * int(name.split("_")[1])
def times(rig, d, n):
    print("measured")
    if "NONE" in os.environ: return {}
    if os.path.exists("then.json"): os.rename("then.json", "ripsaw.json")
    slow = float(os.environ.get("SLOW", 1))
    found = {k[3:]: v * slow for k, v in base.items() if k.startswith("ms.")}
    found.pop(os.environ.get("GONE"), None)
    if "EXTRA" in os.environ: found["new_pass"] = 1.0
    return found
if "BASE" in os.environ: guard.BASE = os.environ["BASE"]
loads = [float(x) for x in os.environ["LOADS"].split()]
os.getloadavg = lambda: (loads.pop(0) if len(loads) > 1 else loads[0], 0, 0)
guard.fewest_instructions, guard.pass_times = count, times
guard.time.sleep = lambda s, sleep=guard.time.sleep: sleep(0.01)
guard.main()
P
# says STATUS TEXT WHAT ARG...: the guard ends with STATUS and prints TEXT.
says() {
    local status=$1 text=$2 what=$3; shift 3
    out=$(PATH=$PWD/bin:$PATH python3 guard.py --rig /none "$@" 2>&1)
    expect_rc $? "$status" "$what: $out"
    expect_has "$out" "$text" "$what"
}
quiet() { echo '{"running": true, "jobs": []}' >ripsaw.json; echo "500 1 3.0 /usr/sbin/mds" >ps.txt; }
missing="passes: NOT MEASURED, no quiet machine in 0.002 min: "

# By hand: the times on a machine with little load, and skipped above it.
quiet
LOADS=2 says 0 "typecheck" "by hand"
LOADS=5.2 says 0 "passes: skipped, load 5.2 is 5 or more" "by hand, loaded"
LOADS=2 SLOW=1.5 says 1 "REGRESSION" "by hand, slower"

# Asked for help, it prints its usage and measures nothing.
for by in --help -h "--update --help"; do
    LOADS=2 says 0 "usage: bench/check/guard.py" "help ($by)" $by
    [[ $out != *measured* && $out != *"n to 8n: exponent"* ]] || fail "help ($by) measured: $out"
done

# In a release: a quiet machine, and each thing in the way.
LOADS=2 says 0 "typecheck" "quiet" --wait 0.002
expect_eq "$(grep -c '^measured$' <<<"$out")" 1 "quiet, measured once"
expect_has "$out" "beside the passes: before: none; after: none" "quiet"
LOADS=2 SLOW=1.5 says 1 "REGRESSION" "quiet, slower" --wait 0.002
LOADS=5.2 says 1 "${missing}load 5.2 is 5 or more" "a load" --wait 0.002
echo "501 1 99.9 /usr/libexec/spotlightknowledged" >>ps.txt
LOADS=2 says 0 "typecheck" "one busy process" --wait 0.002
expect_has "$out" "beside the passes: before: spotlightknowledged at 99.9% of a CPU; after: spotlightknowledged at 99.9% of a CPU" "one busy process"
echo "502 1 50.0 /usr/libexec/mdworker" >>ps.txt
LOADS=2 says 0 "typecheck" "one busy process, and one at half a CPU" --wait 0.002
echo "503 1 51.2 /usr/libexec/fseventsd" >>ps.txt
LOADS=2 says 1 "${missing}busy processes take 151% of a CPU, more than 150%" "two busy processes" --wait 0.002
expect_has "$out" "beside the passes: spotlightknowledged at 99.9% of a CPU, fseventsd at 51.2% of a CPU" "two busy processes"
quiet; echo '{"running": true, "jobs": [{"label": "emdb:x", "id": 7, "waiting": 3, "running": 0}]}' >ripsaw.json
LOADS=2 says 1 "${missing}job emdb:x, 3 live or waiting" "a job that waits" --wait 0.002
RIPSAW_RUN=7 LOADS=2 says 0 "typecheck" "the job the guard runs in" --wait 0.002
: >ripsaw.json; LOADS=2 says 1 "${missing}could not read ripsaw status" "a ripsaw that prints nothing" --wait 0.002
echo '{"running": false}' >ripsaw.json; LOADS=2 says 0 "typecheck" "no pool" --wait 0.002
expect_lacks() { ! grep -qF -- "$2" <<<"$1" || fail "$3: has [$2] in: $1"; }

# Green only when every pass is measured and compared: no times read, a pass
# gone or new, and a baseline without times are red, by hand too.
quiet; grep -v '^ms\.' "$ROOT/bench/check/guard.txt" >bare.txt
for by in "" "--wait 0.002"; do
    LOADS=2 says 0 "passes: all 9 measured and compared" "all ($by)" $by
    LOADS=2 NONE=1 says 1 "passes: NOT MEASURED, rig check --time printed none" "no times read ($by)" $by
    LOADS=2 GONE=lower says 1 "passes: NOT COMPARED, not in both rig check --time and guard.txt: lower" "a pass gone ($by)" $by
    LOADS=2 EXTRA=1 says 1 "passes: NOT COMPARED, not in both rig check --time and guard.txt: new_pass" "a new pass ($by)" $by
    LOADS=2 BASE=$PWD/bare.txt says 1 "passes: NOT COMPARED, not in both rig check --time and guard.txt: lex_and_parse, resolve" "a baseline with no times ($by)" $by
done

# --update writes a whole baseline or none.
cp "$ROOT/bench/check/guard.txt" new.txt
LOADS=5.2 BASE=$PWD/new.txt says 1 "not updating the baseline without the pass times: no quiet machine" "an update, never quiet" --update --wait 0.002
LOADS=2 NONE=1 BASE=$PWD/new.txt says 1 "not updating the baseline without the pass times: rig check --time printed none" "an update, no times read" --update
cmp new.txt "$ROOT/bench/check/guard.txt" || fail $? "a refused update wrote guard.txt"
LOADS=2 SLOW=2 BASE=$PWD/new.txt says 0 "guard: wrote" "an update" --update --wait 0.002
expect_eq "$(grep -c '^ms\.' new.txt)" 9 "an update's times"

# It waits, and times taken while a job came are not counted.
quiet; LOADS="9 9 9 2" says 0 "passes: waiting" "a load that goes" --wait 1
expect_has "$out" "typecheck" "a load that goes"
quiet; echo '{"running": true, "jobs": [{"label": "emdb:x", "id": 7, "waiting": 0, "running": 1}]}' >then.json
LOADS=2 says 1 "${missing}job emdb:x" "a job that came meanwhile" --wait 0.002
expect_has "$out" "measured" "a job that came meanwhile"
expect_lacks "$out" "typecheck" "a job that came meanwhile"

# guards.sh: it asks for the wait, and its last line has the reason.
for g in hash text json; do mkdir -p bench/$g; echo 'print("fine")' >bench/$g/guard.py; done
mkdir bench/check
cat >bench/check/guard.py <<'P'
import os, sys
assert sys.argv[1:] == ["--rig", os.environ["RIG"], "--wait", "15"], sys.argv
said = open("said").read()
print(said)
sys.exit("NOT MEASURED" in said or "REGRESSION" in said)
P
printf '#!/bin/bash\necho 1\n' >bin/rig; printf '#!/bin/bash\necho 1\n' >bin/sysctl; chmod +x bin/*
echo "passes: all 9 measured and compared" >said
out=$(PATH=$PWD/bin:$PATH bash "$ROOT/tools/release/guards.sh" "$PWD/bin/rig" 2>/dev/null); expect_rc $? 0 "guards: $out"
expect_eq "$(tail -n 1 <<<"$out")" "guards GREEN" "guards"
echo "passes: NOT MEASURED, no quiet machine in 15 min: load 9.0 is 5 or more" >said
out=$(PATH=$PWD/bin:$PATH bash "$ROOT/tools/release/guards.sh" "$PWD/bin/rig" 2>/dev/null); expect_rc $? 1 "guards, never quiet: $out"
expect_eq "$(tail -n 1 <<<"$out")" "guards RED: check; passes: NOT MEASURED, no quiet machine in 15 min: load 9.0 is 5 or more" "guards, never quiet"
expect_has "$out" "guards run: 4" "guards, never quiet"
echo "passes: skipped, load 5.2 is 5 or more" >said
out=$(PATH=$PWD/bin:$PATH bash "$ROOT/tools/release/guards.sh" "$PWD/bin/rig" 2>/dev/null); expect_rc $? 1 "guards, a guard that ends with 0 and no times: $out"
expect_eq "$(tail -n 1 <<<"$out")" "guards RED: check; passes: not said to be measured and compared" "guards, a guard that ends with 0 and no times"
printf 'lower 20.0 ms (baseline 10.0)  REGRESSION\npasses: all 9 measured and compared\n' >said
out=$(PATH=$PWD/bin:$PATH bash "$ROOT/tools/release/guards.sh" "$PWD/bin/rig" 2>/dev/null); expect_rc $? 1 "guards, a slower pass: $out"
expect_eq "$(tail -n 1 <<<"$out")" "guards RED: check" "guards, a slower pass"
