# timeout: 120
# Beside a type such as `Int?`, a real way out still counts: a task that can
# fail, dropped by an `e?` or a `return` that runs, is refused, each of ten
# with its place and its whole text, and nothing else in the program is. The
# `Int?` of `make[Int?]` or `$size(Int?)` is a type and no way out, but what a
# cast such as `$intCast` is given does run. The programs without a way out are
# in test/rig/concurrency-task.rig.test, "task fallible beside a type that may
# be none or fail".
#
# The ten stand here and not in test/rig, because every program refused there
# is put to the reference checker too, and it does not know the rule for a lost
# error until 0.7.13: it accepts them. With 0.7.13 they go back into test/rig,
# where the reference checker must refuse them as well.
source "$ROOT/test/cli/_lib.sh"

cat >way_out.rig <<'END'
obj Bag
  k: Int

  fun size[T](?@, n: Int) -> Int
    @k + n

fun half(x: Int) -> Int!
  x / 2

fun make[T](x: T) -> Int
  _ = ?x
  1

fun maybe(k: Int) -> Bag?
  return none if k > 9
  Bag(k: k)

sub both(t: Task[Int!], n: Int)
  print(>t catch 0, n)

fun given(b: ?Bag, x: Int?) -> Int?
  both(half(4)&, make[Int?](x?))
  b.k

fun listed(b: ?Bag, x: Int?) -> Int?
  both(half(4)&, List[Int?]([x?]).len)
  b.k

fun method(b: ?Bag, x: Int?) -> Int?
  both(half(4)&, b.size[Int?](x?))
  b.k

fun object(b: ?Bag, x: Int?) -> Int?
  both(half(4)&, maybe(b.k)?.size[Int?](1))
  b.k

fun index(b: ?Bag, x: Int?) -> Int?
  xs = [1, 2]
  both(half(4)&, xs[x?])
  b.k

fun sum(b: ?Bag, x: Int?) -> Int?
  both(half(4)&, $size(Int?) + x?)
  b.k

fun jump(b: ?Bag, x: Int?) -> Int?
  both(half(4)&, make[Int?](x ?? return none))
  b.k

fun held(x: Int?) -> Int?
  t = half(4)&
  n = make[Int?](x?)
  print(>t catch 0, n)
  n

fun held_object(b: ?Bag) -> Int?
  t = half(4)&
  n = maybe(b.k)?.size[Int?](1)
  print(>t catch 0, n)
  n

fun cast(x: Int?) -> Int?
  t = half(4)&
  k: I32 = 0
  raw
    k = $intCast(x?)
  print(>t catch 0, k)
  1

sub main()
  b = Bag(k: 1)
  print(given(?b, 1) ?? 0, listed(?b, 1) ?? 0, method(?b, 1) ?? 0, object(?b, 1) ?? 0, index(?b, 1) ?? 0, sum(?b, 1) ?? 0, jump(?b, 1) ?? 0, held(1) ?? 0, held_object(?b) ?? 0, cast(1) ?? 0)
END

cat >expected <<'END'
22:18: error: the task `half(4)&` can fail, and it is made before `make[Int?](x?)` leaves, which drops it without waiting for it, so its error would be lost: bind `make[Int?](x?)` to a name first
26:18: error: the task `half(4)&` can fail, and it is made before `List[Int?]([x?]).len` leaves, which drops it without waiting for it, so its error would be lost: bind `List[Int?]([x?]).len` to a name first
30:18: error: the task `half(4)&` can fail, and it is made before `b.size[Int?](x?)` leaves, which drops it without waiting for it, so its error would be lost: bind `b.size[Int?](x?)` to a name first
34:18: error: the task `half(4)&` can fail, and it is made before `maybe(b.k)?.size[Int?](1)` leaves, which drops it without waiting for it, so its error would be lost: bind `maybe(b.k)?.size[Int?](1)` to a name first
39:18: error: the task `half(4)&` can fail, and it is made before `xs[x?]` leaves, which drops it without waiting for it, so its error would be lost: bind `xs[x?]` to a name first
43:18: error: the task `half(4)&` can fail, and it is made before `$size(Int?) + x?` leaves, which drops it without waiting for it, so its error would be lost: bind `$size(Int?) + x?` to a name first
47:18: error: the task `half(4)&` can fail, and it is made before `make[Int?](x ?? return none)` leaves, which drops it without waiting for it, so its error would be lost: bind `make[Int?](x ?? return none)` to a name first
52:18: error: the task `t` can fail, and this `?` drops it without waiting for it, so its error would be lost: before the `?`, wait for it, `>t!`, or throw it away, `<t`
58:7: error: the task `t` can fail, and this `?` drops it without waiting for it, so its error would be lost: before the `?`, wait for it, `>t!`, or throw it away, `<t`
66:18: error: the task `t` can fail, and this `?` drops it without waiting for it, so its error would be lost: before the `?`, wait for it, `>t!`, or throw it away, `<t`
END

out=$(rig check way_out.rig 2>&1)
expect_rc $? 1 "way_out: $out"
grep -E '^[^ ]*way_out\.rig:[0-9]+:[0-9]+: error: ' <<<"$out" | sed 's/^[^ ]*way_out\.rig://' >got
expect_eq "$(wc -l <expected | tr -d ' ')" 10 "the errors this script names"
expect_eq "$(grep -c 'error: ' <<<"$out")" 10 "the errors told"
diff expected got || fail "the ten errors, with their places and texts"
