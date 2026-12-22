# The read-view projection is the rule, with no switch for users:
# `RIG_PROJECTION=0` (0.7.4 to 0.7.6) in the environment changes nothing
# `rig` says or writes, in any build. The program keeps
# what a header reads through a read view with no `?`
# (`qb.xs.find(..) as v`, then `k = v`), and compares, clones, and hashes
# places reached through one: with the projection off it does not check.
#
# The off mode itself is only in a self-check build, as the suite's rig is
# (`RIG_SELF_CHECK_PROJECTION=0`, for tools/emit-equal). That a plain build
# has none: `zig build test` compiles test/plain_build.zig as one, and
# tools/no-projection-switch runs one, by hand and before a release; the end
# of this script shows that tool refuses a rig that has the mode.
source "$ROOT/test/cli/_lib.sh"

cat >kept.rig <<'RIG'
obj Box
  name: String
  xs: List[String]

fun first(qb: ?Box) -> ?String
  k: ?String = "none"
  if qb.xs.find(|q| q.len > 2) as v
    k = v
  k

fun same(a: ?Box, b: ?Box) -> Bool
  a.name == b.name and a.name.hash() == b.name.hash()

fun named(qb: ?Box) -> ?String
  qb.name

sub main()
  b = Box(name: String("box"), xs: List[String]())
  !b.xs.push(String("be"))
  !b.xs.push(String("alpha"))
  print(first(?b), same(?b, ?b), named(?b))
RIG
# Its error names the read view the projection makes, and its fix.
cat >owned.rig <<'RIG'
obj Box
  name: String

fun take(qb: ?Box) -> String
  qb.name

sub main()
  print(take(?Box(name: String("box"))))
RIG

for v in unset 0 1; do
    (
        unset RIG_PROJECTION
        [[ $v == unset ]] || export RIG_PROJECTION=$v
        export RIG_OUT_DIR=$PWD/out
        "$RIG" check kept.rig >"kept.$v" 2>&1; echo "exit $?" >>"kept.$v"
        "$RIG" emit kept.rig >"zig.$v" 2>&1; echo "exit $?" >>"zig.$v"
        "$RIG" check --facts=frames-all kept.rig >"frames.$v" 2>&1; echo "exit $?" >>"frames.$v"
        "$RIG" check owned.rig >"owned.$v" 2>&1; echo "exit $?" >>"owned.$v"
    )
done
expect_eq "$(tail -1 kept.unset)" "exit 0" "kept.rig checks: $(cat kept.unset)"
expect_eq "$(tail -1 zig.unset)" "exit 0" "kept.rig emits"
expect_eq "$(tail -1 frames.unset)" "exit 0" "kept.rig's frames"
expect_eq "$(tail -1 owned.unset)" "exit 1" "owned.rig is rejected"
expect_has "$(cat owned.unset)" '`qb.name` is reached through a read view, so it is one: write `+qb.name` to clone it' "owned.rig's error"
for f in kept zig frames owned; do
    for v in 0 1; do
        cmp -s "$f.unset" "$f.$v" || fail $? "RIG_PROJECTION=$v changes $f: $(diff "$f.unset" "$f.$v" | head -10)"
    done
done

got=$("$ROOT/tools/no-projection-switch" "$RIG" 2>&1)
expect_rc $? 1 "tools/no-projection-switch of a self-check build: $got"
expect_has "$got" "as only a self-check build does" "why it is refused"
