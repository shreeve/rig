# `rig-oracle` on a task that may write what it views: it stays in the name it
# is made in, whoever's the loan is (Core §5, docs/design/concurrency.md "Where
# a task may go"). The verdicts read here are the reference checker's alone. A
# task's call with a `!` of its own is refused before either checker looks.
source "$ROOT/test/cli/_lib.sh"
ORACLE="$ROOT/bin/rig-oracle"
[[ -x $ORACLE ]] || fail $? "bin/rig-oracle is not built"

cat >head.rig <<'RIG'
obj X
  s: String
  n: Int

  fun grow(!@) -> Int
    !@s.append(" and more")
    @n

obj Hits
  n: Cell[Int]

  fun bump(!@) -> Int
    !@n.add(1)
    @n.get()

obj Held
  t: Task[Int]

fun wr(x: !X) -> Int
  !x.s.append(" and more")
  x.n

fun rd(x: ?X) -> Int
  x.n

fun opt(x: (!X)?) -> Int
  if <x as w
    return wr(<w)
  0

fun sl(x: ![]String) -> Int
  x[0] = String("other")
  x.len

fun rdo(x: (?X)?) -> Int
  if x as w
    return w.n
  0

fun num() -> Int
  1

fun some(a: !X) -> (!X)? from a
  a

fun ro(a: ?X) -> (?X)? from a
  a
RIG

cat >body.rig <<'RIG'
# What a call may have stored in a task's place writes from there on.
sub put(l: !Task[Int], p: !X) keeps p
  l = rd(?p)&

sub fill(ts: !Tasks[Int], p: !X) keeps p
  !ts.add(rd(?p)&)

sub no_read_stored(a: !X)
  t = num()&
  put(!t, !a)
  print(a.n)
  print(>t)

sub no_read_filled(a: !X)
  ts = Tasks[Int]()
  fill(!ts, !a)
  print(a.n)
  print(>ts)

sub no_read_moved(a: !X)
  t0 = num()&
  put(!t0, !a)
  t = <t0
  print(a.n)
  print(>t)

# But no call stores a task that writes (`no_through`): the one there only
# reads, and may leave.
fun yes_stored_out(p: !X) -> Task[Int] from p
  t = num()&
  put(!t, !p)
  <t

sub yes_stored_moved(p: !X)
  t0 = num()&
  put(!t0, !p)
  t = <t0
  print(>t)

# A task taken out of a place a call may have stored one in.
sub push(l: !List[Task[Int]], p: !X) keeps p
  !l.push(rd(?p)&)

sub yes_stored_item(p: !X)
  l: List[Task[Int]] = List()
  push(!l, !p)
  t = !l.pop() ?? return
  print(>t)

sub yes_stored_field(p: !X)
  h = Held(t: num()&)
  put(!h.t, !p)
  t = <h.t
  print(>t)

sub no_read_item(a: !X)
  l: List[Task[Int]] = List()
  push(!l, !a)
  t = !l.pop() ?? return
  print(a.n)
  print(>t)

# Sound, and the compiler accepts them. Refused here, as before, for the write
# view on the way to the list, or for what a call stored in a parameter's list.
sub no_item_view()
  l: List[Task[Int]] = List()
  w = !l
  t = !w.pop() ?? num()&
  print(>t)

sub no_item_view_moved()
  l: List[Task[Int]] = List()
  w = !l
  t = !w.pop() ?? num()&
  u = <t
  print(>u)

sub no_item_view_read(p: !X)
  l: List[Task[Int]] = List()
  !l.push(rd(?p)&)
  w = !l
  t = !w.pop() ?? return
  print(>t)

sub no_item_view_stored(p: !X)
  l: List[Task[Int]] = List()
  push(!l, !p)
  w = !l
  t = !w.pop() ?? return
  print(>t)

sub no_item_param(l: !List[Task[Int]], p: !X) keeps p
  push(!l, !p)
  t = !l.pop() ?? return
  print(>t)

sub no_item_param_moved(l: !List[Task[Int]], p: !X) keeps p
  push(!l, !p)
  w = <l
  t = !w.pop() ?? return
  print(>t)

# Waited for, canceled, or dropped where it is made.
fun yes_bound(p: !X) -> Int
  t = wr(!p)&
  >t

fun yes_moved(p: (!X)?) -> Int
  t = opt(<p)&
  >t

fun yes_slice(p: ![]String) -> Int
  t = sl(<p)&
  >t

fun yes_again(p: !X) -> Int
  t = wr(!p)&
  a = >t
  u = !p.grow()&
  a + >u

sub yes_stored(a: !X)
  t = num()&
  put(!t, !a)
  print(>t)
  print(a.n)

sub yes_filled(a: !X)
  ts = Tasks[Int]()
  fill(!ts, !a)
  print(>ts)
  print(a.n)

# A view of a task's place is no task, and stores one that only reads.
fun yes_local_view(p: !X) -> Int
  t = num()&
  l = !t
  l = rd(?p)&
  >t

sub yes_passed_on(l: !Task[Int], p: !X) keeps p
  m = <l
  put(!m, !p)

# A `!` of a value that holds a Cell limits it as a `?` does.
fun yes_marked(h: !Hits) -> Task[Int] from h
  (!h).bump()&

# A task taken out of a list the caller may write is none that writes.
sub yes_item(l: !List[Task[Int]])
  t = !l.pop() ?? return
  print(>t)

sub yes_item_optional(l: !List[Task[Int]])
  o = !l.pop()
  if <o as t
    print(>t)

sub yes_item_moved(l: !List[Task[Int]])
  w = <l
  t = !w.pop() ?? return
  print(>t)

fun yes_item_out(l: !List[Task[Int]]) -> Task[Int]? from l
  !l.pop()

# A task that only reads what its caller may write.
fun yes_read(p: !X) -> Task[Int] from p
  rd(?p)&

fun yes_read_bound(p: !X) -> Task[Int] from p
  t = rd(?p)&
  <t

fun yes_read_named(p: !X) -> Task[Int] from p
  q = ?p
  rd(q)&

fun yes_read_optional(p: !X) -> Task[Int] from p
  rdo(ro(?p))&

fun yes_read_inner(p: (!X)?) -> Task[Int] from p
  if <p as w
    return rd(?w)&
  num()&

fun yes_read_held(p: !X) -> Held from p
  Held(t: rd(?p)&)

sub main()
  a = X(s: String("text"), n: 1)
  print(yes_bound(!a))
RIG
{ cat head.rig; echo; cat body.rig; } >tasks.rig
out=$("$ORACLE" -v tasks.rig 2>&1)
no=0 yes=0
while read -r fn; do
    line=$(grep -E "^([A-Z]+ )?tasks\.rig $fn prod=" <<<"$out")
    case $fn in
    no_read_*) expect_has "$line" 'ref=reject C4' "$fn"; no=$((no + 1)) ;;
    no_*) expect_has "$line" 'ref=reject T2' "$fn"; no=$((no + 1)) ;;
    *) expect_has "$line" 'ref=accept' "$fn"; yes=$((yes + 1)) ;;
    esac
done < <(sed -nE 's/^(fun|sub) ([a-z_]+)\(.*/\2/p' tasks.rig)
expect_eq "$no $yes" "10 35" "functions refused and accepted"

# A task that writes and leaves its name. The compiler's types refuse each of
# these, and the reference judges no module with an error of types. So each
# stands alone here: one that the compiler lets by is refused by T2.
cat >gone.rig <<'RIG'
# The caller's loan, to write, given whole to the task.
fun no_moved(p: (!X)?) -> Task[Int] from p
  opt(<p)&

fun no_bound(p: (!X)?) -> Task[Int] from p
  t = opt(<p)&
  <t

fun no_held(p: (!X)?) -> Held from p
  Held(t: opt(<p)&)

# A new view of what the caller's is of.
fun no_made(p: !X) -> Task[Int] from p
  opt(some(!p))&

# A place reached through a write view is no name of this function.
sub no_through(l: !Task[Int], p: !X) keeps p
  l = wr(!p)&

sub no_through_optional(l: !(Task[Int]?), p: !X) keeps p
  l = wr(!p)&

fun no_local_view(p: !X) -> Int
  t = num()&
  l = !t
  l = wr(!p)&
  >t
RIG
gone=0
while read -r fn; do
    { cat head.rig; echo; awk -v fn="$fn" -v RS= '$0 ~ "(fun|sub) " fn "\\("' gone.rig; printf '\nsub main()\n  print(num())\n'; } >"$fn.rig"
    out=$("$ORACLE" -v "$fn.rig" 2>&1)
    line=$(grep -E "^([A-Z]+ )?$fn\.rig $fn prod=" <<<"$out")
    if [[ -n $line ]]; then
        expect_has "$line" 'ref=reject T2' "$fn"
    else
        expect_has "$out" 'functions of modules with type errors' "$fn"
        expect_has "$("$RIG" check "$fn.rig" 2>&1)" 'holds a write view while it runs' "$fn"
    fi
    gone=$((gone + 1))
done < <(sed -nE 's/^(fun|sub) (no_[a-z_]+)\(.*/\2/p' gone.rig)
expect_eq "$gone" 7 "tasks that write and leave their name"
exit 0
