# The Rig Core

This page states Rig's whole ownership model in plain sentences. The
other documents and the compiler derive their ownership rules from it:
[SPEC](../SPEC.md) gives the details, [SYNTAX](SYNTAX.md) the forms,
and [the welcome page](learn/00-welcome.md) teaches it. A rule anywhere else that does
not follow from a sentence here is a mistake in one of them.

**Scope:** ownership only. Types, numbers and their conversions,
generics' per-instance checks, modules, FFI, and pure syntax are in
SPEC and SYNTAX.

**Status.** Every rule is marked *(built)*, true of today's compiler, or
*(planned)*, decided but not built yet. Every example here is run by the
test suite. A built rule's example runs, or is rejected, as shown. A
planned rule's example is a `rig pending` block: it shows the decided
behavior, and the suite checks that it does not work yet, so the block
becomes an ordinary example in the change that builds the rule
([test/README.md](../test/README.md#doc-examples)).

**Places and views.** *A sigil on a place makes a view, and the place
is limited until the view's last use.*

In `print(?v)` and `grow(!v)`, the `?` or `!` sits on `v`, the
**place**: a variable, a field, or an element. What it makes is a
**view**, a value of type `?T`, `!T`, `[]T`, or `![]T` (the read view
of text is `?String`), which may be copied, returned, and stored.

| `?x` makes | `!x` makes |
|---|---|
| a **read view**: its holder reads through it | a **write view**: its holder may also change through it |

- Any view leaves its place **read-only** until its last use: the
  place may be read, copied, and given more views, but not changed,
  assigned, moved, or dropped.
- A write view of an ordinary value goes further: its place is
  **unusable** until the view's last use, as after a move, except that
  it comes back by itself.

A **cell** (sentence 9) is not ordinary: it changes only through its
own calls, so a write view of it leaves its place read-only. Copying a
read view copies the view, not what it views. A view costs nothing at
run time: what it leaves its place is checked by the compiler alone.
In Rust's terms, a read view is a `&T`, and a write view of an
ordinary value is a `&mut T`.

**The ownership principle.** *Moving ownership, cloning an owned resource,
granting write access, and creating a retained read view are explicit,
and read intent is written once along each ownership path. Temporary
reads may be implicit.* The first three are written `<x`, `+x`, and `!x`,
and the fourth, a read view that is kept, `?x`: a kept read view has one
`?` between it and its owner, in a type (`p: ?P`) or on a value (`?p`),
and what is read through it needs no other (sentence 4).

```rig reject
sub main()
  v: List[Int] = List()
  !v.push(1)
  a = ?v[..]
  b = a
  !v.push(2)
  print(a, b)
```

```error
cannot change `v` while a read view of it is still in use
```

`?v[..]` on line 4 makes a read view, and `b = a` copies it. `v` stays
read-only while `a` and `b` are still used below, so `!v.push(2)` is
rejected. *Borrow*, the word Rust uses, names the same event from the
callee's side; Rig names everything from the side the sigil is on.

---

## 1. Four kinds of value

| Kind | Examples | A plain use | Status |
|---|---|---|---|
| **plain** | `Int`, `Bool`, `Static`, enums, `Simd[T, n]`, objects whose parts are all plain | copies | built |
| **owning** | `List[T]`, `^T` (`^{A}` too), `String`, `error`, objects holding an owner | moves; one owner; dropped once | built |
| **handle** | `*T` (counted; `*{A}` too), `~T` (weak; `~{A}` too), owned closures (`*fun`) | moves; `+h` adds a count | built |
| **view** | `?T`, `!T` (`?{A}`, `!{A}` too), `[]T`, `![]T` | a read view copies; a write view reads the value it sees where that copies (sentence 1), and otherwise moves with `<w` | built |

**An object is a value; `^` puts it on the heap and `*` shares it.** An object
lives where it is declared, inside whatever holds it, and has no
identity of its own: `b = a` copies a plain object and moves an owning
one. The object itself goes on the heap only behind `^`, with one owner,
and is shared only behind `*`, where `+s` adds a count. *(built)*

```rig
obj Point
  x: Int
  y: Int

sub main()
  a = Point(x: 1, y: 2)
  b = a                    # a copy
  b.x = 5
  h = ^Point(x: 3, y: 4)   # on the heap, one owner
  s = *Point(x: 6, y: 7)   # shared
  t = +s
  print(a.x, b.x, h.x, s.x, t.x)
```

```output
1 5 3 6 6
```

**A `^T` is held like a handle and behaves like an owner:** one owner,
moved by `<b`, with `+b` copying its value into a new box. *(built)*

**An object's or enum's kind follows from its parts:** it is owning if
any part is owning or a handle; otherwise a view if any part is a view;
otherwise plain. No part is a write view (§5). *(built)*

```rig
obj Point
  x: Int
  y: Int

sub main()
  a = Point(x: 1, y: 2)
  b = a
  b.x = 5
  print(a.x, b.x)
```

```output
1 5
```

**A vector is plain data, one value like an `Int`.** A `Simd[T, n]`
holds `n` lanes of a number or `Bool`, so it owns nothing and views
nothing: a bare use copies it, it limits no place, and nothing moves,
clones, or drops it but the rules of whatever holds it. Its lanes are
parts of its value, not places, as an Int's bits are: `v[i]` reads a
lane, and no lane is assigned, viewed, or taken (`v.with(i, x)` makes
the changed copy). `v` itself is a place like any other binding,
field, or element, viewed with `?v` and `!v`. Reading a vector out of
bytes copies them, so the vector is no view of what it was read
from. *(built)*

```rig
sub bump(v: !Simd[U8, 4])
  v = v + 1

sub main()
  s = String("abcd")
  v = ?s.read[Simd[U8, 4]](0)
  !s.append("e")
  bump(!v)
  w = v.with(0, 0)
  print(v, w, s)
```

```output
[98, 99, 100, 101] [0, 99, 100, 101] abcde
```

```rig reject
sub main()
  v = Simd[U8, 4].splat(1)
  v[0] = 2
```

```error
a lane of `v` is a value, not a place, so it is not assigned: write `v = v.with(0, x)`
```

**Three kinds the parts can't show:**

- **A type that must not be copied but owns nothing**, such as a random
  generator whose copy would repeat its numbers, says so on the type:
  `obj Random unique`. It moves like an owner. *(built)*
- **A type that holds a `Cell`**, or a bare `Cell[T]`, lives only
  behind `*`: see sentence 9. *(built)*
- **`error`**, which holds an error of any set, is owning whatever the
  program's sets hold, so whether it copies never depends on code
  elsewhere: see "A failure moves its error" (§2). *(built)*

```rig reject
sub main()
  c = Cell(1)
  print(c.get())
```

```error
`Cell(1)` makes a `Cell[Int]`, which holds a Cell, so it lives only behind a shared handle: write `*Cell(1)`
```

## 2. The core, in ten sentences

**1. A bare name or place only reads.** It copies plain data and read
views, and a place reached through an established read view is one
(sentence 4): with `p: ?P`, `k = p.name` makes `k` a `?String`. It reads
owners and handles in place; a write view of a value that copies (§1:
plain data, or a read view) reads the value it sees, so `x = w` with
`w: !Int` copies the Int, and with `w: !Point` the Point. It never clones, writes, or drops, and it moves only where the
value leaves for good: `return x`, alone or as a part of `return x, y`,
`break x`, or `x` as the last value of the function or block that
declares `x`. *(built:* copies, a place reached through a read view
(`k = p.name` of a `p: ?P`), `return x`, a function's last value, a
block's last value when the block declares the name, `break x` of a
name the loop declares, and reading in place: an argument where a view
is expected (`size(v)` for a `?List[Int]` parameter), and a header's
subject (a `for` over a `List`, `if o as x`, a `match` on a `^T`). Write
`<x` when `x` stays in scope after the move: a name declared outside
the block or loop always takes `<x`.*)*
`_ = w` of a write view reads as `x = w` does and keeps nothing: of a
value that copies, it copies what `w` sees and discards the copy, and `w`
stays a write view; of one that does not, it is rejected as `x = w` is,
and `_ = <w` ends the view. *(built)*

```rig
fun make() -> List[Int]
  v: List[Int] = List()
  !v.push(1)
  v

sub main()
  v = make()
  print(v.len)
```

```output
1
```

```rig
sub main()
  v: List[Int] = List()
  !v.push(1)
  !v.push(2)
  for x in v
    print(x)
  print(v.len)
```

```output
1
2
2
```

```rig
sub bump(w: !Int, g: !Int)
  x = w
  w = g
  x += 10
  print(x, w, g)

sub main()
  n = 1
  m = 2
  bump(!n, !m)
  print(n, m)
```

```output
11 2 2
2 2
```

```rig reject
sub show(v: !List[Int])
  y = v
  print(y.len)

sub main()
  xs: List[Int] = List()
  show(!xs)
```

```error
bare use of write view `v` in binding would copy it, and a write view never copies; use `<v` to move it
```

```rig
fun first() -> List[Int]
  r = loop
    v: List[Int] = List()
    !v.push(1)
    break v
  r

sub main()
  print(first().len)
```

```output
1
```

**2. `<x` moves, `+x` makes a new owner.** `<x` moves what `x` holds: of
a name that holds a view, the view, never what it sees, and the new holder
counts as that view of the same place until its last use. A statement
`<x` moves `x` nowhere, so it drops now; a view it drops ends. *(built; a `match !` whose subject is itself a write-view binding (`match !`, `if !o as`, `for t in !v`) is planned)* `+x` is a copy, a count bump, or a deep
copy, as the type says; a `unique` type or one with a `drop` body
has none; `+s` of a `?String` is a new `String`. A `Signal` lives
behind a `*Signal` handle, so a copy of a type holding one counts the
handle. *(built)*

```rig
obj File
  name: ?String

  drop(!@)
    print("closing", @name)

sub main()
  a = File(name: "a.txt")
  b = <a
  <b
  print("end")
```

```output
closing a.txt
end
```

```rig
enum E
  one(n: Int)
  two

sub main()
  e = E.one(n: 1)
  match !e
    .one(s) =>
      y = <s
      y += 4
    .two => pass
  print(e)
```

```output
.one(n: 5)
```

```rig
sub main()
  v: List[Int] = List()
  !v.push(1)
  w = +v
  !w.push(2)
  print(v.len, w.len)
```

```output
1 2
```

```rig file=bag.rig
pub obj Bag
  pub items: List[Int]
```

```rig
use bag

sub main()
  a = bag.Bag(items: List())
  !a.items.push(1)
  b = +a
  !b.items.push(2)
  print(a.items.len, b.items.len)
```

```output
1 2
```

**3. Drop points.** An owner that is not moved is dropped where its
scope ends. *(built)* A block's names drop in reverse order, the last
declared first. A name with nothing to drop, whose value holds no owner
or handle and has no `drop` body, keeps its value until every drop in
its block has run. *(built)* A partly moved name drops only the fields
it still holds ([§5](#5-containers-and-fields-hold-values)). *(built)* A
value no name holds is dropped where its statement ends
([§3](#3-temporaries)). *(built)*
A task, or a set of tasks, that can fail and that a name owns directly
is not dropped unasked, since its error would be lost: it is waited for,
canceled, moved, or given up with `<t` on every path that ends the
name's scope, leaves it, or writes over it; where an error leaves the
function, `errdefer <t` (§7) gives it up. A `return` that may also
succeed is not such a place. One that no name owns yet may not stand
where its statement can be left: `pair(<t, g()!)` is rejected. The rule
does not reach inside another value: a task held in a List, an optional,
a field, or an enum's payload drops with its holder, unasked. Taken out
into a name of its own, it is asked again. *(built)*

**A call that never returns.** `panic`, and a call of a function declared
`-> Never`, as `os.exit` ([std.os](STD.md#stdos)) is, never come back. No
later drop point or `defer` of the scopes around the call is reached: what
they own goes back to the operating system with the process or, where
`task.isolate` or an actor stops a panic, is never dropped. `Never` stands
only as a function's whole result, and no path of its body returns, fails,
or reaches the end. *(built)*

**Where paths meet, only the paths that get there count.** A name is moved
if any of them moved it, and a place is limited by the views any of them
made. A path that ends in `return`, `break`, `continue`, a failure, `panic`,
or a call that never returns does not reach the code after it, so it adds no
move and no view there; what a `break` or `continue` did counts where it
goes. A value whose drop uses its views, as a task's handle does, keeps them
in use to the end of such a path, though the drop never comes: the task is
still running. *(built)*

**4. `?x` makes a read view of the place `x`, and `!x` a write view,
whichever the context expects** ([§4](#4-one-view-table)). Nothing
changes what a read view sees while it is in use, except a cell's own
calls (sentence 9). *(built)*

**Use a value without a mark. Write `?` to keep a read view. Once
established, a read view flows naturally through subsequent reads.** A
view is kept by a name, a field, or a `return`, and by a call, closure, or
task that holds on to it; and a result that holds a view is kept the same
way: `r = ?v`, `r = head(?v)`, `xs = ?b.all()`, `!p.watch(?t)`,
`!xs.push(head(?v))`. Anywhere else a view is only used and needs no `?`:
an argument, a method's self, what `print` and `String` read, and a
header's subject with every place a call there reads
(`for line in body.lines()`), which is read-only while the loop walks it.
Plain data is copied; on plain data, `?` makes a view instead. No view
outlives what it views, whatever is written. A `?` may be written for a use
too, or on a read view already established, and changes nothing there.
Every `!` is written, so a held write view given bare where a read view
goes is only read. *(built)*

**A read view is established where its `?` is written: in a type or on a
value.** In a type: a `?T` parameter, field, or element, a name declared
`?T`, or `@` of a `?@` method. On a value: `?x`, as in `?rr`,
`for p in ?ps`, or `first(?rs)`. What is read from an established read view
is one too, with no other `?`: a name bound to it; a field, element, or
slice of it, or the value of an optional it views (`?o ?? d`, `?o?`),
through any handle or box on the way (sentence 8); a name a
header binds from it; a call's read-view result when every input the
result may view (sentence 7) is established; and a value that is one of
several, a join (§3), when each of its leaves is established. So a kept
read view has one `?` between it and its owner. A place `x` reached this
way means exactly `?x`: the same checks, the same loans, the same code.
With `p: ?P`, `k = p.name` keeps a view and
`return p.name` returns one; with `rs: ?List[P]`, so does
`k = first(rs).name`; with `a, b: ?P`, so does `k = (a if c else b).name`,
a view of what `a` and `b` view. In a generic body this holds at every
`T`: `x = b.value` of a `b: ?Box[T]` makes `x` a `?T`, unless `T`'s bound
says it copies (`[T: Copy]`). A value that copies is still copied
(`n = p.n`), and where an owner is expected the place is still a view:
`s: String = p.name` is rejected, offering `+p.name`. Nothing is reached
inside a cell (sentence 9). *(built*; `k = first(rs).name` of an
`rs: ?List[P]` works and has no suite test yet*)*

**A new view of something you own or can write takes its one `?`.** An
owner, a handle, and a write view are not established read views; neither
is a name a header binds from one with no `?` (it is for use, below), nor a
call's result given one bare. A view kept of any of them is new: it leaves
its place read-only while it lives (sentence 5), so its `?` is written,
once, where the owner is read: `k = ?p.name`, `k = ?w.name` of a `w: !P`,
`k = ?s.name` of a handle `s`, `for p in ?ps`, `k = first(?rs).name`. A
`?` where the view is kept says the same and, for a value that is not
plain data, makes the same code:
`k = ?p.name` inside `for p in ps`, `k = ?first(rs).name`. A whole owner
kept takes a choice: `<rr` moves it, `+rr` clones it, `?rr` views it. A
value made in the statement has no owner to keep it: a view of
`mk().name` ends with its statement (§3). *(built)*

```rig reject
obj P
  name: String

sub main()
  ps = List[P]()
  !ps.push(P(name: String("ann")))
  k: ?String = ""
  for p in ps
    k = p.name
  print(k)
```

```error
`?p.name`
```

```rig reject
obj P
  name: String

fun first(rs: ?List[P]) -> ?P
  rs[0]

sub main()
  rs = List[P]()
  !rs.push(P(name: String("ann")))
  k = first(rs).name
  print(k)
```

```error
write `+first(rs).name` to clone it
```

```rig
obj P
  name: String

fun first(rs: ?List[P]) -> ?P
  rs[0]

sub main()
  ps = List[P]()
  !ps.push(P(name: String("ann")))
  k: ?String = ""
  for p in ?ps
    k = p.name
  j = first(?ps).name
  print(k, j, first(?ps).name.len)
```

```output
ann ann 3
```

**When a header reads something you own or can write with no `?`, the
names it binds are for use: to keep one, or a part of one, write the `?` on
the header (`for p in ?ps`, `for line in ?text.lines()`) or there
(`k = ?p.name`, `best = ?line`).** The header is a `for`, a `match`, a
`matches`, or an `if` or `while ... as`. Both places make the same program.
A name for use is the owner's place under another name, not an established
read view, so nothing read from it is one. A header that reads an
established read view, or whose values are read views by their type with
the subject's type arguments applied (`for v in vs` of a `vs: List[?P]`;
`match w` or `match ?w` of a `w: G[?List[Int]]`, or of a `w: G[?T]` in a
generic body, whose payload is declared `T`), binds established read views
of what those values view: after `for p in ?ps`, `k = p.name` keeps a view
of `ps`. Plain data is copied, and needs no mark.
No `?` keeps a value the header makes: a view of `mk().name` ends with the
header that calls `mk`. *(built)*

```rig
fun longest(text: ?String) -> ?String
  best: ?String = ""
  for line in text.lines()
    best = line if line.len > best.len
  best

sub main()
  body = String("Faro\nLisbon\nPorto")
  best: ?String = ""
  for line in body.lines()
    best = ?line if line.len > best.len
  for line in ?body.lines()
    best = line if line.len > best.len
  print(best, longest(body))
```

```output
Lisbon Lisbon
```

```rig reject
sub main()
  body = String("Faro\nLisbon")
  best: ?String = ""
  for line in body.lines()
    best = line
  print(best)
```

```error
`line` is for use: the `for` that binds it reads `body` with no `?`; to keep it in `best`, write `?line`, or `for line in ?body.lines()`
```

`!` makes a write view of any value, named or temporary: `!mk().pop()` makes
one of the value `mk()` makes, which lives until its statement ends ([§3](#3-temporaries)),
so every change is still marked by `!`. *(built* for the rows of §4
marked built.*)* A written `!` must make a write view: `!x` is rejected
wherever `x` is only read: an operand, an index, `print`, a copy, or an
argument the callee only reads. Write `x` to copy it, `?x` to make a
read view, or `!T` in the type to keep the write view. *(built)*

```rig
sub grow(v: !List[Int])
  !v.push(7)

fun first(v: ?List[Int]) -> Int
  v[0]

sub main()
  v: List[Int] = List()
  grow(!v)
  print(first(?v))
```

```output
7
```

```rig
obj Counter
  n: Int

  fun next(!@) -> Int
    @n += 1
    @n

fun start() -> Counter
  Counter(n: 41)

sub main()
  print((!start()).next())
```

```output
42
```

**5. Any view leaves its place read-only until its last use, and a
write view of an ordinary value leaves it unusable.** Read-only: the
place may be read, copied, and given more views, but not changed,
assigned, moved, or dropped. Unusable: it may not be used at all. A
cell is not ordinary (sentence 9). A view of a place covers every
place inside it, so two places conflict when one holds the other: `p`
and `p.a`, `p.a` and `p.a.b`, but not `p.a` and `p.b`. An element is
not told apart from its array or List: a view of `a[0]` covers all of
`a`. This holds for every type, numbers included. *(built)*

```rig reject
sub add(a: !Int, b: ?Int)
  a += b

sub main()
  n = 1
  add(!n, ?n)
```

```error
cannot use `n` while a write view of it is still in use
```

**6. A place stays read-only or unusable until the last use of every
view of it,** wherever that view went: a field, an array, an optional,
a closure, a result. Dropping a value uses the views it holds only when
its drop runs a `drop` body, which could read them, so the views a
`List[[]Int]` holds end at its last use, not where it is dropped.
When a value's drop runs a `drop` body, its own or one of a value it
holds, that drop is the last use of every view the value holds: where
an assignment replaces the value, after the new value is made (§6),
where its scope ends, or where its statement ends (§3). *(built)* A
task's handle uses its views when it drops, too. A value whose drop uses
its views may view a name declared after it only where that name is in
the same block and has nothing to drop, and what that name views is held
to the same rule. Declare anything else it views first. *(built)*

```rig reject
sub main()
  v: List[Int] = List()
  r = ?v
  !v.push(2)
  print(r.len)
```

```error
cannot change `v` while a read view of it is still in use
```

```rig
sub main()
  a = [1, 2, 3]
  v: List[[]Int] = List()
  !v.push(?a[..2])
  print(v)
  a[0] = 9
  print(a)
```

```output
[[1, 2]]
[9, 2, 3]
```

```rig reject
obj Guard
  items: []Int

  drop(!@)
    print(@items.len)

sub main()
  a = [1, 2, 3]
  g = Guard(items: ?a[..])
  print(g.items[0])
  a[0] = 9
```

```error
cannot assign to `a[0]` while a read view of `a` is still in use
```

```rig reject
obj Guard
  s: ?String

  drop(!@)
    print(@s)

sub main()
  b = String("old")
  a = Guard(s: ?b)
  b = String("new")
  a = Guard(s: ?b)
```

```error
cannot reassign `b` while a read view of it is still in use
```

**7. A call passes on only the views its signature shows.** A function
returns a view only of what was passed to it as a view, or of something
that lives for the whole program: a `Static` (a text literal is one), a
read view of a number literal (`?0`, `?-1`), `true`, `false`, or an enum
literal, a module constant, or `os.args()`. A template, `[a, b]`, and
`n + 1` are made in their statement (§3). Its result counts as a view of each
argument whose type could hold what it views, or, when the result says
`from a`, of `a` alone. A method's `from` may also name a path of
self, as §5 defines one (`from @text`, `from @a.b`), whose type could
hold what the result views. The result then counts as the views self
holds and as a view of that path alone, not of all of self, so a use of
self's other paths may go on while it lives; a use of all of self
(`(!s).m()`, `!s.m()`, `<s`, `s = x`) still touches the path. When the
path is a field declared as a read view (`?T`, `[]T`, `?String`, or an
optional of one), the result counts as the views self holds and as no
view of self, so self may be given another view, even a write view,
while the result lives; when self is itself a view, the result counts
as whatever that view counts as.
The body is checked against the path: each view it returns comes from
that path, a view a call through a bound returns included. *(built)* A
result that holds no write view counts as a read view, even of an
argument passed as a write view, whose write view then ends as the
call returns unless the call keeps it: after `head(!v)`, in its own
statement or through `r = head(!v)`, `v` is read-only, not unusable,
while the result lives. A view reached through a
read view that a value holds counts as that view, not as a view of
the holder, and is kept with no `?` (sentence 4). A view reached
through a write view that a binding holds (`!s.value`, `s: !Slot`) counts as that view, path for path, and as a
view of the binding that ends with the binding's scope. So `if
!@slots[j] as s` may `return !s.value` `from @`, but nothing in that
scope, its defers included, may use `s` while the view lives.
*(built)* What a call stores through a write view passed to it counts,
in the same way, as a view of each argument whose type could hold it;
for a view parameter (a view, an optional of one, or
self), a declared function narrows this to the parameters its
signature names in `keeps` (`sub watch(!@, s: ?String) keeps s`). A
kept view lasts while the holder is used, though the write view of the
holder ends as the call returns; a view the call does not keep lasts no
longer than the call and its result. A function called as a value is
known only by its type, which names no `from` or `keeps`, so nothing
narrows its result or its stores. The compiler checks each body against
its signature, `from` and `keeps` included: a body that stores a view
parameter, on any path, directly or through a call that keeps it, names
it in `keeps`. *(built)*

```rig reject
fun pick(a: ?List[Int]) -> ?List[Int]
  v: List[Int] = List()
  ?v
```

```error
which belongs to this function
```

A `Cursor` holds only a view of the items, so an item `next` hands out
views the List, not the cursor, which moves on:

```rig
obj Item
  n: Int

obj Cursor
  items: ?List[Item]
  i: Int

  fun next(!@) -> ?Item
    @i += 1
    ?@items[@i - 1]

sub main()
  v: List[Item] = List()
  !v.push(Item(n: 1))
  !v.push(Item(n: 2))
  c = Cursor(items: ?v, i: 0)
  a = !c.next()
  b = !c.next()
  print(a.n, b.n)
```

```output
1 2
```

`seen` holds a view, so `next`'s items view the List and not the
reader. `word` views `text` alone, so `at` may be written while it
lives:

```rig
obj Reader
  text: String
  seen: ?List[Int]
  at: Int

  fun next(!@) -> ?Int from @seen
    @at += 1
    ?@seen[@at - 1]

  fun word(?@) -> ?String from @text
    ?@text[..2]

sub main()
  v: List[Int] = List()
  !v.push(7)
  !v.push(8)
  r = Reader(text: String("hi there"), seen: ?v, at: 0)
  a = !r.next()
  b = !r.next()
  w = ?r.word()
  r.at = 0
  print(w, a, b)
```

```output
hi 7 8
```

```rig reject
obj Reader
  text: String
  name: String

  fun word(?@) -> ?String from @text
    ?@name[..2]
```

```error
`word` returns a view of `@name`, but its signature says it views only `@text`
```

```rig
fun head(v: !List[Int]) -> []Int
  !v.push(v.len)
  ?v[..1]

sub main()
  v: List[Int] = List()
  r = head(!v)
  print(v.len, v[0])
  print(r)
  print(head(!v), v.len)
```

```output
1 0
[0]
[0] 2
```

```rig reject
fun head(v: !List[Int]) -> []Int
  !v.push(v.len)
  ?v[..1]

sub main()
  v: List[Int] = List()
  r = head(!v)
  !v.push(5)
  print(r)
```

```error
cannot change `v` while a read view of it is still in use
```

`edit` hands out a view of a slot's value, made through `s`, which views
the slot; the view outlives `s` and keeps `@slots` unusable:

```rig
obj Slot
  key: Int
  value: Int

obj Table
  slots: List[Slot?]

  fun edit(!@, j: Int) -> (!Int)? from @
    if !@slots[j] as s
      return !s.value
    none

sub main()
  t = Table(slots: List())
  !t.slots.push(Slot(key: 1, value: 2))
  if !t.edit(0) as v
    v += 40
  if t.slots[0] as s
    print(s.value)
```

```output
42
```

```rig reject
obj Slot
  key: Int
  value: Int

obj Table
  slots: List[Slot?]

  fun edit(!@, j: Int) -> (!Int)? from @
    if !@slots[j] as s
      v = !s.value
      @slots[j] = none
      return v
    none
```

```error
cannot assign to `@slots[j]` while a write view of `@slots` is still in use
```

```rig
fun first(a: ?List[Int], b: ?List[Int]) -> ?List[Int] from a
  a

sub main()
  x: List[Int] = List()
  y: List[Int] = List()
  r = first(?x, ?y)
  !y.push(1)
  print(r.len)
```

```output
0
```

`watch` keeps the view of the text passed to it, so `text` stays
read-only while `p` is used, yet `p` may be written again at once; `note` keeps nothing, so
`m` may be dropped as soon as it returns:

```rig
obj Parser
  src: ?String
  errors: Int

  sub watch(!@, s: ?String) keeps s
    @src = s

  sub note(!@, msg: ?String)
    if msg.len > @src.len
      @errors += 1

sub main()
  p = Parser(src: "", errors: 0)
  text = String("let x")
  !p.watch(?text)
  m = String("a long message")
  !p.note(?m)
  <m
  print(p.src, p.errors)
```

```output
let x 1
```

```rig reject
obj Parser
  src: ?String

  sub watch(!@, s: ?String) keeps s
    @src = s

sub main()
  p = Parser(src: "")
  text = String("let x")
  !p.watch(?text)
  !text.append(";")
  print(p.src)
```

```error
cannot change `text` while a read view of it is still in use
```

A body that stores a view parameter without naming it is rejected at
the store:

```rig reject
obj Binder
  src: ?String

  sub set_src(!@, s: ?String)
    @src = s

sub main()
  pass
```

```error
`set_src` stores a view of `s` in `@`, which its caller reaches, but its signature does not keep `s`; say so: `keeps s`
```

**Several results.** A function may give several results, `-> (A, B)`,
with `return a, b`; each is a result as described above. The results
never form a value (§5), so the call stands only where each result is
bound at once (`a, b = f()`, `if f() as a, b`, `while f() as a, b`),
where they are returned whole (`return f()`), or where all are
discarded, as one result is. Until its target takes it, each result is
a temporary of the call's statement (§3). The targets take theirs left
to right, by the rule `x = e` has, so a name cannot be bound while a
result not yet taken views it. A result that `_` discards drops at the
statement's end, the last made first, and keeps what it views limited
until then only when its drop runs a `drop` body (sentence 6). Each
result counts as the views its own type could hold, so a `Bool` beside
a view counts as none, and a result may be a write view, as `-> !T` is,
beside results whose types could view nothing it views (sentence 5).
A write view passed to the call that no result counts as a view of, and
that the call does not keep, ends as the call returns, as for one
result. At most one result is a write view. *(built)*

```rig
obj Counter
  n: Int
  m: Int

  fun bump(!@, k: Int) -> (!Int, Bool)
    @n += k
    return !@m, @n > 3

sub main()
  c = Counter(n: 0, m: 0)
  w, big = !c.bump(5)
  w += 10
  print(big, c.m)
```

```output
true 10
```

**8. `*<x` moves `x` into a counted handle, and `*S(...)` makes a new
value there; `^<x` and `^S(...)` put a value alone in a box.** A box has
one owner and no count: it moves, and `+b` copies its value into a new
box. A value is held one way on the heap, as `^T`, `*T`, or `~T`, so a
holding sigil over a held value (`^*T`, `**T`, `*~T`) is rejected; an
API object is held the same three ways, `^{A}`, `*{A}`, and `~{A}`
(§4). Handles only read (a `Cell` inside one changes by a marked call:
sentence 9). A handle or box held in a name is no read view: a view kept
of a part of `s: *P` is written `?s.name`. On the way from an established
read view, a `*` or `^` is read through: with `r: ?R` and a field
`h: *In`, `k = r.h.name` keeps a view. `~h` holds the counted value
weakly, and `*w` is the way back: a new handle while the value lives,
`none` after. *(built)*

```rig
obj User
  name: ?String

sub main()
  u = User(name: "ada")
  a = *<u
  w = ~a
  if *w as h
    print(h.name)
  <a
  if *w as h
    print("still here")
  else
    print("gone")
```

```output
ada
gone
```

**9. Shared storage and cells.** You change what a write view sees
with `!`. A name's own value changes by assigning it. What you share
through `*` changes only by a marked call, `!c.set(5)`, and only a
**cell** has such calls: a `Cell`, or a value that holds one directly,
which is a `Signal`, a channel, an actor (SPEC §18), or an object with
a `Cell` field. A cell changes only through its own calls, each one
complete step, so a write view of it leaves its place read-only, not
unusable, and many views of it may be in use at once (§4).
Nothing is reached inside a cell, in any spelling: a place in what a cell
holds (`r.hc[0]` of a field `hc: *Cell[List[String]]`) is rejected bare,
with `?`, and with `+`, through any handle, box, or view on the way, since
the cell's own calls may change or release it under any reader. What a cell
holds comes out only through those calls. The cell itself is a place like
any other: `k = r.c` of a `r: ?R` keeps `?r.c`.
A value that holds a `Cell` lives only behind `*` (`*Cell(0)`, or a
field of a value made with `*`); it is never a local, parameter,
element, or type argument by value. A `Cell` of one word may go to
other tasks, each change landing at once in one order every task sees,
and so may a *word-Cell object*: an object that holds a `Cell` and
whose every field, as declared, is plain data (§1), a `Cell` of one
word, or another word-Cell object. Through a handle only its Cells
change; its handles, weak ones too, count atomically, and its `drop`
runs in whichever task drops the last. A `get` then a `set` are two
changes, not one. A frozen value, `*Frozen(x)`,
lives only behind `*`: never a local, parameter, element, or type
argument by value. It holds only data that never changes: no `Cell`,
`Signal`, task, closure, view, or handle but another frozen value's.
So nothing it reaches ever changes, its handles are counted atomically
and go to any task, and erased they are a `*{A + Syncs}` (§4), and `?f`
makes a read view of the frozen value, a `?T`. `Cell`, `Signal`, and
owned closures hold no view, so they keep text only as a `Static`; a
`*T` limits whatever the value it holds limits.
*(built)*

```rig
sub main()
  c = *Cell(0)
  d = +c
  !d.set(5)
  print(c.get())
```

```output
5
```

A `Cell` keeps text as a `Static`, so a literal goes in and a `String`'s
bytes do not:

```rig
sub main()
  c = *Cell("one")
  !c.set("two")
  print(c.get())
```

```output
two
```

```rig reject
sub main()
  t = String("abc")
  c = *Cell("one")
  !c.set(?t)
```

```error
expected `Static`, got `?String`
```

```rig reject
obj Edit
  w: !Int

sub main()
  print(1)
```

```error
a write view is never stored inside a value, and `!Int` cannot stand here
```

**Arenas.** An `Arena[T]` (std.arena) holds values that die together.
It is a cell, so it lives behind `*`: `a = arena.Arena[Node].new()`.
`!a.add(x)` moves `x` into the arena and gives a read view of it there,
a `?T` from `a`. `T` must copy (§1), so nothing in an arena needs a
drop, and dropping the arena's last handle frees all of it in one step.
An arena never moves or changes what it holds, so any number of its
views may be in use at once, and more may be added while they are. A
value added may hold views of the arena's own values or of places
outside it; the arena keeps them (sentence 7), so places outside stay
read-only while the arena is used, and a view the arena keeps of itself
ends at the arena's last use, since no drop reads it: an arena's values
are the one value that may view itself (§5). The rest is sentences 5 to
7: an arena is dropped or reassigned only after its views' last use, a
function returns them only `from` an arena passed to it, an owner that
keeps one keeps the arena limited, and a task given one keeps it limited
until `>t`. No call empties an arena, and nothing is allocated in one
but by `add`: the compiler never chooses an arena. *(planned)* It is
never built, this rule or the type, until it has been discussed in full
with the owner and he has approved building it ([ROADMAP](ROADMAP.md),
"Arenas").

```rig pending
use std.arena

obj Node
  left: (?Node)?
  right: (?Node)?

fun make(a: !*arena.Arena[Node], d: Int) -> ?Node from a
  if d == 0
    return !a.add(Node(left: none, right: none))
  l = make(!a, d - 1)
  r = make(!a, d - 1)
  !a.add(Node(left: l, right: r))

fun check(n: ?Node) -> Int
  c = 1
  if n.left as l
    c += check(l)
  if n.right as r
    c += check(r)
  c

sub main()
  total = 0
  for d in 0..3
    a = arena.Arena[Node].new()
    total += check(make(!a, d))
  print(total)
```

```output
11
```

**10. `e!` propagates a failure, and `e?` propagates an absence.** Every
fallible call says what happens to its failure: `!` or `catch`.
*(built)* Failing is always written: an error value meets a `T!` only as
the operand of `return`. *(built)*

```rig reject
error Bad
  oops

fun half(n: Int) -> Int!
  if n % 2 == 1
    Bad.oops
  else
    n / 2

sub main()
  print(half(4) catch 0)
```

```error
return Bad.oops
```

**A failure moves its error.** An error set's member may carry fields,
as an enum's variant does. Each field's type holds no view, holds no
`*` or `~` handle anywhere inside it, and clones (sentence 2), so an
error never limits a place, goes to any task, always has a `+`, and
drops without running a `drop` body. *(built)* An error is plain or
owning by the enum rule (§1), and `error`, which holds an error of any
set, is owning. *(built)* Each fallible call is passed a write view of
a hidden `E?` of its statement, `E` the call's set, empty until the call
fails; the `!` or `catch` that every fallible call carries (sentence 10)
is that view's mark, and since an error holds no view, the call keeps
nothing there and its result views none of it (sentence 7). *(built)*
A failing `return` stores the error it made through its function's
view and leaves, before the scopes it leaves end. On a failure the
caller takes the error out with `<` (§5): `e!` returns it, the same
error, to its own caller, and `catch |err|` makes it the handler's own
binding, which drops when the handler ends unless the handler moves it
on (`return err`, `<err`). *(built)* A `catch` that binds no name, or
`_`, takes it nowhere, a statement `<`, so it drops before its handler
runs. *(built)* A task holds its call's error as it holds its result:
`>t!` and `>t catch` take it as `>t` takes the result, and dropping the
task drops it. *(built)*
Reading, matching, printing, storing, and cloning an error follow its
type, as for any value. *(built)*

```rig reject
error E
  bad

fun f() -> Int!
  return E.bad

sub main()
  n = f() catch |err|
    keep = <err
    print(err, keep)
    0
  print(n)
```

```error
use of `err` after move
```

```rig
error ParseError
  empty
  bad(pos: Int, msg: String)

fun parse(s: ?String) -> Int!ParseError
  return ParseError.empty if s.len == 0
  return ParseError.bad(pos: 0, msg: String("not a digit: ", s)) if s[0] < 0x30 or s[0] > 0x39
  s.len

fun twice(s: ?String) -> Int!ParseError
  parse(s)! * 2

sub main()
  print(twice("42") catch -1, twice("") catch -1)
  n = twice("x1") catch |err|
    print(err)
    match err
      .empty => -1
      .bad(:pos, :msg) =>
        print("at", pos, msg)
        -2
  print(n)
```

```output
4 -1
ParseError.bad(pos: 0, msg: "not a digit: x1")
at 0 not a digit: x1
-2
```

```rig reject
error Lookup
  missing(names: List[?String])
```

```error
an error's field never holds a view: hold a `String` or a `Static`
```

```rig
use std.task

error E
  bad(msg: String)

error ES = E | task.Error

fun f() -> Int!ES
  return E.bad(msg: String("never read"))

sub main()
  t = f()&
  <t
  print("dropped")
```

```output
dropped
```

Only code inside `raw` may break these rules. *(built)*

## 3. Temporaries

*(built)*

**A join is a value, never a place, used and kept leaf by leaf.** A
*join* is an `if` or `match` value, a `loop`'s `break` values, `a ?? b`,
`e catch b`, or the value `e?` or `e!` unwraps. Its *leaves* are the
values that may reach it, through blocks and nested joins. A path that
does not reach it gives no leaf: a jump, `panic`, or a call that never
returns (sentence 3). Neither does `none` where an optional view goes
(§4). A `?` or `+` over a join and one on each leaf are the same:
`?(a if c else b)` is `?a if c else ?b`. So `k = ?oi ?? ?0` keeps a view
of `oi`'s `Int` or of the literal `0`, as `k = ?(oi ?? 0)` does, though an
`Int` copies. A leaf counts by what it is, not by where a `?` is written:
`?s.find(t)` is a `?` on `s` (the self-sigil rule), so its leaf is the
call's result, a value made there. Where leaf types differ among `T`,
`?T` and `!T`, they meet at `?T` when `T` does not copy (sentence 4 says
when a generic `T` does) and at `T` when it does. A `Static` leaf is a
`?String` beside a leaf that views or names a place, and otherwise text
of its own: `mk_opt() ?? "none"` is a `String`. A join that meets at
`?T` is a read view of what each leaf views or holds, and it is
established only where every leaf is (sentence 4). Used, it needs no mark
(sentence 1): with `a: ?P` and `b: P`, `print((a if c else b).name)`
works. Kept, it holds every leaf's place. A leaf an owner holds then
takes its one `?`, as in `k = ?(a if c else b).name`, and a leaf made in
the statement cannot be kept as a view: `+(…)` keeps a value of its own.
Wherever a join, or a path from one, is used where it stands as a view
(a `!`, a `for`'s `!`, a header's subject, or a write view passed or
bound), the sigil goes on each leaf, `!a if c else !b`, and a leaf a name
holds without one is rejected. `<` and `!` change their source, so they
always go on each leaf. Given bare where a read view goes, a join is
viewed where it stands, as `f(a)` is `f(?a)`: `f(a if c else b)` is
`f(?a if c else ?b)`. The exception: a join of plain data, or a path from
one, passed bare where a read view goes (`m.get(o ?? 2)`,
`f((p if c else q).x)`, `f(o?)`), is a value made there, and the call
views a copy of the leaf it gives, as a temporary of its statement.
*(built)*

```rig
sub inc(w: !Int)
  w += 1

sub main()
  a = 1
  b = 2
  c = a < b
  inc(!a if c else !b)
  print(a, b)
```

```output
2 2
```

```rig
sub main()
  m = Map[Int, Int]()
  !m.put(2, 20)
  o: Int? = none
  print(m.get(o ?? 2) ?? 0)
```

```output
20
```

```rig
sub main()
  a = String("a")
  b = String("b")
  c = a.len > 0
  s = ?(a if c else b)
  print(s)
```

```output
a
```

```rig
obj P
  name: String

sub show(a: ?P, c: Bool)
  b = P(name: String("bee"))
  print((a if c else b).name)
  k = ?(a if c else b).name
  print(k)

sub main()
  x = P(name: String("ay"))
  show(?x, true)
  show(?x, false)
```

```output
ay
ay
bee
bee
```

```rig reject
obj P
  name: String

sub show(a: ?P, c: Bool)
  b = P(name: String("bee"))
  k = (a if c else b).name
  print(k)

sub main()
  x = P(name: String("ay"))
  show(?x, true)
```

```error
`(a if c else b).name` may give `b.name`, which `b` owns: write `?(a if c else b).name` to view it or `+(a if c else b).name` to clone it
```

```rig reject
sub main()
  oi: Int? = 7
  k = ?oi ?? ?0
  oi = 5
  print(k)
```

```error
cannot reassign `oi` while a read view of it is still in use
```

**Taking and reading.** An expression either *takes* its value or only
*reads* it.

- **Taking:** a binding, an argument to a parameter that owns it,
  `return`, a stored field or element, or `<`.
- **Reading:** a `print` or `String(...)` argument, or a template's slot,
  an `==` operand, `?e`, `+e`, a `?@` self, a field or
  element read, or the value a call calls.

Reading never moves a name, whatever form reads it: `print(a if c else
b)` moves nothing.

**What counts as a temporary.** A value made where it is only read has
no name: a call's result, a constructor, `+x`, or a block or `match`
value. Its statement is its scope, so it is a *temporary*, dropped when
the statement ends, the last made first, also when the statement fails
or leaves early. A statement that a failure or a jump leaves ends there,
before the defers of the scopes the exit leaves run: its temporaries
drop, and a view made for an operation that never runs, as `!v` is in
`f(!v, g()!)`, has had its last use. What the exit carries, a returned
or `break` value, lives while those defers run (§7). A temporary may be
given a read view or a write view (sentence 4), and a view of it may be
used only within its statement. A value made to be called (`(+h.f)(x)`) is a temporary too *(planned)*, and so
is a template where a `?String` is expected, built in 256 bytes of the
statement's stack, then on the heap.

```rig
error E
  bad

fun num(ok: Bool) -> Int!
  return E.bad if not ok
  1

fun total(a: []Int, n: Int) -> Int
  a.len + n

fun work(nums: !List[Int], ok: Bool) -> Int!
  errdefer !nums.push(0)
  total(?nums[..], num(ok)!)

sub main()
  v: List[Int] = List()
  n = work(!v, false) catch -1
  print(n, v.len)
```

```output
-1 1
```

**Headers are their own statements:** an `if` or `while` condition, a
guard, and the subject of a `match` or `for`. A header's temporaries
end with the header; what the header binds lives through the body. A
value made there that `if … as`, `while … as`, `match`, or `for` binds
is taken, as `<e` would take it: a call's result, or a join whose every
leaf is made there (`mk() if c else <a`). A List or an array in a value made
there (`mk().xs`) is walked in that value, which the loop holds until it
ends: each name views its element, or copies it where a plain use
copies. So
`if String(a, b).starts_with("x")` works, but
`if cut(?String(a, b), "=") as kv` must bind the `String` first, because
`kv` outlives the header. *(built)*

```rig
obj User
  name: ?String
  tags: List[Int]

fun load() -> User
  User(name: "ada", tags: List())

sub main()
  print(load().name)
```

```output
ada
```

```rig
sub main()
  a = "x"
  b = "yz"
  if String(a, b).starts_with("xy")
    print("starts")
```

```output
starts
```

```rig reject
sub main()
  if String("k", "=v").split_once("=") as before, after
    print(after)
```

```error
a view of the temporary `String("k", "=v")` outlives its statement
```

A template where a `?String` goes is the same temporary:

```rig reject
fun starts(s: ?String, prefix: ?String) -> Bool
  s.starts_with(prefix)

fun key(s: ?String) -> (?String)? from s
  k, _ = s.split_once("=")?
  k

sub main()
  a = "x"
  n = a.len + 1
  if starts(`{a}y{n}`, "xy")
    print("starts")
  if key(`k{n}=v`) as k
    print(k)
```

```error
outlives its statement
```

```rig
fun names() -> List[String]
  v: List[String] = List()
  !v.push(String("ada"))
  v

sub main()
  for x in names()
    print(x)
```

```output
ada
```

**A loop reads a view a call returns where it points.** What a value
views is one fact (§9): `first(?ls)` views `ls`, so a `for` over it
walks `ls[0]` in place, as it walks a place, and `ls` stays read-only
while the loop runs. A view of a value made in the header is rejected:
the value ends with the header, so it is bound to a name first. A `?` on
a place in such a value is rejected also where the value copies: write
`for x in mk().xs`, where the loop takes the value, not `for x in
?mk().xs`; to keep a view past the loop, write `t = mk()`, then `for x
in ?t.xs`. What a view reaches is not in the value made, so `for x in
?first(?ls)` walks `ls[0]` as above. On a whole value that copies, `for
x in ?[1, 2]`, a `?` changes nothing. *(built)*

```rig
fun first(lists: ?List[List[String]]) -> ?List[String]
  ?lists[0]

sub main()
  ls: List[List[String]] = List()
  inner: List[String] = List()
  !inner.push(String("a"))
  !ls.push(<inner)
  for x in first(?ls)
    print(x)
```

```output
a
```

## 4. One view table

`?x` and `!x` make the view the context expects; where the context
takes none of the views in `!x`'s column, `!x` is rejected (sentence 4):

| `x` is | `?x` makes | `!x` makes | Status |
|---|---|---|---|
| any `T` | `?T` | `!T` | built |
| `[N]T`, `List[T]` | `[]T` | `![]T` | built |
| a place `p.f` or `v[i]` | the views of the field or element | its write views | built |
| a held `!T` | `?T` | `!T` (passed on) | built |
| `![]T` | `[]T` | `![]T` (passed on) | built |
| `String` | `?String` (also `(?String)?`) | `!String` | built |
| `^T` | the views of `T` | the write views of `T` | built |
| `*T`, `*{A}` | the read views of `T`; of a `*{A}`, the `?{A}` it holds | the handle itself, `!*T` | built |
| `*T` whose `T` is a cell (sentence 9) | the read views of `T` | the handle itself, `!*T`, or a `!T`, which changes only by marked calls | built |
| `X?` | `View?` for each view of `X` | `!(X?)`, by the first row | built |
| a function or closure | `?fun` | | built |
| a `T` that provides `A` | `?{A}` | `!{A}` | built |

`!x` leaves `x` unusable, except where it makes a write view of a
cell (sentence 9), by a marked call or alone: `!c.set(5)`, `!h.bump()`,
`!ch.send(<v)!`, `!a.add(x)`, a select's `!ch.on_recv()`, `hit(!h)` for
a `!Hits`. A cell lives only behind `*`, so its place holds a handle.
It is never replaced whole (`swap` exchanges none: a Cell's own
`!c.swap(v)` does, in one step), and nothing it hands out can dangle:
every view it gives out lasts while it lives, which each such type,
std's `shared.Map` among them, meets by its declaration. So a write
view of it leaves the handle only read-only, and many may be in use at
once, each changing only what every handle shares, while the handle
stays put and keeps the cell alive. Each call is one step; two calls
are two steps, and another task may act between them. So
`!c.add((!c).swap(4))` is accepted, and so is a view `r = ?c` kept
across `!c.set(5)`, whether `c` is a `*Cell[Int]`, a `!*Cell[Int]`, or a
`!Cell[Int]`; a select's arm takes a `!Chan[T]` as it takes the handle. What a write view leaves its place is judged by the
concrete type of the value it sees, not by the view it becomes: `!h` of
a `*Hits` passed where a `!{A}` goes leaves `h` read-only. A value whose
type is an API object `{A}` or a type parameter is no cell, so two
`!{A}` of one owned value, or of a `!{A}` parameter, are two ordinary
write views, and `!s` of a `*{A}` makes a write view only of the
handle. `!h` that makes a write view of the handle itself, a `!*T` the
callee may point elsewhere, leaves `h` unusable, and so does `w = !c`
with no type written, where `c` can be assigned: write
`w: !Cell[Int] = !c` for a write view of the cell. Assigning `h` and
dropping it are refused while any view of it is in use. A marked call
through a read view is rejected (sentence 4). The view begins before
the call's arguments are evaluated, and its place stays limited as long
as the view is used (sentence 6): for the call, for the life of a task
that holds self, or until a select returns. An actor's call gives the
actor a count of its own, not a view, so `!a.add(x)&` keeps nothing
limited once made. *(built)*

No call ever gives a write view into the value a `Cell` holds, as
Rust's `get_mut` would: what `r = head(!v)` leaves of `v`, read-only
but not unusable, relies on it.

```rig
sub main()
  c = *Cell(1)
  !c.add((!c).swap(4))
  r = ?c
  !c.set(7)
  print(r.get())
```

```output
7
```

```rig reject
sub main()
  c = *Cell(1)
  r = ?c
  c = *Cell(2)
  print(r.get())
```

```error
cannot reassign `c` while a read view of it is still in use
```

A view of a value that copies (§1) is copied out where that value is
expected, a plain object, array, or optional as a number is, and the
copy limits nothing but what the views it holds limit, as with a call's
`?Int` result. `a ?? b` is `v` when `a` holds a view `v`, and `b`
otherwise; `a catch b` is the same over a failure (§8). Where `b` runs,
`a` holds nothing, so the views it carried, and only those, have had
their last use there: `w = pick(!v) ?? !v` works, and a view of the same
place that another part of the statement holds stays in use. When `b` is
a `T`, the type the view sees, `v` is copied out to match it, as above:
`m.get(k) ?? 0` is an `Int`, and `m` stays free to change. A fallback
that is a view, a jump, or a call that never returns leaves the view, and
so does `none` where an optional view is expected. When the viewed type does not copy, a `T`
leaf made in that statement, on either side of `??` and at any depth (a
call's result, a constructor, `+d`, `<d`), is viewed there, so the
result is a view of the value found or of the new one. Read in that
statement it works: `print(m.get(k) ?? String("none"))`. Kept, it is
rejected, because a value made in a statement ends with it: write
`+(m.get(k) ?? String("none"))` for a value of its own. A fallback a
name holds takes its `?`: `m.get(k) ?? ?d`. *(built)*

```rig

sub main()
  m = Map[String, Int]()
  for k in ["a", "b", "a"]
    !m.put(String(k), (m.get(k) ?? 0) + 1)
  print(m.get("a") ?? 0, m.get("b") ?? 0)
```

```output
2 1
```

```rig reject

sub main()
  m = Map[String, String]()
  s = m.get("a") ?? String("none")
  print(s)
```

```error
`(m.get("a") ?? String("none"))` may give the new value `String("none")`, and a view of a value made here ends with the statement: write `+(m.get("a") ?? String("none"))` for a value of its own
```

```rig
fun pick(v: !List[Int], ok: Bool) -> (!List[Int])?
  return none if not ok
  !v

sub main()
  v: List[Int] = List()
  w = pick(!v, false) ?? !v
  !w.push(3)
  print(v.len)
```

```output
1
```

```rig reject
fun pick(v: []Int, ok: Bool) -> ([]Int)?
  return none if not ok
  v

fun grow(v: !List[Int]) -> []Int
  !v.push(2)
  ?v[..]

fun both(a: []Int, b: []Int) -> Int
  a.len + b.len

sub main()
  v: List[Int] = List()
  !v.push(1)
  print(both(?v[..], pick(?v[..], false) ?? grow(!v)))
```

```error
cannot change `v` while a read view of it is still in use
```

**A copy or a kept view.** With `oi: Int?`, `n = ?oi ?? 0` copies: `?oi`
is a read view of `oi`, and `?? 0` copies the `Int` out of it. `k =
?(oi ?? 0)` keeps a view of the `Int` in `oi` or of the literal `0` (§3),
so `oi` stays read-only while `k` is used, whichever one it gives; over
`?(oa ?? ob ?? 0)` that holds for `oa` and `ob`. *(built)*

```rig
sub main()
  oi: Int? = 7
  n = ?oi ?? 0
  oi = 5
  print(n, oi ?? 0)
```

```output
7 5
```

```rig reject
sub main()
  oi: Int? = 7
  k = ?(oi ?? 0)
  oi = 5
  print(k)
```

```error
cannot reassign `oi` while a read view of it is still in use
```

A slice `x[a..b]` is the same view, of
part of `x`, and goes unwritten as an argument where `x` does:
`total(w[1..3])` is `total(?w[1..3])`. *(built)* So `!v.sort()` works on a `List` as it does on an array,
and one `fun area(s: ?Shape)` serves a `Shape`, a `^Shape`, and a
`*Shape`. A `String` gives a `?String`, its bytes, and that is its only
read view: `?t`, a loop or pattern binding of a `String`, and a generic
`?T` at `T = String` are all `?String` values, and a read view of a read
view is that read view. `s[i]` reads byte `i` through that view and copies
it out, so it limits nothing, and a byte is never assigned. *(built)* A
`?String` is a view, so nothing makes a write
view of a `?String` place: assign to it to point it at other text, or hold
a `String`. A `Static` is read as a `?String` where the text is only read;
it never converts where the text can be written, and nothing converts a
`?String` to a `Static`. *(built)*

```rig
sub main()
  a = [3, 1, 2]
  !a.sort()
  print(a)
```

```output
[1, 2, 3]
```

```rig
obj P
  x: Int
  y: Int

fun copy(p: ?P) -> P
  p

sub main()
  a = P(x: 1, y: 2)
  b = copy(?a)
  print(b.x)
```

```output
1
```

`?t` of a `String` makes a `?String`, which views its bytes, so the
`String` may not change while the view is used:

```rig
fun or_none(s: (?String)?) -> ?String
  s ?? "none"

sub main()
  t = String("  hi  ")
  print(?t.trim(), or_none(?t).len)
  !t.append("!")
  print(t)
```

```output
hi 6
  hi  !
```

```rig reject
sub main()
  t = String("abc")
  s = ?t[..2]
  !t.append("d")
  print(s)
```

```error
cannot change `t` while a read view of it is still in use
```

```rig
sub main()
  v: List[Int] = List()
  !v.push(3)
  !v.push(1)
  !v.sort()
  print(v[0], v[1])
```

```output
1 3
```

**An API object hides its value's type, never what it views.** `?{A}`,
`!{A}`, and `^{A}` hold a value of some type that provides `A`. A
place gives one by the row above, unwritten where the view lasts only
for the use (sentence 4). A `^T` moves into a `^{A}` and keeps its
box. Only the value reached is erased, never a place's or an element's
type. The API object limits every place the value limited, and since
the type is hidden it may hold anything: a view, a handle, a `drop`
body. So what a `?{A}` or `!{A}` limits is free at its last use, and
what a `^{A}` limits at its drop (sentence 6). A call through one passes
on only the views the API's `from` and `keeps` show (sentence 7).
Erasing a read view of plain data, or of a type parameter's value,
views a local of the erasing block. *(built)*

**Only its methods reach the value:**

- through a `!{A}`, nothing reads, assigns, swaps, or moves it;
- `{A}` is never a type argument, written or inferred, and has no
  default (§5);
- it meets only the `Clone`, `Print`, and `Owned` its braces or API
  name, each checked on the value's type where it is erased, and only
  a `^{A}` has a `+`;
- a `<@` method ends the box, which is dropped exactly once, even if
  the method fails;
- `*{A}` and `~{A}` count, and an API object crosses, as below.
  *(built)*

```rig
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

fun area_of(s: ?{Shape}) -> Float
  s.area()

sub main()
  sq = Square(side: 2.0)
  shapes: List[^{Shape}] = List()
  !shapes.push(^Square(side: 3.0))
  print(area_of(sq), area_of(shapes[0]))
```

```output
4.0 9.0
```

The API object `s` is a read view of `v`, so `v` may not change
while `s` is used:

```rig reject
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

sub main()
  v: List[Square] = List()
  !v.push(Square(side: 1.0))
  s: ?{Shape} = ?v[0]
  !v.push(Square(side: 2.0))
  print(s.area())
```

```error
cannot change `v` while a read view of it is still in use
```

**A shared API object counts a value of hidden type, and an API object
crosses tasks only by a bound it names.** `*{A}` is a counted handle to
a value of some type that provides `A`, and `~{A}` is its weak handle.
A `*T` moves into a `*{A}`, keeping its allocation, and a frozen
value's handle only into a `*{A + Syncs}`. A handle is erased only as
it moves or counts, never through a view. Like every handle, it only
reads: calls reach `?@` methods, `?s` makes a `?{A}` of the value it
holds, and `+s` adds a count. Both forms limit what the value they hold
limits until the last count is dropped. *(built)*

- `Sends` and `Syncs`, in the braces or the API, are facts of the
  hidden value, checked where it is erased (a type parameter's by its
  bounds), as `Owned` is. *(built)*
- A box or a write view goes to another task when its value sends. A
  box, a read view, or a `*{A + Syncs}` is read by several tasks when
  its value syncs. *(built)*
- A `*{A + Syncs}` holds only a frozen value: it counts atomically, has
  no `~`, and names no `Owned`. *(built)*
- An API object without the bound a task needs goes to no task, a
  local one included, at any depth. *(built)*
- No API object, and no owned closure, holds a task. *(built)*

A shared object, its weak handle, and the last count's drop:

```rig
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

sub main()
  s: *{Shape} = *Square(side: 2.0)
  w = ~s
  if *w as h
    print(h.area())
  <s
  if *w as h
    print("still here")
  else
    print("gone")
```

```output
4.0
gone
```

A frozen value erased, read by two tasks:

```rig
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

fun area_of(s: *{Shape + Syncs}) -> Float
  s.area()

sub main()
  s: *{Shape + Syncs} = *Frozen(Square(side: 2.0))
  a = area_of(+s)&
  b = area_of(+s)&
  print(>a + >b)
```

```output
8.0
```

A box whose value sends, given to a task:

```rig
api Job
  fun run(?@) -> Int

obj Sum: Job
  xs: List[Int]

  fun run(?@) -> Int
    n = 0
    for x in @xs
      n += x
    n

fun work(j: ^{Job + Sends}) -> Int
  j.run()

sub main()
  j: ^{Job + Sends} = ^Sum(xs: List([1, 2, 3]))
  t = work(<j)&
  print(>t)
```

```output
6
```

A `*T` whose count is not atomic is no `*{A + Syncs}`:

```rig reject
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

sub main()
  s: *{Shape + Syncs} = *Square(side: 2.0)
  print(s.area())
```

```error
`*Square` is erased to `*{Shape + Syncs}`, which several tasks read, but its count is not atomic: freeze the value, `*Frozen(...)`
```

An API object whose braces and API name no `Sends` goes to no task:

```rig reject
api Job
  fun run(?@) -> Int

obj Sum: Job
  xs: List[Int]

  fun run(?@) -> Int
    @xs.len

fun work(j: ^{Job}) -> Int
  j.run()

sub main()
  j: ^{Job} = ^Sum(xs: List([1, 2, 3]))
  t = work(<j)&
  print(>t)
```

```error
`<j` is given to a task, and `^{Job}` hides its value's type without naming `Sends`: write `^{Job + Sends}`
```

## 5. Containers and fields hold values

`List`, arrays, and fields hold any value but a write view; only a
object field may hold a `Cell`. Each field and element is a place:

- `p.f` and `v[i]` read it (sentence 1), and reached through an
  established read view are read views of it (sentence 4);
- `?p.f`, `!p.f`, `?v[i]`, and `!v[i]` make views of it;
- `<p.f` and `<v[i]` take an optional one, leaving `none`, and `<p.f`
  moves any other field of an object a local owns;
- assigning to it drops the old value.

**A field is a place of its own.** A path here is what a use touches
(the ownership path of sentence 4, from an owner to a view kept of it,
also runs through elements, handles, and calls). A path is a name and
the fields after it, through what a write view the name holds sees, and through
a box. It stops at an element, a handle, or an optional's value, and
a view limits the path so far: `?v[i]` and `!v[j]` both limit `v`, and
`?h.f` with `h: *T` limits `h`. A use touches the path
it names: `?p.a`, `!p.a`, `<p.a`, `p.a = x`, `!p.a.m()`, and
`swap(!p.a, !p.b)` touch `p.a` (and `p.b`); `p`, `<p`, `p = x`,
`(!p).m()`, and `!p.m()` touch all of `p`. A value never holds a view
of itself: storing in a part of `p` a value that views a part of `p`
is rejected. *(built)* An arena is the one exception: the values in it
may view one another, and the arena keeps those views (sentence 9,
"Arenas"). *(planned)*

```rig
obj Arena
  names: List[String]

  sub add(!@, t: ?String)
    !@names.push(String(t))

obj Parser
  a: Arena
  t: String

  sub step(!@)
    !@a.add(@t)

sub main()
  p = Parser(a: Arena(names: List()), t: String("id"))
  !p.step()
  !p.a.add(p.t)
  print(p.a.names.len)
```

```output
2
```

```rig reject
obj P
  name: String
  n: Int

  sub bump(!@)
    @n += 1

sub main()
  p = P(name: String("a"), n: 0)
  r = ?p.name
  !p.bump()
  print(r)
```

```error
cannot change `p` while a read view of `p.name` is still in use
```

```rig reject
obj P
  s: String
  v: ?String

sub main()
  p = P(s: String("abc"), v: "")
  p.v = ?p.s
  print(p.v)
```

```error
cannot store in `p.v` a view of `p.s`: a value never holds a view of itself
```

**Write views are not stored.** A `!T` (also `![]T`, `(!T)?`, `(!T)!`)
is a parameter, self, a result, or a local. It is never a field,
an element, a type argument, or what a `?`, an optional, or a handle
holds. `^T`, optionals, and a generic `T` hold any value but a write view,
as a `List` does. A holder of a read view limits what the view limits:
with `^?v`, `v` stays read-only while the box, or a view it gave out,
is used.
A function type's parameters and result are not parts of a value of
that type: `List[*sub(!Checker)]` holds no write view. *(built)*

A task may give a write view, `w = >t`: the task does not store it. Such
a task is waited for or dropped where it is bound, or given to a call
that waits for it (`task.all`, or a closure called once); its type is
never written, nor stands for a type parameter. `w` keeps every view the
task was given, as it was given. *(built)*

A plain type parameter `T` (not an item, `I.Item`) and an API object
`{A}` never hold a write view or a callable view, at any depth: not in a
field, an element, or the type that stands behind the object. `error`
and an owned closure hold no view at all. So a call's **result** keeps
nothing of a callable view where it is only such a value, and nothing of
any view where it is only an `error` or an owned closure. What a call
keeps elsewhere, in an argument it may write, is asked for each argument
as always. *(built)*

`<` always leaves its source done: a name is ended, an optional place
is emptied to `none`, a field of an owned object moves like a name
(below), and any other place is rejected, a part of a value made there
too, so a field or element that copies is copied with
no `<` (`m = p.n`). `<`'s operand is a place or a made value:
`<(a if c else b)` is rejected: write `<a if c else <b`. *(built)*

```rig
obj Slot
  item: ^Int?

sub main()
  s = Slot(item: ^7)
  if <s.item as b
    print(<b.unbox())
  print(s.item)
```

```output
7
none
```

**A field of an owned object moves like a name.** A local or
parameter that owns an object acts as one name per field, and so on
down, unless a type on the way has a `drop` body. `<p.f` moves `p.f`
as `<x` moves `x`, and a field that copies takes no `<`. `p.f = x`
makes a local's field usable again. Where `p`'s scope ends, only the
fields it still holds drop. Until every moved field is assigned again
on every path, no use touches all of `p` except `p = x`. An optional
field is taken, leaving `none`, where `p.f = x` could assign it; of a
parameter or a capture, where it could not, it moves like any other
field. *(built)*

```rig
obj Entry
  key: String
  value: String

fun value_of(e: Entry) -> String
  <e.value

sub main()
  e = Entry(key: String("k"), value: String("v"))
  v = <e.value
  print(e.key, v)
  e.value = String("w")
  print(value_of(<e))
```

```output
k v
w
```

```rig reject
obj Entry
  key: String
  value: String

sub main()
  e = Entry(key: String("k"), value: String("v"))
  v = <e.value
  f = <e
  print(v, f.key)
```

```error
`e` is partly moved: `e.value` was moved out; assign it first
```

```rig reject
obj File
  name: String

  drop(!@)
    print("close", @name)

sub main()
  f = File(name: String("a.txt"))
  n = <f.name
  print(n)
```

```error
`File` has a `drop` body, which expects every field
```

**A spread gives an object's fields one by one.** `..v`, where `v` is a name
or a field path, in a call or a constructor
([design/options.md](design/options.md)) is one keyword argument `f: v.f` for
each field the call does not name, in the order declared, evaluated where the
spread is written. A field that copies, plain data or a read view, is copied;
a field that moves, an owner or a handle, takes the spread's sigil: `<v.f`
from `..<v` and `+v.f` from `..+v`, so `..<v` leaves `v` partly moved, as
`<v.f` does. A bare `..v` that would give a field that moves is rejected, as
`f: v.f` is (sentence 1); a `..<v` that would move nothing is rejected; and a
spread makes no view, so `..?v` and `..!v` are rejected. A group, `..net: Net`
among a function's parameters, is one parameter per field, and the body reads
`net` as it reads an object parameter `net: Net`, so its fields move as an
owned object's do. `from net` and `keeps net` name the group and stand for
those of its fields that could hold what the result views or the call stores
(sentence 7); a field's own name is not in scope there and is rejected. A type
with a `drop` body, which expects every field (above), or a `unique` type,
which must not be copied (§1), is never taken apart so: it is no group's type
and is never updated, by any sigil, since `..<v` would take its fields apart
and `..v` or `..+v` would make a second value of it, which sentence 2 denies.
*(built)*

```rig
obj Doc
  name: String
  pages: Int = 1

sub show(..doc: Doc)
  print(doc.name, doc.pages)

sub main()
  d = Doc(name: String("a"))
  e = Doc(pages: d.name.len + 1, ..<d)
  show(pages: 9, ..+e)
  show(name: String("b"), ..e)
  show(..<e)
  print(d.pages)
```

```output
a 9
b 2
a 2
1
```

```rig reject
obj File
  name: String
  fd: Int

  drop(!@)
    print("close", @name)

sub main()
  f = File(name: String("a.txt"), fd: 3)
  g = File(fd: 4, ..<f)
  print(g.fd)
```

```error
`File` has a `drop` body, so no update makes one: an update would take its fields apart or duplicate it, and a `drop` type has no clone (Core sentence 2); move `f` whole and set the field
```

**A list of owners works as a list of plain data does.** `List[String]`, `List[List[Int]]`, and a `List` of objects that each own a string take their elements by move and drop each one once. `swap` and `sort_with` only move elements, so they work for any element; `sort` also needs `<`. *(built)*

**Only a value that copies is duplicated without `+`.** An operation that writes copies of a value it leaves in place, as `copy_from`, `fill`, `[n of x]`, `List.filled`, and `resize` do, needs an element type that copies (§1). A read view copies, and each copy limits what the view limits. Anything else is rejected, since each copy would be a clone no `+x` wrote (sentences 1 and 2): write a loop that makes each element with `+x`. The element type decides, so `resize` needs one that copies even when it only shrinks; `!xs.truncate(n)` shrinks any list. *(built)*

```rig reject
sub main()
  rows = List.filled(3, String("a"))
  print(rows)
```

```error
`List.filled` copies its value into every element, and a `String` owns a resource, so it cannot be copied: write a loop that makes each element with `+x` (`for 0..n` with `!xs.push(+x)`)
```

```rig
sub main()
  s = String("ab")
  views = List.filled(2, ?s)
  print(views)
```

```output
["ab", "ab"]
```

```rig
sub main()
  rows: List[List[Int]] = List()
  r: List[Int] = List()
  !r.push(5)
  !rows.push(<r)
  print(rows.len, rows[0].len)
```

```output
1 1
```

```rig
sub main()
  n = 1
  a = [3 of ?n]
  print(a[2])
```

```output
1
```

**Tables.** A `Table[T, n]` is an owning value, like a List. It holds
`n` slots from the moment it is made, each `T()` until written. A
`Slot[n]` is plain data: a number below `n` that only `push`, `of`, and
literals make. A slot is a place, like a List's element: read in place,
viewed with `?t[s]` or `!t[s]`, and assigned (dropping the old value).
`!t.push(x)` makes a write view of the table, assigns slot `len`, and returns
it. It desugars to the forms above: `t[s]` is the element `s` of an
array of `n` elements the table owns, and `!t.push(x)` is
`t[len] = x; len += 1` after a test that `len < n`; `!t.grow(k)` is
`len += k` after a test that `len + k <= n`, each slot keeping what it
holds. No rule here changes for it. *(built)*

```rig reject
sub main()
  t: Table[Int, 4] = Table()
  s = !t.push(1)
  a = ?t[s]
  !t.push(2)
  print(a)
```

```error
cannot change `t` while a read view of it is still in use
```

**A container written in Rig follows its signatures.** `Map[K,
V]` and `Set[K]` are std code with no rule of their own: `!m.put(k,
v)` takes `k` and `v` as any owning parameter does; `m.get(k)` returns
a `(?V)?` view `from @`, which counts as a read view of `m` and not
of `k` (sentence 7); `!m.edit(k)` returns a `(!V)?` that counts as a
write view of `m`; and
`!m.take(k)` hands the value back owned and drops the key. *(built)*

## 6. Bindings and assignment

**Evaluation order.** `x = e` evaluates `e`, then the indexes in `x`
from left to right, then finds `x`'s place, then drops the value the
place held, then stores. `x op= e` is `x = e` with `x` read just before
the store. This matches Rust for `=`. *(built)*

```rig
fun next(i: !Int) -> Int
  i += 1
  i

sub main()
  a = [0, 0, 0]
  i = 0
  a[i] = next(!i)
  print(a)
```

```output
[0, 1, 0]
```

A call evaluates its self, then its arguments in the order the call
writes them, never the parameters' order, named or positional, fallible
or not; then it runs. An operator evaluates its operands left to right,
then yields. Plain data read as a value (an operand, a field or element
read, an argument to a parameter of a plain type) is copied where it
stands, through a view too, and keeps nothing limited there. Whatever else an earlier argument
or operand hands over (a view, which `print` and `String` arguments are;
a value that shares storage its place owns; what a write view reaches)
stays read-only until the call returns or the operator yields, so a
later one can't change it. A write view of a method's self counts as
a read view until the call starts, so `!v.push(v.len)` works; in any
other argument a write view leaves its place unusable at once, so
`grow(!v, v.len)` is rejected. *(built)*

```rig
sub main()
  v: List[Int] = List()
  !v.push(v.len)
  !v.push(v.len)
  print(v)
```

```output
[0, 1]
```

```rig reject
fun grow(v: !List[Int]) -> Int
  !v.push(1)
  v.len

sub main()
  v: List[Int] = List()
  print(v, grow(!v))
```

```error
while an earlier argument's read of it is still in use
```

```rig
fun bump(v: !List[Int]) -> Int
  !v.push(9)
  0

fun f(a: Int, b: Int) -> Int
  a + b

sub main()
  v: List[Int] = List()
  !v.push(1)
  r = ?v[0]
  print(f(b: r, a: bump(!v)))
```

```output
1
```

A field copied out of a view keeps nothing limited, so the view's last
use is behind the write view after it:

```rig
fun bump(a: ![3]Int) -> Int
  a[0] = 9
  0

sub main()
  a = [1, 2, 3]
  r = ?a
  print(r[1] + bump(!a), a)
```

```output
2 [9, 2, 3]
```

A clone that holds no view (`+e.key`, a String) is made where it
stands, as a copied field is, and keeps nothing limited there. So
`!m.take(+e.key)` works where `e` views `m`: the view's last use is
behind the write view. Passing the view itself, `!m.take(e.key)`, keeps
`m` read-only while the call writes it, and is rejected. *(built)*

```rig
sub main()
  m: Map[String, Int] = Map()
  !m.put(String("a"), 1)
  it = ?m.items()
  e = !it.next() ?? return
  n = !m.remove(+e.key) ?? 0
  print(n, m.len)
```

```output
1 0
```

```rig reject
sub main()
  m: Map[String, Int] = Map()
  !m.put(String("a"), 1)
  it = ?m.items()
  e = !it.next() ?? return
  n = !m.remove(e.key) ?? 0
  print(n, m.len)
```

```error
cannot change `m` while a read view of it is still in use
```

**Bindings.** A local binding may be reassigned. Parameters, module
constants, and loop and pattern bindings may not. A local is a
compile-time constant when nothing in its function reassigns it or
writes it through a view, and its value is built from literals, module
constants, compile-time parameters, `target` fields and queries,
conversions such as `U8(65)`, and other such locals. It may then be an
array length or a compile-time argument, and an `if` on it keeps one
branch. Any other call's result never qualifies, and neither does a
float. A write anywhere in the function, even after the use, ends
this. *(built)*

```rig
sub main()
  n = 3
  a: [n]Int = [n of 0]
  limit = 3
  limit += 1
  print(a.len, limit)
```

```output
3 4
```

```rig reject
sub main()
  n = 3
  a: [n]Int = [n of 0]
  n = 4
  print(a.len, n)
```

```error
`n` changes at line 4
```

**View places.** Assigning a view to a place that holds one re-points
it, and assigning a value writes through. A field that holds a read
view re-points the same way. A `!T` a call returns, or that the call's
`!` or `?` gives, is a place too: assigning to it writes through, as it
would through a binding of it. The call finds the place, so it runs
after the value, as an index does. `new` only shadows, and accepts
every binding form.
*(built)*

```rig
sub main()
  m = 1
  n = 2
  w = !m
  w = !n
  w = 5
  print(m, n)
```

```output
1 5
```

```rig
fun slot(v: !List[Int], i: Int) -> !Int from v
  !v.push(7)
  !v[i]

sub main()
  v: List[Int] = List()
  !v.push(1)
  slot(!v, 0) += v.len
  print(v)
```

```output
[2, 7]
```

## 7. Closures and defer

**Closures.** A closure captures each name with a sigil: `?x` makes a
read view of `x` for the closure's life, `!x` a write view, `<x` moves
it in, and `+x` captures what `+x` gives, read through a view: a copy
of a value that copies, a new count of a handle, or a deep copy of an
owner. A capture may name a field path instead, `?p.a` or `!@cache`:
it is `w = ?p.a`, made with the closure and captured `<w`, and in the
body the path names `w`; so with every sigil. Captures are fixed: the body reads them, and writes only
through a captured write view. A closure's life ends at its last use,
so the views a closure literal passed to a call captures last for that
call. A stack closure may be passed as a view (`?fun`) but not stored.
A closure literal passed to a call known to call it exactly once (`time.within`) is that
one call's: what it owns of its captures (`<x`, `+x`, `~x`) it takes as
a function takes a parameter given by value, so the body may move them
out, and drops the rest when it returns. *(built)*

```rig
sub main()
  total = 0
  add = |!total, k: Int| total += k
  add(2)
  add(3)
  print(total)
```

```output
5
```

```rig
sub main()
  v: List[Int] = List()
  !v.push(1)
  f = |+v| v.len
  print(f(), v.len)
```

```output
1 1
```

**An owned closure is a function with its own environment.** `*|...|`
moves or clones its captures into a value behind a counted handle,
`*fun(A) -> R` or `*sub(A)`, which is stored, returned, cloned, and
dropped like any `*T`. The environment holds no view (sentence 9), so
an owned closure captures owners, handles, and plain data, never a
view. Its parameters and result are any a function's may be, and
follow sentences 4 and 7 as a function's do: of a view it is given,
read or write, it keeps what its type could hold (sentence 7); what it
is given to own, it drops, returns,
or stores through a write parameter; its result views only what the
call passed it as a view. So a write view reaches a stored closure only as an
argument, for one call: mutation is never data. Calling a closure
reads what holds it until the call returns (§6), so a closure held in
`x` is not called with `!x`: clone its handle first, `f = +x.f`, then
`f(!x)`. *(built)*

**A function value is an address.** `fun(A) -> R` or `sub(A)`, as a
value, is the address of a named function and holds nothing, so it
moves and shares as an `Int` does and goes to any task. A closure is
never such a value: a stack closure stays in its binding and is passed
only as a callable view `?fun`, which no task takes, and an owned
closure is a `*fun` handle, which goes to no task. *(built)*

```rig
obj Checker
  n: Int

sub main()
  c = Checker(n: 1)
  step = 10
  bump: *fun(!Checker, Int) -> Int = *|+step, k, t|
    k.n += step
    k.n + t
  a = bump(!c, 1)
  b = bump(!c, 2)
  print(a, b, c.n)
```

```output
12 23 21
```

```rig reject
obj Checker
  n: Int
  hook: *sub(!Checker)

  sub run(!@)
    @hook(!@)

sub main()
  bump: *sub(!Checker) = *|k| k.n += 1
  c = Checker(n: 0, hook: <bump)
  !c.run()
```

```error
cannot change `@` while the callee's read of `@hook` is still in use
```

A value made to be called is a temporary of its statement (§3):

```rig pending
obj Hooks
  on: *fun(Int) -> Int

sub main()
  h = Hooks(on: *|x| x + 1)
  print((+h.on)(1))
```

```output
2
```

**Defer.** `defer` and `errdefer` run where their scope ends. They may
read and write what is live there, and never keep a view in use past it.
With `<` they move or drop only what they declare, or take an optional
out of a field or an element, which leaves `none`; out of a parameter or
a captured name that the body owns, `@` included, they take nothing.
One form names a drop
that comes anyway: `errdefer <u`, straight after `u` is declared, says
that `u` is given up where an error leaves the function. What `u` still
holds there is dropped in its turn, as it would be without the line.
What their scope gives back is live while they run. What leaves their
scope, its value or a `return` or `break` value, is live while they
run, with every view it holds, a write view included, so the place it
views stays read-only or unusable (sentence 6) until the last of them
ends. No failure leaves
one: a fallible call in it is caught there, so the error a failing
scope is leaving with is never replaced. *(built)*

```rig
sub main()
  defer print("last")
  print("first")
```

```output
first
last
```

```rig reject
sub main()
  xs: List[Int] = List()
  !xs.push(5)
  r = loop
    defer xs = List()
    break ?xs[0]
  print(r)
```

```error
cannot reassign `xs` while a read view of it is still in use
```

## 8. Outside the core: syntax, not ownership

These are single documented syntax rules, not ownership. Every other
rule in SYNTAX is syntax too.

- **`-x`** always negates. A statement `-x` does nothing and is
  rejected; a drop is written `<x` (sentence 2). *(built)*
- **The self-sigil rule:** `!v.push(x)` applies `!` to `v`, and
  `!mk().pop()` applies it to `mk()`. *(built)*
- **The sigil leads the whole path.** Write `!p.x` for a write view of
  a field, `p.x` to read it, and `p.x = 4` to assign it. `(!p).x`,
  `(?arr)[0]` and `(!v)[0..2]` are rejected. Parentheses around a view
  are only for calling on it: `(!s).insert(k)`. A join of views,
  `(!a if c else !b).x`, and a slice view, `(?t[..])[0]`, are values,
  not views of a place. *(built)*
- **A write call whose `Bool` value is used** is written
  `(!s).insert(k)`, or `not (!s).insert(k)` for its opposite,
  everywhere: a condition, an `as` header, an operand, a binding, an
  argument, a result. A `!` is rejected wherever reading it as `not`
  would also type-check. Any other write call is written short wherever
  its value goes, `x = !v.pop()`; the result is judged with self's type
  arguments applied where the call knows them, so `!flags.remove(0)`
  on a `List[Bool]` is a `Bool`, and a `T` in a generic body is short.
  The long form `(!v).pop()` is valid everywhere. *(built)*
- **Labels**, the `catch` forms, `pass`, and `??`.
- **Habits from other languages that keep Rig's meaning,** documented
  rather than changed: integer `/` and `%` truncate as in C; `u?.n`
  propagates `none` from the function; `break` inside a `match` leaves
  the loop; `catch` binds as `??` does, as Zig's `catch` and `orelse`
  share a level, so `e catch a if c else b` groups as
  `(e catch a) if c else b`.

```rig reject
fun count() -> Int
  3

sub main()
  -count()
```

```error
`-count()` negates a value and discards it
```

```rig reject
obj Seen
  items: List[Int]

  fun insert(!@, k: Int) -> Bool
    for x in ?@items
      return false if x == k
    !@items.push(k)
    true

sub main()
  s = Seen(items: List())
  added = !s.insert(1)
  print(added)
```

```error
`!` makes a write view of `s` and never negates: write `(!s).insert(1)` for what `insert` returns, or `not (!s).insert(1)` for its opposite
```

## 9. Inside the compiler

Not visible to programs: the compiler decides each of these once, and
no pass decides them again by looking at syntax.

- **Per type, one fact each:** copies; unique; needs cleanup; may hold
  a loan; cloneable; how a read view is represented (a copy, or a
  pointer). *(built)*
- **Per expression, one classification** of what it hands over: a
  place, a made value, a sigil's view (a place reached through an
  established read view is its `?x`, and a `?` over a join is one on
  each leaf), a join, or a jump (a call that
  never returns is one here); and of what the
  loans its value carries name: a place, a value made in its statement,
  both, or neither, composed from its parts (a name names a place, a
  path what its root names, a sigil's view where its operand lives, a call what
  the inputs its result carries name, and every other value what its
  parts name) *(built)*; whether the value lives for the whole program
  *(planned)*.
- **Per path, one exit primitive,** which runs defers, reports any loan
  it would drop, and rewinds when the path goes on. *(built)*
- **Per check, one fact:** whether an index, byte read, or integer
  `+` is known to pass. It is, when a guard or check made the same
  test on every path to it and nothing it tested was written in
  between. A binding changes only where an assignment or a `!` says so
  (sentences 4 and 9), so the compiler sees every write. *(built)*

## 10. How a feature earns its way in

- It fits one paragraph on this page, with no exception list.
- Its rules follow the value's type and the marks the program writes,
  never where the value came from.
- It is written as a desugaring into forms this page already covers.
- A second round of soundness fixes stops it for redesign.
- It passes the regression corpus, and runs clean under the sanitizer.
- It answers a line that failed in a real program, not parity with Rust
  or Zig.
