# A key's own `eq` that puts into the shared.Map it is compared in runs
# with no shard locked (std/shared.zig, `put`), so the put goes on where
# it would spin on the lock its caller holds. The key holds a handle to
# its own map, a cycle of strong handles: the debug run reports it as a
# leak, and the release run, which checks none, ends clean.
# timeout: 120
source "$ROOT/test/cli/_lib.sh"

cat >reenter.rig <<'EOF2'
use std.shared

obj Key: Eq + Hash
  n: Int
  m: (*shared.Map[Key, Int])?
  k: *Cell[Int]

  fun eq(?@, other: ?Key) -> Bool
    if other.n < 1000
      if @m as mm
        mine = +mm
        kk = +@k
        j = !kk.add(1)
        _ = !mine.put_if_absent(Key(n: 1000 + j, m: none, k: +kk), 1)
    @n == other.n

  sub hash_into(?@, h: !Hasher)
    !h.add(7)

sub main()
  k = *Cell(0)
  m = shared.Map[Key, Int].new()
  _ = !m.put_if_absent(Key(n: 1, m: +m, k: +k), 10)
  warn("first put")
  _ = !m.put_if_absent(Key(n: 2, m: none, k: +k), 20)
  print("done", m.len())
EOF2

rig build --release reenter.rig -o reenter >build.txt 2>&1 || fail "release build: $(cat build.txt)"
"$TIMEOUT_CMD" -s KILL 20 ./reenter >out.txt 2>err.txt; expect_rc $? 0 "release run"
expect_eq "$(cat out.txt)" "done 3" "release stdout"
expect_eq "$(cat err.txt)" "first put" "release stderr"

RIG_OUT_DIR="$RIG_OUT_DIR/programs/reenter-debug" "$TIMEOUT_CMD" -s KILL 60 "$RIG" run reenter.rig >out.txt 2>err.txt; expect_rc $? 1 "debug run, which reports the cycle"
expect_eq "$(cat out.txt)" "done 3" "debug stdout"
expect_has "$(cat err.txt)" "error: rig: memory leak detected" "the cycle's leak"
echo "a key's eq put into its own map, released and debug"
