# `rig-oracle` on a slice held in a value that a call gives, or that a call
# stored (Core §4, s7): `Vo(r: ?xs[0..])` of an `xs: ?List[Int]` views the
# elements of the List the call was given a view of, and so does every part of
# it reached through that slice. The compiler and the reference checker must
# decide each function as it says.
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

cat >fields.rig <<'RIG'
error Bad
  no

obj Vo
  r: []Int

obj Vv
  v: Vo

obj Gn[T]
  r: []T

obj Vl
  l: ?List[Int]

obj Own
  xs: List[Int]
  n: Int

  fun all(?@) -> Vo
    Vo(r: ?@xs[0..])

  fun part(?@) -> Vo from @xs
    Vo(r: ?@xs[0..])

obj Vm
  r: []Int
  o: ?Own

obj Kp
  k: []Int

  sub keep(!@, a: ?List[Int]) keeps a
    @k = ?a[0..]

fun more(xs: !List[Int]) -> Int
  !xs.push(1)
  0

fun gv(xs: ?List[Int]) -> Vo
  Vo(r: ?xs[0..])

fun gvv(xs: ?List[Int]) -> Vv
  Vv(v: gv(xs))

fun gn[T](xs: ?List[T]) -> Gn[T]
  Gn(r: ?xs[0..])

fun maybe(xs: ?List[Int]) -> Vo?
  Vo(r: ?xs[0..])

fun listed(xs: ?List[Int]) -> List[Vo]
  l: List[Vo] = List()
  !l.push(gv(xs))
  <l

fun slice(xs: ?List[Int]) -> []Int
  ?xs[0..]

fun slice_or_fail(xs: ?List[Int]) -> ([]Int)!
  return Bad.no if xs.len == 0
  ?xs[0..]

fun slice_and_int(xs: ?List[Int]) -> ([]Int, Int)
  return ?xs[0..], 1

fun array(a: ?[3]Int) -> Vo
  Vo(r: ?a[0..])

fun mix(xs: ?List[Int], o: ?Own) -> Vm
  Vm(r: ?xs[0..], o: o)

fun both(xs: ?List[Int], ys: ?List[Bool]) -> (Vo, []Bool)
  return Vo(r: ?xs[0..]), ?ys[0..]

fun same(v: Vo) -> Vo
  v

fun pick(l: ?List[Vo]) -> ?Vo
  ?l[0]

sub put(k: !Kp, a: ?List[Int]) keeps a
  k.k = ?a[0..]

sub add(l: !List[Vo], a: ?List[Int]) keeps a
  !l.push(Vo(r: ?a[0..]))

# oracle: sliced reject C4
sub sliced()
  xs = List([1, 2])
  v = gv(?xs)
  w = v.r[0..]
  _ = more(!xs)
  print(w)

# oracle: element reject C4
sub element()
  xs = List([1, 2])
  v = gv(?xs)
  w = ?v.r[0]
  _ = more(!xs)
  print(w)

# oracle: moved reject C4
sub moved()
  xs = List([1, 2])
  v = gv(?xs)
  w = v.r[0..]
  <xs
  print(w)

# oracle: left reject C5
fun left() -> []Int
  xs = List([1, 2])
  v = gv(?xs)
  v.r[0..]

# oracle: nested reject C4
sub nested()
  xs = List([1, 2])
  v = gvv(?xs)
  w = v.v.r[0..]
  _ = more(!xs)
  print(w)

# oracle: generic reject C4
sub generic()
  xs = List([1, 2])
  v = gn(?xs)
  w = v.r[0..]
  _ = more(!xs)
  print(w)

# oracle: in_generic reject C4
fun in_generic[T](xs: !List[T]) -> Int
  v = gn(?xs)
  w = v.r[0..]
  !xs.clear()
  w.len

# oracle: optional reject C4
sub optional()
  xs = List([1, 2])
  if maybe(?xs) as v
    w = v.r[0..]
    _ = more(!xs)
    print(w)

# oracle: in_list reject C4
sub in_list()
  xs = List([1, 2])
  l = listed(?xs)
  w = l[0].r[0..]
  _ = more(!xs)
  print(w)

# oracle: of_array reject C4
sub of_array()
  xs: [3]Int = [1, 2, 3]
  v = array(?xs)
  w = v.r[0..]
  xs[0] = 9
  print(w)

# oracle: of_self reject C4
sub of_self()
  o = Own(xs: List([1, 2]), n: 3)
  v = ?o.all()
  w = v.r[0..]
  _ = more(!o.xs)
  print(w)

# oracle: of_path reject C4
sub of_path()
  o = Own(xs: List([1, 2]), n: 3)
  v = ?o.part()
  w = v.r[0..]
  _ = more(!o.xs)
  print(w)

# oracle: closure reject C4
sub closure()
  xs = List([1, 2])
  f = |?xs| Vo(r: ?xs[0..])
  v = f()
  w = v.r[0..]
  _ = more(!xs)
  print(w)

# oracle: task reject C4
sub task()
  xs = List([1, 2])
  t = gv(?xs)&
  v = >t
  w = v.r[0..]
  _ = more(!xs)
  print(w)

# oracle: through_view reject C4
sub through_view()
  xs = List([1, 2])
  v = gv(?xs)
  p = ?v
  w = p.r[0..]
  _ = more(!xs)
  print(w)

# oracle: fails reject C4
sub fails()
  xs = List([1, 2])
  v = slice_or_fail(?xs) catch return
  w = ?v[0]
  _ = more(!xs)
  print(w)

# oracle: several reject C4
sub several()
  xs = List([1, 2])
  v, _ = slice_and_int(?xs)
  w = ?v[0]
  _ = more(!xs)
  print(w)

# oracle: stored_in_self reject C4
sub stored_in_self()
  xs = List([1, 2])
  ys = List([3])
  k = Kp(k: ?ys[0..])
  !k.keep(?xs)
  w = k.k[0..]
  _ = more(!xs)
  print(w)

# oracle: stored_in_argument reject C4
sub stored_in_argument()
  xs = List([1, 2])
  ys = List([3])
  k = Kp(k: ?ys[0..])
  put(!k, ?xs)
  w = k.k[0..]
  _ = more(!xs)
  print(w)

# oracle: stored_in_list reject C4
sub stored_in_list()
  xs = List([1, 2])
  l: List[Vo] = List()
  add(!l, ?xs)
  w = l[0].r[0..]
  _ = more(!xs)
  print(w)

# oracle: stored_by_closure reject C4
sub stored_by_closure()
  xs = List([1, 2])
  ys = List([3])
  k = Kp(k: ?ys[0..])
  f = |!k, ?xs| !k.keep(xs)
  f()
  w = k.k[0..]
  _ = more(!xs)
  print(w)

# A name given another view on some path, or on a later pass, before the call.

# oracle: given_later reject C4
sub given_later()
  xs = List([1, 2])
  ys = List([3])
  p = ?ys
  v = slice(p)
  for _ in 0..2
    v = slice(p)
    p = ?xs
  w = ?v[0]
  _ = more(!xs)
  print(w)

# oracle: given_in_if reject C4
sub given_in_if()
  xs = List([1, 2])
  ys = List([3])
  p = ?ys
  if ys.len > 0
    p = ?xs
  v = ?p[0..]
  w = ?v[0]
  _ = more(!xs)
  print(w)

# oracle: given_in_field reject C4
sub given_in_field()
  xs = List([1, 2])
  ys = List([3])
  p = Vl(l: ?ys)
  p.l = ?xs
  v = slice(p.l)
  w = ?v[0]
  _ = more(!xs)
  print(w)

# A view of the whole List, put where a slice goes.

# oracle: given_as_slice reject C4
sub given_as_slice()
  xs = List([1, 2])
  p = ?xs
  v: []Int = p
  w = ?v[0]
  _ = more(!xs)
  print(w)

# oracle: field_as_slice reject C4
sub field_as_slice()
  xs = List([1, 2])
  p = ?xs
  v = Vo(r: p)
  w = v.r[0..]
  _ = more(!xs)
  print(w)

# oracle: set_as_slice reject C4
sub set_as_slice()
  xs = List([1, 2])
  ys = List([3])
  p = ?xs
  v = Vo(r: ?ys)
  v.r = p
  w = v.r[0..]
  _ = more(!xs)
  print(w)

# oracle: optional_as_slice reject C4
sub optional_as_slice()
  xs = List([1, 2])
  o: ([]Int)? = ?xs
  v = o ?? return
  w = ?v[0]
  _ = more(!xs)
  print(w)

# What stays accepted: another List, a copied element, a last use before the
# change, and what the slice does not view.

# oracle: other_list accept
sub other_list()
  xs = List([1, 2])
  ys = List([3])
  v = gv(?xs)
  w = v.r[0..]
  _ = more(!ys)
  print(w)

# oracle: copied accept
sub copied()
  xs = List([1, 2])
  v = gv(?xs)
  n = v.r[0] + v.r.len
  _ = more(!xs)
  print(n)

# oracle: used_before accept
sub used_before()
  xs = List([1, 2])
  v = gv(?xs)
  print(v.r[0..])
  _ = more(!xs)

# oracle: result_of_each accept
sub result_of_each()
  xs = List([1, 2])
  ys = List([true])
  v, u = both(?xs, ?ys)
  print(u)
  w = v.r[0..]
  !ys.clear()
  print(w)

# oracle: holder accept
sub holder()
  xs = List([1, 2])
  l: List[Vo] = List()
  !l.push(gv(?xs))
  w = pick(?l).r[0..]
  !l.clear()
  print(w)

# oracle: holder_given accept
sub holder_given()
  xs = List([1, 2])
  q = gvv(?xs)
  w = same(q.v).r[0..]
  <q
  print(w)

# oracle: other_field accept
sub other_field()
  xs = List([1, 2])
  o = Own(xs: List([3]), n: 4)
  v = mix(?xs, ?o)
  n = v.o.n
  w = v.r[0..]
  print(w, n)
  o.n = 5
  print(o.n)

# oracle: other_path accept
sub other_path()
  o = Own(xs: List([1, 2]), n: 3)
  v = ?o.part()
  w = v.r[0..]
  o.n = 4
  print(w)

# oracle: stored_other accept
sub stored_other()
  xs = List([1, 2])
  ys = List([3])
  k = Kp(k: ?xs[0..])
  !k.keep(?xs)
  w = k.k[0..]
  _ = more(!ys)
  print(w)

sub main()
  a = List([1])
  print(left(), in_generic(!a))
RIG
out=$("$ORACLE" fields.rig 2>&1)
wrong=$(grep '^FAIL' <<<"$out")
[[ -z $wrong ]] || fail "verdicts that differ: $wrong"
expect_has "$out" "not judged: 0 functions of modules with type errors" "fields.rig"
expect_has "$out" "; 0 differences" "fields.rig"
expect_eq "$(grep -c '^# oracle: .* accept$' fields.rig) $(grep -c '^# oracle: .* reject ' fields.rig)" "9 28" "accepted and refused"
