# The standard input: read from a pipe a block at a time and copied whole,
# from tasks too; in debug (sanitized) and --release. Writes, and whether
# a stream is a terminal: std_io_write.sh. io.copy between files and
# sockets: std_io_copy.sh.
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

# Standard input, read into one buffer a block at a time, then copied:
# how many bytes, their sum, and what `io.copy` gave.
cat >cat.rig <<'EOF2'
use std.io
use std.os

fun main() -> Int!
  input = io.stdin()
  if os.args().len > 1
    out = io.stdout()
    return io.copy(!input, !out)! % 2
  buf = String()
  total = 0
  sum = 0
  loop
    !buf.clear()
    n = (!input).read(!buf, 4096)!
    break if n == 0
    total += n
    raw
      for b in ?buf[..]
        sum += Int(b)
  print(total, sum)
  0
EOF2

# The same from a task, which reads on the blocking pool.
cat >tasked.rig <<'EOF2'
use std.io

fun count() -> Int!
  input = io.stdin()
  buf = String()
  total = 0
  while (!input).read(!buf, 65536)! > 0
    total += buf.len
    !buf.clear()
  total

sub main()!
  t = count()&
  print(>t!)
EOF2

big=$(python3 -c "import sys; sys.stdout.buffer.write(bytes(i % 7 for i in range(300000)))" | tee piped.dat | wc -c | tr -d ' ')
for mode in debug release; do
    flag=; [[ $mode == release ]] && flag=--release
    out=$(RIG_SANITIZE=1 rig run $flag cat.rig <piped.dat 2>&1); expect_rc $? 0 "$mode cat: $out"
    expect_eq "$out" "300000 899997" "$mode: stdin read a block at a time"
    out=$(printf 'abc' | RIG_SANITIZE=1 rig run $flag cat.rig 2>&1); expect_rc $? 0 "$mode cat pipe: $out"
    expect_eq "$out" "3 294" "$mode: stdin from a pipe"
    out=$(RIG_SANITIZE=1 rig run $flag cat.rig -- copy <piped.dat 2>/dev/null | cmp - piped.dat 2>&1); expect_rc $? 0 "$mode copy: $out"
    out=$(RIG_SANITIZE=1 rig run $flag tasked.rig <piped.dat 2>&1); expect_rc $? 0 "$mode tasked: $out"
    expect_eq "$out" "300000" "$mode: stdin from a task"
done
exit 0
