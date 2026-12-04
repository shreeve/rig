# In a seeded run of `rig run` (`--seed`, RIG_SEED), a loop that never
# waits lets the other tasks run, so it ends when one of them ends it: a
# deterministic run stops no task by signal, so the program is built with
# yield checks, as `rig test` builds one (docs/internals/scheduler.md,
# "Deterministic runs").
# timeout: 180
source "$ROOT/test/cli/_lib.sh"

# A loop with no call that could wait.
cat >cell.rig <<'RIG'
sub set(x: *Cell[Int])
  !x.set(1)

sub main()
  x = *Cell[Int](0)
  t = set(+x)&
  while x.get() == 0
    pass
  >t
  print("set")
RIG

# A select whose closed channel is ready at once, every time, while the
# other channel's sender has yet to run.
cat >select.rig <<'RIG'
use std.task

sub feed(ch: *Chan[Int], n: Int)!
  for i in 1..=n
    !ch.send(i)!
  !ch.close()

sub main()!
  a = *Chan[Int](4)
  b = *Chan[Int](4)
  fa = feed(+a, 3)&
  fb = feed(+b, 2)&
  n = 0
  a_open = true
  b_open = true
  while a_open or b_open
    match task.select(add: !a.on_recv(), sub: !b.on_recv())!
      .add(v?) => n += v
      .add(none) => a_open = false
      .sub(v?) => n -= v
      .sub(none) => b_open = false
  >fa!
  >fb!
  print(n)
RIG

for p in cell:set select:3; do
    f=${p%:*}
    for seed in 1 2 3 4 5 6; do
        out=$(RIG_OUT_DIR="$RIG_OUT_DIR/programs/$f" "$TIMEOUT_CMD" 20 "$RIG" run --seed=$seed "$f.rig" 2>&1)
        expect_eq "$out" "${p#*:}" "$f.rig with --seed=$seed"
    done
done
out=$(RIG_OUT_DIR="$RIG_OUT_DIR/programs/cell" RIG_SEED=1 "$TIMEOUT_CMD" 20 "$RIG" run cell.rig 2>&1)
expect_eq "$out" set "cell.rig with RIG_SEED=1"
