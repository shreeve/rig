# Safety advisory: calls through an API, and a Cell shared between tasks, in 0.7.10 and earlier

**Who should upgrade:** anyone whose program does one of these four things. We
know of no other program that these holes affect. 0.7.11 fixes a sixth one, in programs that
give a task that can fail to a generic function: it has [its own
advisory](2026-12-24-task-that-can-fail-as-t.md).

- Tasks share a `*Cell` of an enum with a variant written `b()`, of a generic enum
  (`enum G[T]`), or of an error set (`error Bad`), where no variant holds a value:
  part 3. This is found in ordinary code.
- An API is built on two others, `api Both: First + Second`, that each declare a
  method of the same name: parts 1 and 2.
- An API gives a method a body that asks `$plain`, itself or in what it calls, and a
  type writes that method itself: part 4. One question is enough.
- An API declares a method whose type parameter has two bounds, `go[M: Mk + Mj]`, and a
  type writes that method itself: part 5.

**Published:** 2026-12-24. **Affects:** every release from 0.3.0 through 0.7.10.
**Fixed in:** 0.7.11. **Severity:** memory safety. The compiler accepts a
program, with no `raw`, that reads memory that was freed, frees it twice, or
changes it from two tasks at once. Part 5 can also give a wrong result, with no
message.

## What is wrong

In parts 1 and 2, a type that names `Both` on its header must meet both APIs.
So must one that gets `Both` from an `add`, `add Int: Both`, or through another API,
`api Top: Both`.
Where the two declare a method of one name, the compiler held the type's method
against the API named first, and never against the other. A call through the
other then relied on a promise nobody had checked. With the two APIs named on
the header itself, `obj X: First + Second`, both were always checked, but for the
questions about `$plain` (part 4).

### 1. The method's result views more than the second API says

`Last.pick` promises that its result views `b` only. `X.pick` gives back `a`,
which `Either.pick` allows:

```
api Either
  fun pick[T](?@, a: ?T, b: ?T) -> ?T from a, b

api Last
  fun pick[T](?@, a: ?T, b: ?T) -> ?T from b

api Both: Either + Last
  fun size(?@) -> Int

obj X: Both
  n: Int

  fun pick[T](?@, a: ?T, b: ?T) -> ?T from a, b
    a

  fun size(?@) -> Int
    @n

fun go[M: Last](m: ?M, b: ?String) -> ?String from b
  a = String("a text that lives in the heap ", 5)
  m.pick(?a, b)

sub main()
  x = X(n: 1)
  b = String("kept")
  r = go(?x, ?b)
  t = String("something else in its place now ", 6)
  print(r)
  print(t)
```

`go` drops its own `a` when it returns, and `r` still views it. 0.7.10 accepts
the program and prints freed memory: the beginning of the first line is
overwritten. The same went unseen for other things the second API says of the
method, and some of those are unsafe too: what the method keeps, whether it
takes its value or only reads it, and whether it runs a function once.

The type of the result could differ too. Where the method gives a `?String` that
views its own value, and the second API says `Static`, a text that is always there,
the caller keeps the view after the value is dropped, and 0.7.10 prints freed
memory. Where the method gives a `String` and the second API says `Int` or
`?String`, nobody drops the text, and it leaks. A `String` used as a number does not
build.

We found it in methods with a type parameter of their own, `pick[T]`, in both APIs,
and in methods that take a `Self`, `fun pick(?@, a: ?Self, b: ?Self)`; both are in
every release from 0.3.0 through 0.7.10. Most other programs of this shape did not
build.

0.7.11 rejects it: "`X.pick` may give a view of `a`, but `Last.pick` does not: a
call through `Last` would leave `a` free while the result still views it; add
`a` to the `from` of `Last.pick`".

### 2. The two APIs ask different `$plain` questions

A call through an API passes the answers to the `$plain` questions that the
API's method asks. `First.count` asks whether the items are plain, and
`Second.count` asks whether the iterator is. `X.count` asks what `First` asks:

```
api First
  fun count[I: Iter](?@, it: I) -> Int
    (1 if $plain(I.Item) else 0)

api Second
  fun count[I: Iter](?@, it: I) -> Int
    (1 if $plain(I) else 0)

api Both: First + Second
  fun size(?@) -> Int

obj X: Both
  n: Int

  fun count[I: Iter](?@, it: I) -> Int
    new i = <it
    while !i.next() as v
      if $plain(I.Item)
        l = List[I.Item]()
        !l.push(v)
        !l.push(v)                 # plain data copies
        return l.len
      _ = ?v
    0

  fun size(?@) -> Int
    @n

obj Texts                          # plain itself, and gives Strings, which are not
  n: Int

  fun next(!@) -> String?
    @n += 1
    return none if @n > 3
    String("a text that lives in the heap ", @n)

fun go[M: Second](m: ?M) -> Int
  m.count(Texts(n: 0))

sub main()
  x = X(n: 1)
  print(go(?x))
```

`Texts` is plain and its items are not. The call through `Second` passes the
answer about `Texts`, and `X.count` takes it for the answer about the items. It
copies a `String` as if it were a number, and the text is freed twice. A
debug build of 0.7.10 stops with "double free or free of memory that was never
allocated". **A `--release` build does not stop:** it prints a result, with the text
freed twice. 0.7.11 stops the build, and names
`Second.count` and the question.

### 3. Tasks share a Cell of an enum with a variant `b()`, a generic enum, or an error set

All three kinds have the fault, where no variant holds a value. Here it is an enum
with a variant written `b()`:

```
enum K
  a
  b()

sub flip(c: *Cell[K], n: Int)
  for i in 0..n
    d = +c
    !d.set(.b() if i % 2 == 0 else .a)
    _ = d.get()

sub main()
  c: *Cell[K] = *Cell(.a)
  t1 = flip(+c, 2000000)&
  t2 = flip(+c, 2000000)&
  >t1
  >t2
  print("done")
```

A Cell that tasks share counts its handles, and changes its value, in one step
that no other task can come between. Rig does so where the value is one word: an
`Int`, a `Bool`, a `Float`, or a plain enum. An enum with a variant written `b()`, a
generic enum, and an error set are stored in another way, also where no variant
holds a value. The check took them for one word, and the code that runs did not: it
counted and changed in steps that another task can come between. The count of the
handles goes wrong, so the Cell can be freed while a task still uses it. In our runs
of 0.7.10 this program stopped with "integer overflow" or "reached unreachable
code"; nothing makes sure that it stops, and a `--release` build ran to its end.

It is the same for an enum of another module, and however the tasks get the Cell:
given to them, inside a List or an API object, or captured by `par.map`. Where an
object holds such a Cell, the changes of the Cell's value have the same fault,
though our programs of that form did not crash.

0.7.11 takes such a Cell for what it is. Tasks may still share it, but they then run on
one core, as tasks with a `*Cell[String]` do, so nothing comes between. The program
above is accepted. Of 350 generated programs that share
a Cell, 56 crashed with 0.7.10 and none does now. Only
sending such a Cell to another core is an error: a channel of them
given to a task, `take(+ch)&` with a `ch: *Chan[*Cell[K]]`, which crashed with
0.7.10; a closure `par.map` calls that captures one; and an object that holds one,
erased to `^{Flip + Sends + Syncs}`. The first of these says: "`+ch` is given to a
task: `*Chan[*Cell[K]]` holds `*Cell[K]`, a `*` handle to a Cell of more than one
word, which stays with one task; a Cell of an `Int`, `Bool`, `Float`, or plain enum
goes to other tasks; `K` is no such enum, since its variant `b()` is written with
parentheses: declare and make it without them".

### 4. Two `$plain` answers change places

A call through an API passes the answers to the `$plain` questions that the API's own
body asks. `Go.go` asks about `Item` first and then about `Key`. `P.go` asks the same two
questions in the other order:

```
api Mk
  type Item
  type Key

  fun make(?@) -> Item from @

  fun give(?@) -> Key from @

fun ak[N: Mk](n: ?N) -> Bool
  $plain(N.Item)

fun aj[N: Mk](n: ?N) -> Int
  q = n.give()
  if $plain(N.Key)
    l = List[N.Key]()
    !l.push(q)
    !l.push(q)                     # plain data copies
    return l.len
  _ = ?q
  0

api Go
  sub go[M: Mk](?@, m: ?M)
    print(ak[M](m), aj[M](m))      # asks about Item, then Key

obj P: Go
  sub go[M: Mk](?@, m: ?M)
    print(aj[M](m), ak[M](m))      # asks about Key, then Item

obj Two: Mk
  n: Int

  fun make(?@) -> Int
    @n

  fun give(?@) -> String
    String("a text that lives in the heap ", 5)

sub by[X: Go, M: Mk](x: ?X, m: ?M)
  x.go(m)

sub main()
  by(?P(), ?Two(n: 1))
```

`Two` makes an `Int`, which is plain, and gives a `String`, which is not. In the call
through `Go`, `P.go` takes each answer for the other's. So `aj` copies the `String` as
plain data, and the text is freed twice. A debug build of 0.7.10 stops with "double free
or free of memory that was never allocated". **A `--release` build does not stop:** it
prints the wrong answers, `2 false`. With the two questions in the API's order, 0.7.10
runs it right.

One question in each body is enough. Where `Go.go` asks only `$plain(M.Item)` and `P.go`
only `$plain(M.Key)`, `P.go` takes the answer about `Item` for the one about `Key`.

The bounds on the associated types do the same, also where the questions are in the API's
order: the answers change places where the API writes
`go[M: Mk, M.Key: Print, M.Item: Copy]` and the type
`go[M: Mk, M.Item: Copy, M.Key: Print]`.

It is the same with two bounds, `go[M: Mk + Mj]`, with one question about each API's
associated type.

0.7.11 accepts the program, and gives each question its own answer: it prints `0 true`.
Where the type's method and the API's body do not ask the same questions, the build
stops and says so.

### 5. A call through an API runs the wrong API's method

`A.go` writes its bounds `Mk + Mj`, and `X.go` writes the same two as `Mj + Mk`. Both
APIs declare a `tell`. In `zn.rig`:

```
pub obj Z
  pub n: Int
```

and the program:

```
use zn

api Mk
  fun tell(?@) -> Int

api Mj
  fun tell(?@) -> Int

api A
  fun go[M: Mk + Mj](?@, m: ?M) -> Int

obj X: A
  n: Int

  fun go[M: Mj + Mk](?@, m: ?M) -> Int
    Mk.tell(m)

add zn.Z: Mk
  fun tell(?@) -> Int
    1

add zn.Z: Mj
  fun tell(?@) -> Int
    2

fun ca[N: A](n: ?N) -> Int
  z = zn.Z(n: 0)
  n.go(?z)

sub main()
  x = X(n: 1)
  z = zn.Z(n: 0)
  print("direct", x.go(?z), "through the API", ca(?x))
```

`X.go` calls `Mk.tell`, which gives 1. The call through `A` runs `Mj`'s `tell` in its
place: 0.7.10 prints `direct 1 through the API 2`. **The result is wrong, with no
message.** In other programs of this shape Zig stops the build, and some run right.
Of 2,640 generated programs that differ only in the order of the bounds, 0.7.10 gave a
wrong result in 319, and Zig stopped 838. They were made to hit this fault, so they do
not say how often it is met.

It can also read freed memory, where the two methods give different things. Let
`Mk.tell` give a `Static`, a text that is always there, let `Mj.tell` give a
`?String from @`, a view of a `String` that `Z` holds, and let `A.go`, `X.go`, and `ca`
give the `Static`. The call through `A` then gives the view for the `Static`, `ca` drops
its `z` when it returns, and the caller reads the text of a value that is gone.

With the bounds in the API's order, both programs are right in 0.7.10.

It is the same where the method is called by its API's name, `A.go(n, ?z)`, in a task or a
closure, and in an API's default that calls another method of the API.

0.7.11 accepts both programs and runs the method that is named: the first prints
`direct 1 through the API 1`, and the second `static`. There is no error, so a program
that ran with the wrong method gives another result after the upgrade.

## What to do

Upgrade to 0.7.11 and build again. A program it accepts needs no change.
[MIGRATING-0.7](../MIGRATING-0.7.md#a-method-meets-every-api-that-declares-it-0711)
says what to write in one it rejects.

If you can't upgrade yet, do all of these that apply. Each was run with 0.7.10 and the
sanitizer, but this is no proof that a program is then safe: only 0.7.11 checks it.

- **A Cell that tasks share (part 3):** make its type a plain enum: `b` in place of
  `b()`, no type parameter, and an enum in place of an error set.
- **An API built on two that each declare a method of one name (parts 1 and 2):** name
  the two on the type's header, or on the `add`, in its place, `obj X: First + Second`.
  The same goes for an API that builds on such a one: name what is under it. 0.7.10
  then holds against both what the method's result views, what the method keeps, how
  it takes its values, whether it runs a closure once, and the types, and rejects one
  that does not meet both. It does not do so for every question about `$plain`: follow
  the last point too. Where a function needs an `X` as a `Both`, this can't be
  written: upgrade.
- **Bounds (parts 4 and 5):** write a method's bounds in one order everywhere: in every
  API that declares it, in the type's own method, and in one an `add` gives. The same
  goes for the bounds on associated types.
- **`$plain` (part 4):** where a body in an API or a type's method asks `$plain`, itself
  or in what it calls, ask the same questions in the same order in every API that
  declares the method and in the type's method. One whose answer is not used is
  `_ = $plain(M.Key)`. Follow the point on bounds too.

## How it was found, and what we did

Parts 1 and 2 were found in a review of the change that lets APIs share a name.
Part 3 was found when a reviewer saw that the build refuses `compare_swap` on such
an enum: the check and the code that runs disagreed on which types are one word.
The compiler now holds a type's method against every API that declares it, and one
question decides which types are one word. We generated unsafe programs of the
first two kinds: 671, and 168 over two modules, and then a second set for methods
that take a `Self`. 0.7.11 rejects every unsafe one, in every form we tried. That is
evidence, not proof.

## Which releases

Every release from 0.3.0 through 0.7.10, 17 of them, accepts the programs of
parts 1 and 2, and both then use freed memory: 0.3.0, 0.4.0, 0.4.1, 0.5.0,
0.5.1, 0.6.0, and 0.7.0 through 0.7.10. So do the other forms of the first part:
what the method keeps, whether it takes its value or reads it, whether it runs a
function once, a default of the first API that serves the second, and a result of
another type, which leaked or read freed memory. Before 0.7.4 some of the programs
need the older spelling of a view, `?@s` for `@s`. Each
release's compiler was built from its tag, and the program run with `rig run`
and the sanitizer on Linux (x86-64); 0.7.10 on macOS too. The published binaries
were not run. Before 0.3.0 Rig had no `api`.

Part 3 is in the same 17 releases: a program with three tasks went wrong in each of
three runs in every one of them, for each of the three kinds, and ran clean with a
plain enum.

Part 4 is in the same 17 releases: its program used freed memory in every one, and was
right in every one with the two questions in the API's order. The form with two bounds
used freed memory in 0.3.0, 0.7.4, 0.7.9, and 0.7.10, the four it was run on. The form with
bounds on the associated types used freed memory in all 17, and was right in all 17 with
the bounds in the API's order. The form with one question in each body used freed memory
in 0.7.9 and 0.7.10, run on macOS only; with bounds on the associated types, in the API's
order, it did so in the 16 releases before 0.7.10, which stops that build.

Part 5 is in the same 17 releases as the others: its program that reads freed
memory does so in every one, and is right in every one with the bounds in the API's
order. The program with the wrong result was run with 0.7.9 and 0.7.10.
