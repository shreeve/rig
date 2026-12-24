# timeout: 300
# A type parameter stands for a value, never for a value or an error: a
# call, a constructor, and an associated type that would make one `X!`
# have an error, whichever of the arguments gives it and wherever what they
# name is declared, and what it says to write instead compiles. `X!` is what a task or a function gives, `Task[T!]`,
# and generics over those run, with the sanitizer.
# builds: shared
source "$ROOT/test/cli/_lib.sh"

export RIG_SANITIZE=1

# What every program below declares: a function that fails, and one that
# copies its parameter.
cat >head.txt <<'END'
fun g(n: Int) -> String!
  String("a text that is long enough for the heap ", n)

fun plain(n: Int) -> String
  String("a text that is long enough for the heap ", n)

sub dup[T: Copy](x: T)
  l = List[T]()
  !l.push(x)
  !l.push(x)
  print(l.len)
END

# refused <name> <text>: the program on stdin, with `head.txt` and without a
# change, and with its declarations in the other order, is refused with TEXT.
refused() {
    local out at
    { cat; echo; cat head.txt; } >"$1.rig"
    awk 'BEGIN { RS = ""; ORS = "\n\n" } { d[NR] = $0 } END { for (i = NR; i; i--) print d[i] }' "$1.rig" >"$1_turned.rig"
    for at in "$1" "$1_turned"; do
        out=$(rig check "$at.rig" 2>&1)
        expect_rc $? 1 "$at: $out"
        expect_has "$out" "$2" "$at"
    done
    n=$((n + 1))
}
# takes <name>: so written, the program on stdin compiles and runs.
takes() {
    local out
    { cat; echo; cat head.txt; } >"$1_takes.rig"
    out=$(rig run "$1_takes.rig" 2>&1) || fail $? "$1, as its error says: $out"
}
n=0
value="a type parameter stands for a value, never for a value or an error"

# By what a parameter's type holds.
while IFS='|' read -r name takes gives waits give; do
    refused "$name" "argument 1 would make \`T\` of \`w\` a \`String!\`; $value: declare \`$gives\` where \`w\` declares \`$takes\`" <<END
sub w[T](t: $takes)
  print("called")

sub main()
$(printf '%b' "$give")
END
    takes "$name" <<END
sub w[T](t: $gives)
$(printf '%b' "$waits")

sub main()
$(printf '%b' "$give")
END
done <<'END'
task|Task[T]|Task[T!]|  _ = >t catch return|  w(g(1)&)
view|?Task[T]|?Task[T!]|  _ = ?t|  t = g(1)&\n  w(?t)\n  _ = >t catch return
set|Tasks[T]|Tasks[T!]|  _ = >t catch return|  ts = Tasks[String!]()\n  w(<ts)
list|List[Task[T]]|List[Task[T!]]|  for u in <t\n    _ = >u catch return|  ts = List[Task[String!]]()\n  w(<ts)
optional|Task[T]?|Task[T!]?|  if <t as u\n    _ = >u catch return|  t: Task[String!]? = g(1)&\n  w(<t)
function|fun(Int) -> T|fun(Int) -> T!|  _ = t(1) catch return|  w(g)
function_view|?fun(Int) -> T|?fun(Int) -> T!|  _ = t(1) catch return|  w(g)
closure|*fun(Int) -> T|*fun(Int) -> T!|  _ = t(1) catch return|  f: *fun(Int) -> String! = *|n| g(n)!\n  w(<f)
END

# A value that owns nothing, whose error owns all the same, and a `sub`.
refused int "argument 1 would make \`T\` of \`w\` an \`Int!\`; $value: declare" <<'END'
fun half(n: Int) -> Int!
  n / 2

fun w[T](t: Task[T]) -> T
  >t

sub main()
  _ = w(half(4)&) catch 0
END
takes int <<'END'
fun half(n: Int) -> Int!
  n / 2

fun w[T](t: Task[T!]) -> T!
  >t!

sub main()
  _ = w(half(4)&) catch 0
END
refused sub "argument 1 would make \`T\` of \`w\` a \`Void!\`; $value, and a \`sub\` gives no value; take it in a function that names what it gives, \`Void!\`, with no \`T\`" <<'END'
sub say(n: Int)!
  print(n)

sub w[T](t: Task[T])
  print("called")

sub main()
  w(say(4)&)
END
takes sub <<'END'
sub say(n: Int)!
  print(n)

sub w(t: Task[Void!])
  >t catch return

sub main()
  w(say(4)&)
END

# At a constructor, a method, and a second parameter; from the type expected
# of the result; from one generic to the next.
refused object "argument 1 would make \`T\` of \`H\` a \`String!\`; $value: declare \`fun(Int) -> T!\` where \`H\` declares \`fun(Int) -> T\`" <<'END'
obj H[T]
  f: fun(Int) -> T

sub main()
  h = H(f: g)
  _ = ?h
END
takes object <<'END'
obj H[T]
  f: fun(Int) -> T!

sub main()
  h = H(f: g)
  _ = ?h
END
refused method "argument 1 would make \`T\` of \`put\` a \`String!\`; $value: declare \`Task[T!]\`" <<'END'
obj K
  n: Int
  sub put[T: Copy](?@, t: Task[T])
    dup(>t)

sub main()
  k = K(n: 1)
  k.put(g(1)&)
END
takes method <<'END'
obj K
  n: Int
  sub put[T](?@, t: Task[T!])
    print(@n)
    _ = >t catch return

sub main()
  k = K(n: 1)
  k.put(g(1)&)
END
refused method_value "argument 1 would make \`T\` of \`w\` a \`String!\`; $value: declare \`fun(?K) -> T!\` where \`w\` declares \`fun(?K) -> T\`" <<'END'
obj K
  n: Int
  fun made(?@) -> String!
    g(@n)!

sub w[T: Copy](f: fun(?K) -> T)
  k = K(n: 1)
  dup(f(?k))

sub main()
  w(K.made)
END
takes method_value <<'END'
obj K
  n: Int
  fun made(?@) -> String!
    g(@n)!

sub w[T](f: fun(?K) -> T!)
  k = K(n: 1)
  _ = f(?k) catch return

sub main()
  w(K.made)
END
refused second "argument 2 would make \`U\` of \`w\` a \`String!\`; $value: declare \`Task[U!]\`" <<'END'
sub w[T, U](t: Task[T], u: Task[U])
  print("called")

sub main()
  w(plain(1)&, g(2)&)
END
refused result "the type expected of the result would make \`T\` of \`nothing\` a \`String!\`; $value: declare \`Task[T!]?\`" <<'END'
fun nothing[T]() -> Task[T]?
  none

sub main()
  t: Task[String!]? = nothing()
  _ = ?t
END
takes result <<'END'
fun nothing[T]() -> Task[T!]?
  none

sub main()
  t: Task[String!]? = nothing()
  _ = ?t
END
refused passed_on "argument 1 would make \`T\` of \`w\` a \`U!\`; $value: declare \`Task[T!]\`" <<'END'
sub w[T](t: Task[T])
  print("called")

sub over[U](t: Task[U!])
  w(<t)

sub main()
  over(g(1)&)
END

# Two arguments that differ: brackets may not give `String!` either.
refused conflict "(argument 1) and \`String!\` (argument 2); they must have one type" <<'END'
sub w[T](t: Task[T], u: Task[T])
  print("called")

sub main()
  w(plain(1)&, g(2)&)
END

# From another module, whose declarations are not to be changed here.
cat >lib.rig <<'END'
pub sub wait[T](t: Task[T])
  _ = >t

pub fun nothing[T]() -> Task[T]?
  none

pub api Mk
  type Item
  fun make(?@) -> Item from @
END
refused elsewhere "argument 1 would make \`T\` of \`lib.wait\` a \`String!\`; $value: handle the failure inside what you pass, so that it gives a \`String\`" <<'END'
use lib

sub main()
  lib.wait(g(1)&)
END
refused result_elsewhere "the type expected of the result would make \`T\` of \`lib.nothing\` a \`String!\`; $value: name the type of the value where the result goes, \`String\`" <<'END'
use lib

sub main()
  t: Task[String!]? = lib.nothing()
  _ = ?t
END
refused associated_elsewhere "never for a value or an error: handle the failure in the method of \`K\`, so that it gives a \`String\`" <<'END'
use lib

obj K: lib.Mk
  n: Int
  fun make(?@) -> String!
    g(@n)!

sub main()
  k = K(n: 1)
  _ = ?k
END
takes elsewhere <<'END'
use lib

obj K: lib.Mk
  n: Int
  fun make(?@) -> String
    g(@n) catch "none"

fun safe(n: Int) -> String
  g(n) catch "none"

sub main()
  lib.wait(safe(1)&)
  t: Task[String]? = lib.nothing()
  _ = ?t
  k = K(n: 1)
  _ = ?k
END

# An associated type, and an addition to every task.
refused associated "\`K\` would make \`Item\` of \`Mk\` a \`String!\`; an associated type stands for a value, never for a value or an error: declare \`Item!\` where a method of \`Mk\` gives \`Item\`" <<'END'
api Mk
  type Item
  fun make(?@) -> Item from @

obj K: Mk
  n: Int
  fun make(?@) -> String!
    g(@n)!

sub main()
  k = K(n: 1)
  _ = ?k
END
takes associated <<'END'
api Mk
  type Item
  fun make(?@) -> Item! from @

obj K: Mk
  n: Int
  fun make(?@) -> String!
    g(@n)!

sub main()
  k = K(n: 1)
  print(k.make() catch return)
END
for of in Task Tasks; do
    give='t = g(1)&'
    [ $of = Tasks ] && give='t = Tasks[String!]()'
    for bound in T 'T: Copy'; do
        for call in '(<t).eat()' 'w(<t)'; do
            says="no method \`eat\` on a \`$of[String!]\`: "
            [ "$call" = 'w(<t)' ] && says="\`w\` needs \`N: Eat\`, and \`$of[String!]\` does not provide \`Eat\`; "
            refused "addition_$n" "$says\`$of[T]\` provides \`Eat\` only where \`T\` is a value, never a value or an error; for one that can fail, write a function that takes a \`$of[T!]\`" <<END
api Eat
  fun eat(<@) -> Int

add $of[$bound]: Eat
  fun eat(<@) -> Int
    t = <@
    _ = >t
    1

fun w[N: Eat](n: N) -> Int
  (<n).eat()

sub main()
  $give
  print($call)
END
        done
    done
    takes "addition_$of" <<END
fun eaten[T](t: $of[T!]) -> Int
  _ = >t catch return 0
  1

sub main()
  $give
  print(eaten(<t))
END
done

# A failure that nothing handles is that error, as in any call.
refused bare "fallible call to \`g\` must be wrapped with \`!\` (propagate) or \`catch\` (handle)" <<'END'
sub main()
  dup(g(1))
END
# A closure literal that gives a task fails in no body.
refused closure_of_task "argument 1 would make \`T\` of \`w\` a \`String!\`; $value: declare \`?fun(Int) -> Task[T!]\` where \`w\` declares \`?fun(Int) -> Task[T]\`" <<'END'
sub w[T](f: ?fun(Int) -> Task[T])
  t = f(1)
  _ = >t

sub main()
  w(|n| g(n)&)
END
takes closure_of_task <<'END'
sub w[T](f: ?fun(Int) -> Task[T!])
  t = f(1)
  _ = >t catch return

sub main()
  w(|n| g(n)&)
END
refused bare_in_closure "fallible call to \`g\` must be wrapped with \`!\` (propagate) or \`catch\` (handle)" <<'END'
sub w[T: Copy](f: ?fun(Int) -> T)
  dup(f(1))

sub main()
  w(|n| g(n))
END
[ "$n" = 32 ] || fail 1 "checked $n programs, not 32"

# Each of these is stopped twice more. With the error above left out (only a
# self-check build can), by the check of every instance, however it was made;
# with that left out too, by what the type holds: `X!` is no value that
# copies, whatever X is, so each is refused before it frees a text twice.
instance() {
    out=$(RIG_SELF_CHECK_FALLIBLE=call rig check "$1.rig" 2>&1)
    expect_rc $? 1 "$1, by its instance: $out"
    expect_has "$out" "; it stands for a value, never for a value or an error" "$1, by its instance"
}
stops() {
    local out
    { cat; echo; cat head.txt; } >"$1.rig"
    out=$(RIG_SELF_CHECK_FALLIBLE=all rig check "$1.rig" 2>&1)
    expect_rc $? 1 "$1, by what it holds: $out"
    expect_has "$out" "$2" "$1, by what it holds"
    instance "$1"
    out=$(rig check "$1.rig" 2>&1)
    expect_has "$out" "$value" "$1"
}
stops copied "\`two[String!]\` cannot use \`T = String!\`: \`String!\` cannot be copied" <<'END'
fun two[T: Copy](t: Task[T]) -> List[T]
  x = >t
  l = List[T]()
  !l.push(x)
  !l.push(x)
  l

sub main()
  l = two(g(1)&)
  print(l.len)
END
stops held "\`a\` owns a \`B[String!]\`, which can't be copied by \`=\`" <<'END'
obj B[T]
  v: T

fun keep[T](t: Task[T]) -> B[T]
  B(v: >t)

sub main()
  a = keep(g(1)&)
  b = a
  _ = ?b
END
stops given "\`two[String!]\` cannot use \`T = String!\`: \`String!\` cannot be copied" <<'END'
sub two[T: Copy](f: ?fun(Int) -> Task[T])
  t = f(1)
  dup(>t)

sub main()
  two(|n| g(n)&)
END
stops handle "\`two[*Cell[Int]!]\` cannot use \`T = *Cell[Int]!\`: \`*Cell[Int]!\` cannot be copied" <<'END'
fun cell(n: Int) -> (*Cell[Int])!
  *Cell(n)

sub two[T: Copy](t: Task[T])
  dup(>t)

sub main()
  two(cell(1)&)
END
stops number "\`two[Int!]\` cannot use \`T = Int!\`: \`Int!\` cannot be copied" <<'END'
fun half(n: Int) -> Int!
  n / 2

sub two[T: Copy](t: Task[T])
  dup(>t)

sub main()
  two(half(4)&)
END
for api in Owned Clone Sends Syncs Print; do
    stops "asks_$api" "\`w[String!]\` cannot use \`T = String!\`" <<END
sub w[T: $api](t: Task[T])
  print("called")

sub main()
  w(g(1)&)
END
done
# With both left out, a task whose error no body waits for is lost by a body
# that drops a `Task[T]`: each of these is refused by what `T` is.
cat >lost.rig <<'END'
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub at_the_end[T](t: Task[T])
  print("held")

sub on_one_path[T](t: Task[T], n: Int)
  if n > 0
    <t
  print("held")

sub a_set[T](ts: Tasks[T])
  print("held")

sub put_in_a_set[T](t: Task[T])
  ts: Tasks[T] = Tasks()
  !ts.add(<t)

sub over[T](a: Task[T], b: Task[T])
  x = <a
  x = <b
  <x

sub over_a_view[T](a: !Task[T], b: Task[T])
  a = <b

sub at_a_return[T](t: Task[T], n: Int)
  return if n > 5
  <t

sub at_a_break[T](l: List[Task[T]], n: Int)
  for t in <l
    break if n > 5
    <t

sub taken[T](o: Task[T]?)
  if <o as t
    print("held")

# What copies may be given with an error too.
sub of_a_copy[T: Copy](t: Task[T])
  print("held")

sub of_plain[T: Copy + Owned](t: Task[T])
  print("held")

# The other passes it on, and the body it goes to drops it.
sub passed_on[T](t: Task[T])
  at_the_end(<t)

sub to_any[T](x: T)
  print("held")

sub to_a_bare_one[T](t: Task[T])
  to_any(<t)

sub unnamed[T](t: Task[T])
  _ = back(<t)

fun back[T](t: Task[T]) -> Task[T]
  <t

obj B[T]
  t: Task[T]

  sub put(?@, u: Task[T])
    print("held")

  sub put_any[U](?@, u: Task[U])
    print("held")

api P
  sub given[T](?@, t: Task[T])
    print("held")

obj Q: P
  n: Int

sub main()
  at_the_end(f(0)&)
  on_one_path(f(0)&, 1)
  ts: Tasks[Int!] = Tasks()
  a_set(<ts)
  put_in_a_set(f(0)&)
  over(f(0)&, f(1)&)
  t = f(0)&
  over_a_view(!t, f(1)&)
  <t
  at_a_return(f(0)&, 0)
  l = List[Task[Int!]]()
  at_a_break(<l, 0)
  taken(f(0)&)
  passed_on(f(0)&)
  to_a_bare_one(f(0)&)
  unnamed(f(0)&)
  b = B(t: f(0)&)
  b.put(f(0)&)
  b.put_any(f(0)&)
  Q(n: 1).given(f(0)&)
END
out=$(RIG_SELF_CHECK_FALLIBLE=all rig check lost.rig 2>&1)
expect_rc $? 1 "lost, by what it holds: $out"
while IFS= read -r says; do
    expect_has "$out" "$says" "lost, by what it holds"
done <<'END'
lost.rig:101:5: error: `B[Int!].put` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: `u` is dropped where its scope ends without being waited for
lost.rig:84:3: error: `at_the_end[Int!]` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: `t` is dropped where its scope ends without being waited for
lost.rig:85:3: error: `on_one_path[Int!]` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: `t` is dropped on some paths where its scope ends without being waited for
lost.rig:13:6:   note: `t` is dropped here, but not on every path
lost.rig:87:3: error: `a_set[Int!]` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: `ts` is dropped where its scope ends without being waited for
lost.rig:88:3: error: `put_in_a_set[Int!]` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: `ts` is dropped where its scope ends without being waited for
lost.rig:89:3: error: `over[Int!]` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: `x` is written over without being waited for
lost.rig:91:3: error: `over_a_view[Int!]` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: what `a` views is written over without being waited for
lost.rig:93:3: error: `at_a_return[Int!]` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: a `return` drops `t` without waiting for it
lost.rig:95:3: error: `at_a_break[Int!]` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: a `break` drops `t` without waiting for it
lost.rig:96:3: error: `taken[Int!]` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: `t` is dropped where its scope ends without being waited for
lost.rig:99:3: error: `unnamed[Int!]` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: `back(<t)` is dropped by `_ =` without being waited for
lost.rig:102:5: error: `put_any[Int!]` breaks a rule in the generic body, where `U = Int!` is what a call that can fail gives: `u` is dropped where its scope ends without being waited for
lost.rig:103:11: error: `Q.given` breaks a rule in the generic body, where `T = Int!` is what a call that can fail gives: `t` is dropped where its scope ends without being waited for
lost.rig:98:3: error: `to_any[Task[Int!]]` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail: `x` is dropped where its scope ends without being waited for
lost.rig:98:3:   note: `to_any[Task[Int!]]` is made by `to_a_bare_one[Int!]`
END
expect_eq "$(grep -c ': error: ' <<<"$out")" 14 "lost, by what it holds: $out"
instance lost
out=$(rig check lost.rig 2>&1)
expect_has "$out" "$value" "lost"
# Where `T` is to copy, that `X!` does not comes first.
{ cat lost.rig; printf '%s\n' '  of_a_copy(f(0)&)' '  of_plain(f(0)&)'; } >lost_copied.rig
out=$(RIG_SELF_CHECK_FALLIBLE=all rig check lost_copied.rig 2>&1)
expect_rc $? 1 "lost_copied, by what it holds: $out"
for of in of_a_copy of_plain; do
    expect_has "$out" "\`$of[Int!]\` cannot use \`T = Int!\`: \`Int!\` cannot be copied" "lost_copied, by what it holds"
done
instance lost_copied
# Written as the error says, `Task[T!]`, the same bodies lose the error too, and
# each has that error itself.
cat >told.rig <<'END'
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub at_the_end[T](t: Task[T!])
  print("held")

sub on_one_path[T](t: Task[T!], n: Int)
  if n > 0
    <t
  print("held")

sub a_set[T](ts: Tasks[T!])
  print("held")

sub put_in_a_set[T](t: Task[T!])
  ts: Tasks[T!] = Tasks()
  !ts.add(<t)

sub over[T](a: Task[T!], b: Task[T!])
  x = <a
  x = <b
  <x

sub over_a_view[T](a: !Task[T!], b: Task[T!])
  a = <b

sub at_a_return[T](t: Task[T!], n: Int)
  return if n > 5
  <t

sub at_a_break[T](l: List[Task[T!]], n: Int)
  for t in <l
    break if n > 5
    <t

sub taken[T](o: Task[T!]?)
  if <o as t
    print("held")

# No call here is needed: each body has its own error.
sub of_a_copy[T](t: Task[T!])
  print("held")

sub of_plain[T](t: Task[T!])
  print("held")

# The other passes it on, and the body it goes to drops it.
sub passed_on[T](t: Task[T!])
  at_the_end(<t)

sub to_any[T](x: T)
  print("held")

sub to_a_bare_one[T](t: Task[T!])
  to_any(<t)

sub unnamed[T](t: Task[T!])
  _ = back(<t)

fun back[T](t: Task[T!]) -> Task[T!]
  <t

obj B[T]
  t: Task[T!]

  sub put(?@, u: Task[T!])
    print("held")

  sub put_any[U](?@, u: Task[U!])
    print("held")

api P
  sub given[T](?@, t: Task[T!])
    print("held")

obj Q: P
  n: Int

sub main()
  at_the_end(f(0)&)
  on_one_path(f(0)&, 1)
  ts: Tasks[Int!] = Tasks()
  a_set(<ts)
  put_in_a_set(f(0)&)
  over(f(0)&, f(1)&)
  t = f(0)&
  over_a_view(!t, f(1)&)
  <t
  at_a_return(f(0)&, 0)
  l = List[Task[Int!]]()
  at_a_break(<l, 0)
  taken(f(0)&)
  passed_on(f(0)&)
  to_a_bare_one(f(0)&)
  unnamed(f(0)&)
  b = B(t: f(0)&)
  b.put(f(0)&)
  b.put_any(f(0)&)
  Q(n: 1).given(f(0)&)
END
out=$(rig check told.rig 2>&1)
expect_rc $? 1 "told: $out"
while IFS= read -r says; do
    expect_has "$out" "$says" "told"
done <<'END'
told.rig:8:19: error: the task `t` can fail, and it is dropped where its scope ends without being waited for, so its error would be lost: wait for it, `>t!`, or handle its error with `catch`
told.rig:11:20: error: the task `t` can fail, and some path drops it where its scope ends without waiting for it, so its error would be lost there: wait for it there too, `>t!`, or throw it away there, `<t`
told.rig:13:6:   note: `t` is dropped here, but not on every path
told.rig:16:14: error: the tasks of `ts` can fail, and they are dropped where its scope ends without being waited for, so their errors would be lost: wait for them, `>ts!`, or handle the error with `catch`
told.rig:20:3: error: the tasks of `ts` can fail, and they are dropped where its scope ends without being waited for, so their errors would be lost: wait for them, `>ts!`, or handle the error with `catch`
told.rig:25:3: error: the task `x` can fail, and this writes over it without waiting for it, so its error would be lost: wait for it first, `>x!`, or throw it away, `<x`
told.rig:29:3: error: the task `a` views can fail, and this writes over it without waiting for it, so its error would be lost: wait for it first where it is held, since a view cannot
told.rig:32:3: error: the task `t` can fail, and this `return` drops it without waiting for it, so its error would be lost: before the `return`, wait for it, `>t!`, or throw it away, `<t`
told.rig:37:5: error: the task `t` can fail, and this `break` drops it without waiting for it, so its error would be lost: before the `break`, wait for it, `>t!`, or throw it away, `<t`
told.rig:41:12: error: the task `t` can fail, and it is dropped where its scope ends without being waited for, so its error would be lost: wait for it, `>t!`, or handle its error with `catch`
told.rig:45:18: error: the task `t` can fail, and it is dropped where its scope ends without being waited for, so its error would be lost: wait for it, `>t!`, or handle its error with `catch`
told.rig:48:17: error: the task `t` can fail, and it is dropped where its scope ends without being waited for, so its error would be lost: wait for it, `>t!`, or handle its error with `catch`
told.rig:62:7: error: the task `back(<t)` can fail, and it is dropped by `_ =` without being waited for, so its error would be lost: name it, `t = ...`, and wait for it, `>t!`, or throw it away, `<t`
told.rig:70:15: error: the task `u` can fail, and it is dropped where its scope ends without being waited for, so its error would be lost: wait for it, `>u!`, or handle its error with `catch`
told.rig:73:22: error: the task `u` can fail, and it is dropped where its scope ends without being waited for, so its error would be lost: wait for it, `>u!`, or handle its error with `catch`
told.rig:77:20: error: the task `t` can fail, and it is dropped where its scope ends without being waited for, so its error would be lost: wait for it, `>t!`, or handle its error with `catch`
told.rig:98:3: error: `to_any[Task[Int!]]` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail: `x` is dropped where its scope ends without being waited for, so its error would be lost: wait for it before the call, and pass what it gives
told.rig:98:3:   note: `to_any[Task[Int!]]` is made by `to_a_bare_one[Int]`
END
expect_eq "$(grep -c ': error: ' <<<"$out")" 16 "told: $out"
# So does a method with a bound of its own, where its `T` is the task and a `_`,
# an arm that leaves a field out, or a new value drops it.
cat >own.rig <<'END'
error E
  bad
fun f(n: Int) -> Int!
  return E.bad if n > 0
  n
obj Bag[T]
  n: Int
enum En[T]
  one(x: T, n: Int)
  two
sub Bag[T: Sends].us(?@, x: T)
  _ = <x
sub Bag[T: Sends].each(?@, l: List[T])
  for _ in <l
    print("a")
sub Bag[T: Sends].opt(?@, o: T?)
  if <o as _
    print("a")
sub Bag[T: Sends].arm(?@, e: En[T])
  match <e
    .one(:n) => print(n)
    .two => print("b")
sub Bag[T: Sends].over(?@, a: T, b: T)
  x = <a
  x = <b
  _ = <x
sub main()
  b = Bag[Task[Int!]](n: 1)
  b.us(f(1)&)
  l = List[Task[Int!]]()
  b.each(<l)
  o: Task[Int!]? = f(1)&
  b.opt(<o)
  b.arm(En.one(x: f(1)&, n: 1))
  b.over(f(1)&, f(1)&)
  i = Bag[Task[Int]](n: 1)
  il = List[Task[Int]]()
  i.each(<il)
END
out=$(rig check own.rig 2>&1)
expect_rc $? 1 "own: $out"
while IFS= read -r says; do
    expect_has "$out" "$says" "own"
done <<'END'
own.rig:31:5: error: `Bag[Task[Int!]].each` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail: `_` is dropped at once without being waited for, so its error would be lost: name it and throw it away, `<t`, or wait for it before the call, and pass what it gives
own.rig:33:5: error: `Bag[Task[Int!]].opt` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail: `_` is dropped at once without being waited for, so its error would be lost: name it and throw it away, `<t`, or wait for it before the call, and pass what it gives
own.rig:34:5: error: `Bag[Task[Int!]].arm` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail: what `.one(:n)` gives no name is dropped at once without being waited for, so its error would be lost: name it and throw it away, `<t`, or wait for it before the call, and pass what it gives
own.rig:35:5: error: `Bag[Task[Int!]].over` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail: `x` is written over without being waited for, so its error would be lost: throw it away first, `<x`, or wait for it before the call, and pass what it gives
END
expect_eq "$(grep -c ': error: ' <<<"$out")" 4 "own: $out"
# `$plain` of it is false, so the branch that copies is not taken.
{ cat head.txt; cat <<'END'; } >plain.rig

fun two[T](t: Task[T]) -> Int
  x = >t
  l = List[T]()
  if $plain(T)
    !l.push(x)
    !l.push(x)
  else
    !l.push(<x)
  l.len

sub main()
  print(two(g(1)&))
END
out=$(RIG_SELF_CHECK_FALLIBLE=all rig run plain.rig 2>&1) || fail $? "plain, by what it holds: $out"
expect_eq "$out" 1 "plain, by what it holds"
out=$(rig check plain.rig 2>&1)
expect_has "$out" "$value" "plain"
instance plain
# Nor is anything copied here: a `T` has no place for the fields of an error,
# so a program that read `why` of one would read no value.
cat >fields.rig <<'END'
use std.task

error E
  bad(why: String)
  worse(n: Int)

error L = E | task.Error

fun half(n: Int) -> Int!L
  return E.bad(why: String("odd ", n)) if n % 2 == 1
  n / 2

fun held[T](t: Task[T]) -> T?
  >t

sub main()
  x = held(half(3)&)
  if <x as y
    n = y catch |e|
      match <e
        E.bad(why) => print("bad", why)
        E.worse(m) => print("worse", m)
        _ => print("other")
      return
    print(n)
END
out=$(rig check fields.rig 2>&1)
expect_rc $? 1 "fields: $out"
expect_has "$out" "argument 1 would make \`T\` of \`held\` an \`Int!L\`; $value" "fields"
instance fields

# Generics over what a task or a function gives.
cat >runs.rig <<'END'
use std.task
use std.par

error E
  bad(why: String)

error L = E | task.Error

fun g(n: Int) -> String!L
  return E.bad(why: String("no ", n)) if n > 5
  String("text ", n)

fun loose(n: Int) -> String!
  String("any ", n)

obj H[T]
  t: Task[T!L]

fun one[T](t: Task[T!L]) -> T!L
  >t!

fun any[T](t: Task[T!]) -> T!
  >t!

fun held[T](h: H[T]) -> T!L
  t = <h.t
  >t!

fun each[T](ts: List[Task[T!L]]) -> List[T]!L
  l = List[T]()
  for t in <ts
    !l.push(>t!)
  l

fun all[T](ts: Tasks[T!L]) -> List[T]!L
  >ts!

fun call[T](f: ?fun(Int) -> T!L) -> T!L
  f(2)!

# The task itself is a value, whatever it gives.
fun same[T](t: T) -> T
  <t

sub say(r: String)
  print(r)

sub tried()!L
  say(one(g(1)&)!)
  say(held(H(t: g(3)&))!)
  say(call(g)!)
  ts = List[Task[String!L]]()
  !ts.push(g(4)&)
  !ts.push(g(5)&)
  print(each(<ts)!)
  s = Tasks[String!L]()
  !s.add(g(1)&)
  !s.add(g(2)&)
  print(all(<s)!.len)
  x, y = task.all(g(1)&, g(2)&)!
  print(x, y)
  t = same(g(5)&)
  say(>t!)
  _ = one(g(9)&)!

sub main()
  say(any(loose(1)&) catch "none")
  print(par.map([1, 2], loose) catch List())
  tried() catch |e|
    match e
      E.bad(why) => print("failed:", why)
      _ => print("other")
END
out=$(rig run runs.rig 2>&1) || fail $? "runs: $out"
expect_eq "$out" 'any 1
["any 1", "any 2"]
text 1
text 3
text 2
["text 4", "text 5"]
2
text 1 text 2
text 5
failed: no 9' "runs"

# lacks <name>: the program NAME/main.rig is refused with the errors on
# standard input, in any order: each one's whole text and place, and no other.
lacks() {
    local out
    out=$(cd "$1" && rig check main.rig 2>&1)
    expect_rc $? 1 "$1: $out"
    expect_eq "$(grep ': error: ' <<<"$out" | LC_ALL=C sort)" "$(LC_ALL=C sort)" "$1"
    l=$((l + 1)) lacked+=("$1")
}
l=0 lacked=()

# What a task that can fail has not: a method, by its name, and an API, at a
# bound of a function, of a type, and of a method, and as a view.
mkdir own other within lib

# Nothing adds anything to a task.
cat >own/main.rig <<'END'
fun g(n: Int) -> Int!
  n / 2

api Shape
  fun area(?@) -> Int

sub show[T: Shape](x: ?T)
  print(x.area())

sub view(x: ?{Shape})
  print(x.area())

obj Held[T: Shape]
  v: T

obj Wrap[T]
  v: T

fun Wrap[T: Shape].size(?@) -> Int
  @v.area()

sub main()
  t = g(1)&
  t.finished()
  show(?t)
  view(?t)
  <t
  ts = Tasks[Int!]()
  !ts.push(g(1)&)
  show(?ts)
  <ts
  h = Held(v: g(1)&)
  _ = ?h
  r = Wrap(v: g(1)&)
  print(r.size())
END
lacks own <<'END'
main.rig:24:5: error: no method `finished` on type `Task`
main.rig:25:3: error: `show[Task[Int!]]` cannot use `T = Task[Int!]`: `show` needs `T: Shape`, and `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
main.rig:26:8: error: `view(?t)` cannot make a view of `t` as a `?{Shape}`: `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
main.rig:29:7: error: no method `push` on type `Tasks`
main.rig:30:3: error: `show[Tasks[Int!]]` cannot use `T = Tasks[Int!]`: `show` needs `T: Shape`, and `Tasks[Int!]` does not provide `Shape`; write `add Tasks[Int!]: Shape` in the module of `Shape`
main.rig:32:7: error: `Held[Task[Int!]]` cannot use `T = Task[Int!]`: `Held` needs `T: Shape`, and `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
main.rig:35:11: error: `Wrap[Task[Int!]].size` needs `T: Shape`, and `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
END

# What is added to tasks is not what is asked for.
cat >other/main.rig <<'END'
fun g(n: Int) -> Int!
  n / 2

api Shape
  fun area(?@) -> Int

sub show[T: Shape](x: ?T)
  print(x.area())

sub view(x: ?{Shape})
  print(x.area())

obj Held[T: Shape]
  v: T

obj Wrap[T]
  v: T

fun Wrap[T: Shape].size(?@) -> Int
  @v.area()

api Eat
  fun eat(<@) -> Int

add Task[T]: Eat
  fun eat(<@) -> Int
    t = <@
    _ = >t
    1

add Tasks[T]: Eat
  fun eat(<@) -> Int
    t = <@
    _ = >t
    1

obj Sq: Shape
  n: Int
  fun area(?@) -> Int
    @n

  fun finished(?@) -> Int
    @n

sub main()
  t = g(1)&
  t.finished()
  show(?t)
  view(?t)
  <t
  ts = Tasks[Int!]()
  !ts.push(g(1)&)
  show(?ts)
  <ts
  h = Held(v: g(1)&)
  _ = ?h
  r = Wrap(v: g(1)&)
  print(r.size())
END
lacks other <<'END'
main.rig:47:5: error: no method `finished` on type `Task`
main.rig:48:3: error: `show[Task[Int!]]` cannot use `T = Task[Int!]`: `show` needs `T: Shape`, and `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
main.rig:49:8: error: `view(?t)` cannot make a view of `t` as a `?{Shape}`: `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
main.rig:52:7: error: no method `push` on type `Tasks`
main.rig:53:3: error: `show[Tasks[Int!]]` cannot use `T = Tasks[Int!]`: `show` needs `T: Shape`, and `Tasks[Int!]` does not provide `Shape`; write `add Tasks[Int!]: Shape` in the module of `Shape`
main.rig:55:7: error: `Held[Task[Int!]]` cannot use `T = Task[Int!]`: `Held` needs `T: Shape`, and `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
main.rig:58:11: error: `Wrap[Task[Int!]].size` needs `T: Shape`, and `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
END

# In a module that is imported.
cat >within/lib.rig <<'END'
fun g(n: Int) -> Int!
  n / 2

api Shape
  fun area(?@) -> Int

sub show[T: Shape](x: ?T)
  print(x.area())

sub view(x: ?{Shape})
  print(x.area())

obj Held[T: Shape]
  v: T

obj Wrap[T]
  v: T

fun Wrap[T: Shape].size(?@) -> Int
  @v.area()

pub sub run()
  t = g(1)&
  t.finished()
  show(?t)
  view(?t)
  <t
  ts = Tasks[Int!]()
  !ts.push(g(1)&)
  show(?ts)
  <ts
  h = Held(v: g(1)&)
  _ = ?h
  r = Wrap(v: g(1)&)
  print(r.size())
END
cat >within/main.rig <<'END'
use lib

sub main()
  lib.run()
END
lacks within <<'END'
lib.rig:24:5: error: no method `finished` on type `Task`
lib.rig:25:3: error: `show[Task[Int!]]` cannot use `T = Task[Int!]`: `show` needs `T: Shape`, and `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
lib.rig:26:8: error: `view(?t)` cannot make a view of `t` as a `?{Shape}`: `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
lib.rig:29:7: error: no method `push` on type `Tasks`
lib.rig:30:3: error: `show[Tasks[Int!]]` cannot use `T = Tasks[Int!]`: `show` needs `T: Shape`, and `Tasks[Int!]` does not provide `Shape`; write `add Tasks[Int!]: Shape` in the module of `Shape`
lib.rig:32:7: error: `Held[Task[Int!]]` cannot use `T = Task[Int!]`: `Held` needs `T: Shape`, and `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
lib.rig:35:11: error: `Wrap[Task[Int!]].size` needs `T: Shape`, and `Task[Int!]` does not provide `Shape`; write `add Task[Int!]: Shape` in the module of `Shape`
END

# From the root, with the APIs, what they are added to, and the bounds in
# another module; the last two are added to a task, but not to one that can
# fail.
cat >lib/lib.rig <<'END'
pub fun g(n: Int) -> Int!
  n / 2

pub api Shape
  fun area(?@) -> Int

pub sub show[T: Shape](x: ?T)
  print(x.area())

pub sub view(x: ?{Shape})
  print(x.area())

pub obj Held[T: Shape]
  pub v: T

pub obj Wrap[T]
  pub v: T

pub fun Wrap[T: Shape].size(?@) -> Int
  @v.area()

pub api Eat
  fun eat(<@) -> Int

add Task[T]: Eat
  fun eat(<@) -> Int
    t = <@
    _ = >t
    1

add Tasks[T]: Eat
  fun eat(<@) -> Int
    t = <@
    _ = >t
    1

pub fun w[N: Eat](n: N) -> Int
  (<n).eat()
END
cat >lib/main.rig <<'END'
use lib

sub main()
  t = lib.g(1)&
  t.finished()
  lib.show(?t)
  lib.view(?t)
  <t
  ts = Tasks[Int!]()
  !ts.push(lib.g(1)&)
  lib.show(?ts)
  <ts
  h = lib.Held(v: lib.g(1)&)
  _ = ?h
  r = lib.Wrap(v: lib.g(1)&)
  print(r.size())
  u = lib.g(1)&
  print((<u).eat())
  v = lib.g(1)&
  print(lib.w(<v))
END
lacks lib <<'END'
main.rig:5:5: error: no method `finished` on type `Task`
main.rig:6:7: error: `lib.show[Task[Int!]]` cannot use `T = Task[Int!]`: `lib.show` needs `T: lib.Shape`, and `Task[Int!]` does not provide `lib.Shape`; write `add Task[Int!]: lib.Shape` in the module of `lib.Shape`
main.rig:7:12: error: `lib.view(?t)` cannot make a view of `t` as a `?{lib.Shape}`: `Task[Int!]` does not provide `lib.Shape`; write `add Task[Int!]: lib.Shape` in the module of `lib.Shape`
main.rig:10:7: error: no method `push` on type `Tasks`
main.rig:11:7: error: `lib.show[Tasks[Int!]]` cannot use `T = Tasks[Int!]`: `lib.show` needs `T: lib.Shape`, and `Tasks[Int!]` does not provide `lib.Shape`; write `add Tasks[Int!]: lib.Shape` in the module of `lib.Shape`
main.rig:13:11: error: `lib.Held[Task[Int!]]` cannot use `T = Task[Int!]`: `lib.Held` needs `T: lib.Shape`, and `Task[Int!]` does not provide `lib.Shape`; write `add Task[Int!]: lib.Shape` in the module of `lib.Shape`
main.rig:16:11: error: `Wrap[Task[Int!]].size` needs `T: lib.Shape`, and `Task[Int!]` does not provide `lib.Shape`; write `add Task[Int!]: lib.Shape` in the module of `lib.Shape`
main.rig:18:14: error: no method `eat` on a `Task[Int!]`: `Task[T]` provides `Eat` only where `T` is a value, never a value or an error; for one that can fail, write a function that takes a `Task[T!]`
main.rig:20:13: error: `lib.w[Task[Int!]]` cannot use `N = Task[Int!]`: `lib.w` needs `N: lib.Eat`, and `Task[Int!]` does not provide `lib.Eat`; `Task[T]` provides `Eat` only where `T` is a value, never a value or an error; for one that can fail, write a function that takes a `Task[T!]`
END
mkdir asked generic elsewhere values

# What no task has, asked for in the other places a type is asked something:
# a field, a method after a view, a clone, a key, an order, `==`, a box, a view
# as an API object, and a lambda's parameter.
cat >asked/main.rig <<'END'
api Shape
  fun area(?@) -> Int

fun g(n: Int) -> String!
  String("t ", n)

sub ap[T](f: ?fun(T) -> Int, x: T)
  print(f(<x))

sub main()
  t = g(1)&
  print(t.eat)
  k = t.on_ed()
  print(k)
  (?t).foo().bar()
  u = +t
  <u
  m: Map[Task[Int!], Int] = Map()
  print(m.len)
  l = List[Task[String!]]()
  !l.sort()
  print(l.contains(g(1)&))
  b: ^{Shape} = ^g(1)&
  print(b.area())
  s: *{Shape} = *g(1)&
  print(s.area())
  ap(|w| w.eat(), g(1)&)
END
lacks asked <<'END'
main.rig:12:11: error: no field `eat` on type `Task`
main.rig:13:9: error: no method `on_ed` on type `Task`
main.rig:15:8: error: no method `foo` on type `Task`
main.rig:16:8: error: `+t` cannot clone a `Task[String!]`: it holds a unique value, which a copy would duplicate; move it with `<t`, or pass a view of it
main.rig:18:6: error: `Map[Task[Int!], Int]` cannot use `K = Task[Int!]`: `Task[Int!]` cannot be hashed
main.rig:21:6: error: `sort[Task[String!]]` cannot use `T = Task[String!]`: `Task[String!]` cannot be ordered
main.rig:22:11: error: `List.contains` cannot use `T = Task[String!]`: `Task[String!]` cannot be compared with `==`
main.rig:23:18: error: `^` boxes a value, and a `Task[String!]` is a handle to work the runtime holds already: hold it as it is
main.rig:25:17: error: `*g(1)&` cannot be viewed as a `*{Shape}`: `Task[String!]` does not provide `Shape`; write `add Task[String!]: Shape` in the module of `Shape`
main.rig:27:12: error: no method `eat` on type `Task`
END

# In a generic function: as it is written, and in the instance a call makes.
cat >generic/main.rig <<'END'
api Shape
  fun area(?@) -> Int

fun g(n: Int) -> String!
  String("t ", n)

sub show[N: Shape](x: ?N)
  print(x.area())

sub ap[T](t: Task[T!])
  t.foo()
  show(?t)
  <t

sub main()
  ap(g(1)&)
END
lacks generic <<'END'
main.rig:11:5: error: no method `foo` on type `Task`
main.rig:12:3: error: `show[Task[T!]]` cannot use `N = Task[T!]`: `show` needs `N: Shape`, and `Task[T!]` does not provide `Shape`; write `add Task[T!]: Shape` in the module of `Shape`
main.rig:16:3: error: `show[Task[String!]]` cannot use `N = Task[String!]`: `show` needs `N: Shape`, and `Task[String!]` does not provide `Shape`; write `add Task[String!]: Shape` in the module of `Shape`
END

# A `T` that would be a value or an error, of another module's function, by
# an argument and by the result, and of its type, by a field.
cat >elsewhere/lib.rig <<'END'
pub sub wait[T](t: Task[T])
  _ = >t

pub fun none_yet[T]() -> Task[T]?
  none

pub obj Held[T]
  pub f: fun(Int) -> T
END
cat >elsewhere/main.rig <<'END'
use lib

fun g(n: Int) -> String!
  String("t ", n)

sub say(n: Int)!
  print(n)

sub main()
  lib.wait(say(1)&)
  t: Task[Void!]? = lib.none_yet()
  _ = ?t
  h = lib.Held(f: g)
  _ = ?h
END
lacks elsewhere <<'END'
main.rig:10:7: error: argument 1 would make `T` of `lib.wait` a `Void!`; a type parameter stands for a value, never for a value or an error, and a `sub` gives no value; take it in a function that names what it gives, `Void!`, with no `T`
main.rig:11:25: error: the type expected of the result would make `T` of `lib.none_yet` a `Void!`; a type parameter stands for a value, never for a value or an error, and a `sub` gives no value; take it in a function that names what it gives, `Void!`, with no `T`
main.rig:13:11: error: argument 1 would make `T` of `lib.Held` a `String!`; a type parameter stands for a value, never for a value or an error: handle the failure inside what you pass, so that it gives a `String`
END

# A call that can fail where a parameter names `T` in a type says to handle
# the failure, each once, whatever `T` would be. The task in the last call is
# an error of its own.
cat >values/main.rig <<'END'
fun g(n: Int) -> String!
  String("t ", n)

sub opt[T](x: T?)
  _ = ?x

sub view[T](x: ?T)
  _ = x

sub change[T](x: !T)
  _ = x

sub all[T](x: List[T])
  print(x.len)

sub both[T](x: T, y: Task[T])
  _ = ?x
  _ = >y

sub main()
  opt(g(1))
  view(?g(1))
  change(!g(1))
  all([g(1), g(2)])
  both(g(1), g(2)&)
END
lacks values <<'END'
main.rig:21:7: error: fallible call to `g` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:22:9: error: fallible call to `g` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:23:11: error: fallible call to `g` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:24:8: error: fallible call to `g` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:24:14: error: fallible call to `g` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:25:8: error: fallible call to `g` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:25:3: error: argument 2 would make `T` of `both` a `String!`; a type parameter stands for a value, never for a value or an error: declare `Task[T!]` where `both` declares `Task[T]`
END

mkdir given bounded known each

# After that error the call gives no type, so nothing that uses what it gave has
# an error that only follows: a function with a bound,
cat >given/main.rig <<'END'
obj Bag[T]
  v: T

fun half(n: Int) -> Int!
  n / 2

fun show[T: Print](b: ?Bag[T]) -> String
  "{b.v}"

sub main()
  b = Bag(v: half(4))
  print(show(?b))
END
lacks given <<'END'
main.rig:11:14: error: fallible call to `half` must be wrapped with `!` (propagate) or `catch` (handle)
END

# a method with one,
cat >bounded/main.rig <<'END'
obj Bag[T]
  v: T

fun half(n: Int) -> Int!
  n / 2

fun Bag[T: Print].text(?@) -> String
  "{@v}"

sub main()
  b = Bag(v: half(4))
  print(b.text())
END
lacks bounded <<'END'
main.rig:11:14: error: fallible call to `half` must be wrapped with `!` (propagate) or `catch` (handle)
END

# a parameter of a type that is known,
cat >known/main.rig <<'END'
obj Bag[T]
  v: T

fun half(n: Int) -> Int!
  n / 2

sub take(b: Bag[Int])
  print(b.v)

sub main()
  b = Bag(v: half(4))
  take(<b)
END
lacks known <<'END'
main.rig:11:14: error: fallible call to `half` must be wrapped with `!` (propagate) or `catch` (handle)
END

# or whatever else would use it.
cat >each/main.rig <<'END'
fun half(n: Int) -> Int!
  n / 2

sub may()!
  print(half(4)!)

fun app[U](f: ?fun() -> U) -> U
  f()

sub main()
  x = half(4)
  print(x + 1)
  y = app(|| half(4))
  z = [half(4), y]
  print(half(4).abs(), z[0])
  for i in 0..half(4)
    print(i)
  if half(4) > 1
    print("a")
  u = may()
  print(u)
END
lacks each <<'END'
main.rig:11:7: error: fallible call to `half` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:13:14: error: fallible call to `half` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:14:8: error: fallible call to `half` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:15:9: error: fallible call to `half` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:16:15: error: fallible call to `half` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:18:6: error: fallible call to `half` must be wrapped with `!` (propagate) or `catch` (handle)
main.rig:20:7: error: fallible call to `may` must be wrapped with `!` (propagate) or `catch` (handle)
END

expect_eq "$l" 12 "the programs refused by whole texts"

# An editor is told the same of each: `rig lsp` publishes what `rig check`
# prints, every error and note at its place.
python3 - "$RIG" "$ROOT" "${lacked[@]}" <<'PY' || exit 1
import os, sys

rig, root, names = sys.argv[1], sys.argv[2], sys.argv[3:]
sys.path.insert(0, os.path.join(root, "test", "cli"))
import _lsp

c = _lsp.Client(rig)
c.request("initialize", {"capabilities": {}})
c.notify("initialized", {})
failed = len(names) != 12
for name in names:
    path = os.path.abspath(os.path.join(name, "main.rig"))
    status, cli = _lsp.cli_diagnostics(rig, path, os.path.dirname(path))
    got = _lsp.lsp_diagnostics(c, path)
    if status != 1 or not cli or sorted(got) != sorted(cli):
        failed = True
        print(f"FAIL: {name}: `rig check` exited {status} with {len(cli)} diagnostics, and `rig lsp` published {len(got)}")
        for d in sorted(set(cli) ^ set(got)):
            print("  only one of them:", d)
c.request("shutdown")
status, err = c.finish()
if status != 0 or err:
    failed = True
    print(f"FAIL: rig lsp exited {status}: {err}")
sys.exit(1 if failed else 0)
PY
