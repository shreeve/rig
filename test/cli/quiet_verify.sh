# A quiet check, one run only to learn something, leaves the module's facts
# and the checker's own state as they were (`check/quiet.zig`): with
# `RIG_QUIET_VERIFY=1` a self-checking build digests them before and after
# each one, and panics where one is changed. Every 40th case of the
# suite's behavior and reject programs, and programs written for the notes
# a quiet check writes: closures tried before their call's types are known,
# with headers, chains, and matches in them. A note that stays on purpose
# (`projected`) has a case of its own, whose message needs it:
# reject/projection, "a generic call given a projected place: the error
# offers a clone".
# timeout: 300
source "$ROOT/test/cli/_lib.sh"

cat >notes.rig <<'EOF2'
enum Shape
  dot
  box(w: Int, h: Int)

obj Row
  name: String
  cells: List[Int]
  shape: Shape
  next: Int?

fun apply[T, U](v: ?T, f: ?fun(?T) -> U) -> U
  f(v)

fun both[T: Copy](a: T, b: T, f: ?fun(T, T) -> T) -> T
  f(a, b)

fun total(r: ?Row) -> Int
  match r.shape
    .dot => 0
    .box(:w, :h) => w * h

sub main()
  xs = List[Int]()
  !xs.push(3)
  !xs.push(4)
  r = Row(name: String("row"), cells: <xs, shape: .box(w: 2, h: 5), next: 7)
  n = apply(?r, |x| x.cells.map(|c| c + 1).sum() + total(x))
  m = apply(?r, |x| (x.next ?? 0) + x.name.len)
  k = both(1, 2, |a, b| a * 10 + b)
  s = [r.name.len, 9].map(|y| [1, 2].filter(|+y, z| z < y).count()).sum()
  print(n, m, k, s)
EOF2
out=$(RIG_QUIET_VERIFY=1 "$RIG" run notes.rig 2>&1) || fail $? "notes.rig: $out"
expect_eq "$out" "19 10 12 4" "notes.rig"

# A closure of statements tried so: a guard (`y = y ?? return 0`), and a
# loop over text, whose error is reported once, by the check that is kept.
cat >guard.rig <<'EOF2'
obj Row
  next: Int?

fun apply[T, U](v: ?T, f: ?fun(?T) -> U) -> U
  f(v)

sub main()
  r = Row(next: 7)
  n = apply(?r, |x|
    y = x.next
    y = y ?? return 0
    y ?? 1
  )
  print(n)
EOF2
out=$(RIG_QUIET_VERIFY=1 "$RIG" run guard.rig 2>&1) || fail $? "guard.rig: $out"
expect_eq "$out" "7" "guard.rig"
cat >text.rig <<'EOF2'
fun apply[T, U](v: ?T, f: ?fun(?T) -> U) -> U
  f(v)

sub main()
  s = String("row")
  n = apply(?s, |x|
    k = 0
    for c in x
      k += c.int()
    k
  )
  print(n)
EOF2
out=$(RIG_QUIET_VERIFY=1 "$RIG" check text.rig 2>&1) && fail "text.rig: accepted"
expect_eq "$(grep -c 'error: a `for` walks no text' <<<"$out")" "1" "text.rig: $out"

n=0
while IFS= read -r f; do
  out=$(RIG_QUIET_VERIFY=1 "$RIG" check "$f" 2>&1)
  rc=$?
  ((rc < 2)) || fail "$rc" "${f#"$RIG_TESTS"/}: $out"
  n=$((n + 1))
done < <(find "$RIG_TESTS/behavior" "$RIG_TESTS/reject" -name '*.rig' | LC_ALL=C sort | awk 'NR % 40 == 1')
((n >= 200)) || fail "only $n programs checked"
echo "$n programs"
