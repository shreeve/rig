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
