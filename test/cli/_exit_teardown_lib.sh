# What exit_teardown.sh and exit_teardown_early.sh share: parked.rig, and
# `td`, 1 where a release build's `os.exit` tears down.
source "$ROOT/test/cli/_lib.sh"

# Tables of 24 MiB: on 4 workers their regions' pieces are 96 MiB, a
# multiple of a page table's 32 MiB but no power of two.
cat >parked.rig <<'EOF'
use std.os
use std.time

obj Big
  t: Table[Int, 3000000]

fun nap(ms: Int) -> Int!
  xs: List[Int] = List()
  time.sleep(ms: ms)!
  for i in 0..1000
    !xs.push(i)
  xs.len

sub main()!
  keep: List[Big] = List()
  for i in 0..64
    b = Big(t: Table())
    !b.t.push(i)
    !keep.push(<b)
  ts = Tasks[Int!]()
  errdefer <ts
  for i in 0..16
    !ts.add(nap(100000 + i)&)
  time.sleep(ms: 5)!
  print("exiting", keep.len)
  os.exit(4)
EOF

td=0; [[ $(uname) == Darwin || $(uname) == Linux ]] && td=1
