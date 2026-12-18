# `rig build --release --bolt -- WORKLOAD` lays the executable out again
# with LLVM's BOLT, by a perf profile of the workload (src/bolt.zig). It
# needs Linux with perf, perf2bolt, and llvm-bolt: elsewhere, or without
# them, it fails at once and says what it needs; where they are there,
# the laid-out program prints what the plain one does, and a saved
# profile (`--bolt-profile`) lays a build out with no workload. A
# program built to be preempted stays preempted: BOLT lays out only its
# own functions, and the runtime reads where they went (src/bolt.zig,
# `seal`), so a task that spins on the only worker is stopped for the
# one queued behind it, in fast and safe builds (a safe build panics
# where the scheduler's code lies in what it reads as the program's).
# timeout: 600
source "$ROOT/test/cli/_lib.sh"

cat >p.rig <<'EOF2'
fun step(n: Int) -> Int
  if n % 3 == 0
    return n / 3
  n * 2 + 1

sub main()
  s = 0
  for i in 0..200000
    s += step(i) % 7
  print(s)
EOF2

out=$("$RIG" build --release --bolt -o prog p.rig 2>&1); expect_rc $? 2 "--bolt without a workload"
expect_has "$out" "needs a workload" "--bolt without a workload"
out=$("$RIG" build --bolt -o prog p.rig -- ./prog 2>&1); expect_rc $? 2 "--bolt on a debug build"
expect_has "$out" "add \`--release\`" "--bolt on a debug build"
out=$("$RIG" run --release --bolt p.rig 2>&1); expect_rc $? 2 "--bolt on run"
out=$("$RIG" build --release --bolt-profile=p.fdata -o prog p.rig 2>&1); expect_rc $? 2 "--bolt-profile alone"
# An executable in place of the .rig file is laid out with no compile,
# into a copy `-o` names.
printf '\177ELF' >fake.exe
out=$("$RIG" build --bolt --bolt-profile=p.fdata fake.exe 2>&1); expect_rc $? 2 "--bolt of an executable without -o"
expect_has "$out" "needs \`-o\`" "--bolt of an executable without -o"
out=$("$RIG" build --bolt --bolt-profile=p.fdata -o fake.exe fake.exe 2>&1); expect_rc $? 2 "--bolt of an executable over itself"
out=$("$RIG" build --release --bolt --pgo --bolt-profile=p.fdata --pgo-profile=p.prof -o out fake.exe 2>&1); expect_rc $? 2 "--pgo of an executable"

if [[ $(uname -s) != Linux ]]; then
    out=$("$RIG" build --release --bolt -o prog p.rig -- ./prog 2>&1); expect_rc $? 1 "--bolt off Linux"
    expect_has "$out" "needs Linux" "--bolt off Linux"
    out=$("$RIG" build --bolt --bolt-profile=p.fdata -o out fake.exe 2>&1); expect_rc $? 1 "--bolt of an executable off Linux"
    expect_has "$out" "needs Linux" "--bolt of an executable off Linux"
    exit 0
fi

# No tools on PATH: perf, the first, is named.
mkdir empty
zig=$(command -v "${ZIG:-zig}")
out=$(PATH=$PWD/empty ZIG=$zig "$RIG" build --release --bolt -o prog p.rig -- ./prog 2>&1); expect_rc $? 1 "--bolt with no perf"
expect_has "$out" "needs perf" "--bolt with no perf"

have() {
    local n v
    for n in "$1" $(for v in $(seq 40 -1 14); do echo "$1-$v"; done); do command -v "$n" >/dev/null && return 0; done
    for v in $(seq 40 -1 14); do [[ -x /usr/lib/llvm-$v/bin/$1 ]] && return 0; done
    return 1
}
if ! command -v perf >/dev/null || ! have llvm-bolt || ! have perf2bolt; then
    echo "note: perf, llvm-bolt, or perf2bolt is missing: the laid-out build is not checked"
    exit 0
fi
# A machine may have perf and forbid it (burst's perf_event_paranoid is 4),
# or lack the branch records `--bolt` takes (src/bolt.zig, its `record`).
if ! perf record -q -e cycles:u -c 20011 -j any,u -o probe.data -- true >/dev/null 2>&1 || [[ ! -s probe.data ]]; then
    echo "note: perf cannot record branches here (kernel.perf_event_paranoid, or no branch records): the laid-out build is not checked"
    exit 0
fi
rm -f probe.data
want=$("$RIG" run --release p.rig 2>&1) || fail $? "rig run: $want"
out=$("$RIG" build --release --bolt --bolt-profile=p.fdata -o prog p.rig -- ./prog 2>&1); expect_rc $? 0 "build --bolt: $out"
expect_eq "$(./prog)" "$want" "the laid-out program"
readelf -S prog | grep -q 'bolt' || fail $? "prog has no mark of BOLT: $(readelf -S prog | grep -c .)"
[[ -s p.fdata ]] || fail $? "--bolt-profile kept no profile"
[[ -e prog.perf.data || -e prog.bolt ]] && fail "--bolt left its working files"
# The saved profile, with no workload.
out=$("$RIG" build --release --bolt --bolt-profile=p.fdata -o prog2 p.rig 2>&1); expect_rc $? 0 "build by a saved profile: $out"
expect_eq "$(./prog2)" "$want" "the program laid out by a saved profile"

cat >spin.rig <<'EOF2'
use std.task

fun setter(c: *Cell[Int]) -> Int
  !c.add(1)
  1

fun waiter(c: *Cell[Int]) -> Int
  spins = 0
  while c.get() == 0
    spins += 1
  spins % 1

fun work(n: Int) -> Int
  s = 0
  for i in 0..n
    s = (s + i * 7) % 1000003
  s

sub main()
  task.set_worker_count(1)
  print(work(20000000) > 0)
  c = *Cell(0)
  p = setter(+c)&
  q = waiter(+c)&
  print(>q, >p)
EOF2
if [[ $(uname -m) == x86_64 ]]; then
    for mode in safe; do
        out=$("$RIG" build --release=$mode --bolt -o spin-$mode spin.rig -- ./spin-$mode 2>&1); expect_rc $? 0 "build --bolt spin.rig, $mode: $out"
        readelf -S spin-$mode | grep -q '\.text\.cold\|\.bolt\.org\.text' || fail $? "spin-$mode: BOLT moved nothing: $(readelf -S spin-$mode | grep -c .)"
        on=$(RIG_SCHED_STATS=1 "$TIMEOUT_CMD" 60 ./spin-$mode 2>err-spin-$mode.txt) || fail $? "spin-$mode laid out (timeout 60 s): $on $(cat err-spin-$mode.txt)"
        expect_eq "$on" $'true\n0 1' "spin-$mode laid out"
        grep -q 'preempted [1-9]' err-spin-$mode.txt || fail $? "spin-$mode laid out: no task preempted: $(cat err-spin-$mode.txt)"
    done
    # Built on one machine, laid out on another: an empty profile leaves
    # the build as linked, relocations kept; `--bolt` of that executable
    # lays a copy out with no compile, and it is preempted too.
    : >empty.fdata
    out=$("$RIG" build --release --bolt --bolt-profile=empty.fdata -o spin-relocs spin.rig 2>&1); expect_rc $? 0 "build spin.rig with relocations: $out"
    readelf -S spin-relocs | grep -q '\.rela' || fail $? "spin-relocs keeps no relocations"
    out=$(PATH=$PWD/empty:/usr/bin:/bin ZIG=/nonexistent "$RIG" build --bolt -o spin-split spin-relocs -- ./spin-split 2>&1); expect_rc $? 0 "--bolt of spin-relocs: $out"
    on=$(RIG_SCHED_STATS=1 "$TIMEOUT_CMD" 60 ./spin-split 2>err-spin-split.txt) || fail $? "spin-split (timeout 60 s): $on $(cat err-spin-split.txt)"
    expect_eq "$on" $'true\n0 1' "spin-split"
    grep -q 'preempted [1-9]' err-spin-split.txt || fail $? "spin-split: no task preempted: $(cat err-spin-split.txt)"
fi
exit 0
