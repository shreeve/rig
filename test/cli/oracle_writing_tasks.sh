# `rig-oracle` on a task that gives a write view, and on one that writes and is
# given to a closure (Core §5, SPEC §18 "Loans"): where it may go, and what the
# view it gives keeps. Each verdict is the reference checker's alone, stated
# beside its function.
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

cat >writes.rig <<'RIG'
use std.time

error Bad
  no

api Mk
  type Item

  fun make(!@) -> Item from @

obj X: Mk
  s: String
  n: Int

  fun make(!@) -> !String from @
    !@s

obj Y: Mk
  n: Int

  fun make(!@) -> !Int from @
    !@n

obj Keep[M: Mk]
  k: Int

  fun pass(?@, x: M.Item) -> M.Item from x
    <x

  fun through(x: M.Item) -> M.Item from x
    <x

fun pick[T, U](x: !T, s: ?U) -> ?U from x, s
  s

fun nx() -> X
  X(s: String("text, long enough for the heap"), n: 1)

fun pass(x: !X) -> !X from x
  <x

fun pass2(x: !X, y: ?X) -> !X from x
  !x.s.append(y.s)
  <x

fun ipass(x: !Int) -> !Int from x
  <x

fun opass(x: !X) -> (!X)? from x
  <x

fun epass(x: !X) -> (!X)! from x
  return Bad.no if x.n > 5
  <x

fun spass(x: ![]Int) -> ![]Int from x
  <x

fun tk[M: Mk](x: M.Item) -> M.Item from x
  <x

fun wr(x: !X) -> Int
  !x.s.append("+")
  x.n

fun ewr(x: !X) -> Int!
  return Bad.no if x.n > 5
  !x.s.append("+")
  x.n

sub ws(x: !X)
  !x.s.append("+")

fun rd(x: ?X) -> Int
  x.n

fun wait(t: Task[Int]) -> Int
  >t

fun go(f: once ?fun() -> Int) -> Int
  f()

fun goT(f: once ?fun() -> Task[Int]) -> Task[Int] from f
  f()

fun goL(f: once ?fun() -> List[Task[Int]]) -> List[Task[Int]] from f
  f()

fun many(f: ?fun() -> Int) -> Int
  f() + 1

fun pass3(x: !X, l: ?List[Int]) -> !X from x
  !x.s.append(l.len)
  <x

fun pass4(x: !X, l: !List[Int]) -> !X from x
  !l.push(1)
  <x

fun one() -> Int
  1

fun lgo(l: !List[Task[Int]], f: once ?fun(!List[Task[Int]]) -> Int) -> Int
  f(!l)

obj Slot
  t: Task[Int]?

obj Hits
  n: Cell[Int]

  fun bump(!@) -> Int
    !@n.add(1)
    @n.get()

fun hp(h: !*Hits) -> !*Hits from h
  <h

# What a task gives may be a write view: the task does not store it. The view
# keeps every view the task was given, as it was given.

# oracle: wait_push accept
sub wait_push(a: !X)
  t = pass(<a)&
  w = >t
  !w.s.append("!")

# oracle: local_wait accept
sub local_wait()
  a = nx()
  t = pass(!a)&
  w = >t
  !w.s.append("!")
  print(a.s)

# oracle: direct accept
sub direct()
  a = nx()
  t = pass(!a)&
  print(wr(>t))
  print(a.s)

# oracle: dropped accept
sub dropped()
  a = nx()
  t = pass(!a)&
  <t
  print(a.s)

# oracle: left accept
sub left()
  a = nx()
  t = pass(!a)&
  print(1)

# oracle: fails accept
sub fails()!
  a = nx()
  t = epass(!a)&
  w = >t!
  !w.s.append("!")
  print(a.s)

# oracle: opt accept
sub opt()
  a = nx()
  t = opass(!a)&
  if >t as w
    !w.s.append("!")
  print(a.s)

# oracle: slice accept
sub slice()
  l = [1, 2, 3]
  t = spass(!l[..])&
  w = >t
  w[0] = 5
  print(l[0])

# oracle: item accept
sub item()
  a = nx()
  t = tk[X](!a.make())&
  w = >t
  !w.append("!")
  print(a.s)

# oracle: out_of_param accept
fun out_of_param(a: !X) -> !X from a
  t = pass(<a)&
  >t

# oracle: other_read_ok accept
sub other_read_ok()
  a = nx()
  b = nx()
  t = pass2(!a, ?b)&
  w = >t
  print(b.s)
  !w.s.append("!")

# oracle: kept_other_read accept
sub kept_other_read()
  a = nx()
  l = List[Int]([1, 2])
  t = pass3(!a, ?l)&
  w = >t
  print(l.len)
  !w.s.append("!")

# oracle: kept_after accept
sub kept_after()
  a = nx()
  l = List[Int]([1, 2])
  t = pass4(!a, !l)&
  w = >t
  !w.s.append("!")
  !l.push(3)
  print(l.len, a.s)

# oracle: marked accept
sub marked()
  h = *Hits(n: Cell[Int](1))
  t = hp(!h)&
  w = >t
  print(!w.bump())

# oracle: read_in_closure accept
sub read_in_closure()
  a = nx()
  t = pass(!a)&
  f = |?t| 1
  print(f())
  w = >t
  !w.s.append("!")

# oracle: before_wait reject C4
sub before_wait()
  a = nx()
  t = pass(!a)&
  print(a.s)
  w = >t
  !w.s.append("!")

# oracle: while_w reject C4
sub while_w()
  a = nx()
  t = pass(!a)&
  w = >t
  print(a.s)
  !w.s.append("!")

# oracle: change_while_w reject C4
sub change_while_w()
  a = nx()
  t = pass(!a)&
  w = >t
  a = nx()
  print(w.s)

# oracle: moved_while_w reject C4
sub moved_while_w()
  a = nx()
  t = pass(!a)&
  w = >t
  _ = <a
  print(w.s)

# oracle: outlives reject C4
sub outlives()
  b = nx()
  w = !b
  if b.n > 0
    a = nx()
    t = pass(!a)&
    w = >t
  !w.s.append("!")

# oracle: out_of_function reject C5
fun out_of_function() -> !X from static
  a = nx()
  t = pass(!a)&
  >t

# oracle: other_read reject C4
sub other_read()
  a = nx()
  b = nx()
  t = pass2(!a, ?b)&
  w = >t
  b = nx()
  !w.s.append(w.s)

# oracle: kept_other_type reject C4
sub kept_other_type()
  a = nx()
  l = List[Int]([1, 2])
  t = pass3(!a, ?l)&
  w = >t
  !l.push(3)
  !w.s.append("!")

# oracle: kept_other_write reject C4
sub kept_other_write()
  a = nx()
  l = List[Int]([1, 2])
  t = pass4(!a, !l)&
  w = >t
  print(l.len)
  !w.s.append("!")

# A closure called once may take a task that writes, and one that gives a write
# view, and wait for it or drop it.

# oracle: own_once accept
sub own_once()
  a = nx()
  t = wr(!a)&
  n = go(|<t| >t)
  print(a.s, n)

# oracle: own_drop accept
sub own_drop()
  a = nx()
  t = wr(!a)&
  n = go(|<t| 0)
  print(a.s, n)

# oracle: own_view accept
sub own_view()
  a = nx()
  t = pass(!a)&
  n = go(|<t| wr(>t))
  print(a.s, n)

# oracle: own_nested accept
sub own_nested()
  a = nx()
  t = pass(!a)&
  n = go(|<t| go(|<t| wr(>t)))
  print(a.s, n)

# oracle: own_fails accept
sub own_fails()
  a = nx()
  t = ewr(!a)&
  n = go(|<t| >t catch 0)
  print(a.s, n)

# oracle: read_out accept
sub read_out()
  a = nx()
  t = rd(?a)&
  u = goT(|<t| <t)
  print(a.s, >u)

# One that gives a write view does not move on in there, nor to a closure that may
# be called again; one that writes and gives a value may, but not out.

# oracle: own_moves accept
sub own_moves()
  a = nx()
  t = wr(!a)&
  n = go(|<t|
    u = <t
    >u
  )
  print(a.s, n)

# oracle: own_lists accept
sub own_lists()
  a = nx()
  t = wr(!a)&
  n = go(|<t|
    l: List[Task[Int]] = List()
    !l.push(<t)
    l.len
  )
  print(a.s, n)

# oracle: own_passes accept
sub own_passes()
  a = nx()
  t = wr(!a)&
  n = go(|<t| wait(<t))
  print(a.s, n)

# oracle: own_moves_G reject T2
sub own_moves_G()
  a = nx()
  t = pass(!a)&
  n = go(|<t|
    u = <t
    wr(>u)
  )
  print(a.s, n)

# oracle: own_ternary_G reject T2
sub own_ternary_G(k: Int)
  a = nx()
  t = pass(!a)&
  n = go(|<t, +k|
    u = <t if k > 0 else <t
    wr(>u)
  )
  print(a.s, n)

# oracle: many_W accept
sub many_W()
  a = nx()
  t = wr(!a)&
  f = |<t| 1
  n = f() + f()
  print(n)

# oracle: many_G reject T2
sub many_G()
  a = nx()
  t = pass(!a)&
  f = |<t| 1
  n = f() + f()
  print(n)

# oracle: many_then_use reject C4
sub many_then_use()
  a = nx()
  t = wr(!a)&
  f = |<t| 1
  print(a.s)
  n = f() + f()
  print(n)

# oracle: own_gives_task reject T2
sub own_gives_task()
  a = nx()
  t = wr(!a)&
  u = goT(|<t| <t)
  print(>u)

# oracle: own_list_out reject T2
sub own_list_out()
  a = nx()
  t = wr(!a)&
  l = goL(|<t|
    m: List[Task[Int]] = List()
    !m.push(<t)
    <m
  )
  print(l.len)

# oracle: own_stored_out reject T2
sub own_stored_out()
  a = nx()
  t = wr(!a)&
  l: List[Task[Int]] = List()
  n = go(|<t, !l|
    !l.push(<t)
    1
  )
  print(n, l.len)

# oracle: own_field_out reject T2
sub own_field_out()
  a = nx()
  t = wr(!a)&
  h = Slot(t: none)
  n = go(|<t, !h|
    h.t = <t
    1
  )
  if <h.t as u
    print(n, >u)

# oracle: own_early_out reject T2
sub own_early_out(k: Int)
  a = nx()
  t = wr(!a)&
  u = goT(|<t, +k|
    if k > 0
      return <t
    one()&
  )
  print(a.s, >u)

# oracle: own_given_out reject T2
sub own_given_out()
  a = nx()
  t = wr(!a)&
  l: List[Task[Int]] = List()
  n = lgo(!l, |<t, x: !List[Task[Int]]|
    !x.push(<t)
    1
  )
  print(n, l.len)

# oracle: own_nested_out reject T2
sub own_nested_out()
  a = nx()
  t = wr(!a)&
  u = goT(|<t| goT(|<t| <t))
  print(>u)

# oracle: own_param_out reject T2
fun own_param_out(p: !X) -> Task[Int] from p
  t = wr(<p)&
  goT(|<t| <t)

# So is one whose result is an associated type, where that is a write view. What it
# gives views what the call was given, also an `Int`, as a call's result does.

# oracle: gen_moves reject T2
fun gen_moves_in[M: Mk](x: M.Item) -> Int
  t = tk[M](<x)&
  go(|<t|
    u = <t
    _ = >u
    1
  )

sub gen_moves()
  a = nx()
  print(gen_moves_in[X](!a.make()))

# oracle: int_item reject C4
sub int_item()
  b = Y(n: 1)
  t = tk[Y](!b.make())&
  y = >t
  b = Y(n: 2)
  print(?y)

# oracle: int_item_ok accept
sub int_item_ok()
  b = Y(n: 1)
  t = tk[Y](!b.make())&
  y = >t
  y = y + 1
  print(b.n)

# oracle: gen_in_list reject W1
fun gen_in_list_in[M: Mk + Sends, M.Item: Sends](m: !M) -> Int
  t = !m.make()&
  go(|<t|
    l = [<t]
    l.len
  )

sub gen_in_list()
  a = nx()
  print(gen_in_list_in[X](!a))

# oracle: gen_moved reject T2
fun gen_moved_in[M: Mk + Sends, M.Item: Sends](m: !M) -> Int
  t = !m.make()&
  go(|<t|
    u = <t
    <u
    1
  )

sub gen_moved()
  a = nx()
  print(gen_moved_in[X](!a))

# oracle: gen_waited accept
fun gen_waited_in[M: Mk + Sends, M.Item: Sends](m: !M) -> Int
  t = !m.make()&
  go(|<t|
    _ = >t
    1
  )

sub gen_waited()
  a = nx()
  print(gen_waited_in[X](!a))

# oracle: gen_many reject T2
fun gen_many_in[M: Mk + Sends, M.Item: Sends](m: !M) -> Int
  t = !m.make()&
  many(|<t|
    1
  )

sub gen_many()
  a = nx()
  print(gen_many_in[X](!a))

# The body of another module's `time.within` is not written out here, so what these
# calls do in it is left undecided. What the closure lets out is not.

# oracle: within_int incomplete
sub within_int()!
  a = nx()
  t = wr(!a)&
  n = time.within(5, |<t| >t)!
  print(a.s, n)

# oracle: within_fails incomplete
sub within_fails()!
  a = nx()
  t = ewr(!a)&
  n = time.within(5, |<t| >t!)!
  print(a.s, n)

# oracle: within_view incomplete
sub within_view()!
  a = nx()
  t = pass(!a)&
  n = time.within(5, |<t| wr(>t))!
  print(a.s, n)

# oracle: within_dropped incomplete
sub within_dropped()!
  a = nx()
  t = ewr(!a)&
  n = time.within(5, |<t|
    <t.cancel()!
    0
  )!
  print(a.s, n)

# oracle: within_nested incomplete
sub within_nested()!
  a = nx()
  t = wr(!a)&
  n = time.within(5, |<t| time.within(4, |<t| >t)!)!
  print(a.s, n)

# oracle: within_gives_task reject T2
sub within_gives_task()!
  a = nx()
  t = wr(!a)&
  u = time.within(5, |<t| <t)!
  print(>u)

# oracle: within_stored_out reject T2
sub within_stored_out()!
  a = nx()
  t = wr(!a)&
  l: List[Task[Int]] = List()
  n = time.within(5, |<t, !l|
    !l.push(<t)
    1
  )!
  print(a.s, n)
  print(l.len)

# oracle: param_loan_within incomplete
sub param_loan_within(p: !X)!
  t = wr(<p)&
  n = time.within(5, |<t| >t)!
  print(n)

# oracle: param_loan_within_out reject T2
fun param_loan_within_out(p: !X) -> Task[Int]! from p
  t = wr(<p)&
  time.within(5, |<t| <t)!

# A task beside them changes nothing for a write view whose place could
# hold nothing that the result views (Core §7).
# oracle: beside_task accept
sub beside_task()
  n = 1
  b = String("some text")
  t = one()&
  s = pick(!n, ?b)
  n = 2
  print(s, >t)

# oracle: beside_none accept
sub beside_none()
  n = 1
  b = String("some text")
  s = pick(!n, ?b)
  n = 2
  print(s)

# oracle: beside_task_text reject C4
sub beside_task_text()
  n = String("other text")
  b = String("some text")
  t = one()&
  s = pick(!n, ?b)
  n = String("a new text")
  print(s, >t)

sub main()
  print(1)
RIG
out=$("$ORACLE" writes.rig 2>&1)
wrong=$(grep '^FAIL' <<<"$out")
[[ -z $wrong ]] || fail "verdicts that differ: $wrong"
expect_has "$out" "not judged: 0 functions of modules with type errors" "writes.rig"
expect_eq "$(grep -c '^# oracle: .* accept$' writes.rig) $(grep -c '^# oracle: .* incomplete$' writes.rig) $(grep -c '^# oracle: .* reject ' writes.rig)" "29 6 30" "accepted, accepted but for an instance, and refused"
exit 0
