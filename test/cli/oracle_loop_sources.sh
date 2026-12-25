# `rig-oracle` on what a `for` walks where the elements hold views (Core s4,
# s5): the loop views the List or the array itself, so nothing changes it while
# an element is in use, and what is stored through an element of `!l` is in `l`
# afterwards. The compiler and the reference checker must decide each function
# as it says.
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

cat >loops.rig <<'RIG'
obj Kp
  r: []Int
  n: Int

obj Gp[T]
  r: ?T
  n: Int

obj Ho
  l: List[Kp]
  a: [2]Kp

sub more(xs: !List[Int])
  !xs.push(1)

fun made(ys: ?List[Int]) -> Kp
  Kp(r: ?ys[0..], n: 1)

fun listed(ys: ?List[Int]) -> List[Kp]
  l: List[Kp] = List()
  !l.push(made(ys))
  <l

sub put(k: !Kp, x: ?List[Int]) keeps x
  k.r = ?x[0..]

# A write walk of a List.

# oracle: pushed reject C4
sub pushed()
  ys = List([1])
  l = listed(?ys)
  for q in !l
    !l.push(made(?ys))
    q.n = 3

# oracle: read reject C4
sub read()
  ys = List([1])
  l = listed(?ys)
  for q in !l
    print(l.len)
    q.n = 3

# oracle: emptied reject C4
sub emptied()
  ys = List([1])
  l = listed(?ys)
  for q in !l
    l = List()
    q.n = 3

# oracle: field_pushed reject C4
sub field_pushed()
  ys = List([1])
  h = Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
  for q in !h.l
    !h.l.push(made(?ys))
    q.n = 3

# oracle: generic_pushed reject C4
sub generic_pushed()
  ys = List([1])
  l: List[Gp[List[Int]]] = List()
  !l.push(Gp(r: ?ys, n: 1))
  for q in !l
    !l.push(Gp(r: ?ys, n: 1))
    q.n = 3

# oracle: given_pushed reject C4
sub given_pushed(l: !List[Kp], k: Kp)
  for q in !l
    !l.push(k)
    q.n = 3

# oracle: stored reject C4
sub stored()
  xs = List([2])
  ys = List([1])
  l = listed(?ys)
  for q in !l
    put(!q, ?xs)
  more(!xs)
  print(l[0].r)

# oracle: stored_once reject C4
sub stored_once()
  xs = List([2])
  ys = List([1])
  l = listed(?ys)
  for q in !l
    if q.n == 1
      put(!q, ?xs)
      break
  more(!xs)
  print(l[0].r)

# oracle: stored_in_field reject C4
sub stored_in_field()
  xs = List([2])
  ys = List([1])
  h = Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
  for q in !h.l
    put(!q, ?xs)
  more(!xs)
  print(h.l[0].r)

# An array, whose elements copy and are still seen where they stand.

# oracle: array_changed reject C4
sub array_changed()
  ys = List([1])
  a: [2]Kp = [made(?ys), made(?ys)]
  for q in ?a
    a[0].n = 3
    print(q.n)

# oracle: array_bare reject C4
sub array_bare()
  ys = List([1])
  a: [2]Kp = [made(?ys), made(?ys)]
  for q in a
    a[0] = made(?ys)
    print(q.n)

# oracle: array_field reject C4
sub array_field()
  ys = List([1])
  h = Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
  for q in ?h.a
    h.a = [made(?ys), made(?ys)]
    print(q.n)

# oracle: array_written reject C4
sub array_written()
  ys = List([1])
  a: [2]Kp = [made(?ys), made(?ys)]
  for q in !a
    print(a[0].n)
    q.n = 3

# oracle: array_stored reject C4
sub array_stored()
  xs = List([2])
  ys = List([1])
  a: [2]Kp = [made(?ys), made(?ys)]
  for q in !a
    put(!q, ?xs)
  more(!xs)
  print(a[0].r)

# An array reached through a view of its owner, or through a handle.

# oracle: array_viewed reject C4
sub array_viewed()
  ys = List([1])
  h = Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
  k = ?h
  for q in ?k.a
    h.a = [made(?ys), made(?ys)]
    print(q.n)

# oracle: array_viewed_bare reject C4
sub array_viewed_bare()
  ys = List([1])
  h = Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
  k = ?h
  for q in k.a
    h.a = [made(?ys), made(?ys)]
    print(q.n)

# oracle: array_write_viewed reject C4
sub array_write_viewed()
  ys = List([1])
  h = Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
  k = !h
  for q in ?k.a
    h.a = [made(?ys), made(?ys)]
    print(q.n)

# oracle: array_handle reject C4
sub array_handle()
  ys = List([1])
  h = *Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
  for q in ?h.a
    h = *Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
    print(q.n)

# oracle: array_in_viewed_list reject C4
sub array_in_viewed_list()
  ys = List([1])
  hs: List[Ho] = List()
  !hs.push(Ho(l: listed(?ys), a: [made(?ys), made(?ys)]))
  k = ?hs
  for q in ?k[0].a
    hs = List()
    print(q.n)

# What stays accepted: a change after the loop, of another part, or of what no
# element views, and a view an element holds, kept past a change of the holder.

# oracle: after accept
sub after()
  ys = List([1])
  l = listed(?ys)
  a: [2]Kp = [made(?ys), made(?ys)]
  for q in !l
    q.n = 3
  for q in ?a
    print(q.n)
  !l.push(made(?ys))
  a[0].n = 3
  print(l.len, a[0].n)

# oracle: twice accept
sub twice()
  xs = List([2])
  ys = List([1])
  l = listed(?ys)
  for q in !l
    put(!q, ?xs)
  for q in !l
    put(!q, ?ys)
  !l.push(made(?ys))
  print(l[0].r)

# oracle: written_only accept
sub written_only()
  xs = List([2])
  ys = List([1])
  l = listed(?ys)
  a: [2]Kp = [made(?ys), made(?ys)]
  for q in !l
    q.n = 3
    more(!xs)
  for q in !a
    q.n = 3
    more(!xs)
  print(l[0].r, a[0].r)

# oracle: other_part accept
sub other_part()
  ys = List([1])
  h = Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
  for q in ?h.a
    !h.l.push(made(?ys))
    print(q.n)
  for q in !h.l
    h.a[0].n = 3
    q.n = 4
  print(h.l.len, h.a[0].n)

# oracle: kept accept
sub kept()
  ys = List([1])
  a: [2]Kp = [made(?ys), made(?ys)]
  w = ?ys[0..]
  for q in ?a
    w = q.r
  a[0].n = 3
  print(w, a[0].n)

# oracle: viewed_after accept
sub viewed_after()
  ys = List([1])
  h = Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
  w = ?ys[0..]
  k = ?h
  for q in ?k.a
    w = q.r
  g = *Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
  for q in ?g.a
    w = q.r
  g = *Ho(l: listed(?ys), a: [made(?ys), made(?ys)])
  h.a = [made(?ys), made(?ys)]
  print(w, h.a[0].n, g.a[0].n)

sub main()
  ys = List([1])
  l = listed(?ys)
  given_pushed(!l, made(?ys))
RIG
out=$("$ORACLE" loops.rig 2>&1)
wrong=$(grep '^FAIL' <<<"$out")
[[ -z $wrong ]] || fail "verdicts that differ: $wrong"
expect_has "$out" "not judged: 0 functions of modules with type errors" "loops.rig"
expect_has "$out" "; 0 differences" "loops.rig"
expect_eq "$(grep -c '^# oracle: .* accept$' loops.rig) $(grep -c '^# oracle: .* reject ' loops.rig)" "6 19" "accepted and refused"
