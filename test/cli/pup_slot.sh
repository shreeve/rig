# tools/pup-slot (Linux only; elsewhere it checks the script parses): a
# board slot pauses a build and close resumes it; a board slot waits, and
# gives up with 75, when too few free 2 MiB blocks remain or a test suite
# runs, leaving nothing paused; a slot's owner's builds run on; no slot pauses a mete task, a
# slot of either kind waits while mete runs one (also after compacting) or can't be read, and
# counts the tasks mete starts in it. Its state, log, block count, mete pool and the processes it may touch
# are the test's own, so no real build is paused, and it runs pup-slot under another name, so a
# real `pup-slot board` never takes the test's board slots for real ones.
# timeout: 120
source "$ROOT/test/cli/_lib.sh"

bash -n "$ROOT/tools/pup-slot" || fail "pup-slot does not parse"
[[ $(uname) == Linux && -r /proc/buddyinfo ]] || exit 0
ln -s "$ROOT/tools/pup-slot" pupslottest-slot
S=$PWD/pupslottest-slot

export PUP_SLOT_NOSUDO=1 PUP_SLOT_TICK=1 PUP_SLOT_WAIT=4
export PUP_SLOT_BUILD_RE='[p]upslottest-build' PUP_SLOT_SUITE_RE='[p]upslottest-suite'
export PUP_SLOT_OPEN_RE='^ *[0-9]+ pupslottest-open [^ ]+ [^ ]+ (board|ab)( |$)'
# A stand-in for `mete status`: the pool in ./pool (none while it is
# empty) running the tasks in ./run, its folder ./metehome, so the test
# never reads a real pool, which may be running the test itself. From the
# call numbered in ./flip on, it reports one task more.
cat >fake-mete <<'EOF'
#!/bin/bash
d=${0%/*}
n=$(($(cat "$d/calls" 2>/dev/null || echo 0) + 1)); echo $n >"$d/calls"
p=$(cat "$d/pool" 2>/dev/null)
[[ -n $p ]] || { echo "pool: not running (start it with \`mete pool\`), folder $d/metehome"; exit 0; }
r=$(cat "$d/run"); [[ -s $d/flip ]] && ((n >= $(cat "$d/flip"))) && r=$((r + 1))
printf 'pool: running (pid %s), 8 workers, folder %s\n\nrunning: %s of 8\n' "$p" "$d/metehome" "$r"
EOF
chmod +x fake-mete; : >pool; mkdir metehome; : >metehome/log
export PUP_SLOT_METE=$PWD/fake-mete PUP_SLOT_METE_HOME=$PWD/metehome
export PUP_SLOT_LOG=$PWD/slots.log PUP_SLOT_CORRECTNESS=$PWD/corr
buddy() { echo "Node 0, zone   Normal 1 1 1 1 1 1 1 1 1 $1 0" >"$PWD/buddy"; }
export PUP_SLOT_BUDDYINFO=$PWD/buddy
msnow() { local t=${EPOCHREALTIME/[.,]/}; echo "${t%???}"; }
# However the test ends, its slots' guards end, or they would pause the
# builds of its next run.
trap 'rm -f "$PWD"/t*/slot-active' EXIT
pstate() { ps -o stat= -p "$1" | cut -c1; }
# named PID NAME: wait (50 ms at a time, up to 5 s) until PID has exec'd as NAME.
named() { local i; for ((i = 0; i < 100; i++)); do [[ $(ps -o args= -p "$1" 2>/dev/null) == "$2"* ]] && return 0; sleep 0.05; done; fail "$2 never started"; }

bash -c 'exec -a pupslottest-build sleep 60' &
b=$!
named $b pupslottest-build

# A board slot with room pauses the build; close resumes it.
buddy 100
export PUP_SLOT_TMP=$PWD/t1; mkdir -p "$PUP_SLOT_TMP"
out=$("$S" open 7 5 board "a test"); rc=$?
expect_rc $rc 0 "a board slot opens"
expect_has "$out" "slot 7 (board) open" "the open line"
expect_eq "$(pstate $b)" T "the build is paused"
expect_has "$("$S" state)" "blocks=100" "state"
expect_has "$("$S" state)" "paused=1 running=0 late=0" "state counts the paused, the running and the late"
# A build that starts in the slot: the guard pauses it and counts it late.
bash -c 'exec -a pupslottest-build sleep 60' &
l=$!
for _ in $(seq 120); do [[ $(pstate $l) == T ]] && break; sleep 0.05; done
expect_eq "$(pstate $l)" T "a build started in the slot is paused"
for _ in $(seq 60); do [[ $("$S" state) == *late=1* ]] && break; sleep 0.05; done
expect_has "$("$S" state)" "late=1" "and counted late"
out=$("$S" close 7); rc=$?
expect_rc $rc 0 "close"
expect_eq "$(pstate $b)" S "the build is resumed"
expect_eq "$(pstate $l)" S "the late build is resumed"
expect_has "$("$S" state)" "slot=none paused=0" "a closed slot's state names no slot"
kill $l
expect_has "$("$S" state)" "running=1" "a resumed build counts as running"
expect_has "$(cat slots.log)" 'open 7 board 5min label="a test" blocks=100' "the log"
expect_has "$(cat slots.log)" 'o9=Normal:100 o10=Normal:0 frag=fragmented' "the log records orders 9 and 10 and a fragmented slot"
expect_has "$(cat slots.log)" 'close 7 early blocks=' "the close is logged"

# Too few free blocks: it gives up with 75 and leaves the build running.
buddy 10
export PUP_SLOT_TMP=$PWD/t2; mkdir -p "$PUP_SLOT_TMP"
out=$("$S" open 8 5 board 2>&1); rc=$?
expect_rc $rc 75 "a board slot without room"
expect_has "$out" "only 10 free 2 MiB blocks" "the reason"
expect_eq "$(pstate $b)" S "nothing left paused"
[[ ! -e $PUP_SLOT_TMP/slot-active ]] || fail "a slot opened without room"

# Room held at order 10 (4 MiB blocks, two 2 MiB blocks each) and in every
# zone counts: 10 + 2*25 in Normal and 4 in DMA32 make 64.
printf 'Node 0, zone    DMA32 1 1 1 1 1 1 1 1 1 4 0\nNode 0, zone   Normal 1 1 1 1 1 1 1 1 1 10 25\n' >"$PWD/buddy"
expect_has "$("$S" state)" "blocks=64" "order 10 and every zone count"

# Per zone, and the threshold (PUP_SLOT_MIN_O9) from the environment.
printf 'Node 0, zone    DMA32 1 1 1 1 1 1 1 1 1 4 0\nNode 0, zone   Normal 1 1 1 1 1 1 1 1 1 300 25\n' >"$PWD/buddy"
export PUP_SLOT_TMP=$PWD/t4a; mkdir -p "$PUP_SLOT_TMP"
out=$("$S" open 6 5 board 2>&1); rc=$?
expect_rc $rc 0 "a roomy slot opens"
[[ $out != *WARNING* ]] || fail "a slot with 304 order-9 blocks warned"
"$S" close 6 >/dev/null
expect_has "$(cat slots.log)" 'o9=DMA32:4,Normal:300 o10=DMA32:0,Normal:25 frag=ok' "per-zone orders, not fragmented"
export PUP_SLOT_TMP=$PWD/t4b; mkdir -p "$PUP_SLOT_TMP"
out=$(PUP_SLOT_MIN_O9=400 "$S" open 5 5 board 2>&1); rc=$?
expect_rc $rc 0 "a fragmented slot still opens"
expect_has "$out" "WARNING slot 5 is fragmented: 304 free order-9 blocks (< 400)" "the warning"
"$S" close 5 >/dev/null
expect_has "$(tail -1 slots.log)" 'close 5 early' "closed"
expect_has "$(grep 'open 5' slots.log)" 'frag=fragmented' "the threshold is the environment's"

# A test suite running: it waits rather than pausing the suite's builds.
buddy 100
bash -c 'exec -a pupslottest-suite sleep 60' &
s=$!
named $s pupslottest-suite
export PUP_SLOT_TMP=$PWD/t3; mkdir -p "$PUP_SLOT_TMP"
out=$("$S" open 9 5 board 2>&1); rc=$?
expect_rc $rc 75 "a slot while a suite runs"
expect_has "$out" "test suites running (PIDs $s)" "the reason"
expect_eq "$(pstate $b)" S "nothing paused while a suite runs"
kill $s

# A running correctness build: a board slot waits for it; a file whose
# start time is not its PID's (a reused PID) counts for nothing.
mkdir -p corr
bash -c 'exec -a pupslottest-corr sleep 60' &
c=$!
named $c pupslottest-corr
start=$(sed 's/^.*) //' /proc/$c/stat | awk '{ print $20 }')
echo "run $start" >corr/$c
export PUP_SLOT_TMP=$PWD/t4; mkdir -p "$PUP_SLOT_TMP"
out=$("$S" open 10 5 board 2>&1); rc=$?
expect_rc $rc 75 "a board slot while a correctness build runs"
expect_has "$out" "correctness builds running (PIDs $c)" "the reason"
echo "run 1" >corr/$c
export PUP_SLOT_TMP=$PWD/t5; mkdir -p "$PUP_SLOT_TMP"
out=$("$S" open 11 5 board); rc=$?
expect_rc $rc 0 "a stale correctness file is ignored"
"$S" close 11 >/dev/null
[[ -e corr/$c ]] || fail "pup-slot removed a file it does not own"
kill $c

# A slot's own job: the builds under PUP_SLOT_OWNER run on, at open and
# when they start inside the slot; every other build is paused.
bash -c 'exec -a pupslottest-build sleep 60 & wait' &
o=$!
for _ in $(seq 100); do ob=$(pgrep -P $o) && break; sleep 0.05; done
named $ob pupslottest-build
export PUP_SLOT_TMP=$PWD/t6; mkdir -p "$PUP_SLOT_TMP"
out=$(PUP_SLOT_OWNER=$o "$S" open 12 5 ab); rc=$?
expect_rc $rc 0 "an ab slot with an owner opens"
expect_eq "$(pstate $ob)" S "the owner's build runs on"
expect_eq "$(pstate $b)" T "another build is paused"
bash -c 'exec -a pupslottest-build sleep 60' &
l=$!
for _ in $(seq 120); do [[ $(pstate $l) == T ]] && break; sleep 0.05; done
expect_eq "$(pstate $l)" T "a build outside the owner, started in the slot, is paused"
expect_eq "$(pstate $ob)" S "the owner's build still runs"
"$S" close 12 >/dev/null
[[ ! -e $PUP_SLOT_TMP/pup-slot/owner ]] || fail "close left the owner behind"
expect_eq "$(pstate $b)" S "close resumes the other build"
kill $l $ob $o $b 2>/dev/null; kill -CONT $l $ob $b 2>/dev/null

# mete: no slot pauses a process inside a mete task (a descendant of the
# pool) nor a waiting `mete run`. A slot of either kind waits while mete
# runs a task, and counts a task that starts in it.
bash -c 'exec -a pupslottest-build sleep 60' &
b=$!
named $b pupslottest-build
bash -c 'exec -a "mete run -l t:t -- pupslottest-build" sleep 60' &
w=$!
named $w "mete run"
# The pool runs a task (a shell) whose child builds, as a real task's do.
bash -c 'bash -c "exec -a pupslottest-build sleep 60 & wait" & wait' &
pool=$!
for _ in $(seq 100); do task=$(pgrep -P $pool) && mb=$(pgrep -P $task) && break; sleep 0.05; done
named $mb pupslottest-build
echo $pool >pool; echo 1 >run
export PUP_SLOT_TMP=$PWD/t7; mkdir -p "$PUP_SLOT_TMP"
out=$("$S" open 13 5 ab 2>&1); rc=$?
expect_rc $rc 75 "an ab slot while mete runs a task"
expect_has "$out" "mete tasks running (1)" "the reason"
expect_eq "$(pstate $b)" S "nothing paused while mete runs"
echo 0 >run; echo 0 >calls; echo 2 >flip
out=$(PUP_SLOT_WAIT=0 "$S" open 13 5 ab 2>&1); rc=$?
expect_rc $rc 75 "an ab slot whose mete starts a task as it compacts"
expect_has "$out" "mete tasks running (1) after compacting" "the reason"
: >flip
out=$("$S" open 13 5 ab); rc=$?
expect_rc $rc 0 "an ab slot opens on an idle pool"
expect_eq "$(pstate $mb)" S "it pauses no process inside a mete task"
expect_eq "$(pstate $w)" S "nor a waiting mete run"
expect_eq "$(pstate $b)" T "and pauses a build outside mete"
out=$("$S" board); rc=$?
expect_rc $rc 0 "board: an ab slot is open"
expect_has "$out" "ab slot 13 is open" "which"
echo 1 >run
expect_has "$("$S" state)" "paused=1 running=1 late=0" "a mete task in it counts as running"
"$S" close 13 >/dev/null
expect_eq "$(pstate $b)" S "close resumes the build"
"$S" board >/dev/null; rc=$?
expect_rc $rc 1 "no slot open or waiting"
export PUP_SLOT_TMP=$PWD/t8; mkdir -p "$PUP_SLOT_TMP"
out=$("$S" open 14 5 board 2>&1); rc=$?
expect_rc $rc 75 "a board slot while mete runs a task"
expect_has "$out" "mete tasks running (1)" "the reason"
expect_eq "$(pstate $b)" S "nothing paused while mete runs"
echo 0 >run
# A task that starts while the opener pauses and compacts: mete's second
# read (the first is the check before pausing) reports it.
echo 0 >calls; echo 2 >flip
export PUP_SLOT_TMP=$PWD/t10; mkdir -p "$PUP_SLOT_TMP"
out=$(PUP_SLOT_WAIT=0 "$S" open 16 5 board 2>&1); rc=$?
expect_rc $rc 75 "a board slot whose mete starts a task as it compacts"
expect_has "$out" "mete tasks running (1) after compacting" "the reason"
expect_eq "$(pstate $b)" S "the paused build is resumed"
: >flip
echo "1 start 1 t:t before" >>metehome/log
export PUP_SLOT_TMP=$PWD/t9; mkdir -p "$PUP_SLOT_TMP"
out=$("$S" open 15 5 board); rc=$?
expect_rc $rc 0 "a board slot opens on an idle pool"
expect_eq "$(pstate $b)" T "it pauses a build outside mete"
expect_eq "$(pstate $mb)" S "never one inside a mete task"
expect_eq "$(pstate $w)" S "nor a waiting mete run"
out=$("$S" board); rc=$?
expect_rc $rc 0 "board: a board slot is open"
expect_has "$out" "board slot 15 is open" "which"
expect_has "$("$S" state)" "running=0 late=0 mete=0" "an idle pool, and no task started since the open"
echo 1 >run; echo "$(msnow) start 1 t:t one" >>metehome/log
expect_has "$("$S" state)" "paused=1 running=1 late=0 mete=1" "a mete task in a board slot runs on and counts"
"$S" close 15 >/dev/null
expect_has "$(tail -1 slots.log)" "close 15 early" "closed"
expect_has "$(tail -1 slots.log)" "mete_started=1" "the close counts the tasks mete started"
expect_eq "$(pstate $b)" S "close resumes the build"
# A flag with no slot of pup-slot's behind it (a race part made it):
# board answers busy, and state counts no mete starts, even from a mark
# left behind (as an older close left it).
g=$(cat "$PUP_SLOT_TMP/pup-slot/watcher")
touch "$PUP_SLOT_TMP/slot-active"
for _ in $(seq 60); do kill -0 $g 2>/dev/null || break; sleep 0.05; done
kill -0 $g 2>/dev/null && fail "a closed slot's guard runs on under a new flag"
echo "$PWD/metehome/log 0 0" >"$PUP_SLOT_TMP/pup-slot/mete-log"
expect_has "$("$S" state)" "mete=0" "no count outside an open slot"
expect_has "$("$S" state)" "slot=race paused=0" "nor the closed slot's number or pauses"
out=$("$S" board); rc=$?
expect_rc $rc 0 "board: a flag with no slot behind it"
expect_has "$out" "a race holds the machine" "which"
rm -f "$PUP_SLOT_TMP/slot-active"
export PUP_SLOT_TMP=$PWD/t13; mkdir -p "$PUP_SLOT_TMP"; touch "$PUP_SLOT_TMP/slot-active"
"$S" board >/dev/null; rc=$?
expect_rc $rc 0 "board: a flag with no kind file"
rm -f "$PUP_SLOT_TMP/slot-active"

# A pool that seems to run (its folder is there) but can't be read: a
# slot of either kind waits.
export PUP_SLOT_METE=$PWD/no-such-mete
for k in board ab; do
    export PUP_SLOT_TMP=$PWD/t11-$k; mkdir -p "$PUP_SLOT_TMP"
    out=$("$S" open 17 5 $k 2>&1); rc=$?
    expect_rc $rc 75 "a slot ($k) while mete can't be read"
    expect_has "$out" "WARNING cannot read" "the warning"
    expect_has "$out" "mete's pool can't be read" "the reason"
    expect_eq "$(pstate $b)" S "nothing paused"
done
export PUP_SLOT_METE=$PWD/fake-mete
kill $b $w $mb $task $pool 2>/dev/null

# board: an opener that waits counts, of either kind.
for k in ab "board x"; do
    bash -c "exec -a 'pupslottest-open 99 5 $k' sleep 60" &
    o=$!
    named $o pupslottest-open
    out=$("$S" board); rc=$?
    expect_rc $rc 0 "a waiting opener ($k)"
    expect_has "$out" "a slot waits to open (PIDs $o)" "which"
    kill $o; wait $o 2>/dev/null
done

# Without a slot (a race run inside `cpuq drain`): mete-idle waits for an
# idle pool, and state --since counts the tasks mete started after a mark.
echo $$ >pool; echo 1 >run
out=$("$S" mete-idle 1 2>&1); rc=$?
expect_rc $rc 75 "mete-idle while mete runs a task"
expect_has "$out" "mete tasks running (1)" "the reason"
echo 0 >run
"$S" mete-idle 1; rc=$?
expect_rc $rc 0 "mete-idle on an idle pool"
m=$("$S" mete-mark)
expect_eq "$m" "$(wc -c <metehome/log | tr -d ' ')" "the mark is where mete's log ends"
expect_has "$("$S" state --since "$m")" "mete=0 mete_started=0" "nothing started since the mark"
echo "$(msnow) start 3 t:t two" >>metehome/log
echo "$(msnow) end 3 t:t two exit 0 0.010s" >>metehome/log
expect_has "$("$S" state --since "$m")" "mete_started=1" "a task started since the mark"
"$S" state --since x >/dev/null 2>&1; rc=$?
expect_rc $rc 2 "a MARK is a number"
exit 0
