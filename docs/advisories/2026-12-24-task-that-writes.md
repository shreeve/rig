# Safety advisory: a task that may write to a value its caller still reads, in 0.7.11 and earlier

**Who should upgrade:** anyone whose program gives a task something that may hold a write view of a value. Only a plain `!x`, given to a task that the same function binds to a name, was held right. We found four ways:

- The task takes the write view inside an optional, `(!X)?`, or a slice that writes, `(![]T)?`: part 1.
- A generic function gives a task a value whose type an API leaves open, `M.Item`, and that type is a
  write view: part 2.
- A function takes a task to fill in, `!Task[T]`, and `keeps` a write view in it: part 3. Here the task may be given a plain `!x`.
- A call to an actor is given a `(!X)?`: part 4.

**What the program does with the task afterwards is no reason to stay.** It does harm where the task is returned, put into a field or an enum, or given to a function that gives it back, also where all
of that is in one function. If you are in doubt, upgrade.

**Published:** 2026-12-24. **Affects:** every release from 0.3.0 through 0.7.11.
0.1.0 through 0.2.9 had no tasks.
**0.7.12 also fixes [a hole in generic functions](2026-12-24-item-that-is-a-write-view.md)** and [one in what an `errdefer` counts for](2026-12-24-which-ways-out-fail.md). Neither needs a task.
**Fixed in:** 0.7.12. **Severity:** memory safety. The compiler accepts a program, with no `raw`,
that reads memory which a task has freed, or reads a value while a task changes it.

## What is wrong

A task that writes to a value has to stay with the name it is bound to, in the function that owns the value, so that nobody reads
the value before the task is done. The compiler holds a task to that when it is given a `!X`. It asked
only whether the argument **is** a write view, not whether it **holds** one. A task that got past the
question could go anywhere, and the compiler then took it for one that only reads.

### 1. The write view is in an optional

```
use std.time

obj X
  s: String
  n: Int

fun some(a: !X) -> (!X)? from a
  a

fun opt(x: (!X)?) -> Int
  time.sleep(ms: 5) catch return 0
  if <x as w
    !w.s.append("+more text, long enough to grow the buffer")
    return w.n
  0

fun start(a: !X) -> Task[Int] from a
  opt(some(!a))&

sub main()
  a = X(s: String("text ", 1, ", long enough for the heap"), n: 1)
  t = start(!a)
  r = ?a.s
  print(r)
  time.sleep(ms: 60) catch return
  print(r)
  print(>t)
```

`main` reads `a.s` while the task adds to it. The text grows, moves to other memory, and the old
memory is freed. The second `print(r)` reads what was freed: with the sanitizer the program stops with "use of
freed memory". **Without the sanitizer nothing is said, in a debug build or with `--release`:** in 0.7.11 both print zero bytes where the
text began, and end with 0. So do the programs of parts 2 to 4.

The same happens where the task is returned in a field, `H(t: opt(some(!a))&)`, in a `List`, a `Tasks` set, an enum, or an optional, and where it goes
through `task.all`, `task.select`, or another task that waits for it.

**It needs no function that returns the task.** This `main` does the same harm:

```
use std.time

obj X
  s: String
  n: Int

obj H
  t: Task[Int]

fun some(a: !X) -> (!X)? from a
  a

fun opt(x: (!X)?) -> Int
  time.sleep(ms: 5) catch return 0
  if <x as w
    !w.s.append("+more text, long enough to grow the buffer")
    return w.n
  0

sub main()
  a = X(s: String("text ", 1, ", long enough for the heap"), n: 1)
  h = H(t: opt(some(!a))&)
  r = ?a.s
  print(r)
  time.sleep(ms: 60) catch return
  print(r)
  t = <h.t
  print(>t)
```

So it is with an enum that holds the task, with an object's optional field, and with `t = ident(opt(some(!a))&)`, where `fun ident(t: Task[Int]) -> Task[Int] from t`. In a list, in an optional,
from an `if` that gives one of two tasks, or under another name in the same function, 0.7.11 refused the read.

### 2. The write view is an associated type

`Z` says that its `Item` is a `!X`. The body of `start` can't see that, and nothing asked again at
the call `start[Z]`:

```
use std.time

obj X
  s: String
  n: Int

api Mk
  type Item

  fun make(!@) -> Item from @

obj Z: Mk
  x: X

  fun make(!@) -> !X from @
    !@x

sub wz(x: !X)
  !x.s.append("+more text, long enough to grow the buffer")

fun gen[M: Mk](x: M.Item, f: fun(M.Item) -> Int) -> Int
  time.sleep(ms: 5) catch return 0
  f(<x) + $size(M)

fun wf(x: !X) -> Int
  wz(!x)
  1

fun start[M: Mk](p: M.Item, f: fun(M.Item) -> Int) -> Task[Int] from p
  gen[M](<p, f)&

sub main()
  a = X(s: String("text ", 1, ", long enough for the heap"), n: 1)
  t = start[Z](!a, wf)
  r = ?a.s
  print(r)
  time.sleep(ms: 60) catch return
  print(r)
  print(>t)
```

### 3. The task is put into one that the caller gave

```
use std.time

obj X
  s: String
  n: Int

fun wr(x: !X) -> Int
  time.sleep(ms: 5) catch return 0
  !x.s.append("+more text, long enough to grow the buffer")
  x.n

fun num() -> Int
  1

sub put(l: !Task[Int], p: !X) keeps p
  l = wr(!p)&

fun start(p: !X) -> Task[Int] from p
  t = num()&
  put(!t, !p)
  <t

sub main()
  a = X(s: String("text ", 1, ", long enough for the heap"), n: 1)
  t = start(!a)
  r = ?a.s
  print(r)
  time.sleep(ms: 60) catch return
  print(r)
  print(>t)
```

### 4. The task is a call to an actor

An actor's method may take no `!X`, but a `(!X)?` was let through:

```
use std.time

error Bad
  bad

obj X
  s: String
  n: Int

obj Act
  n: Int

  sub grow(!@, x: (!X)?)!
    end = time.Stopwatch.start()
    while end.elapsed().ms() < 30
      @n += 1
    if <x as w
      !w.s.append("+more text, long enough to grow the buffer")
    return Bad.bad if @n < 0

fun some(a: !X) -> (!X)? from a
  a

fun mk() -> X
  X(s: String("text ", 1, ", long enough for the heap"), n: 1)

fun st(c: *Actor[Act], p: !X) -> Task[Void!] from p
  !c.grow(some(!p))&

sub main()
  c = *Actor(Act(n: 1))
  a = mk()
  t = st(+c, !a)
  r = ?a.s
  print(r)
  time.sleep(ms: 80) catch return
  print(r)
  >t catch print("failed")
```

0.7.12 refuses all four:

- the first: ``this task holds a write view while it runs, so it stays where it is bound: `t = opt(some(!a))&`, then `>t` ``;
- the second, at `start[Z](!a, wf)`: ``this gives away a task that holds a write view of `p` while it runs, and such a task is only waited for, canceled, or thrown away where it is bound: `>t` ``;
- the third: the first one's error, for `wr(!p)&`;
- the fourth: ``a method an actor runs takes no write view: `some(!p)` is a `(!X)?`, which holds one``.

**Also refused, though safe.** The compiler goes by what the task is given, not by when you wait for it or what it does. 0.7.11 accepted these, and they ran clean. They are the forms that we
found by trying the ways to hold such a task one by one; there may be more.

| Refused now | Write instead |
|---|---|
| a task that is given a `(!X)?` and is put in a field, a list, or an optional, taken from `x if c else y`, moved, `u = <t`, or given to a call, and is waited for before anyone reads the value | `t = opt(some(!a))&`, then `>t`, in each branch if there are two; where the task has to be held in something, give it the value itself, as below |
| the same where the task only reads | a parameter `?X`, and `looks(?a)&`. Such a task may be held in anything |
| any call to an actor that is given a `(!X)?`, also one that is no task or is waited for at once: `!c.grow(some(!a))`. `!c.grow(none)` is still accepted | a method that takes the value and gives it back, `a = !c.grown(<a)`; or, where it only reads, one that takes a `?X`, `!c.size(?a)` |
| a task that only reads, through a write view that a function passed on, and that is put into what the caller gave: `l = rd(ident(!p))&`, with an `l: !Task[Int]` and `fun ident(a: !X) -> !X from a` | `l = rd(?p)&` |

## What to do

Upgrade to 0.7.12 and build again. In a program it rejects, write what follows below;
[MIGRATING-0.7](../MIGRATING-0.7.md#from-0711-to-0712) has a program for it.

If you can't upgrade yet, do one of two things.

**Start the task where the value lives, give it a name, and wait for it by that name:** no function that returns the task, no field or list that holds it, and no call that takes it. The compiler then holds
`a` until `>t`, and refuses `a.s` before it:

```
use std.time

obj X
  s: String
  n: Int

fun some(a: !X) -> (!X)? from a
  a

fun opt(x: (!X)?) -> Int
  time.sleep(ms: 5) catch return 0
  if <x as w
    !w.s.append("+more text, long enough to grow the buffer")
    return w.n
  0

sub main()
  a = X(s: String("text ", 1, ", long enough for the heap"), n: 1)
  t = opt(some(!a))&
  n = >t
  r = ?a.s
  print(r)
  print(n)
```

**Or give the task the value itself,** and take it back as its result. Such a task may go anywhere:

```
use std.time

obj X
  s: String
  n: Int

fun work(x: X) -> X
  time.sleep(ms: 5) catch print("canceled")
  new x = <x
  !x.s.append("+more text, long enough to grow the buffer")
  x

fun start(x: X) -> Task[X]
  work(<x)&

sub main()
  a = X(s: String("text ", 1, ", long enough for the heap"), n: 1)
  t = start(<a)
  time.sleep(ms: 60) catch return
  b = >t
  print(b.s)
```

An actor's method does the same:

```
use std.time

obj X
  s: String
  n: Int

obj Act
  n: Int

  fun grow(!@, x: X) -> X
    @n += 1
    new x = <x
    !x.s.append("+more text, long enough to grow the buffer")
    x

sub main()
  c = *Actor(Act(n: 1))
  a = X(s: String("text ", 1, ", long enough for the heap"), n: 1)
  t = !c.grow(<a)&
  time.sleep(ms: 30) catch return
  b = >t
  print(b.s)
```

All three run clean with the sanitizer in the 13 releases where we ran them: 0.3.0, 0.4.0, 0.5.0, 0.6.0, 0.7.0, and 0.7.4
through 0.7.11. A plain `!X` in the
place of the `(!X)?` is no way round for a task that has to leave: every release run refuses it, and rightly.

## How it was found, and what we did

A reviewer found it on 2026-12-24, in work for 0.7.12, while settling why the compiler and the reference checker gave
different answers for eight programs. The compiler was right about the eight; a ninth, written beside them, was accepted by it and read freed
memory. We tried the whole class the same day and found the other ways. The compiler now asks whether a type holds a write view at any depth, asks again for each type that a generic function is
used with, and stops with an error where it doesn't know. The reference checker was mended apart from it, from the written rules.
We generated 404 programs, which cross the ways to give a write view with the ways for a task to leave. 0.7.5 through 0.7.11 each accept 106 of them
that must be refused. 0.7.12 accepts none. Of the safe
programs made beside them, the 474 that it accepts all ran clean with the sanitizer and with `--release`, at commit fcfb41aa3. That is evidence, not proof.

## Which releases

All four parts do harm in every release from 0.3.0 through 0.7.11, each built from its tag
and run on Linux (x86-64), with the sanitizer and with `--release`. On macOS (arm64) we ran 0.7.10 and 0.7.11, with the same result. The published binaries were
not run. Before 0.7.0 `append` was called `add`: write `!w.s.add(...)` there. In 0.3.0 `time.sleep` takes nanoseconds: `time.sleep(5_000_000)`.
