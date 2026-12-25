# `rig-oracle` on a read through a view that a value holds (Core s4, s5):
# `k.r[0]` sees what `k.r` views, but reads that view out of `k` to reach it, so
# no write view of `k`, and no task that writes it, is in use then. The compiler
# and the reference checker must decide each function as it says.
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

cat >held.rig <<'RIG'
obj Kp
  r: []Int
  n: Int
  s: ?String
  l: ?List[Int]

obj Bx
  k: Kp
  j: Kp

fun made(ys: ?List[Int], t: ?String) -> Kp
  Kp(r: ?ys[0..], n: 1, s: t, l: ys)

fun listed(ys: ?List[Int], t: ?String) -> List[Kp]
  l: List[Kp] = List()
  !l.push(made(ys, t))
  <l

sub longer(l: !List[Kp], v: Kp)
  !l.push(v)

fun count(l: ?List[Kp]) -> Int
  l.len

# Through a write view of the holder.

# oracle: element reject C4
sub element()
  ys = List([1])
  t = String("a")
  k = made(?ys, ?t)
  w = !k
  print(k.r[0])
  w.n = 3

# oracle: length reject C4
sub length()
  ys = List([1])
  t = String("a")
  k = made(?ys, ?t)
  w = !k
  print(k.r.len)
  w.n = 3

# oracle: text reject C4
sub text()
  ys = List([1])
  t = String("a")
  k = made(?ys, ?t)
  w = !k
  print(k.s.len)
  w.n = 3

# oracle: viewed_list reject C4
sub viewed_list()
  ys = List([1])
  t = String("a")
  k = made(?ys, ?t)
  w = !k
  print(k.l.len, k.l[0])
  w.n = 3

# oracle: in_list reject C4
sub in_list()
  ys = List([1])
  t = String("a")
  m = listed(?ys, ?t)
  w = !m
  print(m[0].r[0])
  !w.clear()

# oracle: in_array reject C4
sub in_array()
  ys = List([1])
  t = String("a")
  a: [2]Kp = [made(?ys, ?t), made(?ys, ?t)]
  w = !a
  print(a[0].r[0])
  w[0].n = 3

# oracle: in_field reject C4
sub in_field()
  ys = List([1])
  t = String("a")
  b = Bx(k: made(?ys, ?t), j: made(?ys, ?t))
  w = !b.k
  print(b.k.r[0])
  w.n = 3

# While a task writes the holder.

# oracle: task_element reject C4
sub task_element()
  ys = List([1])
  t = String("a")
  m = listed(?ys, ?t)
  v = made(?ys, ?t)
  e = longer(!m, v)&
  print(m[0].r[0])
  >e

# oracle: task_text reject C4
sub task_text()
  ys = List([1])
  t = String("a")
  m = listed(?ys, ?t)
  v = made(?ys, ?t)
  e = longer(!m, v)&
  print(m[0].s.len)
  >e

# What stays accepted: a read once the write view or the task is done, of
# another part, beside a read view or a reading task, and through a view taken
# out of the holder before.

# oracle: after accept
sub after()
  ys = List([1])
  t = String("a")
  k = made(?ys, ?t)
  m = listed(?ys, ?t)
  w = !k
  w.n = 3
  print(k.r[0], k.r.len, k.s.len, k.l.len)
  e = longer(!m, k)&
  >e
  print(m[0].r[0], m[0].s.len)

# oracle: other_part accept
sub other_part()
  ys = List([1])
  t = String("a")
  b = Bx(k: made(?ys, ?t), j: made(?ys, ?t))
  w = !b.k
  print(b.j.r[0], b.j.s.len)
  w.n = 3

# oracle: beside_reads accept
sub beside_reads()
  ys = List([1])
  t = String("a")
  k = made(?ys, ?t)
  m = listed(?ys, ?t)
  v = ?k
  print(k.r[0], k.s.len)
  print(v.n)
  e = count(?m)&
  print(m[0].r[0])
  print(>e)

# oracle: taken_before accept
sub taken_before()
  ys = List([1])
  t = String("a")
  k = made(?ys, ?t)
  r = k.r
  s = k.s
  w = !k
  print(r[0], s.len)
  w.n = 3

# oracle: through_view accept
sub through_view()
  ys = List([1])
  t = String("a")
  k = made(?ys, ?t)
  w = !k
  print(w.r[0], w.s.len)
  w.n = 3

sub main()
  element()
RIG
out=$("$ORACLE" held.rig 2>&1)
wrong=$(grep '^FAIL' <<<"$out")
[[ -z $wrong ]] || fail "verdicts that differ: $wrong"
expect_has "$out" "not judged: 0 functions of modules with type errors" "held.rig"
expect_has "$out" "; 0 differences" "held.rig"
expect_eq "$(grep -c '^# oracle: .* accept$' held.rig) $(grep -c '^# oracle: .* reject ' held.rig)" "5 9" "accepted and refused"
