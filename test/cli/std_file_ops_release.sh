# std_file_ops.sh's checks of the operations in --release (that script says
# what they are), and canceled reads leaving no descriptor open, checked in
# --release only. The FIFOs in --release: std_file_ops_fifo.sh.
# timeout: 300
# builds: shared
source "$ROOT/test/cli/_std_file_ops_lib.sh"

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
    errdefer <t
    time.sleep(ms: 1)!
    _ = <t.cancel() catch |e| -2
  for i in 0..n
    t = many()&
    errdefer <t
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

out=$(rig run --release fds.rig 2>&1); expect_rc $? 0 "fds: $out"
expect_eq "$out" "true true" "canceled reads leave no descriptor open"
run_ops release
exit 0
