# tools/gate-flaky, the rule of docs/internals/process/gates.md ("A
# crash that passes on rerun"): a gate keeps each first-pass death whole
# in a folder of its own that nothing deletes, and a crash (a signal, an
# unexpected panic, a sanitizer finding) whose job passes on rerun leaves
# the gate unresolved (FLAKY-CRASH, exit 3), never GREEN, and so does a
# timeout (FLAKY-HANG, exit 3); a wrong output
# that passes on rerun lets it pass, listed (FLAKY). The jobs here are
# fixtures, each a script that fails its first run and passes its second,
# and the first pass writes .swarm as test/rig.rip does (died/JOB, its
# line of errors.log, kept/JOB/), so no gate and no build is needed.
source "$ROOT/test/cli/_lib.sh"

G=$ROOT/tools/gate-flaky
[ -x "$G" ] || fail $? "no tools/gate-flaky"
export HOME=$PWD/home
mkdir -p "$HOME" fixtures

# A job that crashes once: its first run panics and aborts (SIGABRT,
# status 134), as concurrency-actor.056 did on burst; its second passes.
cat >fixtures/crash.sh <<'SH'
n=$(cat "$1" 2>/dev/null || echo 0); echo $((n + 1)) >"$1"
if [ "$n" = 0 ]; then echo "42 42"; echo "case.rig:21:5: panic: mid" >&2; kill -ABRT $$; fi
echo "caught task.Error.panicked"
SH
# A job that prints the wrong output once, then the right one.
cat >fixtures/wrong.sh <<'SH'
n=$(cat "$1" 2>/dev/null || echo 0); echo $((n + 1)) >"$1"
if [ "$n" = 0 ]; then echo 2; else echo 1; fi
SH
# A job that hangs past its time limit once, then passes, as a lost
# wakeup would.
cat >fixtures/hang.sh <<'SH'
n=$(cat "$1" 2>/dev/null || echo 0); echo $((n + 1)) >"$1"
if [ "$n" = 0 ]; then exec sleep 30; fi
echo done
SH
T=${TIMEOUT_CMD:-$(command -v timeout || command -v gtimeout)}

# One job's run as test/rig.rip's `test` verb checks it (exit 0 and the
# output wanted); a death goes into .swarm as rig.rip writes it.
job() {  # job ID FIXTURE WANT
    local id=$1 fx=$2 want=$3 out err code msg ended=null k=.swarm/kept/$1
    out=$("$T" 2 bash "fixtures/$fx.sh" "state.$id" 2>err.txt); code=$?; err=$(cat err.txt)
    if [[ $code -eq 124 ]]; then msg="timed out after 2s"; code=null ended='"timed out after 2s"'
    elif [[ $code -ne 0 ]]; then msg="expected exit 0, got $code: $(head -1 err.txt)"
    elif [[ $out != "$want" ]]; then msg="output differs at line 1: expected \"$want\", got \"$out\""
    else return 0; fi
    msg="t.rig.test:1 test \"$id\": $msg"
    : >".swarm/died/$id"
    echo "$id: $msg" >>.swarm/errors.log
    mkdir -p "$k"
    echo "$id: $msg" >"$k/reason.txt"
    printf '{"verb": "test", "name": "%s", "opts": {"seeds": "20"}, "args": [], "out": "%s\\n"}\n' "$id" "$want" >"$k/case.json"
    printf '{"cmd": ["bash", "fixtures/%s.sh"], "env": {"RIG_SANITIZE": "1", "RIG_SEED": "7"}, "expect": null, "code": %s, "ended": %s}\n' "$fx" "$code" "$ended" >"$k/run-1.json"
    printf '%s\n' "$out" >"$k/run-1.stdout"; printf '%s\n' "$err" >"$k/run-1.stderr"
    printf '{"job": "%s", "rig": "%s/bin/rig", "rig_sha256": "0123", "loadavg": ["9.00"]}\n' "$id" "$ROOT" >"$k/job.json"
}
pass() {  # pass ID:FIXTURE:WANT...: a fresh .swarm, each job run once
    rm -rf .swarm; mkdir -p .swarm/died .swarm/kept
    local j; for j in "$@"; do IFS=: read -r id fx want <<<"$j"; job "$id" "$fx" "$want"; done
    ls .swarm/died
}

# 1. A crash on the first run that passes on the second: not green.
rm -f state.*
dead=$(pass "concurrency-actor.056:crash:caught task.Error.panicked")
expect_eq "$dead" "concurrency-actor.056" "the crash died on the first run"
D=$HOME/gate-logs/flaky/0123456789-1
out=$("$G" keep .swarm "$D" --workers 8 --root "$ROOT" 2>&1) || fail $? "keep: $out"
expect_has "$out" "gate-flaky: crash concurrency-actor.056" "keep classifies the crash"
expect_has "$out" "kept the first failure of 1 job(s) in $D (" "keep names the folder and its size"
for f in reason.txt case.json run-1.json run-1.stdout run-1.stderr job.json gate.txt class.txt; do
    [ -s "$D/concurrency-actor.056/$f" ] || fail $? "the kept folder lacks $f"
done
expect_has "$(cat "$D/concurrency-actor.056/run-1.stderr")" "case.rig:21:5: panic: mid" "the first run's stderr, kept"
expect_has "$(cat "$D/concurrency-actor.056/run-1.json")" '"RIG_SEED": "7"' "the seed, kept"
g=$(cat "$D/concurrency-actor.056/gate.txt")
for k in "host:" "uptime:" "workers: 8" "head:" "rig:" "rig sha256:"; do expect_has "$g" "$k" "gate.txt's $k"; done
dead=$(pass "concurrency-actor.056:crash:caught task.Error.panicked")
expect_eq "$dead" "" "the rerun passed"
out=$("$G" verdict "$D" $dead 2>&1)
expect_rc $? 3 "a crash that passed on rerun leaves the gate needing triage"
expect_has "$out" "FLAKY-CRASH concurrency-actor.056: " "the FLAKY-CRASH line"
expect_has "$out" "1 FLAKY-CRASH" "the count"
expect_has "$out" "first failures kept in $D (" "the verdict names the folder and its size"
grep -q GREEN <<<"$out" && fail "a FLAKY-CRASH verdict says GREEN: $out"
expect_has "$(cat "$D/concurrency-actor.056/run-1.stderr")" "panic: mid" "the rerun left the first failure as it was"
# Text only, the binary named by path and sha256, never copied.
for f in "$D"/concurrency-actor.056/*; do
    grep -Iq . "$f" || fail $? "a kept file is not text: $f"
done
expect_has "$g" "rig: $ROOT/bin/rig" "the binary's path"
[ -e "$D/concurrency-actor.056/rig" ] && fail "a copy of the binary was kept"
# Each host's own $HOME/gate-logs/flaky/, which nothing deletes.
grep -qF 'kept=$HOME/gate-logs/flaky/$S10-$$' "$ROOT/tools/burst-core" || fail $? "burst-core keeps elsewhere than \$HOME/gate-logs/flaky/SHA10-PID"
grep -Eq '^ *tools/gate-flaky (keep|verdict) ' "$ROOT/tools/burst-core" || fail $? "burst-core does not run tools/gate-flaky"
grep -Eq 'rm |rmtree|unlink|remove' "$G" && fail "tools/gate-flaky deletes something"
out=$("$G" keep .swarm "$D" 2>&1)
expect_rc $? 0 "a second keep with no deaths"
mkdir -p .swarm/died; : >.swarm/died/concurrency-actor.056; echo "concurrency-actor.056: again" >.swarm/errors.log
out=$("$G" keep .swarm "$D" 2>&1)
expect_rc $? 0 "a keep over a kept job"
expect_has "$(cat "$D/concurrency-actor.056~2/reason.txt")" "again" "a job kept again goes in a fresh folder"
expect_has "$(cat "$D/concurrency-actor.056/reason.txt")" "panic: mid" "a kept job is never overwritten"

# 2. A wrong output once, then right: the gate passes, the job listed.
rm -f state.*
E=$HOME/gate-logs/flaky/0123456789-2
pass concurrency-sets.019:wrong:1 >/dev/null
out=$("$G" keep .swarm "$E" --workers 8 2>&1) || fail $? "keep: $out"
expect_has "$out" "gate-flaky: fail concurrency-sets.019" "keep classifies a wrong output"
dead=$(pass concurrency-sets.019:wrong:1)
expect_eq "$dead" "" "the rerun passed"
out=$("$G" verdict "$E" $dead 2>&1)
expect_rc $? 0 "a wrong output that passed on rerun lets the gate pass"
expect_has "$out" "FLAKY concurrency-sets.019: " "the FLAKY line"
grep -q "^FLAKY-CRASH" <<<"$out" && fail "a wrong output called a crash: $out"
expect_has "$(cat "$E/concurrency-sets.019/run-1.stdout")" "2" "its first output, kept"

# 2b. A hang once, then a pass: not green either (FLAKY-HANG).
rm -f state.*
H=$HOME/gate-logs/flaky/0123456789-4
dead=$(pass std-net.006:hang:done)
expect_eq "$dead" "std-net.006" "the hang died on the first run"
out=$("$G" keep .swarm "$H" --workers 8 --root "$ROOT" 2>&1) || fail $? "keep: $out"
expect_has "$out" "gate-flaky: hang std-net.006" "keep classifies the hang"
expect_has "$(cat "$H/std-net.006/run-1.json")" '"ended": "timed out after 2s"' "the hang's run, kept"
dead=$(pass std-net.006:hang:done)
expect_eq "$dead" "" "the rerun passed"
out=$("$G" verdict "$H" $dead 2>&1)
expect_rc $? 3 "a hang that passed on rerun leaves the gate needing triage"
expect_has "$out" "FLAKY-HANG std-net.006: " "the FLAKY-HANG line"
expect_has "$out" "1 FLAKY-HANG" "the count"
grep -q GREEN <<<"$out" && fail "a FLAKY-HANG verdict says GREEN: $out"

# 3. A job that dies twice is the gate's failure, not a flake.
out=$("$G" verdict "$D" concurrency-actor.056 2>&1)
expect_rc $? 0 "a job that died again"
grep -q "^FLAKY" <<<"$out" && fail "a job that died twice listed as a flake: $out"

# 4. A clean run: nothing kept, no lines, status 0.
rm -f state.*
F=$HOME/gate-logs/flaky/0123456789-3
pass concurrency-sets.019:wrong:2 >/dev/null
[[ -z $(ls .swarm/died) ]] || fail $? "the clean run died"
out=$("$G" keep .swarm "$F" 2>&1) || fail $? "keep on a clean run: $out"
expect_eq "$out" "" "keep on a clean run"
[ -e "$F" ] && fail "a clean run made a kept folder"
out=$("$G" verdict "$F" 2>&1) || fail $? "verdict on a clean run: $out"
expect_eq "$out" "" "verdict on a clean run"

# 5. How a reason reads, by the lines of errors.log, the real ones first.
while IFS='|' read -r want line; do
    got=$(printf '%s\n' "$line" | "$G" classify | cut -d' ' -f1)
    expect_eq "$got" "$want" "the class of: $line"
done <<'LINES'
crash|concurrency-actor.056: concurrency-actor.rig.test:1226 test "a panic on an actor's task stops what its method started": expected exit 0, got 134: a_panic_on_an_actor_s_task_stops_what_its_method_started.rig:21:5: panic: mid
fail|cli.dense_actors: test/cli/dense_actors.sh:1 script "dense_actors": FAIL: sanitized stops run 2: stops.rig:21:5: panic: mid
fail|t056.x: t.rig.test:1 test "a": expected exit 0, got 1: t056.rig:21:5: panic: mid
capacity|q.009: q.rig.test:1 test "g": queue and run deadline exceeded after 3700.0s
hang|cli.blocking_cancel: test/cli/blocking_cancel.sh:1 script "blocking_cancel": timed out after 120s
hang|std-net.012: std-net.rig.test:348 test "net tasks share a listener": timed out after 10s
hang|cli.y: test/cli/y.sh:1 script "y": exit 124: ripsaw: timeout
fail|cli.task_spread: test/cli/task_spread.sh:1 script "task_spread": FAIL: free tasks did not spread: CPU time over wall time was 10/10 (local tasks: 7/10), expected at least 1.5
fail|concurrency-sets.019: concurrency-sets.rig.test:399 test "sets all generic fun": output differs at line 1: expected "1", got "2"
crash|std-x.001: std-x.rig.test:1 test "x": killed by signal SIGSEGV (11) after 0.3s
crash|std-x.002: std-x.rig.test:9 test "y": memory leak detected: 1 block
crash|fail-x.003: fail-x.rig.test:4 fail "z": the compiler crashed: thread 1 panic: reached unreachable code
crash|oracle.a: test/oracle/a:1 oracle "a": exit 137 (SIGKILL: out of memory or external kill)
crash|cli.x: test/cli/x.sh:1 script "x": exit 139: Segmentation fault at address 0x0
fail|runtime-panic.004: runtime-panic.rig.test:7 bomb "b": expected panic "index out of bounds", exited 0
crash|runtime-panic.005: runtime-panic.rig.test:9 bomb "c": expected panic "one"; got: c.rig:3:5: panic: two
crash|runtime-panic.006: runtime-panic.rig.test:11 bomb "d": expected panic "one"; got: Segmentation fault at address 0x8
fail|runtime-exit.007: runtime-exit.rig.test:2 test "e": expected exit 134, got 1: no
fail|output-x.008: output-x.rig.test:1 test "f": output differs at line 2: expected "panic: a", got "panic: b"
LINES

# 6. A kept run decides past its reason, by its exit status first: an
# abort the case did not ask for is a crash, one a `bomb` asks for is
# not, unless its panic is another; a panic's report alone (a task caught
# it) is not, at exit 0 or 1; a sanitizer finding is, at any status and
# any verb.
k=.swarm/kept/k
mkrun() {  # mkrun VERB EXIT CODE STDERR REASON
    rm -rf .swarm; mkdir -p .swarm/died "$k"; : >.swarm/died/k
    echo "k: k.rig.test:1 $1 \"k\": $5" >.swarm/errors.log; cp .swarm/errors.log "$k/reason.txt"
    printf '{"verb": "%s", "opts": {%s}, "args": [], "out": "1\\n"}\n' "$1" "$2" >"$k/case.json"
    printf '{"expect": null, "code": %s, "ended": null}\n' "$3" >"$k/run-1.json"
    printf '%b\n' "$4" >"$k/run-1.stderr"; : >"$k/run-1.stdout"
}
n=10
while IFS='|' read -r want verb opts code err reason; do
    mkrun "$verb" "$opts" "$code" "$err" "$reason"
    n=$((n + 1)); out=$("$G" keep .swarm "$HOME/gate-logs/flaky/0123456789-$n" 2>&1)
    expect_has "$out" "gate-flaky: $want k" "kept run: $verb exit $code, $reason"
done <<'RUNS'
crash|test||134|k.rig:2:3: panic: mid|stderr differs
fail|bomb||134|k.rig:2:3: panic: two|stderr differs
crash|bomb||139|Segmentation fault at address 0x0|stderr differs
fail|test||0|k.rig:2:3: panic: mid|stderr differs
crash|test||0|error: rig: use of freed memory at address 0x10|stderr differs
fail|test|"exit": "3"|3|k.rig:2:3: panic: mid|stderr differs
crash|script||134||exit 134:
fail|test||1|k.rig:21:5: panic: mid\n  k.rig:21:5 in S.work|expected exit 0, got 1: k.rig:21:5: panic: mid
crash|bomb||134|k.rig:3:5: panic: index out of bounds|expected panic "mid"; got: k.rig:3:5: panic: index out of bounds
crash|script||1|FAIL: output differs\nerror: rig: use of freed memory at 0x10|FAIL: output differs
fail|script||1||FAIL: bomb: expected [134], got [1]: t.rig:2:3: panic: two
RUNS

# 7. Ripsaw's queue deadline is the host's load: listed, not triage.
mkrun test "" null "" "queue and run deadline exceeded after 3700.0s"
C=$HOME/gate-logs/flaky/0123456789-99
"$G" keep .swarm "$C" >/dev/null 2>&1
out=$("$G" verdict "$C" 2>&1)
expect_rc $? 0 "a queue deadline that passed on rerun"
expect_has "$out" "FLAKY k: capacity: " "the capacity line"
# 8. A script's program that a signal ends: `fail $?` passes the status
# on, also when the message runs commands of its own, so the gate sees a
# crash, not a wrong output (as cli.dense_actors' aborts were).
rc=0; ( out=$(sh -c 'kill -ABRT $$' | cat) || fail $? "run: $(echo detail)" ) >/dev/null || rc=$?
expect_rc "$rc" 134 "fail after a program a signal ended"
rc=0; ( false || fail $? "plain: $(sh -c 'kill -ABRT $$')" ) >/dev/null 2>&1 || rc=$?
expect_rc "$rc" 1 "fail after a plain failure, a message that aborts"
rc=0; ( yes | head -1 >/dev/null; (exit 141) || fail $? "a broken pipe" ) >/dev/null || rc=$?
expect_rc "$rc" 1 "SIGPIPE is not a crash"
exit 0
