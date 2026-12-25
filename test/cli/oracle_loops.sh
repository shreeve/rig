# `rig-oracle` on a view that a name keeps from one round of a loop to the next
# (Core §5): the same `!x`, made again, is a new view, and a live name that still
# holds the one of the round before stands in its way. The compiler and the
# reference checker must decide each function as it says.
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

cat >loops.rig <<'RIG'
obj Pair
  a: Int
  b: Int

obj Two
  a: Int
  s: String

  fun at(!@) -> !Int from @
    !@a

enum Way
  one(n: Int)
  empty

obj Seen
  v: ?String

api Mk
  type Item

  fun make(!@) -> Item from @

fun slot(x: !Int) -> !Int from x
  <x

fun text(x: !String) -> !String from x
  <x

fun ends(x: !String) -> ?String from x
  ?x

sub two(a: !Int, b: !Int)
  a = a + b

sub both(a: !String, b: !String)
  !a.append(b)

fun sum(a: ?Int, b: ?Int) -> Int
  a + b

fun rest(x: !Two) -> !Two from x
  <x

# oracle: twice reject C4
sub twice()
  x = 0
  y = 0
  w = !y
  for _ in 0..3
    p = slot(!x)
    two(!w, !p)
    w = <p
  print(x, y)

# oracle: twice_view reject C4
sub twice_view()
  x = 0
  y = 0
  w = !y
  for _ in 0..3
    p = !x
    two(!w, !p)
    w = <p
  print(x, y)

# oracle: twice_text reject C4
sub twice_text()
  x = String("a")
  y = String("b")
  w = !y
  for _ in 0..3
    p = text(!x)
    both(!w, !p)
    w = <p
  print(x, y)

# oracle: twice_method reject C4
sub twice_method()
  x = Two(a: 1, s: "a")
  y = 0
  w = !y
  for _ in 0..3
    p = !x.at()
    two(!w, !p)
    w = <p
  print(x.a, y)

# oracle: twice_field reject C4
sub twice_field()
  x = Pair(a: 1, b: 2)
  y = 0
  w = !y
  for _ in 0..3
    p = slot(!x.a)
    two(!w, !p)
    w = <p
  print(x.a, y)

# oracle: twice_param reject C4
sub twice_param(x: !Int, y: !Int)
  w = !y
  for _ in 0..3
    p = slot(!x)
    two(!w, !p)
    w = <p

# oracle: only_made reject C4
sub only_made()
  x = 0
  y = 0
  w = !y
  for _ in 0..3
    p = slot(!x)
    w = w + 1
    w = <p
  print(x, y)

# oracle: read_kept reject C4
sub read_kept()
  x = String("a")
  s = ?x
  for _ in 0..3
    r = ends(!x)
    print(s)
    s = r
  print(x)

# oracle: in_inner reject C4
sub in_inner()
  x = 0
  y = 0
  w = !y
  for _ in 0..3
    for _ in 0..2
      p = slot(!x)
      two(!w, !p)
      w = <p
  print(x, y)

# oracle: from_outer reject C4
sub from_outer()
  x = 0
  y = 0
  w = !y
  for _ in 0..3
    p = slot(!x)
    for _ in 0..2
      w = w + 1
    w = <p
  print(x, y)

# oracle: continues reject C4
sub continues()
  x = 0
  y = 0
  w = !y
  for i in 0..3
    p = slot(!x)
    if i == 1
      w = <p
      continue
    two(!w, !p)
  print(x, y)

# oracle: whiles reject C4
sub whiles()
  x = 0
  y = 0
  n = 0
  w = !y
  while n < 3
    n = n + 1
    p = slot(!x)
    two(!w, !p)
    w = <p
  print(x, y)

# oracle: in_list reject C4
sub in_list()
  x = String("a")
  l: List[?String] = List()
  for _ in 0..3
    !l.push(ends(!x))
  print(l.len)

# oracle: in_field reject C4
sub in_field()
  x = String("a")
  y = String("b")
  k = Seen(v: ?y)
  for _ in 0..3
    r = ends(!x)
    print(k.v)
    k = Seen(v: r)
  print(x)

# oracle: in_task reject C4
sub in_task()
  x = 0
  y = 0
  w = !y
  for _ in 0..3
    t = slot(!x)&
    p = >t
    two(!w, !p)
    w = <p
  print(x, y)

# oracle: in_generic reject C4
fun in_generic[T: Owned](x: !T, y: !T, f: ?sub(!T, !T)) -> Int
  w = !y
  for _ in 0..3
    p = !x
    f(!w, !p)
    w = <p
  1

# oracle: in_closure reject C4
sub in_closure()
  x = 0
  y = 0
  f = |!x, !y|
    w = !y
    for _ in 0..3
      p = slot(!x)
      two(!w, !p)
      w = <p
  f()
  print(x, y)

# oracle: same_element reject C4
sub same_element()
  y = 0
  w = !y
  v: List[Way] = List()
  !v.push(Way.one(n: 1))
  for t in !v
    for _ in 0..2
      match !t
        .one(s) => w = <s
        .empty => pass
      w = w + 1
  print(y, v.len)

# oracle: by_if reject C4
sub by_if()
  x: Int? = 1
  y = 0
  w = !y
  for _ in 0..3
    if !x as v
      two(!w, !v)
      w = <v
  print(y)

# oracle: by_loop reject C4
sub by_loop()
  y = 0
  w = !y
  l = List[Int]([1, 2])
  for _ in 0..3
    for v in !l
      two(!w, !v)
      w = <v
  print(y, l.len)

# oracle: by_own_name reject C4
sub by_own_name()
  x = Two(a: 1, s: "a")
  y = 0
  w = !y
  m = !x
  for _ in 0..3
    p = !m.a
    two(!w, !p)
    w = <p
  print(y, x.a)

# oracle: name_of_pass reject C5
sub name_of_pass()
  y = 0
  w = !y
  for i in 0..3
    x = i
    p = slot(!x)
    w = <p
    w = w + 1
  print(w)

# oracle: handed_on reject C4
sub handed_on()
  a = List[Int]([1, 2])
  y = 0
  z = 0
  v = !y
  w = !z
  for _ in 0..3
    w = <v
    v = !a[0]
    two(!w, !v)
  print(y, z, a.len)

# oracle: first_found reject C4
sub first_found()
  a = List[Int]([1, 2])
  y = 0
  v = !y
  for _ in 0..3
    for x in !a
      v = !x
      break
    v = v + 1
  print(y, a.len)

# oracle: each_name accept
sub each_name()
  x = Two(a: 1, s: "a")
  for _ in 0..3
    m = !x
    p = !m.a
    p = p + 1
  print(x.a)

# oracle: each_round accept
sub each_round()
  x = 0
  y = 0
  for _ in 0..3
    w = !y
    p = slot(!x)
    two(!w, !p)
    w = <p
    w = w + 1
  print(x, y)

# oracle: then_leaves accept
sub then_leaves()
  x = 0
  y = 0
  w = !y
  for i in 0..3
    p = slot(!x)
    p = p + i
    if i == 1
      w = <p
      break
  w = w + 1
  print(x, y)

# oracle: new_first accept
sub new_first()
  x = 0
  y = 0
  w = !y
  for _ in 0..3
    w = !y
    w = w + 1
    p = slot(!x)
    w = <p
  w = w + 1
  print(x, y)

# oracle: reads_only accept
sub reads_only()
  x = 1
  y = 2
  w = ?y
  for _ in 0..3
    p = ?x
    print(sum(w, p))
    w = p
  print(x, y)

# oracle: reads_listed accept
sub reads_listed()
  x = String("a")
  l: List[?String] = List()
  for _ in 0..3
    !l.push(?x)
  print(l.len, x)

# oracle: passes_on accept
sub passes_on()
  x = Two(a: 1, s: "a")
  w = !x
  for _ in 0..3
    w = rest(<w)
    w.a = w.a + 1
  print(x.a)

# oracle: views_again accept
sub views_again()
  x = 0
  w = !x
  for _ in 0..3
    p = slot(!w)
    p = p + 1
  w = w + 1
  print(x)

# oracle: other_field accept
sub other_field()
  x = Pair(a: 1, b: 2)
  w = !x.b
  for _ in 0..3
    p = slot(!x.a)
    two(!w, !p)
  print(x.a, x.b)

sub main()
  print(1)
RIG
out=$("$ORACLE" loops.rig 2>&1)
wrong=$(grep '^FAIL' <<<"$out")
[[ -z $wrong ]] || fail "verdicts that differ: $wrong"
expect_has "$out" "not judged: 0 functions of modules with type errors" "loops.rig"
expect_has "$out" "; 0 differences" "loops.rig"
expect_eq "$(grep -c '^# oracle: .* accept$' loops.rig) $(grep -c '^# oracle: .* reject ' loops.rig)" "9 24" "accepted and refused"

# A name of the round itself (`for t in !v`) is another place in each round, so
# a view of it does not stand in the way of the next one's. The compiler is
# stricter: there the view stays held to `t` (test/oracle/differences). Made of
# one name in every round, it is the same place.
cat >rounds.rig <<'RIG'
enum Way
  one(n: Int)
  empty

fun slot(x: !Int) -> !Int from x
  <x

sub two(a: !Int, b: !Int)
  a = a + b

# oracle: name_of_round accept
sub name_of_round()
  y = 0
  w = !y
  v: List[Way] = List()
  !v.push(Way.one(n: 1))
  !v.push(Way.one(n: 2))
  for t in !v
    match !t
      .one(s) => w = <s
      .empty => pass
  w = w + 1
  print(y, v.len)

# The view of the round before is used while the one of this round is made:
# they are of two places, so neither ends the other.
# oracle: both_rounds accept
sub both_rounds()
  y = 0
  w = !y
  v = List([1, 2, 3])
  for t in !v
    p = slot(!t)
    two(!w, !p)
    w = <p
  w = w + 1
  print(y, v.len)

# oracle: name_before reject C4
sub name_before()
  y = 0
  w = !y
  v: List[Way] = List()
  !v.push(Way.one(n: 1))
  t = !v[0]
  for _ in 0..2
    match !t
      .one(s) => w = <s
      .empty => pass
  w = w + 1
  print(y, v.len)

sub main()
  print(1)
RIG
out=$("$ORACLE" rounds.rig 2>&1)
wrong=$(grep '^FAIL' <<<"$out")
[[ -z $wrong ]] || fail "verdicts that differ: $wrong"
expect_has "$out" "not judged: 0 functions of modules with type errors" "rounds.rig"
expect_has "$out" "STRICTER rounds.rig name_of_round prod=reject ref=accept" "rounds.rig"
expect_has "$out" "STRICTER rounds.rig both_rounds prod=reject ref=accept" "rounds.rig"
expect_has "$out" "; 2 differences" "rounds.rig"
exit 0
