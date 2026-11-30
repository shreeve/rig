# tools/pup-slot (Linux only; elsewhere it checks the script parses): a
# board slot pauses a build and close resumes it; a board slot waits, and
# gives up with 75, when too few free 2 MiB blocks remain or a test suite
# runs, leaving nothing paused; a slot's owner's builds run on. Its state, log, block count and the
# processes it may touch are the test's own, so no real build is paused.
# timeout: 90
source "$ROOT/test/cli/_lib.sh"

S=$ROOT/tools/pup-slot
bash -n "$S" || fail "pup-slot does not parse"
[[ $(uname) == Linux && -r /proc/buddyinfo ]] || exit 0

export PUP_SLOT_NOSUDO=1 PUP_SLOT_TICK=1 PUP_SLOT_WAIT=4
export PUP_SLOT_BUILD_RE='[p]upslottest-build' PUP_SLOT_SUITE_RE='[p]upslottest-suite'
export PUP_SLOT_LOG=$PWD/slots.log PUP_SLOT_CORRECTNESS=$PWD/corr
buddy() { echo "Node 0, zone   Normal 1 1 1 1 1 1 1 1 1 $1 0" >"$PWD/buddy"; }
export PUP_SLOT_BUDDYINFO=$PWD/buddy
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
exit 0
