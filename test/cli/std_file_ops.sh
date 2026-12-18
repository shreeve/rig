# std.file's layer of operations: append, rename, mkdir, remove, unlink,
# rmdir, exists,
# open and create giving a File read and written as a net.Stream is,
# an open of a FIFO that does not wait for its writer (`wait: false`),
# missing parents made only with `parents: true`, each failure a
# file.Error; and every call a fallible waiting point, failing in a
# task past its deadline or canceled. In debug (sanitized) and --release.
# timeout: 300
# builds: shared
source "$ROOT/test/cli/_lib.sh"

cat >ops.rig <<'EOF2'
use std.file

sub copy(from: ?String, to: ?String)!
  if file.open(from)! as src
    dst = file.create(to, parents: true)!
    buf = String()
    while (!src).read(!buf, 3)! > 0
      (!dst).write(buf)!
      buf = String()

sub main()!
  file.mkdir("d")!
  file.write("d/a.txt", "hello")!
  file.append("d/a.txt", " world")!
  file.append("d/new/b.txt", "b") catch |e|
    print("append with no parent", e)
  file.append("d/new/b.txt", "b", parents: true)!
  print(file.read("d/a.txt")! ?? String("none"), file.read("d/new/b.txt")! ?? String("none"))
  file.mkdir("d/x/y/z") catch |e|
    print("mkdir with no parent", e)
  file.mkdir("d/x/y/z", parents: true)!
  file.mkdir("d/x/y")!
  file.mkdir("d/x/y", parents: true)!
  file.mkdir("d/a.txt") catch |e|
    print("mkdir on a file", e)
  file.mkdir("d/a.txt", parents: true) catch |e|
    print("mkdir parents on a file", e)
  _ = file.create("d/q/f.txt") catch |e|
    print("create with no parent", e)
  print(file.exists("d/a.txt")!, file.exists("d/x")!, file.exists("d/none")!, file.exists("d/link")!, file.exists("d/a.txt/x")!)
  file.rename("d/a.txt", "d/c.txt")!
  print(file.read("d/a.txt")! == none, file.read("d/c.txt")! ?? String("none"))
  file.rename("d/nothing", "d/c2.txt") catch |e|
    print("rename nothing", e)
  _ = file.remove("d/x") catch |e|
    print("remove a full directory", e)
    false
  print(file.remove("d/x/y/z")!, file.remove("d/x/y/z")!, file.remove("d/c.txt")!)
  copy("d/new/b.txt", "d/copy/b2.txt")!
  file.write("d/long.txt", "0123456789abcdef")!
  copy("d/long.txt", "d/long2.txt")!
  print(file.read("d/copy/b2.txt")! ?? String("none"), file.read("d/long2.txt")! ?? String("none"))
  print(file.open("d/none.txt")! == none)
  if file.open("d")! as dir
    got = String()
    _ = (!dir).read(!got, 10) catch |e|
      # The descriptor's path is absolute, so only its tail is printed.
      match e
        .is_directory(:path) => print("read a directory file.Error.is_directory", path.ends_with("/d"))
        _ => print("read a directory", e)
      0
  file.remove("d/link")!
  if file.read_dir("d")! as es
    for e in es
      print(" ", e.name, e.kind)
EOF2

# `unlink` removes anything but a directory, a link itself and not what
# it names; `rmdir` only an empty directory. Each is one system call, so
# where the systems differ (a trailing `/`), each gives its own answer.
cat >rm.rig <<'EOF2'
use std.file

sub main()!
  print(file.unlink("u/f")!, file.unlink("u/link")!, file.unlink("u/fifo")!, file.unlink("u/none")!)
  print(file.exists("u/d")!, file.exists("u/link")!)
  _ = file.rmdir("u/full") catch |e|
    print("rmdir a full directory", e)
    false
  _ = file.rmdir("u/elink") catch |e|
    print("rmdir a link to a directory", e)
    false
  slash = file.rmdir("u/elink/") catch |e|
    print("rmdir link/", e)
    false
  print("rmdir link/", slash, file.exists("u/e")!)
  dir = file.unlink("u/d/") catch |e|
    print("unlink dir/", e)
    false
  print("unlink dir/", dir)
  print(file.rmdir("u/d")!, file.rmdir("u/d")!, file.rmdir("u/none")!, file.exists("u/full/x")!)
EOF2

# Past a deadline, or canceled, a call fails before it reaches the pool;
# and a call already waiting on the pool, here opening a FIFO no one
# writes, ends its wait at the deadline or the cancel, and the call
# itself ends then too, so the program ends with none left waiting. A
# canceled task sleeps for a minute, far longer than a loaded machine
# delays the cancel, so only the cancel can end its wait; the last line
# checks that no wait lasted anywhere near as long.
cat >stop.rig <<'EOF2'
use std.file
use std.time

fun late() -> Int!
  time.sleep(ms: 10) catch |e|
    print("sleep", e)
  _ = file.read("f.txt")!
  0

fun waits() -> Int!
  time.sleep(60)!
  file.write("never.txt", "x")!
  0

fun slow() -> Int!
  (file.read("fifo")! ?? String()).len

# A File read a few bytes at a time on the pool, from a task.
fun reads() -> String!
  got = String()
  if file.open("h.txt")! as f
    while (!f).read(!got, 4)! > 0
      pass
  got

fun slow_within() -> Int!
  time.within(ms: 50, f: slow)!

sub main()!
  file.write("f.txt", "x")!
  file.write("h.txt", "hello world")!
  h = reads()&
  print(>h!)
  print(time.within(ms: 1, f: late) catch |e| -1)
  t = waits()&
  print(<t.cancel() catch |e| -2)
  print(file.read("never.txt")! == none)
  t0 = time.Stopwatch.start()
  print(slow_within() catch |e| -3)
  r = slow()&
  time.sleep(ms: 50)!
  print(<r.cancel() catch |e| -4)
  print(t0.elapsed() < time.duration(30))
EOF2

# A FIFO opened with `wait: false`, which no writer has opened: the open
# returns at once and reads its end. Then a writer opens it and waits
# before writing: a read waits for the bytes, in the read, since the
# File is not left nonblocking, or, on macOS, where a FIFO's is, in a
# poll. An open that waits for a
# writer that never comes is stopped by its deadline, and the writer the
# program opens then lets the abandoned open end.
cat >fifo.rig <<'EOF2'
use std.file
use std.time

fun opens() -> Int!
  if file.open("p")! as f
    return 1
  0

fun opens_within() -> Int!
  time.within(ms: 100, f: opens)!

sub main()!
  f = file.open("p", wait: false)! ?? return
  buf = String()
  print((!f).read(!buf, 10)!)
  file.write("opened", "")!
  while not file.exists("ready")!
    time.sleep(ms: 10)!
  print((!f).read(!buf, 10)!, buf)
  print((!f).read(!buf, 10)!)
  # From a task, so the scheduler runs the open on its pool.
  t = opens_within()&
  _ = >t catch |e|
    print(e)
    -1
  file.append("p", "x")!
  time.sleep(ms: 300)!
EOF2

# FIFOs whose writers wait in their opens before the program reads them,
# from a task and from `main`: each read takes its writer's bytes, as a
# read that opens nothing until its open waits on the pool does. And a
# FIFO no one writes, which `exists`, `stat`, `realpath`, and `read_dir`
# of its directory look at without opening it, so none waits.
cat >fiforead.rig <<'EOF2'
use std.file

fun got(path: ?String) -> String!
  file.read(path)! ?? String()

fun looks() -> Bool!
  s = file.stat("q/idle")! ?? return false
  real = file.realpath("q/idle")! ?? return false
  entries = file.read_dir("q")! ?? return false
  file.exists("q/idle")! and s.kind == file.Kind.other and real.len > 6 and entries.len == 3

sub main()!
  t = got("q/w")&
  print(>t!)
  print(got("q/w2")!)
  l = looks()&
  print(>l!, looks()!)
EOF2

# FIFOs read whole, each as a blocking read would, whoever comes first:
# a reader before its writer (`late`); a writer that opens and writes
# nothing (`empty`); more than a full pipe's 64 KiB, its writer first
# (`big`) and, from a task, its reader first (`big2`); and a writer that
# writes twice, a while apart, and leaves (`pieces`).
cat >fifomore.rig <<'EOF2'
use std.file

fun got(path: ?String) -> String!
  file.read(path)! ?? String("none")

sub main()!
  print(got("r/late")!)
  empty = got("r/empty")!
  print(empty.len)
  big = got("r/big")!
  print(big.len)
  t = got("r/big2")&
  big2 = >t!
  print(big2.len)
  print(got("r/pieces")!)
EOF2

# FIFOs whose writers open them and leave, writing nothing, as their
# readers wait: each read comes to the end. Eight readers at once, 500
# reads each, each read's writer a task that opens a moment after the
# read may have begun to wait. On macOS a read parked in the kernel can
# miss such a writer's leaving and wait for good.
cat >fifoleave.rig <<'EOF2'
use std.file
use std.time

# Opens the FIFO `e/f{k}` to write, and closes it having written nothing.
sub leave(k: Int, i: Int)!
  time.sleep(us: i % 4 * 100)!
  file.write(`e/f{k}`, "")!

# Reads the FIFO `e/f{k}` `rounds` times: how many reads came to the end.
fun ends(k: Int, rounds: Int) -> Int!
  n = 0
  for i in 0..rounds
    t = leave(k, i)&
    n += 1 if (file.read(`e/f{k}`)! ?? String("none")).len == 0
    >t!
  n

sub main()!
  ts = List[Task[Int!]]()
  for k in 0..8
    !ts.push(ends(k, 500)&)
  total = 0
  while !ts.pop() as t
    total += >t!
  print(total)
EOF2

# A stdin the program inherits not blocking, as a parent may leave it:
# a read waits for the bytes in a poll, as a blocking read would, and
# reads the end once the writer leaves.
cat >nbstdin.rig <<'EOF2'
use std.io

sub main()!
  f = io.stdin()
  got = String()
  n = (!f).read(!got, 10)!
  while n > 0
    n = (!f).read(!got, 10)!
  print(got)
EOF2

# In a directory the program may not write; root may, so it is left out
# then.
cat >denied.rig <<'EOF2'
use std.file

sub make()!
  f = file.create("ro/g.txt")!
  (!f).write("x")!

sub main()
  file.append("ro/f.txt", "x") catch |e|
    print("append", e)
  _ = file.remove("ro/f.txt") catch |e|
    print("remove", e)
    false
  _ = file.unlink("ro/f.txt") catch |e|
    print("unlink", e)
    false
  _ = file.rmdir("ro/sub") catch |e|
    print("rmdir", e)
    false
  file.rename("ro/f.txt", "g.txt") catch |e|
    print("rename", e)
  make() catch |e|
    print("create", e)
  _ = file.exists("shut/f.txt") catch |e|
    print("exists", e)
    false
EOF2

# Many reads canceled, before their calls on the pool run and wherever
# they are, leave no descriptor open: the count of open descriptors is the
# same after as before. Release only: in debug, Zig's stat of a poller's
# entry in /dev/fd panics (EBADF) where release reports it.
cat >fds.rig <<'EOF2'
use std.file
use std.time

# How many descriptors the process has open: the entries of
# /proc/self/fd (Linux) or /dev/fd (macOS).
fun count() -> Int!
  path = "/proc/self/fd" if file.exists("/proc/self/fd")! else "/dev/fd"
  if file.read_dir(path)! as es
    return es.len
  -1

# Sleep a second: false when canceled first.
fun napped() -> Bool
  time.sleep(1) catch return false
  true

# A read whose task is canceled first: the stop comes before the call on
# the pool runs, so it never runs.
fun first() -> Int!
  if file.open("h.txt")! as f
    _ = napped()
    got = String()
    return (!f).read(!got, 4) catch |e| -1
  0

# Reads a byte at a time until canceled, wherever that finds it.
fun many() -> Int!
  n = 0
  while n >= 0
    if file.open("h.txt")! as f
      got = String()
      while (!f).read(!got, 1)! > 0
        n += 1
  n

# `n` reads canceled before they run, then `n` canceled wherever they are.
sub stress(n: Int)!
  for _ in 0..n
    t = first()&
    time.sleep(ms: 1)!
    _ = <t.cancel() catch |e| -2
  for i in 0..n
    t = many()&
    time.sleep(us: (i % 3) * 100)!
    _ = <t.cancel() catch |e| -2
  # Calls the canceled tasks left running finish, and close what they hold.
  time.sleep(ms: 200)!

sub main()!
  file.write("h.txt", "hello world")!
  # A first round makes what the runtime keeps open: workers' pollers.
  stress(20)!
  before = count()!
  stress(200)!
  after = count()!
  print(before == after, before > 2)
EOF2

want_ops='append with no parent file.Error.not_found(path: "d/new/b.txt")
hello world b
mkdir with no parent file.Error.not_found(path: "d/x/y/z")
mkdir on a file file.Error.already_exists(path: "d/a.txt")
mkdir parents on a file file.Error.already_exists(path: "d/a.txt")
create with no parent file.Error.not_found(path: "d/q/f.txt")
true true false false false
true hello world
rename nothing file.Error.not_found(path: "d/nothing")
remove a full directory file.Error.not_empty(path: "d/x")
true false true
b 0123456789abcdef
true
read a directory file.Error.is_directory true
  copy .directory
  long.txt .file
  long2.txt .file
  new .directory
  x .directory'
# macOS follows the link in `link/` and removes the directory it names,
# where Linux will not; and `unlink` of a directory fails with each
# system's reason.
if [[ $(uname -s) == Darwin ]]; then
    want_slash='rmdir link/ true false'
    want_dir=$'unlink dir/ file.Error.not_permitted(path: "u/d/")\nunlink dir/ false'
else
    want_slash=$'rmdir link/ file.Error.not_directory(path: "u/elink/")\nrmdir link/ false true'
    want_dir=$'unlink dir/ file.Error.is_directory(path: "u/d/")\nunlink dir/ false'
fi
want_rm="true true true false
true false
rmdir a full directory file.Error.not_empty(path: \"u/full\")
rmdir a link to a directory file.Error.not_directory(path: \"u/elink\")
$want_slash
$want_dir
true false false true"
out=$(rig run --release fds.rig 2>&1); expect_rc $? 0 "fds: $out"
expect_eq "$out" "true true" "canceled reads leave no descriptor open"

for mode in debug release; do
    flag=; [[ $mode == release ]] && flag=--release
    rm -rf d f.txt h.txt never.txt fifo; mkfifo fifo
    # A link that names nothing, made before `ops.rig` makes `d`: `mkdir`
    # of a directory there already is fine.
    mkdir d; ln -s nowhere d/link
    out=$(RIG_SANITIZE=1 rig run $flag ops.rig 2>&1); expect_rc $? 0 "$mode ops: $out"
    expect_eq "$out" "$want_ops" "$mode: append, mkdir, rename, remove, open, create"
    rm -rf u; mkdir -p u/d u/e u/full; printf 'f' >u/f; printf 'x' >u/full/x
    ln -s d u/link; ln -s e u/elink; mkfifo u/fifo
    out=$(RIG_SANITIZE=1 rig run $flag rm.rig 2>&1); expect_rc $? 0 "$mode rm: $out"
    expect_eq "$out" "$want_rm" "$mode: unlink and rmdir"
    out=$(RIG_SANITIZE=1 rig run $flag stop.rig 2>&1); expect_rc $? 0 "$mode stop: $out"
    expect_eq "$out" $'hello world\nsleep task.Error.timeout\n-1\n-2\ntrue\n-3\n-4\ntrue' "$mode: past a deadline, and canceled, before and on the pool"
    rig build $flag -o nowait fifo.rig >build.log 2>&1 || fail $? "$mode build fifo: $(cat build.log)"
    rm -f p opened ready; mkfifo p
    RIG_SANITIZE=1 "$TIMEOUT_CMD" 20 ./nowait >fifo.out 2>&1 &
    pid=$!
    while [[ ! -e opened ]] && kill -0 $pid 2>/dev/null; do sleep 0.02; done
    [[ -e opened ]] && "$TIMEOUT_CMD" 10 bash -c 'exec 3>p; touch ready; sleep 0.3; printf hi >&3'
    wait $pid; rc=$?
    out=$(cat fifo.out); expect_rc $rc 0 "$mode fifo: $out"
    expect_eq "$out" $'0\n2 hi\n0\ntask.Error.timeout' "$mode: a FIFO opened without waiting, then read waiting"
    rig build $flag -o fiforead fiforead.rig >build.log 2>&1 || fail $? "$mode build fiforead: $(cat build.log)"
    rm -rf q; mkdir q; mkfifo q/w q/w2 q/idle
    "$TIMEOUT_CMD" 10 sh -c 'printf hi >q/w' & w1=$!
    "$TIMEOUT_CMD" 10 sh -c 'printf yo >q/w2' & w2=$!
    sleep 0.1
    out=$(RIG_SANITIZE=1 "$TIMEOUT_CMD" -s KILL 10 ./fiforead 2>&1); expect_rc $? 0 "$mode fiforead: $out"
    wait $w1 $w2
    expect_eq "$out" $'hi\nyo\ntrue true' "$mode: FIFOs read with their writers waiting, and one looked at"
    rig build $flag -o fifomore fifomore.rig >build.log 2>&1 || fail $? "$mode build fifomore: $(cat build.log)"
    rm -rf r; mkdir r; mkfifo r/late r/empty r/big r/big2 r/pieces
    "$TIMEOUT_CMD" 10 sh -c 'sleep 0.3; printf late >r/late' & w1=$!
    "$TIMEOUT_CMD" 10 sh -c 'sleep 0.6; : >r/empty' & w2=$!
    "$TIMEOUT_CMD" 10 sh -c 'head -c 200000 /dev/zero | tr "\0" a >r/big' & w3=$!
    "$TIMEOUT_CMD" 10 sh -c 'sleep 0.9; head -c 150000 /dev/zero | tr "\0" b >r/big2' & w4=$!
    "$TIMEOUT_CMD" 10 sh -c 'sleep 1.2; { printf a; sleep 0.2; printf b; } >r/pieces' & w5=$!
    out=$(RIG_SANITIZE=1 "$TIMEOUT_CMD" -s KILL 20 ./fifomore 2>&1); expect_rc $? 0 "$mode fifomore: $out"
    wait $w1 $w2 $w3 $w4 $w5
    expect_eq "$out" $'late\n0\n200000\n150000\nab' "$mode: FIFOs read whole, reader or writer first"
    rig build $flag -o fifoleave fifoleave.rig >build.log 2>&1 || fail $? "$mode build fifoleave: $(cat build.log)"
    rm -rf e; mkdir e; mkfifo e/f0 e/f1 e/f2 e/f3 e/f4 e/f5 e/f6 e/f7
    out=$(RIG_SANITIZE=1 "$TIMEOUT_CMD" -s KILL 20 ./fifoleave 2>&1); expect_rc $? 0 "$mode fifoleave: $out"
    expect_eq "$out" 4000 "$mode: FIFOs read to the end their writers leave, writing nothing"
    rig build $flag -o nbstdin nbstdin.rig >build.log 2>&1 || fail $? "$mode build nbstdin: $(cat build.log)"
    out=$(RIG_SANITIZE=1 "$TIMEOUT_CMD" -s KILL 20 python3 -I -c '
import fcntl, os, subprocess, sys, time
r, w = os.pipe()
fcntl.fcntl(r, fcntl.F_SETFL, fcntl.fcntl(r, fcntl.F_GETFL) | os.O_NONBLOCK)
p = subprocess.Popen([sys.argv[1]], stdin=r)
os.close(r)
time.sleep(0.2)
os.write(w, b"hi")
time.sleep(0.2)
os.write(w, b" yo")
os.close(w)
sys.exit(p.wait())
' ./nbstdin 2>&1); expect_rc $? 0 "$mode nbstdin: $out"
    expect_eq "$out" "hi yo" "$mode: a stdin inherited not blocking, read waiting"
    if [[ $(id -u) -ne 0 ]]; then
        rm -rf ro shut; mkdir ro ro/sub shut; printf 'f' >ro/f.txt; chmod 400 ro/f.txt; chmod 500 ro; chmod 000 shut
        out=$(RIG_SANITIZE=1 rig run $flag denied.rig 2>&1); rc=$?
        chmod 700 ro shut
        expect_rc $rc 0 "$mode denied: $out"
        expect_eq "$out" $'append file.Error.denied(path: "ro/f.txt")\nremove file.Error.denied(path: "ro/f.txt")\nunlink file.Error.denied(path: "ro/f.txt")\nrmdir file.Error.denied(path: "ro/sub")\nrename file.Error.denied(path: "ro/f.txt")\ncreate file.Error.denied(path: "ro/g.txt")\nexists file.Error.denied(path: "shut/f.txt")' "$mode: denied"
    fi
done
exit 0
