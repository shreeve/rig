# `rig-oracle` on `task.all` with a task that gives a write view (Core §5, §7):
# the call gives the view back, which keeps what its task was given, and a read
# view beside it stands where its type could view nothing the write view writes.
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

cat >all.rig <<'RIG'
use std.task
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

fun nx() -> X
  X(s: String("text, long enough for the heap"), n: 1)

fun pass(x: !X) -> !X from x
  <x

fun ipass(x: !Int) -> !Int from x
  <x

fun epass(x: !X) -> (!X)! from x
  return Bad.no if x.n > 5
  <x

fun wr(x: !X) -> Int
  !x.s.append("+")
  x.n

fun wait(t: Task[Int]) -> Int
  >t

fun go(f: once ?fun() -> Int) -> Int
  f()

fun pass3(x: !X, l: ?List[Int]) -> !X from x
  !x.s.append(l.len)
  <x

fun pass4(x: !X, l: !List[Int]) -> !X from x
  !l.push(1)
  <x

fun slpass(l: !List[String]) -> !List[String] from l
  <l

fun lpass(l: !List[Int]) -> !List[Int] from l
  <l

fun one() -> Int
  1

fun text(x: ?X) -> ?String from x
  ?x.s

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

# `task.all` waits for a task that gives a write view, and gives the view.

# oracle: all_G_and_int accept
sub all_G_and_int()
  a = nx()
  w, k = task.all(pass(!a)&, one()&)
  !w.s.append("!")
  print(a.s, k)

# oracle: all_G_named_and_int accept
sub all_G_named_and_int()
  a = nx()
  t = pass(!a)&
  k, w = task.all(one()&, <t)
  !w.s.append("!")
  print(a.s, k)

# oracle: all_G_fails accept
sub all_G_fails()!
  a = nx()
  t = epass(!a)&
  errdefer <t
  k, w = task.all(one()&, <t)!
  !w.s.append("!")
  print(a.s, k)

# oracle: all_in_closure incomplete
sub all_in_closure()!
  a = nx()
  t = pass(!a)&
  n = time.within(5, |<t|
    w, k = task.all(<t, one()&)
    !w.s.append("!")
    k
  )!
  print(a.s, n)

# oracle: all_G_out_param accept
fun all_G_out_param(a: !X) -> !X from a
  w, k = task.all(pass(<a)&, one()&)
  print(k)
  <w

# oracle: all_G_use_before reject C4
sub all_G_use_before()
  a = nx()
  t = pass(!a)&
  k, w = task.all(one()&, <t)
  print(a.s)
  !w.s.append("!")
  print(k)

# oracle: all_G_then_wait reject C1
sub all_G_then_wait()
  a = nx()
  t = pass(!a)&
  k, w = task.all(one()&, <t)
  !w.s.append("!")
  v = >t
  !v.s.append("!")
  print(k)

# oracle: all_G_out reject C5
fun all_G_out() -> !X from static
  a = nx()
  w, k = task.all(pass(!a)&, one()&)
  print(k)
  <w

# oracle: all_G_and_far accept
sub all_G_and_far()
  l = List[Int]([1, 2])
  b = nx()
  w, s = task.all(lpass(!l)&, text(?b)&)
  !w.push(3)
  print(s)

# oracle: all_far_read_ends accept
sub all_far_read_ends()
  l = List[Int]([1, 2])
  b = nx()
  w, s = task.all(lpass(!l)&, text(?b)&)
  !w.push(3)
  !l.push(4)
  print(s, l.len)

# oracle: all_far_own_view reject C4
sub all_far_own_view()
  l = List[Int]([1, 2])
  b = nx()
  w, s = task.all(lpass(!l)&, text(?b)&)
  !w.push(3)
  b = nx()
  print(s)

# oracle: all_G_and_near reject C4
sub all_G_and_near()
  l: List[String] = List()
  b = nx()
  w, s = task.all(slpass(!l)&, text(?b)&)
  !w.push(String("c"))
  print(s)

sub main()
  print(1)
RIG
out=$("$ORACLE" all.rig 2>&1)
wrong=$(grep '^FAIL' <<<"$out")
[[ -z $wrong ]] || fail "verdicts that differ: $wrong"
expect_has "$out" "not judged: 0 functions of modules with type errors" "all.rig"
expect_eq "$(grep -c '^# oracle: .* accept$' all.rig) $(grep -c '^# oracle: .* incomplete$' all.rig) $(grep -c '^# oracle: .* reject ' all.rig)" "6 1 5" "accepted, accepted but for an instance, and refused"
exit 0
