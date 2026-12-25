# `rig-oracle` on a task that can fail: what a name owns directly is waited for,
# moved, or given up on every way out, by `errdefer <t` where an error leaves
# the function (Core §2 sentence 3, §7), and that line's own rules. Each verdict
# is the reference checker's alone, stated beside its function.
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

cat >lost.rig <<'RIG'
use std.task
use std.time

error E
  bad
  worse

enum Held
  one(n: Int, t: Task[Int!])
  two

obj Box
  t: Task[Int!]

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

fun pair(t: Task[Int!], n: Int) -> Int!
  >t! + n

fun two() -> (Task[Int!], Task[Int!])
  return f(1)&, f(2)&

fun two_or() -> (Task[Int!], Task[Int!])!
  n = f(0)!
  return f(n)&, f(2)&

# oracle: named accept
fun named(n: Int) -> Int!
  t = f(1)&
  errdefer <t
  k = f(n)!
  k + >t!

# oracle: unnamed reject T3
fun unnamed(n: Int) -> Int!
  t = f(1)&
  k = f(n)!
  k + >t!

# oracle: waited_first accept
fun waited_first(n: Int) -> Int!
  t = f(1)&
  j = >t!
  j + f(n)!

# oracle: both_named accept
fun both_named(n: Int) -> Int!
  t, u = two()
  errdefer <t
  errdefer <u
  k = f(n)!
  k + >t! + >u!

# oracle: one_named reject T3
fun one_named(n: Int) -> Int!
  t, u = two()
  errdefer <t
  k = f(n)!
  k + >t! + >u!

# oracle: last_wait accept
fun last_wait() -> Int!
  t = f(1)&
  u = f(2)&
  errdefer <u
  a = >t!
  a + >u!

# oracle: last_wait_no reject T3
fun last_wait_no() -> Int!
  t = f(1)&
  u = f(2)&
  a = >t!
  a + >u!

# oracle: too_late reject B2
fun too_late(n: Int) -> Int!
  t = f(1)&
  print(n)
  errdefer <t
  k = f(n)!
  k + >t!

# oracle: after_other reject B2
fun after_other(n: Int) -> Int!
  t = f(1)&
  errdefer print("x")
  errdefer <t
  k = f(n)!
  k + >t!

# oracle: before_other accept
fun before_other(n: Int) -> Int!
  t = f(1)&
  errdefer <t
  errdefer print("x")
  k = f(n)!
  k + >t!

# oracle: in_a_branch reject B2
fun in_a_branch(n: Int) -> Int!
  t = f(1)&
  if n > 0
    errdefer <t
    print(n)
  k = f(n)!
  k + >t!

# oracle: parameter accept
fun parameter(t: Task[Int!], n: Int) -> Int!
  errdefer <t
  k = f(n)!
  k + >t!

# oracle: parameter_no reject T3
fun parameter_no(t: Task[Int!], n: Int) -> Int!
  k = f(n)!
  k + >t!

# oracle: parameter_late reject B2
fun parameter_late(t: Task[Int!], n: Int) -> Int!
  print(n)
  errdefer <t
  k = f(n)!
  k + >t!

# oracle: rounds accept
fun rounds(n: Int) -> Int!
  l = List[Task[Int!]]()
  !l.push(f(0)&)
  s = 0
  for t in <l
    errdefer <t
    s += f(n)!
    s += >t!
  s

# oracle: rounds_no reject T3
fun rounds_no(n: Int) -> Int!
  l = List[Task[Int!]]()
  !l.push(f(0)&)
  s = 0
  for t in <l
    s += f(n)!
    s += >t!
  s

# oracle: rounds_break reject T3
fun rounds_break(n: Int) -> Int!
  l = List[Task[Int!]]()
  !l.push(f(0)&)
  for t in <l
    errdefer <t
    break if n > 3
    print(>t!)
  n

# oracle: arm accept
fun arm(h: Held, n: Int) -> Int!
  match <h
    .one(n: i, :t) =>
      errdefer <t
      k = f(i)!
      return k + >t!
    .two => print(n)
  0

# oracle: arm_no reject T3
fun arm_no(h: Held, n: Int) -> Int!
  match <h
    .one(n: i, :t) =>
      print(i)
      k = f(n)!
      return k + >t!
    .two => print(n)
  0

# oracle: arm_guard reject T3
fun arm_guard(h: Held, n: Int) -> Int!
  match <h
    .one(n: i, :t) if f(i)! > 0 =>
      errdefer <t
      k = f(n)!
      return k + >t!
    .one => print("one")
    .two => print(n)
  0

# oracle: arm_guard_pure accept
fun arm_guard_pure(h: Held, k: Int) -> Int!
  match <h
    .one(n: i, :t) if i > k =>
      errdefer <t
      j = f(i)!
      return j + >t!
    .one(n: i, :t) => return >t! + i
    .two => print(k)
  0

# oracle: from_optional accept
fun from_optional(o: Task[Int!]?, n: Int) -> Int!
  if <o as t
    errdefer <t
    return f(n)! + >t!
  0

# oracle: nested_name reject B2
fun nested_name(o: Task[Int!]?, n: Int) -> Int!
  if <o as t
    if n > 0
      errdefer <t
      print(n)
    return f(n)! + >t!
  0

# oracle: in_a_list accept
fun in_a_list(n: Int) -> Int!
  l = List[Task[Int!]]()
  !l.push(f(0)&)
  f(n)!

# oracle: in_an_optional accept
fun in_an_optional(n: Int) -> Int!
  o: Task[Int!]? = f(0)&
  k = f(n)!
  _ = ?o
  k

# oracle: in_a_field accept
fun in_a_field(n: Int) -> Int!
  b = Box(t: f(0)&)
  k = f(n)!
  _ = ?b
  k

# oracle: argument reject T3
fun argument(t: Task[Int!], n: Int) -> Int!
  errdefer <t
  pair(<t, f(n)!)!

# oracle: argument_made reject T3
fun argument_made(n: Int) -> Int!
  pair(f(1)&, f(n)!)!

# oracle: argument_after accept
fun argument_after(n: Int) -> Int!
  k = f(n)!
  pair(f(1)&, k)!

# oracle: all_nested reject T3
fun all_nested(n: Int) -> Int!
  a, b = task.all(f(1)&, f(f(n)!)&)!
  a + b

# oracle: results reject T3
fun results(t: Task[Int!], n: Int) -> (Task[Int!], Int)!
  errdefer <t
  return <t, f(n)!

# oracle: results_first accept
fun results_first(t: Task[Int!], n: Int) -> (Int, Task[Int!])!
  errdefer <t
  return f(n)!, <t

# oracle: failing_call accept
fun failing_call() -> Int!
  t, u = two_or()!
  errdefer <t
  errdefer <u
  >t! + >u!

# oracle: failing_call_caught accept
fun failing_call_caught() -> Int!
  t, u = two_or() catch return E.worse
  errdefer <t
  errdefer <u
  >t! + >u!

# oracle: return_error accept
fun return_error(n: Int) -> Int!
  t = f(1)&
  errdefer <t
  return E.worse if n > 2
  >t!

# oracle: return_error_no reject T3
fun return_error_no(n: Int) -> Int!
  t = f(1)&
  return E.worse if n > 2
  >t!

# oracle: return_maybe reject T3
fun return_maybe(n: Int) -> Int!
  t = f(1)&
  errdefer <t
  return n if n > 0 else E.worse

# oracle: return_maybe_settled accept
fun return_maybe_settled(n: Int) -> Int!
  t = f(1)&
  errdefer <t
  k = >t catch n
  return k if n > 0 else E.worse

# oracle: return_value reject T3
fun return_value(n: Int) -> Int!
  t = f(1)&
  errdefer <t
  return n if n > 0
  >t!

# oracle: absent reject T3
fun absent(n: Int?) -> Int?
  t = f(1)&
  k = n?
  <t
  k

# oracle: a_set accept
fun a_set(n: Int) -> Int!
  ts = Tasks[Int!]()
  errdefer <ts
  !ts.add(f(n)&)
  k = f(n)!
  l = >ts!
  k + l.len

# oracle: a_set_no reject T3
fun a_set_no(n: Int) -> Int!
  ts = Tasks[Int!]()
  !ts.add(f(n)&)
  k = f(n)!
  l = >ts!
  k + l.len

# oracle: set_add_no reject T3
fun set_add_no(n: Int) -> Int!
  ts = Tasks[Int!]()
  !ts.add(f(f(n)!)&)
  l = >ts!
  l.len

# oracle: a_string accept
fun a_string(n: Int) -> Int!
  s = String("a")
  errdefer <s
  k = f(n)!
  k + s.len

# oracle: written_over reject T3
fun written_over(n: Int) -> Int!
  t = f(1)&
  errdefer <t
  t = f(2)&
  >t! + f(n)!

# oracle: written_again accept
fun written_again(n: Int) -> Int!
  t = f(1)&
  errdefer <t
  a = >t!
  t = f(2)&
  b = f(n)!
  a + b + >t!

# oracle: written_again_line reject B2
fun written_again_line(n: Int) -> Int!
  t = f(1)&
  errdefer <t
  a = >t!
  t = f(2)&
  errdefer <t
  b = f(n)!
  a + b + >t!

# oracle: taken_from_list reject T3
fun taken_from_list(n: Int) -> Int!
  l = List[Task[Int!]]()
  !l.push(f(0)&)
  t = !l.pop() ?? return 0
  k = f(n)!
  k + >t!

# oracle: taken_no_name reject T3
fun taken_no_name(n: Int) -> Int!
  l = List[Task[Int!]]()
  !l.push(f(0)&)
  pair(!l.pop() ?? f(3)&, f(n)!)!

# oracle: caught accept
fun caught(n: Int) -> Int
  t = f(1)&
  k = f(n) catch 3
  k + (>t catch 1)

fun apply(n: Int, g: ?fun(Int) -> Int!) -> Int!
  g(n)!

# An error that leaves the closure leaves the function's tasks alone.
# oracle: closure accept
fun closure(n: Int) -> Int!
  t = f(1)&
  a = apply(n, |k| f(k)!) catch 0
  a + >t!

# oracle: closure_own reject T3
fun closure_own(n: Int) -> Int!
  apply(n, |k|
    t = f(k)&
    j = f(k)!
    j + >t!
  )!

# oracle: closure_own_named accept
fun closure_own_named(n: Int) -> Int!
  apply(n, |k|
    t = f(k)&
    errdefer <t
    j = f(k)!
    j + >t!
  )!

# oracle: within incomplete
fun within(n: Int) -> Int!
  t = f(n)&
  time.within(5, |<t| >t!)!

# oracle: within_no reject T3
fun within_no(n: Int) -> Int!
  t = f(n)&
  time.within(5, |<t, +n|
    k = f(n)!
    k + >t!
  )!

# oracle: within_named incomplete
fun within_named(n: Int) -> Int!
  t = f(n)&
  time.within(5, |<t, +n|
    errdefer <t
    k = f(n)!
    k + >t!
  )!

# oracle: within_never reject T3
fun within_never(n: Int) -> Int!
  t = f(n)&
  time.within(5, |<t|
    _ = ?t
    f(0)!
  )!

# oracle: thrown_away accept
sub thrown_away()
  t = f(1)&
  _ = <t
  <f(1)&

# oracle: guard_group reject T3
fun guard_group(n: Int) -> Int!
  o: Task[Int!]? = f(n)&
  if <o as t and n > 3
    return >t!
  0

# oracle: ternary_line reject B2
fun ternary_line(n: Int) -> Int!
  t = f(1)&
  errdefer <t if n > 0
  k = f(n)!
  k + >t!

# oracle: a_block reject B2
fun a_block(n: Int) -> Int!
  t = f(1)&
  errdefer
    <t
  k = f(n)!
  k + >t!

# oracle: a_defer reject B2
fun a_defer(n: Int) -> Int!
  t = f(1)&
  defer <t
  k = f(n)!
  k

# oracle: a_view accept
fun a_view(t: ?Task[Int!], n: Int) -> Int!
  _ = t
  f(n)!

# oracle: over_a_view reject T3
fun over_a_view(t: !Task[Int!], n: Int) -> Int!
  t = f(1)&
  f(n)!

# oracle: over_an_element accept
fun over_an_element(n: Int) -> Int!
  l = List[Task[Int!]]()
  !l.push(f(0)&)
  l[0] = f(1)&
  f(n)!

# oracle: loop_continue reject T3
fun loop_continue(n: Int) -> Int!
  for i in 0..n
    t = f(i)&
    errdefer <t
    continue if i == 2
    print(>t!)
  n

# oracle: moved_on accept
fun moved_on(n: Int) -> Task[Int!]!
  t = f(1)&
  errdefer <t
  k = f(n)!
  print(k)
  t

# oracle: on_some_paths reject T3
fun on_some_paths(n: Int) -> Int!
  t = f(1)&
  errdefer <t
  if n > 0
    <t
  f(n)!

# The line names, once, what the body owns and may drop.
# oracle: line_of_a_view reject B2
fun line_of_a_view(n: Int) -> Int!
  s = String("a")
  u = ?s
  errdefer <u
  k = f(n)!
  k + u.len

# oracle: line_of_a_write_view reject B2
fun line_of_a_write_view(n: Int) -> Int!
  s = String("a")
  u = !s
  errdefer <u
  k = f(n)!
  !u.append("b")
  k

# oracle: line_of_a_parameter_view reject B2
fun line_of_a_parameter_view(u: ?String, n: Int) -> Int!
  errdefer <u
  k = f(n)!
  k + u.len

# oracle: line_of_an_element reject C7
fun line_of_an_element(n: Int) -> Int!
  l = List[String]()
  k = 0
  for u in l
    errdefer <u
    k += f(n)! + u.len
  k

# oracle: line_of_a_type_parameter accept
fun line_of_a_type_parameter[T](u: T, n: Int) -> Int!
  errdefer <u
  f(n)!

# oracle: line_twice reject B2
fun line_twice(n: Int) -> Int!
  t = f(1)&
  errdefer <t
  errdefer <t
  k = f(n)!
  k + >t!

# oracle: line_in_parentheses reject B2
fun line_in_parentheses(n: Int) -> Int!
  t = f(1)&
  errdefer (<t)
  k = f(n)!
  k + >t!

# Refused where they are written, though no error leaves after them.
# oracle: block_before_no_error reject B2
fun block_before_no_error(n: Int) -> Int!
  k = f(n)!
  s = String("a")
  errdefer
    <s
  k

# oracle: late_before_no_error reject B2
fun late_before_no_error(n: Int) -> Int!
  k = f(n)!
  s = String("a")
  print(k)
  errdefer <s
  k

# oracle: payload_passed_over accept
sub payload_passed_over(h: Held)
  match <h
    .one(:n) => print(n)
    .two => print(2)

# oracle: element_view_over reject T3
sub element_view_over(l: !List[Task[Int!]])
  for w in !l
    w = f(1)&

# oracle: field_over accept
sub field_over()
  b = Box(t: f(1)&)
  b.t = f(2)&

# oracle: joined_lost reject T3
sub joined_lost(n: Int)
  t = f(1)& if n > 0 else f(2)&
  print(n)

sub main()
  print(named(0) catch -1)
RIG
out=$("$ORACLE" lost.rig 2>&1)
wrong=$(grep '^FAIL' <<<"$out")
[[ -z $wrong ]] || fail "verdicts that differ: $wrong"
expect_has "$out" "not judged: 0 functions of modules with type errors" "lost.rig"
expect_eq "$(grep -c '^# oracle: .* accept$' lost.rig) $(grep -c '^# oracle: .* reject T3$' lost.rig) $(grep -c '^# oracle: .* reject [BC][0-9]$' lost.rig)" "32 30 17" "functions accepted, refused for a lost error, and refused for the line"

# A generic body loses an error where it is called with such a task as its `T`:
# a method that nothing calls is not asked about, nor one that only such a
# method calls. Rig calls `eq`, `order`, `hash_into`, and `print` by itself, of
# a type that names their API on its header: those are asked where the type is.
cat >generic.rig <<'RIG'
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

obj Bag[T]
  xs: List[T] = List()

  sub skip(!@)
    if !@xs.pop() as x
      print("one")

  sub twice(!@)
    !@skip()

sub drain[T](b: !Bag[T])
  !b.twice()

obj Kk[T]: Eq
  n: Int
  l: List[T]

  sub lose(?@)
    z = List[T]()
    while !z.pop() as y
      _ = ?y

  fun eq(?@, other: ?Kk[T]) -> Bool
    @lose()
    @n == other.n

obj Plain[T]
  n: Int

  fun eq_of(?@, other: ?Plain[T]) -> Bool
    z = List[T]()
    while !z.pop() as y
      _ = ?y
    @n == other.n

obj Up[T]
  xs: List[T]

  fun next(!@) -> Int?
    if !@xs.pop() as y
      return 1
    none

api Sized
  fun size(?@) -> Int

obj Mine[T]: Sized
  n: Int

  fun size(?@) -> Int
    z = List[T]()
    while !z.pop() as y
      _ = ?y
    @n

fun sized[S: Sized](s: ?S) -> Int
  s.size()

# oracle: called reject T3
sub called()
  b: Bag[Task[Int!]] = Bag()
  !b.skip()

# oracle: called_deep reject T3
sub called_deep()
  b: Bag[Task[Int!]] = Bag()
  drain(!b)

# oracle: only_held_chain accept
sub only_held_chain()
  b: Bag[Task[Int!]] = Bag()
  !b.xs.push(f(2)&)
  _ = ?b

# oracle: only_held accept
sub only_held()
  b: Bag[Task[Int!]] = Bag()
  !b.xs.push(f(1)&)

# oracle: fine_type accept
sub fine_type()
  b: Bag[Task[Int]] = Bag()
  !b.skip()

# oracle: eq_calls reject T3
sub eq_calls()
  k = Kk[Task[Int!]](n: 1, l: List())
  _ = ?k

# oracle: eq_no_header accept
sub eq_no_header()
  k = Plain[Task[Int!]](n: 1)
  _ = ?k

# oracle: eq_no_header_called reject T3
sub eq_no_header_called()
  k = Plain[Task[Int!]](n: 1)
  print(k.eq_of(?k))

# oracle: not_iterated accept
sub not_iterated()
  u = Up[Task[Int!]](xs: List())
  _ = ?u

# oracle: iterated reject T3
sub iterated()
  u = Up[Task[Int!]](xs: List())
  for i in !u
    print(i)

# oracle: api_not_called accept
sub api_not_called()
  m = Mine[Task[Int!]](n: 1)
  _ = ?m

# oracle: api_bound reject T3
sub api_bound()
  m = Mine[Task[Int!]](n: 1)
  print(sized(?m))

sub main()
  print(1)
RIG
out=$("$ORACLE" generic.rig 2>&1)
wrong=$(grep '^FAIL' <<<"$out")
[[ -z $wrong ]] || fail "verdicts that differ: $wrong"
expect_has "$out" "not judged: 0 functions of modules with type errors" "generic.rig"
expect_eq "$(grep -c '^# oracle: .* accept$' generic.rig) $(grep -c '^# oracle: .* reject T3$' generic.rig)" "6 6" "instances accepted and refused"
exit 0
