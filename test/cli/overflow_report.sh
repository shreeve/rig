# timeout: 300
# A fault's report always comes out: `error: rig: stack overflow`, or the
# sanitizer's `error: rig: use of freed memory`, after what `print` has
# buffered. Each handler runs on its thread's alternate signal stack and
# flushes that buffer first, which here blocks on a full pipe while
# signals the program handles reach the thread (SIGURG, which preemption
# sends a busy worker every millisecond, and SIGPIPE, which every program
# handles): on Linux a handler that had left that stack to flush had its
# own frames overwritten by the next signal's, and the program ended by
# SIGABRT with no report (docs/internals/INTERNALS.md, "The message"). A
# second overflow, or a panic, on another worker in that time waits for the
# first one's report, and an overflow waits for a panic's.
source "$ROOT/test/cli/_lib.sh"

# One task overflows its stack; given `two`, two at once; given `panic`,
# one, while another panics 2 s later; given `late`, the panic first.
# It says it is ready on stderr before it prints.
cat >dives.rig <<'EOF2'
use std.os
use std.time

fun dive(depth: Int, prev: ?[300000]Int) -> Int
  a = [300000 of depth]
  a[depth % 1000] = prev[0]
  a[0] + dive(depth + 1, ?a)

fun start(wait: Int) -> Int
  time.sleep(ms: wait) catch warn("canceled")
  first = [300000 of 0]
  dive(0, ?first)

fun fails(wait: Int) -> Int
  time.sleep(ms: wait) catch warn("canceled")
  panic("a task failed")

sub main()
  warn("ready")
  print("before")
  args = os.args()
  how = "one"
  if args.len > 1
    how = args[1]
  wait = 0
  if how == "late"
    wait = 400
  ts = Tasks[Int]()
  !ts.add(start(wait)&)
  if how == "two"
    !ts.add(start(0)&)
  if how == "panic"
    !ts.add(fails(2000)&)
  if how == "late"
    !ts.add(fails(0)&)
  print(>ts)
EOF2

# A use of freed memory in a task, written by hand into the emitted
# package, as safe Rig has none to write (test/cli/fault_signal.sh).
cat >freed.rig <<'EOF2'
called fun freed(i: Int) -> Int
  i + 1

sub main()
  warn("ready")
  print("before")
  t = freed(1)&
  print(>t)
EOF2

# blocked.py SECONDS PROGRAM [ARGS]: run it with stdout a full pipe, send it
# signals for that long once it is ready, then read the pipe. Its status is
# the program's, its stdout what the program wrote; the program's stderr is
# err.txt.
cat >blocked.py <<'EOF2'
import os, signal, subprocess, sys, time
r, w = os.pipe()
os.set_blocking(w, False)
full = 0
for size in (4096, 1):
    try:
        while True:
            full += os.write(w, b"." * size)
    except BlockingIOError:
        pass
os.set_blocking(w, True)
p = subprocess.Popen(sys.argv[2:], stdout=w, stderr=open("err.txt", "wb"))
os.close(w)
# Its handlers are in place once it runs `main`; before that a SIGPIPE
# would end it.
end = time.monotonic() + 60
while os.path.getsize("err.txt") == 0 and p.poll() is None:
    if time.monotonic() > end:
        p.kill()
        sys.exit("the program did not start")
    time.sleep(0.01)
end = time.monotonic() + int(sys.argv[1])
while time.monotonic() < end and p.poll() is None:
    time.sleep(0.01)
    p.send_signal(signal.SIGURG)
    p.send_signal(signal.SIGPIPE)
out = b""
while got := os.read(r, 65536):
    out += got
code = p.wait()
sys.stdout.buffer.write(out[full:])
sys.exit(128 - code if code < 0 else code)
EOF2

# report <what> <message> <workers> <seconds> <program> [args...]: it wrote
# what it printed, and the message, once each, and no panic's. With `either`
# set, the report may be the panic's, which may leave output another worker
# is writing unwritten.
report() {
    local what=$1 msg=$2 workers=$3 out rc
    shift 3
    out=$(RIG_WORKERS=$workers quiet python3 -I blocked.py "$@"); rc=$?
    expect_rc $rc 134 "$what ($(head -c 300 err.txt))"
    [[ -n ${either:-} ]] || expect_eq "$out" "before" "stdout of $what"
    [[ -n ${either:-} ]] || expect_eq "$(grep -cF "$msg" err.txt)" 1 "reports of $what ($(head -c 300 err.txt))"
    expect_eq "$(grep -cE "$msg|panic: a task failed" err.txt)" 1 "reports of $what ($(head -c 300 err.txt))"
}

for mode in "" --release; do
    RIG_SANITIZE=0 rig build $mode -o dives dives.rig >build.log 2>&1 || fail $? "build $mode dives.rig: $(cat build.log)"
    over="error: rig: stack overflow"
    report "a task's stack overflow $mode" "$over" 1 1 ./dives
    report "a task's stack overflow beside idle workers $mode" "$over" 3 1 ./dives
    report "two tasks' stack overflows $mode" "$over" 3 1 ./dives two
    report "a stack overflow, then a panic $mode" "$over" 2 3 ./dives panic
    either=1 report "a panic, then a stack overflow $mode" "$over" 3 1 ./dives late
done

RIG_SANITIZE=1 rig emit freed.rig >/dev/null 2>&1 || fail $? "emit freed.rig"
pkg=$RIG_OUT_DIR/programs/freed+RIG_SANITIZE=1
perl -0pi -e 's/(pub noinline fn freed\(i: i64\)[^\n]* i64 \{).*?\n\}/$1\n    const a = rig.defaultAllocator();\n    const b = a.alloc(i64, 4) catch unreachable;\n    a.free(b);\n    return \@as(*volatile i64, \&b[\@intCast(i)]).*;\n}/s' "$pkg/__rig_main.zig"
grep -q 'a.free(b)' "$pkg/__rig_main.zig" || fail $? "the use of freed memory was not written into the package"
(cd "$pkg" && zig_once "$PWD/../freed-debug" -- . -- "${ZIG:-zig}" build-exe -O Debug -femit-bin="$PWD/../freed-debug" __rig_main.zig) >build.log 2>&1 || fail $? "build freed: $(cat build.log)"
report "a task's use of freed memory" "error: rig: use of freed memory" 1 1 "$RIG_OUT_DIR/programs/freed-debug"
exit 0
