# Two more programs `rig build --release --pgo` optimizes (pgo.sh says what
# it does): one whose task runs on a dense stack, and one that ends by
# `os.exit`, whose profile is written as it ends.
# timeout: 900
# release-only: src/pgo.zig src/pgo_dump.c src/main.zig src/runtime.zig src/emit.zig
source "$ROOT/test/cli/_pgo_lib.sh"

case $(uname -s) in
Linux|Darwin) ;;
*) exit 0 ;;
esac
need_tools

# The build that trains has its dense guard sealed, or its dense paths
# train as cold: the workload reads the guard from the executable it runs.
cat >dense.rig <<'EOF2'
fun one() -> Int
  1

sub main()
  t = one()&
  print(>t)
EOF2
cat >train.sh <<'EOF2'
python3 - <<'PY' || exit 7
import sys
d = open("dense", "rb").read()
i = d.find(b"rig-dense-guard!")
sys.exit(0 if i >= 0 and int.from_bytes(d[i + 16:i + 24], "little") > 0 else 1)
PY
exec ./dense
EOF2
"$RIG" emit dense.rig 2>&1 | grep -q 'spawnDense(one' || fail $? "dense.rig: one is not on a dense stack"
out=$(rig build --release --pgo -o dense dense.rig -- sh train.sh 2>&1); expect_rc $? 0 "build with a sealed trained program: $out"
expect_eq "$(./dense)" "1" "the program trained on a dense stack"

# A program that ends by `os.exit` writes its profile as it ends.
cat >q.rig <<'EOF2'
use std.os

fun step(n: Int) -> Int
  if n % 3 == 0
    return n / 3
  n * 2 + 1

sub main()
  s = 0
  for i in 0..100000
    s += step(i) % 7
  print(s)
  os.exit(3)
EOF2
want=$(rig run --release q.rig 2>&1); expect_rc $? 3 "rig run q"
out=$(rig build --release --pgo -o qprog q.rig -- ./qprog 2>&1); expect_rc $? 0 "build --pgo by a workload that exits by os.exit: $out"
out=$(./qprog); expect_rc $? 3 "the optimized program's os.exit"
expect_eq "$out" "$want" "the optimized program that exits by os.exit"
exit 0
