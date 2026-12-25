# `rig-oracle` and the compiler on a task taken out of a List through a view:
# through `w = !l`, a field of an object, or a parameter's List. The transfer
# gives the task over whole, so it is used once (C1), what it reads stays
# unchanged while it may run (C4) and outlives it (C5). Each function says what
# the reference checker decides, and the compiler must decide the same. In the
# C4 and C5 ones the refusal stands at the List, whose write loan the task still
# carries; it comes before the loan on what the task reads.
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

cat >item_views.rig <<'RIG'
obj X
  s: String
  n: Int

obj Bag
  l: List[Task[Int]]
  n: Int

fun num() -> Int
  1

fun rd(x: ?X) -> Int
  x.n + x.s.len

fun wr(x: !X) -> Int
  !x.s.append(" and more")
  x.n

sub push(l: !List[Task[Int]], x: !X) keeps x
  !l.push(rd(?x)&)

fun take(l: !List[Task[Int]]) -> Task[Int]?
  !l.pop()

fun give(t: Task[Int]) -> Int
  >t

fun same(t: Task[Int]) -> Task[Int]
  t

# oracle: twice_view reject C1
sub twice_view(p: !X, k: Int)
  l: List[Task[Int]] = List()
  w = !l
  t = !w.pop() ?? num()&
  print(>t)
  print(>t)

# oracle: twice_param_kept reject C1
sub twice_param_kept(p: !X, k: Int, l: !List[Task[Int]]) keeps p
  push(!l, !p)
  t = !l.pop() ?? num()&
  print(>t)
  print(>t)

# oracle: twice_field reject C1
sub twice_field(p: !X, k: Int)
  b = Bag(l: List(), n: 1)
  push(!b.l, !p)
  w = !b.l
  t = !w.pop() ?? num()&
  print(>t)
  print(>t)

# oracle: moved_wait_view reject C1
sub moved_wait_view(p: !X, k: Int)
  l: List[Task[Int]] = List()
  w = !l
  t = !w.pop() ?? num()&
  u = <t
  print(>t)
  print(>u)

# oracle: given_wait_view_call reject C1
sub given_wait_view_call(p: !X, k: Int)
  l: List[Task[Int]] = List()
  push(!l, !p)
  w = !l
  t = take(!w) ?? num()&
  print(give(<t))
  print(>t)

# oracle: drop_wait_param_moved reject C1
sub drop_wait_param_moved(p: !X, k: Int, l: !List[Task[Int]]) keeps p
  push(!l, !p)
  w = <l
  t = !w.pop() ?? num()&
  <t
  print(>t)

# oracle: some_path_view_late reject C1
sub some_path_view_late(p: !X, k: Int)
  l: List[Task[Int]] = List()
  w = !l
  !w.push(rd(?p)&)
  t = !w.pop() ?? num()&
  if k == 1
    print(>t)
  print(>t)

# oracle: some_round_view_kept reject C1
sub some_round_view_kept(p: !X, k: Int)
  l: List[Task[Int]] = List()
  push(!l, !p)
  w = !l
  t = !w.pop() ?? num()&
  for _ in 0..k
    print(>t)

# oracle: same_twice_field_obj reject C1
sub same_twice_field_obj(p: !X, k: Int)
  b = Bag(l: List(), n: 1)
  push(!b.l, !p)
  w = !b
  t = !w.l.pop() ?? num()&
  u = same(<t)
  print(>u)
  print(>t)

# oracle: back_twice_view reject C1
sub back_twice_view(p: !X, k: Int)
  l: List[Task[Int]] = List()
  w = !l
  t = !w.pop() ?? num()&
  m: List[Task[Int]] = List()
  !m.push(<t)
  print(>t)

# oracle: gone_write_view_held reject C4
sub gone_write_view_held(p: !X, k: Int)
  l: List[Task[Int]] = List()
  !l.push(rd(?p)&)
  w = !l
  t = !w.pop() ?? num()&
  <l
  p.n = 3
  print(>t)

# oracle: gone_write_field reject C4
sub gone_write_field(p: !X, k: Int)
  b = Bag(l: List(), n: 1)
  push(!b.l, !p)
  w = !b.l
  t = !w.pop() ?? num()&
  <b
  p.n = 3
  print(>t)

# oracle: gone_hand_view_late reject C4
sub gone_hand_view_late(p: !X, k: Int)
  l: List[Task[Int]] = List()
  w = !l
  !w.push(rd(?p)&)
  t = !w.pop() ?? num()&
  <l
  u = wr(!p)&
  print(>u)
  print(>t)

# oracle: gone_moved_view_call reject C4
sub gone_moved_view_call(p: !X, k: Int)
  l: List[Task[Int]] = List()
  push(!l, !p)
  w = !l
  t = take(!w) ?? num()&
  <l
  v = <t
  p.n = 3
  print(>v)

# oracle: returned_view_held reject C5
fun returned_view_held(p: !X, k: Int) -> Task[Int]
  o = X(s: String("own"), n: 2)
  l: List[Task[Int]] = List()
  !l.push(rd(?o)&)
  w = !l
  t = !w.pop() ?? num()&
  <t

# oracle: returned_field_obj reject C5
fun returned_field_obj(p: !X, k: Int) -> Task[Int]
  o = X(s: String("own"), n: 2)
  b = Bag(l: List(), n: 1)
  push(!b.l, !o)
  w = !b
  t = !w.l.pop() ?? num()&
  <t

# oracle: outlives_view_late reject C5
sub outlives_view_late(p: !X, k: Int)
  m: List[Task[Int]] = List()
  if k == 1
    o = X(s: String("own"), n: 2)
    l: List[Task[Int]] = List()
    w = !l
    !w.push(rd(?o)&)
    t = !w.pop() ?? num()&
    !m.push(<t)
  print(m.len)

# oracle: outlives_field reject C5
sub outlives_field(p: !X, k: Int)
  m: List[Task[Int]] = List()
  if k == 1
    o = X(s: String("own"), n: 2)
    b = Bag(l: List(), n: 1)
    push(!b.l, !o)
    w = !b.l
    t = !w.pop() ?? num()&
    !m.push(<t)
  print(m.len)

# oracle: outlives_name_view_held reject C5
sub outlives_name_view_held(p: !X, k: Int)
  t = num()&
  if k == 1
    o = X(s: String("own"), n: 2)
    l: List[Task[Int]] = List()
    !l.push(rd(?o)&)
    w = !l
    t = !w.pop() ?? num()&
  print(>t)

# oracle: wait_view_held accept
sub wait_view_held(p: !X, k: Int)
  l: List[Task[Int]] = List()
  !l.push(rd(?p)&)
  w = !l
  t = !w.pop() ?? num()&
  print(>t)

# oracle: wait_view_call accept
sub wait_view_call(p: !X, k: Int)
  l: List[Task[Int]] = List()
  push(!l, !p)
  w = !l
  t = take(!w) ?? num()&
  print(>t)

# oracle: wait_field accept
sub wait_field(p: !X, k: Int)
  b = Bag(l: List(), n: 1)
  push(!b.l, !p)
  w = !b.l
  t = !w.pop() ?? num()&
  print(>t)

# oracle: wait_param_kept accept
sub wait_param_kept(p: !X, k: Int, l: !List[Task[Int]]) keeps p
  push(!l, !p)
  t = !l.pop() ?? num()&
  print(>t)

# oracle: wait_param_moved accept
sub wait_param_moved(p: !X, k: Int, l: !List[Task[Int]]) keeps p
  push(!l, !p)
  w = <l
  t = !w.pop() ?? num()&
  print(>t)

# oracle: moved_view_late accept
sub moved_view_late(p: !X, k: Int)
  l: List[Task[Int]] = List()
  w = !l
  !w.push(rd(?p)&)
  t = !w.pop() ?? num()&
  u = <t
  print(>u)

# oracle: moved_param_kept accept
sub moved_param_kept(p: !X, k: Int, l: !List[Task[Int]]) keeps p
  push(!l, !p)
  t = !l.pop() ?? num()&
  u = <t
  print(>u)

# oracle: given_field_obj accept
sub given_field_obj(p: !X, k: Int)
  b = Bag(l: List(), n: 1)
  push(!b.l, !p)
  w = !b
  t = !w.l.pop() ?? num()&
  print(give(<t))

sub main()
  print(1)
RIG
out=$("$ORACLE" -v item_views.rig 2>&1)
wrong=$(grep '^FAIL' <<<"$out")
[[ -z $wrong ]] || fail "verdicts that differ: $wrong"
expect_has "$out" "not judged: 0 functions of modules with type errors" "item_views.rig"
expect_has "$out" "; 0 differences, 0 allowlisted" "the compiler and the reference"
expect_eq "$(grep -c ' prod=reject ref=reject ' <<<"$out") $(grep -c '^# oracle: .* accept$' item_views.rig)" "19 8" "functions refused by both, and sound ones"
exit 0
