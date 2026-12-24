# The values of a constant that wraps beside a type parameter, one for each
# integer type, are found by check and only read by emit
# (`SemContext.each_constants`). A self-check build folds the constant again
# wherever emit asks, and stops where the record is missing or has other
# values; here each fault is made on purpose.
# builds: shared
source "$ROOT/test/cli/_lib.sh"

cat >each.rig <<'END'
fun half[T: Integer](a: T) -> T
  a + (255 +% 1) / 2

fun pick[T: Integer](a: T, c: Bool) -> T
  a +% ((3 -% 5) if c else (4 -| 9))

sub main()
  x: U8 = 3
  y: I16 = 3
  print(half(x), half(y), pick(x, true), pick(y, false))
END
cat >none.rig <<'END'
fun next[T: Integer](a: T) -> T
  a + (7 - 5) / 2

sub main()
  print(next(3))
END

out=$(rig run each.rig 2>&1) || fail $? "each.rig: $out"
expect_eq "$out" "3 131 1 -2" "each constant is of its instance's type"

stops() {
    local out
    out=$(RIG_SELF_CHECK_EACH=$1 rig emit each.rig 2>&1) && fail 1 "$1: the build went on"
    expect_has "$out" "$2" "$1"
}
stops missing "internal error: \`each\`: the constant at 2:7 has values that check did not record"
stops written "internal error: \`each\`: the constant at 2:7 was recorded with other values than it has"

# A program without such a constant has no record to be wrong.
for fault in missing written; do
    out=$(RIG_SELF_CHECK_EACH=$fault rig run none.rig 2>&1) || fail $? "none.rig, $fault: $out"
    expect_eq "$out" "4" "none.rig, $fault"
done
