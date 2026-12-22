# Ownership without a collector

> **Make ordinary code effortless and consequential decisions explicit.**
>
> Use a value without a mark. Write `?` to keep a read view. Once
> established, a read view flows naturally through subsequent reads.

Every program that allocates must answer one question: when is
memory given back? C leaves it to you, and a missed `free` leaks while
a second one corrupts the heap. Go, Java, and Python hand it to a
garbage collector, which frees memory at a moment you cannot see and
may pause the program to do it.

Rust answers at compile time, with no collector. The price is a
second language of lifetimes:

```rust
fn longest<'a>(a: &'a str, b: &'a str) -> &'a str {
    if a.len() >= b.len() { a } else { b }
}
```

The `'a` says the result lives no longer than both arguments. You
write it, and thread it through every type that holds a reference.

Rig frees every allocation at a point you can see, with no collector
and no lifetime syntax. This chapter shows where each value is released,
how the compiler tracks a view without being told, and the one leak it
does not prevent.

## Four kinds of value

Every value in Rig is one of four kinds, and the kind decides what a
plain use does:

```rig
obj Point
  x: Int
  y: Int

sub main()
  p = Point(x: 1, y: 2)
  q = p
  q.x = 9
  names = List([3, 4])
  kept = <names
  shared = *Point(x: 5, y: 6)
  again = +shared
  view = ?kept
  print(p.x, q.x, kept.len, again.x, view.len)
```

```output
1 9 2 5 2
```

- **Plain** data owns nothing, so it copies: `q = p` makes a second
  `Point`, and changing `q` leaves `p` alone. Numbers, `Bool`, and
  objects and enums of plain parts are plain.
- An **owning** value holds a resource, such as a `List`'s memory. It
  has one owner, so it moves, and `<names` says so.
- A **handle** points at a value on the heap. `*Point(...)` makes a
  counted one, and `+shared` adds a count.
- A **view** sees a value it does not own. `?kept` makes a read view of `kept`, and
  `kept` stays where it is.

A bare owner never copies by accident. The compiler names the three
things you might have meant:

```rig reject
sub main()
  names = List([3, 4])
  kept = names
  print(kept.len)
```

```error
`names` owns a `List[Int]`, which can't be copied by `=`: write `<names` to move it, `+names` to clone it, or `?names` to view it
```

Only owners and handles release anything. So the rest of the chapter
asks two questions: where does an owner drop, and how long may a view
of it last?

## Where a value drops

An owner that is not moved drops where its scope ends, on every path
out of it:

```rig
obj Ticket
  id: Int

  drop(!@)
    print("ticket", @id, "closed")

sub file(t: Ticket)
  print("filed", t.id)

sub run(urgent: Bool)
  a = Ticket(id: 1)
  b = Ticket(id: 2)
  if urgent
    file(<b)
    return
  print("routine")

sub main()
  run(true)
  print("--")
  run(false)
```

```output
filed 2
ticket 2 closed
ticket 1 closed
--
routine
ticket 2 closed
ticket 1 closed
```

On the urgent path, `file(<b)` moves the second ticket into `file`,
which drops it when it returns, and the early `return` drops the first.
On the routine path, both drop at the end of `run`, the last declared
first. No path forgets a ticket, and none closes one twice.

## What `rig emit` shows

`rig emit` prints the Zig a program becomes. Here is `run`:

```text
pub inline fn run(__rig_in_urgent: bool) void {
    const urgent = rig.rt(__rig_in_urgent);
    var a = Ticket{ .id = 1 };
    defer rig.drop(&a);
    var b = Ticket{ .id = 2 };
    var __rig_alive_b = true;
    defer if (__rig_alive_b) { __rig_alive_b = false; rig.drop(&b); };
    if (urgent) {
        rig.rt(file(rig.take(&__rig_alive_b, b)));
        return;
    }
    rig.print(.{ "routine", "\n" });
}
```

Each owner gets a Zig `defer`, which runs on every way out of the
scope, in reverse order. `a` is never moved, so its `defer` is plain.
`b` may be moved, so its `defer` is **guarded** by a flag:
`rig.take` clears the flag as it hands `b` to `file`, and the `defer`
then does nothing. The cost of a move that might happen is one Boolean,
and you can read it in the output. That is the whole mechanism.

## A view out of a function

A function may hand back a view of what it was passed as a view. Here is
`longest`, with no lifetime written:

```rig
fun longest(a: ?String, b: ?String) -> ?String
  if a.len >= b.len
    a
  else
    b

sub main()
  city = String("Lisbon")
  town = String("Porto")
  r = longest(?city, ?town)
  print(r, r.len)
  !town.append(" and Gaia")
  print(longest(city, town))
```

```output
Lisbon 6
Porto and Gaia
```

The signature is the whole contract. The result is a `?String`, and
both arguments could hold one, so `r` is a view of `city` and of
`town`, and both stay read-only until the last use of `r`. After the
first `print`, `town` may change. Use a value without a mark; write `?`
to keep a read view. The sigils are written where `r` keeps the result, and
in the last line it is used at once, so they go unwritten. `longest` itself
writes none: once established, a read view flows naturally through
subsequent reads. Its parameters are `?String`, so `a` and `b` are read
views already, and what is read from them is one too, as `p.name` is of
a `p: ?Person`. A kept read view has one `?` between it and its owner, here
the one at the call. Plain data is copied; on plain data, `?` makes a view
instead.

A `?` over a branching value views each branch: `?(city if c else town)`
is `?city if c else ?town` ([Branching values](#branching-values) has
the rest). It works over owners, as below, and over read
views such as `a` and `b` in `longest`, where it changes nothing:

```rig
sub main()
  city = String("Lisbon")
  town = String("Porto")
  r = ?(city if city.len > 5 else town)
  print(r)
```

```output
Lisbon
```

## Keeping what a loop finds

A `for` uses what it walks, so `for line in text.lines()` needs no `?`, and
`text` is read-only until the loop ends. Its name is for use as well:

```rig
sub main()
  text = String("Faro\nLisbon\nPorto")
  best: ?String = ""
  for line in text.lines()
    best = ?line if line.len > best.len
  print(best)
```

```output
Lisbon
```

`best` outlives the pass, so its view is kept, and the `?` says so. When a
header reads an owned value with no `?`, the names it binds are for use: to
keep one, or a part of one, write the `?` there (`best = ?line`) or on the
header (`for line in ?text.lines()`). A `match`, a `matches`, and an `if` or
`while` with `as` are headers too.

Both spellings make the same program. Mark the keep for one kept view, where
the reader sees what stays; mark the header when several are kept, or when
the loop is there to collect them:

```rig
sub main()
  text = String("Faro\nLisbon\nPorto")
  long: List[?String] = List()
  short: List[?String] = List()
  for line in ?text.lines()
    if line.len > 4
      !long.push(line)
    else
      !short.push(line)
  print(long, short)
```

```output
["Lisbon", "Porto"] ["Faro"]
```

After `for p in ?people`, `p` is a read view, and so is what is read
from it: `first = p.name` keeps a view of `people` with no other `?`. Over
an owner, `for p in people`, `p` is for use, and the `?` goes on the
header or at the keep, `first = ?p.name`. A call given an owner takes the
`?` where the owner is read: `k = first(?people).name`.

## What a view cannot outlive

A function may not return a view of something it owns, because that
value drops when the function returns:

```rig reject
fun longest(a: ?String, b: ?String) -> ?String
  joined = String(a, b)
  if joined.len > 10
    ?joined
  else
    a
```

```error
cannot return a view of `joined`, which belongs to this function
```

And a caller may not drop what a live result views:

```rig reject
fun longest(a: ?String, b: ?String) -> ?String
  if a.len >= b.len
    a
  else
    b

sub main()
  city = String("Lisbon")
  town = String("Porto")
  r = longest(?city, ?town)
  <town
  print(r)
```

```error
cannot drop `town` while a read view of it is still in use
```

## Saying which argument: `from`

Sometimes a result views only one of the arguments. `from` says which:

```rig
fun strip(s: ?String, prefix: ?String) -> ?String from s
  if s.starts_with(prefix)
    s[prefix.len..]
  else
    s

sub main()
  line = String("cmd: deploy")
  tag = String("cmd: ")
  rest = strip(?line, ?tag)
  <tag
  print(rest)
```

```output
deploy
```

Without `from s`, `rest` would keep `tag` read-only too, and `<tag` would be
rejected. With it, `tag` is free again as `strip` returns. The
standard library writes its own `text.strip_prefix` the same way.

`from` is not a promise you are trusted to keep. The compiler checks
the body against it:

```rig reject
fun strip(s: ?String, prefix: ?String) -> ?String from s
  if s.starts_with(prefix)
    s[prefix.len..]
  else
    prefix
```

```error
`strip` returns a view of `prefix`, but its signature says it views only `s`
```

Rust would write `'a` and `'b` here. Rig writes one word, and only
when the default, every argument that could hold the result, is too
wide.

## A view a callee keeps: `keeps`

A call may also keep a view after it returns, by storing it in what it
was passed as a write view. `keeps` says so:

```rig
obj Watcher
  page: ?String
  hits: Int

  sub watch(!@, page: ?String) keeps page
    @page = page

  sub look(!@, word: ?String)
    if @page.contains(word)
      @hits += 1

sub main()
  w = Watcher(page: "", hits: 0)
  page = String("the quick brown fox")
  !w.watch(?page)
  word = String("fox")
  !w.look(?word)
  <word
  !w.look("cat")
  print(w.page, w.hits)
  !page.append(" jumps")
  print(page)
```

```output
the quick brown fox 1
the quick brown fox jumps
```

`watch` keeps `page`, so `page` stays read-only while `w` is used. `look`
keeps nothing, so `word` may drop the moment `look` returns. After the
last use of `w`, `page` may change, but not before:

```rig reject
obj Watcher
  page: ?String

  sub watch(!@, page: ?String) keeps page
    @page = page

sub main()
  w = Watcher(page: "")
  page = String("the quick brown fox")
  !w.watch(?page)
  !page.append(" jumps")
  print(w.page)
```

```error
cannot change `page` while a read view of it is still in use
```

The error's note names the call that kept it. A body that stores a
view without saying so is rejected, with the clause to write:

```rig reject
obj Watcher
  page: ?String

  sub watch(!@, page: ?String)
    @page = page
```

```error
its signature does not keep `page`; say so: `keeps page`
```

So a signature tells a caller everything a call does with its views:
`from` says what the result views, and `keeps` what the call holds on
to. Every other view ends when the call returns.

## Views in fields and containers

A view is a value like any other. A field may hold one, and so may a
`List`:

```rig
obj Shortlist
  all: ?List[String]
  short: List[?String]

sub main()
  names: List[String] = List()
  !names.push(String("ada"))
  !names.push(String("grace"))
  !names.push(String("alan"))
  short: List[?String] = List()
  for n in names
    !short.push(?n) if n.len <= 4
  s = Shortlist(all: ?names, short: <short)
  print(s.all.len, s.short)
  !names.push(String("edsger"))
  print(names.len)
```

```output
3 ["ada", "alan"]
4
```

No name is copied. `short` holds two views into `names`, and `s` a
view of the whole list, so `s` is a view itself and leaves `names` read-only
until its last use. A `Shortlist` has no `drop` body that could read
its views, so its drop at the end of `main` is no use. The push comes
after the last use, and is accepted. Before it, the push would be
rejected: it could move the list's storage out from under `s`.

One shape is never allowed: a value that views a part of itself. Moving
such a value would leave the view pointing at its old place.

```rig reject
obj Doc
  body: String
  title: ?String

sub main()
  d = Doc(body: String("Notes on Rig"), title: "")
  d.title = ?d.body
  print(d.title)
```

```error
cannot store in `d.title` a view of `d.body`: a value never holds a view of itself
```

## Temporaries

A value that no name holds drops at the end of its statement:

```rig
obj Report
  title: String

  drop(!@)
    print("drop", @title)

fun load(name: ?String) -> Report
  Report(title: String(name))

sub main()
  print(load("monday").title.len)
  keep = load("tuesday")
  print(load("wednesday").title, keep.title)
  print("end")
```

```output
6
drop monday
wednesday tuesday
drop wednesday
end
drop tuesday
```

`load("monday")` makes a report that nothing names, a **temporary**.
It drops where its statement ends, even if the statement fails or
leaves early. `keep` names its report, so that one lasts to the end of
`main`. A view of a temporary may not outlive its statement:

```rig reject
obj Report
  title: String

fun load(name: ?String) -> Report
  Report(title: String(name))

sub main()
  t = ?load("monday").title
  print(t)
```

```error
a view of the temporary `load("monday")` outlives its statement, which drops it; bind the value to a name first: `t1 = load("monday")`, then `t = ?t1.title`
```

## Branching values

Some expressions give one of several values: an `if` value, a `match`
value, a loop's `break` values, `a ?? b`, `e catch b`, and `e?`. Rig
calls such an expression a **join**, and each value that may reach it a
branch (the compiler's messages say *leaf*). Ownership works branch by
branch. The mark you would write on
one value goes on each branch, and a mark over the whole join is the
same as one on each branch: `?(a if c else b)` is `?a if c else ?b`, and
`+(a if c else b)` is `+a if c else +b`.

Only the chosen branch runs, and it runs once. A branch that never
gives a value, such as `return`, `panic`, or a call that never returns,
is no branch at all:

```rig
use std.os

fun make(name: Static) -> String
  print("making", name)
  String(name)

fun die() -> Never
  os.exit(1)

sub main()
  c = true
  s = make("left") if c else make("right")
  o: String? = String("found")
  k = ?(o ?? die())
  print(s, k)
```

```output
making left
left found
```

`make("right")` never runs, and nothing is made twice. `k` views the
`String` in `o`: `die()` gives no value, so it adds nothing to what `k`
may view.

### Use one without a mark

A join you use at once needs no mark, whatever its branches are. Here
`a` is a read view and `b` an owner:

```rig
obj Person
  name: String
  age: Int

sub show(a: ?Person, c: Bool)
  b = Person(name: String("Bea"), age: 2)
  print((a if c else b).name)

sub main()
  x = Person(name: String("Al"), age: 1)
  show(?x, true)
  show(?x, false)
  m = Map[Int, String]()
  !m.put(1, String("Ann"))
  print(m.get(1) ?? "guest", m.get(2) ?? "guest")
```

```output
Al
Bea
Ann guest
```

`(a if c else b).name` sees `a.name` or `b.name` for the length of the
`print`. Plain data is copied, as from any place, so the branches stay
free to change:

```rig
obj Person
  name: String
  age: Int

sub main()
  a = Person(name: String("Al"), age: 1)
  b = Person(name: String("Bea"), age: 2)
  c = a.age > 1
  n = (a if c else b).age
  b.age = 9
  print(a.age, n, b.age)
```

```output
1 2 9
```

### Keep a view: `?`

To keep a view of a join, write its one `?`, as you would for a single
place. Kept bare, it is an error, because one branch is a value an
owner holds; the message names that branch and both fixes:

```rig reject
obj Person
  name: String

sub show(a: ?Person, c: Bool)
  b = Person(name: String("Bea"))
  k = (a if c else b).name
  print(k)

sub main()
  x = Person(name: String("Al"))
  show(?x, true)
```

```error
`(a if c else b).name` may give `b.name`, which `b` owns: write `?(a if c else b).name` to view it or `+(a if c else b).name` to clone it
```

With `k = ?(a if c else b).name`, `k` views whichever `name` was chosen,
and both `x` and `b` stay read-only while `k` is used.

A join whose every branch is written `?` keeps the view too, even of
plain data. `k = ?oi ?? ?0` is `k = ?(oi ?? 0)`, and `oi` may not change
while `k` lives:

```rig reject
sub main()
  oi: Int? = 7
  k = ?oi ?? ?0
  oi = 4
  print(k)
```

```error
cannot reassign `oi` while a read view of it is still in use
```

To copy the value out instead, drop the `?`s: `k = oi ?? 0`. A literal
is constant data that never changes or drops, so `?0` views a constant
and limits nothing.

A block `if`, a `match`, and a loop take the mark before the keyword:
`?match n` is a `?` on each branch, and `+match n` a `+` on each. Kept
bare, the message says so:

```rig reject
obj Person
  name: String

sub main()
  a = Person(name: String("Al"))
  b = Person(name: String("Bea"))
  n = a.name.len
  k = match n
    2 => a
    _ => b
  print(k.name)
```

```error
`match n` may give `a` or `b`: write `?match n` to view it or `+match n` to clone it
```

With `k = ?match n`, it prints `Al`, as it does with `2 => ?a` and
`_ => ?b`.

`e?` is a join too: it gives the value inside, or returns `none` from
the function, and a return is no branch. So `?(o?).name` views the name
in `o`:

```rig
obj Person
  name: String

fun name_len(o: Person?) -> Int?
  k = ?(o?).name
  k.len

sub main()
  print(name_len(Person(name: String("Al"))) ?? -1)
  print(name_len(none) ?? -1)
```

```output
2
-1
```

### Keep a value of your own: `+` or `<`

`+` always clones. Over a join it clones only the branch that runs,
once: the other branch is never evaluated or cloned. The copy is yours,
and the branches are free:

```rig
obj Person
  name: String

fun make() -> Person
  Person(name: String("new"))

sub show(c: Bool)
  a = Person(name: String("Al"))
  x = +(a if c else make())
  a.name = String("Ann")
  print(x.name, a.name)

sub main()
  show(false)
  show(true)
```

```output
new Ann
Al Ann
```

A view of `make()` could not be kept, since the value it makes drops
at the end of its statement; the message for a kept `(a if c else
make()).name` offers this `+`.

`<` moves, and changes the place it takes from, so it goes on each
branch: `<a if c else <b`. Neither name may be used after, since either
may have moved. A literal beside a moved `String` is text of its own,
so the result is an owned `String`:

```rig
sub main()
  s = String("mine")
  c = s.len > 9
  u = <s if c else "lit"
  !u.append("!")
  print(u)
```

```output
lit!
```

When a value is made there and an owner is the other branch, there is
no view to offer, so the message names the move and the clone for that
branch:

```rig reject
obj Config
  port: Int
  host: String

error ConfigError
  missing

fun load(path: ?String) -> Config!
  return ConfigError.missing if path.len == 0
  Config(port: 80, host: String("h"))

sub main()
  dflt = Config(port: 8080, host: String("localhost"))
  cfg = load("") catch dflt
  print(cfg.port)
```

```error
`(load("") catch dflt)` may give `dflt`: write `catch <dflt` to move it or `catch +dflt` to clone it
```

### Write through one: `!`

`!` changes its place too, so it goes on each branch as well. The
join is then a write view of the branch chosen:

```rig
obj Person
  name: String

  sub rename(!@)
    @name = String("Sam")

sub inc(w: !Int)
  w += 1

sub main()
  a = 1
  b = 2
  c = a < b
  inc(!a if c else !b)
  p = Person(name: String("Al"))
  q = Person(name: String("Bea"))
  (!p if a > 1 else !q).rename()
  print(a, b, p.name, q.name)
```

```output
2 2 Sam Bea
```

A `!` over the whole join is an error that says to put it on each
branch, and so is a `!@` method called on a bare join:

```rig reject
obj Person
  name: String

  sub rename(!@)
    @name = String("Sam")

sub main()
  p = Person(name: String("Al"))
  q = Person(name: String("Bea"))
  c = p.name.len > 2
  (p if c else q).rename()
  print(p.name)
```

```error
this `Person` may be `p` or `q`, which a write view reaches only through each leaf: write `(!p if c else !q)`
```

A write view that a branch binds, given as the value of a join that is
a read view, is kept as a read view, so it is written `?w`:

```rig reject
obj Person
  name: String

sub main()
  dp = Person(name: String("dflt"))
  c = dp.name.len > 3
  keep = if c
    w = !dp
    w
  else
    ?dp
  print(keep.name)
```

```error
a view of `w` is kept here, so it is written `?w`
```

With `?w` in place of `w`, it prints `dflt`.

In short: a join is marked as its branches are. Use it bare; write one
`?` to keep a view, `+` to clone, before the keyword of a block; write
`<` or `!` on each branch.
[CORE §3](../CORE.md#3-temporaries) states the rule.

## Closures and their captures

A closure names everything it takes from outside, each with a sigil:

```rig
obj Log
  name: ?String

  drop(!@)
    print("log", @name, "closed")

sub main()
  count = 0
  step = 5
  bump = |!count, +step| count += step
  bump()
  bump()
  title = String("clicks")
  log = Log(name: "ui")
  show = |?title, <log, +count|
    print(log.name, title, count)
  show()
  show()
  print("count is", count)
```

```output
ui clicks 10
ui clicks 10
count is 10
log ui closed
```

The sigils mean what they mean everywhere else. `|!count|` makes a
write view of `count` and `|?title|` a read view of `title`, for as long as
the closure lives. `|+step|` takes a copy. `|<log|` moves the log in,
and the closure releases it once, when the closure itself goes. A bare
name in the bars is always a parameter, never a capture.

A capture's view lasts until the closure's last use:

```rig reject
sub main()
  count = 0
  bump = |!count| count += 1
  bump()
  print(count)
  bump()
```

```error
cannot use `count` while a write view of it is still in use
```

## Closures that outlive their function

A closure written as above lives in the stack frame that made it, so
it cannot be returned or stored:

```rig reject
fun counter() -> fun() -> Int
  n = 0
  |+n| n + 1
```

```error
closures cannot escape their defining scope
```

A `*` in front makes an **owned closure**: its captures move to the
heap, behind a counted handle, a `*fun(...)`. State that changes
between calls lives in a captured `Cell`:

```rig
fun counter(start: Int) -> *fun() -> Int
  n = *Cell(start)
  *|<n|
    !n.set(n.get() + 1)
    n.get()

sub main()
  next = counter(10)
  also = +next
  print(next(), next(), also())
```

```output
11 12 13
```

`also = +next` is a second handle to the same closure, so both count
from one cell. When the last handle drops, the closure drops, and the
cell with it.

An owned closure can go anywhere, so it holds no view. It captures
owners, handles, and plain data, never a view: `*|?name| name.len` is
rejected, because the closure could outlive `name`.

## Shared state that changes

A shared handle only reads, since other handles see the same value.
What changes goes in a `Cell`, as the counter showed, by a marked call. A `Signal` is a
value plus a list of owned closures that run when it changes:

```rig
sub main()
  temp = *Signal(20)
  seen = *Cell(0)
  !temp.subscribe(*|~temp, +seen|
    !seen.add(1)
    if *temp as t
      print("now", t.get())
  )
  !temp.set(22)
  !temp.set(25)
  print("updates", seen.get())
```

```output
now 22
now 25
updates 2
```

The subscriber reads its own signal, so it captures it with `|~temp|`,
a **weak handle**. Inside, `*temp` upgrades it: a strong handle while
the signal lives, `none` after. `|+seen|` takes a second strong handle
to the counter. The signal owns the subscriber, so a strong `|+temp|`
would make each keep the other alive, and neither would ever drop.

## The one leak: a cycle

That is the one leak the compiler does not prevent: a cycle of strong
handles. A tree whose children point back at their parent is the usual
way to make one. Here the back pointer is weak:

```rig
obj Folder
  name: ?String
  files: Cell[List[*File]]

  drop(!@)
    print("drop folder", @name)

obj File
  name: ?String
  folder: ~Folder

  drop(!@)
    print("drop file", @name)

  fun path(?@) -> String
    if *@folder as f
      String(f.name, "/", @name)
    else
      String("(gone)/", @name)

sub main()
  docs = *Folder(name: "docs", files: Cell(List()))
  a = *File(name: "a.txt", folder: ~docs)
  b = *File(name: "b.txt", folder: ~docs)
  !docs.files.push(+a)
  !docs.files.push(<b)
  print(a.path(), docs.files.len)
  <docs
  print(a.path())
```

```output
docs/a.txt 2
drop folder docs
drop file b.txt
(gone)/a.txt
drop file a.txt
```

The folder owns its files through strong handles, and each file
reaches its folder through `~Folder`, which keeps nothing alive. So
`<docs` drops the folder and its list. `b.txt` had no other handle and
drops too. `a.txt` survives, because `main` holds `a`, and its `path`
finds the folder gone.

Make the back pointer strong, and the program still compiles:

```rig
obj Folder
  name: ?String
  files: Cell[List[*File]]

obj File
  name: ?String
  folder: *Folder

sub main()
  docs = *Folder(name: "docs", files: Cell(List()))
  a = *File(name: "a.txt", folder: +docs)
  !docs.files.push(<a)
  print(docs.files.len)
```

But the folder holds the file and the file holds the folder, so neither
count reaches zero. Rust and Swift leak here too. Rig does not hide it:

```text
$ rig run folders.rig
1
error: rig: memory leak detected: 3 allocations (128 bytes) never freed
note: build with RIG_LEAK_TRACE=1 set (`RIG_LEAK_TRACE=1 rig run ...`) to see where each was allocated
$ echo $?
1
```

So a child holds its parent weakly, and a callback that refers back to its owner captures it with `|~owner|`.

## What a debug build checks

`rig run` builds in Zig's debug mode with a leak-checking allocator.
When `main` ends, everything it owns is dropped, and then the check
runs: anything still allocated is reported, as above, and the program
exits with status 1. `RIG_LEAK_TRACE=1` shows where each leaked block
was allocated. Built with `RIG_SANITIZE=1`, a program also crashes at
the first use of freed memory, instead of reading a stale value.

These checks exist to catch the compiler, not you. Rig holds itself to
one rule, *accept means correct*: a program `rig check` accepts runs
with no leak, no double free, and no use of freed memory. The only
exceptions are a cycle of strong handles and code inside `raw`. Every
example here that runs does so under the sanitizing allocator, and a
leak in any of them fails the test suite.

## Summary

| Question | Rig's answer |
|---|---|
| When is an owner released? | where its scope ends, on every path, or at `<x` |
| When is a temporary released? | at the end of its statement |
| When is a shared value released? | when its last strong handle drops |
| How long does a view limit its place? | until the last use of every view of it |
| How is a branching value marked? | as its branches: bare to use, one `?` or `+` over it, `<` or `!` on each branch |
| What does a result view? | every argument that could hold it, or those `from` names |
| What does a call keep? | only the arguments `keeps` names |
| What changes behind a handle? | a `Cell` or a `Signal`, by a marked call |
| What can leak? | a cycle of strong handles; break it with `~` |

Drops come from scopes, views from the sigils, and what crosses a call
from its signature:

**Every release happens at a point you can see, and every view is
checked against the value it came from.**

## What is not there yet

- Rig has no lifetime syntax, so a few programs Rust accepts are
  rejected. A function called as a value, `f(?x, ?y)`, is known only
  by its type, which has no `from` or `keeps`: its result views every
  argument that could hold it.
- A `for` over a `List` of owners that a call makes, `for x in
  names()`, is planned. Today, bind the list to a name first.
- A cycle is reported at exit in a debug build, but not found or
  broken at run time. There is no cycle collector, by design.

## Where to go next

- [Errors and optionals: failure you can see](03-errors.md) shows how a
  function fails or finds nothing, and how a failure still drops every
  owner on its way out.
- [CORE](../CORE.md) states the ownership model in ten sentences, and
  [BEYOND-RUST](../BEYOND-RUST.md) compares it with Rust's lifetimes.
- The reference: [SPEC §7, Ownership](../../SPEC.md#7-ownership),
  [§8, Drop](../../SPEC.md#8-drop-and-drop-glue),
  [§9, Shared and weak handles](../../SPEC.md#9-shared-and-weak-handles),
  [§10, Cell and Signal](../../SPEC.md#10-cell-list-box-string-and-signal),
  and [§11, Closures](../../SPEC.md#11-closures).
