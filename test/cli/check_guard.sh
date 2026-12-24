# The check-speed guard in a release (bench/check/guard.py --wait) never
# passes with the pass times skipped: it takes them on a quiet machine alone,
# waits a bounded time for one, and else fails and says what was in the way,
# which tools/release/guards.sh puts on its last line, the one a red gate
# shows. The machine's state here is stand-ins'; nothing is built or timed.
source "$ROOT/test/cli/_lib.sh"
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
    if os.path.exists("then.json"): os.rename("then.json", "ripsaw.json")
    slow = float(os.environ.get("SLOW", 1))
    return {k[3:]: v * slow for k, v in base.items() if k.startswith("ms.")}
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

# In a release: a quiet machine, and each thing in the way.
LOADS=2 says 0 "typecheck" "quiet" --wait 0.002
expect_eq "$(grep -c measured <<<"$out")" 1 "quiet, measured once"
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
if os.path.exists("late"):
    print("passes: NOT MEASURED, no quiet machine in 15 min: load 9.0 is 5 or more"); sys.exit(1)
P
printf '#!/bin/bash\necho 1\n' >bin/rig; printf '#!/bin/bash\necho 1\n' >bin/sysctl; chmod +x bin/*
out=$(PATH=$PWD/bin:$PATH bash "$ROOT/tools/release/guards.sh" "$PWD/bin/rig" 2>/dev/null); expect_rc $? 0 "guards: $out"
expect_eq "$(tail -n 1 <<<"$out")" "guards GREEN" "guards"
touch late
out=$(PATH=$PWD/bin:$PATH bash "$ROOT/tools/release/guards.sh" "$PWD/bin/rig" 2>/dev/null); expect_rc $? 1 "guards, never quiet: $out"
expect_eq "$(tail -n 1 <<<"$out")" "guards RED: check; pass times not measured, no quiet machine in 15 min: load 9.0 is 5 or more" "guards, never quiet"
expect_has "$out" "guards run: 4" "guards, never quiet"
