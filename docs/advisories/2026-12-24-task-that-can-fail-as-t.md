# Safety advisory: a call that can fail, where a generic function takes its result as a `T`, in 0.7.10 and earlier

**Who should upgrade:** anyone whose program gives a task that can fail to a generic
function of its own that takes a `Task[T]`, where the task gives something that owns
memory (a `String`, a `List`, a `*` handle, or an object that holds one), or can fail
with an error that has fields, as `std.file`'s do: `file.Error.not_found(path: ...)`.
This is found in ordinary code, such as a helper that waits for tasks. In 0.1.0 through
0.2.9, which had no tasks, a function given as a `fun(Int) -> T` does the same.

**Published:** 2026-12-24. **Affects:** every release from 0.1.0 through 0.7.10.
**Fixed in:** 0.7.11. **Severity:** memory safety. The compiler accepts a program, with
no `raw`, that frees memory twice, reads memory that was freed, or reads through a
pointer that was never set.

0.7.11 fixes five more holes, in calls through an API and in a Cell that tasks share:
[the other advisory](2026-12-24-two-apis-and-shared-cells.md).

## What is wrong

`wait` takes a `Task[T]` and is given a `Task[String!]`, so its `T` is `String!`, a text
or an error:

```
error E
  bad

fun g(n: Int) -> String!
  return E.bad if n > 5
  String("a text that lives in the heap ", 5)

obj Box[T]
  v: T

fun wait[T](t: Task[T]) -> Box[T]
  Box(v: >t)

sub eat[T](x: T)
  <x
  print("eaten")

sub main()
  a = wait(g(1)&)
  b = a                            # a copy of what owns a text
  eat(a)
  eat(b)
```

The compiler took such a `T` for plain data, which copies. So it let the program use `a`
again after `eat(a)` had dropped it, though the text in it has one owner. The text is
freed twice: a debug build of 0.7.10 stops with "double free", and the sanitizer reports
a use of freed memory. **A `--release` build says nothing** and goes on with memory it has
freed.

The same happens where the function gives the value back as a `T?` or puts it in a
`List[T]`, where it takes its tasks in a list, `List[Task[T]]`, or from a closure,
`?fun(Int) -> Task[T]`, and in a method that a program adds to every task, `add Task[T: Copy]: Eat`, called on a task that can fail. Two
questions a generic function asks to be safe had the wrong answer:

- **`[T: Copy]` did not help.** `fun two[T: Copy](t: Task[T])` refuses a `Task[String]`,
  since a `String` can't be copied, but took a `Task[String!]` and copied the text.
- **`$plain(T)` was `true`** for a `String!`, so a function that copies only what it says
  is plain copied the text.

With a `*` handle, a debug build can end normally too; only the sanitizer saw that one.
A value nobody copied was sometimes not freed at all.

**An error that has fields is unsafe too, even where the task gives an `Int!`.** `wait`
can't see that the task failed. The wait drops the error's fields, as in
`E.bad(why: ...)`, and what `wait` gives back holds the error's name alone. Where the
caller then asks for the error, `x catch |e|`, and prints it, matches it, or drops it, or
passes it on with `x!`, the program reads its fields through a pointer that was never set.
0.7.10 crashes there. In a `--release` build anything may happen: one program took the
wrong arm of its `match`, with no message.

A task that gives plain data, and whose error has no fields, went right in every program
we ran. Where the signature says `Task[T!]`, or where no type parameter is involved,
`t = g(1)&` and `>t!`, both kinds are right.

0.7.11 refuses the call. A type parameter stands for a value, never for a value or an
error, as the [SPEC](../../SPEC.md#13-errors) says; the compiler did not hold a type it
found from an argument to that. The error for the program above:

```
argument 1 would make `T` of `wait` a `String!`; a type parameter stands for a value, never
for a value or an error: declare `Task[T!]` where `wait` declares `Task[T]`
```

**It refuses programs that ran right too:** a generic function that waits for a task which
gives an `Int!`, whose error has no fields, is refused as well.

## What to do

Upgrade to 0.7.11 and build again. In a program it rejects, write what follows below;
[MIGRATING-0.7](../MIGRATING-0.7.md#from-0710-to-0711) has the other forms.

If you can't upgrade yet, write the error in the signature, `Task[T!]` for `Task[T]`. `T`
is then the `String`, and the compiler checks it as it should. The body says what happens
on an error, with `>t!` or `>t catch`:

```
error E
  bad

fun g(n: Int) -> String!
  return E.bad if n > 5
  String("a text that lives in the heap ", 5)

obj Box[T]
  v: T

fun wait[T](t: Task[T!]) -> Box[T]!
  Box(v: >t!)

sub eat[T](x: T)
  <x
  print("eaten")

sub main()
  a = wait(g(1)&) catch return
  eat(<a)
  b = wait(g(9)&) catch return
  eat(<b)
```

It is right in every release from 0.3.0 through 0.7.10, run with the sanitizer, and with
`b = a` in it, each refuses it. A function written so no longer takes a task that can't
fail. Where one is used for both, write it twice. An `add Task[T]` can't be written with
`T!`: put what the method does in a function that takes a `Task[T!]`. In 0.1.0 through
0.2.9, write `fun(Int) -> T!` for `fun(Int) -> T`, which is right in each of the 17.

## How it was found, and what we did

A reviewer found it on 2026-12-24, in work for 0.7.12, by asking for each kind of type
whether the compiler and the code that runs agree on what owns memory. Of the kinds
tried, a `T!` was the only one on which they did not. The compiler now refuses what makes
a type parameter a `T!`, and a second check stops an instance that has one, however it
was made.

We generated 542 programs. 0.7.11 refuses the 306 that must be refused, of which 0.7.10
accepts 182, and it accepts the 218 safe ones, which run clean with the sanitizer. For the
other 18 the SPEC does not say which it must be. That is evidence, not proof.

## Which releases

Every release has it. Each one's compiler was built from its tag, and the programs run
with `rig run`, with the sanitizer, and with `--release`: all 34 on macOS (arm64), and 29 of
them on Linux (x86-64) too, where what is said here holds as well: 0.1.0 through 0.5.1,
0.7.0 through 0.7.4, 0.7.9, and 0.7.10. The published binaries were not run.

- **0.3.0 through 0.7.10,** 17 releases: the program above, the optional, the list, the
  list of tasks, the closure, `add Task[T: Copy]`, `[T: Copy]`, and `$plain` free memory
  twice in every one. With a function value in place of the task, or an associated type that
  a method gives as a `String!`, Zig stops the build.
- **An error's fields:** where the caller asks for the error with `x catch |e|`, 0.7.0
  through 0.7.10 crash, and 0.3.0 through 0.6.0 go on with a 0 or an empty text in the
  field's place. Passed on with `x!`, it crashes in every release where that was run: 0.3.0,
  0.4.0, 0.5.1, 0.6.0, 0.7.0, and 0.7.10 on macOS, and the 12 from 0.3.0 on that are named
  above on Linux.
- **0.1.0 through 0.2.9,** 17 releases: a function value whose call can fail and gives a
  `Vec[Int]`, taken as a `fun(Int) -> T` that gives a `T?`, frees memory twice in every one.
