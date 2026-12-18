#!/usr/bin/env bash
# Stack traces through preempted code: the trampoline
# in a preempted fiber's trace, and the program's lines, which on the Mac
# need no `.dSYM`. Each program is built
# apart from its timed run, so a loaded machine's slow compile counts
# against the script's limit and not against a run.
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

cat > spin.rig <<'RIG'
use std.task

fun setter(c: *Cell[Int]) -> Int
  !c.add(1)
  1

fun waiter(c: *Cell[Int]) -> Int
  spins = 0
  while c.get() == 0
    spins += 1
  spins % 1

sub main()
  task.set_worker_count(1)
  c = *Cell(0)
  p = setter(+c)&
  q = waiter(+c)&
  print(>q, >p)
RIG

# The trampoline is a frame like a call's: a trace taken where a fiber
# is preempted (`RIG_PREEMPT_TRACE=1`, the first preemption's) walks
# through it into the stopped code and on to the fiber's base. A debug
# build is preempted on arm64 macOS and, built by LLVM, on Linux x86-64,
# where the trampoline's frame describes the stopped stack pointer by an
# expression (`sched.preemptEntryX86`).
case "$(uname -s)/$(uname -m)" in
    Darwin/arm64) entry=preemptEntryArm ;;
    Linux/x86_64) entry=preemptEntryX86 ;;
    *) entry= ;;
esac
if [[ -n $entry ]]; then
    "$RIG" build -o spin spin.rig >build.txt 2>&1 || fail $? "build spin.rig: $(cat build.txt)"
    # The trampoline is a signal frame: its CIE's augmentation has an S
    # (`.cfi_signal_frame`), the program's only one, so an unwinder looks
    # up the stopped instruction itself and not the byte before it. The
    # trace below shows this only when a stop lands where the byte before
    # is another function's; this shows it every run. (A file, not a pipe:
    # grep -q stops early, and under pipefail objdump's broken pipe fails.)
    if command -v objdump >/dev/null; then
        objdump --dwarf=frames spin >frames.txt 2>/dev/null
        grep -Eq 'Augmentation: +"[^"]*S' frames.txt \
            || fail $? "spin.rig: the trampoline is not a signal frame (no CIE with an S)"
    else
        echo "note: no objdump, so the signal frame is not checked"
    fi
    out=$(RIG_PREEMPT_TRACE=1 "$TIMEOUT_CMD" 60 ./spin 2>trace.txt) || fail $? "spin.rig, debug, with the trace: $out $(cat trace.txt)"
    expect_eq "$out" "0 1" "spin.rig, debug, with the trace"
    grep -q " in $entry " trace.txt || fail $? "spin.rig: the trace has no trampoline: $(cat trace.txt)"
    n=$(grep -c " in $entry " trace.txt)
    [[ $n == 1 ]] || fail $? "spin.rig: the trace walks the trampoline $n times: $(head -20 trace.txt)"
    # The frame right after the trampoline is the stopped code, named at
    # the stopped instruction itself (the trampoline is a signal frame):
    # `waiter`, or `turn`, inlined into its loop, where a stop can land.
    stopped=$(awk -v e=" in $entry " 'f && /: 0x[0-9a-f]+ in /{print; exit} index($0,e){f=1}' trace.txt)
    [[ $stopped == *" in waiter "* || $stopped == *" in turn "* ]] || fail $? "spin.rig: the trace does not reach the stopped code: $(cat trace.txt)"
    grep -q ' in fiberMain ' trace.txt || fail $? "spin.rig: the trace stops at the trampoline: $(cat trace.txt)"
fi

# On arm64 macOS a program built to be preempted is linked with its
# program section folded into `__text` (`linkSealed`), whose functions
# get the stabs of functions, so traces place them with no `.dSYM`: a
# panic in the program's code shows its Rig place, and with
# RIG_ZIG_TRACE=1 Zig's line, and no build runs `dsymutil`.
if [[ "$(uname -s)/$(uname -m)" == Darwin/arm64 ]] && command -v dsymutil >/dev/null; then
    cat > boom.rig <<'RIG'

fun deep(xs: ?List[Int], i: Int) -> Int
  xs[i] + 1

fun work(n: Int) -> Int
  xs = List[Int]()
  for i in 0..n
    !xs.push(i)
  deep(?xs, n + 3)

sub main()
  t = work(10)&
  print(>t)
RIG
    "$RIG" build -o boom boom.rig >build.txt 2>&1 || fail $? "build boom.rig: $(cat build.txt)"
    RIG_NO_CRASH_REPORT=1 RIG_ZIG_TRACE=1 "$TIMEOUT_CMD" 60 ./boom >boom.out 2>&1 && fail "boom.rig did not panic: $(cat boom.out)"
    grep -q '^  boom\.rig:3:3 in deep$' boom.out || fail $? "boom.rig: the trace has no place for deep: $(head -30 boom.out)"
    grep -qE '__rig_main\.zig:[0-9]+:[0-9]+: 0x[0-9a-f]+ in deep ' boom.out || fail $? "boom.rig: Zig's trace has no line for deep: $(head -30 boom.out)"
    # No build runs `dsymutil`, the first or the same again, which copies
    # the kept executable.
    mkdir -p fake
    printf '#!/bin/sh\necho "$@" >> %s/dsymutil.log\nexec %s "$@"\n' "$PWD" "$(command -v dsymutil)" > fake/dsymutil
    chmod +x fake/dsymutil
    for k in 1 2; do
        PATH="$PWD/fake:$PATH" "$RIG" build -o boom-bin boom.rig >/dev/null 2>&1 || fail $? "build $k of boom.rig"
    done
    [[ ! -e dsymutil.log ]] || fail $? "dsymutil ran for a sealed build: $(cat dsymutil.log)"
    [[ ! -e boom-bin.dSYM && ! -e boom.dSYM ]] || fail $? "a sealed build has a .dSYM"
fi
