# Welcome to Rig

Rig is a systems language for people who want Python's readability,
Zig's cost model, and Rust's memory safety in one place. There is no
garbage collector, and only the few types that own memory allocate it.
Blocks are indented, types are inferred, and most lines look like
pseudocode. The compiler checks
the program, then writes [Zig](https://ziglang.org), and Zig optimizes,
generates code, and links.

This guide is for programmers arriving from another language. It shows
Rig's central idea, tours the language, translates the forms you
already know, and lists the habits that will trip you up, with what the
compiler says when they do. The [journeys](README.md) teach the
language from the first line. [SYNTAX.md](../SYNTAX.md) shows how every
form is written, and [SPEC.md](../../SPEC.md) says what each one means.

Every `rig` example here is compiled and run by the test suite. A
program followed by an `output` block prints exactly that, with no
leaks; a program marked as rejected fails with the errors shown.

## Contents

- [The central idea](#the-central-idea)
- [A first program](#a-first-program)
- [Running a program](#running-a-program)
- [A tour](#a-tour)
- [From Rust and Zig](#from-rust-and-zig)
- [From C, Python, Ruby, JavaScript, and Go](#from-c-python-ruby-javascript-and-go)
- [Habits that trip people up](#habits-that-trip-people-up)
- [What the compiler guarantees](#what-the-compiler-guarantees)
- [What Rig does not have](#what-rig-does-not-have)
- [Where to go next](#where-to-go-next)

## The central idea

**Sigils are the language's mechanics; words are its libraries.** How
data is bound, taken, viewed, held, failed, and run at the same time is
written where it happens, as a one-character **sigil**, and a sigil
means the same thing wherever it appears:

| Mechanic | Sigils |
|---|---|
| Binding | `x = e` binds or assigns, `new x = e` shadows |
| Taking and copying | `<x` moves (alone on a line, drops), `+x` copies or makes another handle |
| Views | `?x` makes a read view, `!x` a write view; as types, `?T` and `!T` |
| Holding | `*x` shared (`*w` upgrades a weak handle), `^x` boxed, `~x` weak, `@` self |
| Failure and absence | `T?` may be absent, `T!` may fail; `e?` and `e!` pass them on |
| Concurrency | `f(x)&` sends work off, `>t` takes its result back |

[QUICK](../QUICK.md) fits them on a page, and
[the sigils journey](01-sigils.md) teaches them one at a time.

What a library chooses is a word: canceling a task, `<t.cancel()`, or
waiting for the first of several, `<ts.wait_first()`.

Next to Rust and Zig:

| Sigil | Meaning | Rust | Zig |
|---|---|---|---|
| `<x` | move `x` | `x` (implicit move) | copy, then stop using `x` |
| `?x` | read view of `x` | `&x` | `x` or `&x` |
| `!x` | write view of `x` | `&mut x` | `&x` |
| `+x` | clone: a new owner | `x.clone()`, `Rc::clone(&x)` | copy, or a manual refcount bump |
| `^x` | move into a box with one owner | `Box::new(x)` | `allocator.create(T)` |
| `*x` | move into a shared, counted handle | `Rc::new(x)` | a hand-written refcounted box |
| `e!` | propagate failure | `e?` | `try e` |
| `f(x)&` | run the call as a task | `tokio::spawn(f(x))` | `std.Thread.spawn(...)` |
| `>t` | wait for the task and take its result | `t.await` | `t.join()` |

Four points are the ones that surprise readers from other languages:

- **Names say what a value is; sigils say how you hold it.** Every named
  type is an owner (`List[T]`, `String`, `Cell[T]`, an object of yours),
  and a view is never a name: it is written `?T` or `!T`, or is a slice
  `[]T`, so the read view of text is `?String`. `^T` is a box, a `T`
  alone on the heap, like Rust's `Box<T>`; `*T` is a counted pointer,
  like Rust's `Rc<T>`.
- **Prefix or suffix.** A prefix sigil says how you hold a value, and a
  suffix `?` or `!` is control flow (`e?` passes `none` up, `e!` passes
  a failure up). Types follow suit: `T?` is an optional and `T!` a `T`
  that may fail. The by-position table of `?` and `!` is in
  [the sigils journey](01-sigils.md#-and--one-idea-each).
- **`!` is never "not".** Logical negation is `not`, so `!v.pop()` makes
  a write view of `v` and never negates (`if !done` is an error that says to
  use `not`; see [below](#habits-that-trip-people-up)). A move to
  nowhere is a drop: `<x` standing alone as a statement drops `x` now,
  and `-n` is only ever arithmetic negation.
- **A sigil on a place makes a view.** `?` or `!` on a variable, a
  field, or an element makes a read view or a write view, and until its
  last use the place is read-only (unusable, for a write view of an
  ordinary value). Rust calls all of this a "borrow"; Rig gives each part
  its own word, named from the sigil's side ([CORE](../CORE.md)).
- **Use a value without a mark. Write `?` to keep a read view. Once
  established, a read view flows naturally through subsequent reads.**
  `print(p.name)` only uses `p`; `k = ?p.name` keeps a view of an owner
  `p`; and with `p: ?Person`, or after `for p in ?people`, `k = p.name`
  keeps one with no other `?`. A kept read view has one `?` between it
  and its owner. Plain data is copied, and no view outlives what it
  views.

A reader sees every move, clone, write, and failure path on the line
where it happens; reading is unmarked, and, as in Rust, a value is
dropped where its scope ends unless `<x` drops it sooner. The compiler
checks each one: no use after move, no double free, no dangling view,
no leak. The one leak it does not prevent is a cycle of strong handles,
as in Rust and Swift; a weak handle breaks it.

## A first program

```rig
fun label(n: Int) -> ?String
  match n % 15
    0 => "fizzbuzz"
    3, 6, 9, 12 => "fizz"
    5, 10 => "buzz"
    _ => "-"

sub main()
  for n in 1..7
    print(n, label(n))
```

```output
1 -
2 -
3 fizz
4 -
5 buzz
6 fizz
```

`fun` declares a function that returns a value, and `sub` one that
returns nothing. The last expression of a `fun` is its value. `1..7`
counts from 1 up to, not including, 7. `print` takes any number of
values and separates them with spaces. Objects, moves, optionals,
errors, and closures are taught in [docs/learn/](README.md).

## Running a program

```bash
bin/rig run hello.rig                  # check, build, and run (debug, leak-checked)
bin/rig run hello.rig -- a b           # the same, passing the program `a` and `b`
bin/rig run --release hello.rig        # the same, optimized (safe)
bin/rig build -o hello hello.rig       # a native executable
bin/rig build --release hello.rig      # the same, optimized (safe)
bin/rig build --release --pgo -o app app.rig -- ./train.sh   # optimized by a profile
bin/rig test hello.rig                 # run the file's own `test` blocks
bin/rig test --seeds=20 hello.rig      # the same, under 20 schedules
bin/rig check hello.rig                # check only
bin/rig emit hello.rig                 # print the Zig it generates
bin/rig clean                          # remove the cache of built programs
bin/rig lsp                            # the language server (editors/README.md)
```

The [README](../../README.md#install) says how to build `bin/rig`.

A debug build reports any allocation still live when `main` returns,
and exits 1; set `RIG_LEAK_TRACE=1` when building to see where each
was allocated. `rig run`, `build`, and `test` keep built programs in a
cache under `~/.cache/rig`, which they trim themselves. `rig --help`
lists every command, option, and environment variable, the cache's
included.

`--pgo` builds the program with LLVM's counters, runs the workload
after `--` (a command that runs the built `app`), and builds it again
by the profile it gathered; `--bolt` lays a build out by one instead.
On Trig, PGO is 10% faster on projects it was not trained on, and
`rig --help` has both flags' requirements.

## A tour

The rest of the language, briefly, before the translations. The
journeys teach each part at length.

### Ownership without a garbage collector

Rig's ownership model is Rust's with two differences: every transfer
is written, and there is no lifetime syntax, since the checker follows
where each view came from. The whole model fits on one page,
[CORE](../CORE.md).

```rig
obj File
  name: ?String
  lines: Int

  sub write(!@, n: Int)
    @lines += n

  drop(!@)
    print("closing", @name, "after", @lines, "lines")

fun size(f: ?File) -> Int
  f.lines

sub archive(f: File)
  print("archiving", f.name)

sub main()
  log = File(name: "log.txt", lines: 0)
  !log.write(3)
  print(size(?log))
  archive(<log)
  cfg = *File(name: "cfg.toml", lines: 2)
  cfg2 = +cfg
  <cfg
  print("still open:", cfg2.name)
```

```output
3
archiving log.txt
closing log.txt after 3 lines
still open: cfg.toml
closing cfg.toml after 2 lines
```

- **Views.** `!log.write(3)` makes a write view of `log`, and `size(?log)`
  a read view. The sigil at the call shows what the call may do to
  your value. Views are checked, never counted, so they cost nothing at
  run time. A place has many read views or one write view at a time,
  never both, and a write view of an ordinary value leaves it unusable.
- **Moving.** `<log` moves the file into `archive`, which owns it and
  closes it on return; a later use of `log` is a compile error.
- **Sharing.** `*File(...)` puts a file behind a counted handle, `+cfg`
  makes a second owner, and `<cfg` alone on its line drops the first
  one now. The file closes when `cfg2`, its last owner, goes out of
  scope.

An object is a value: it lives where it is declared, and `^` puts it on
the heap or `*` shares it only when a sigil says so. There are no
finalizers. A cycle of strong handles leaks, and a debug build reports
the leak; a weak handle, `~x`, breaks the cycle.

### Errors and optionals

A `T?` may be `none` and a `T!` may fail. Every call to either says
what happens: `e?` and `e!` pass the absence or failure up, `??` and
`catch` handle it.

```rig
error Stack
  empty

fun peek(v: ?List[Int]) -> Int?
  return none if v.len == 0
  v[v.len - 1]

fun pop(v: !List[Int]) -> Int!
  return Stack.empty if v.len == 0
  !v.pop() ?? 0

fun next(v: ?List[Int]) -> Int?
  peek(?v)? + 1

fun drain(v: !List[Int]) -> Int!
  pop(!v)! + pop(!v)!

sub main()
  v: List[Int] = List()
  !v.push(1)
  !v.push(2)
  print(next(?v))
  print(drain(!v) catch -1)
  print(next(?v), drain(!v) catch -1)
```

```output
3
3
none -1
```

`peek` makes a read view of `v` and gives an `Int?`; `next` passes its `none`
up with `?`. `pop` makes a write view of `v` and gives an `Int!`; `drain`
passes a failure up with `!`, which `catch` turns into `-1`. There are
no exceptions and no hidden control flow.

A function may name the set it fails with, `-> T!E`, and a member may
carry fields, as an enum's variant does:

```rig
error Parse
  empty
  bad(at: Int)

fun digit(s: ?String) -> Int!Parse
  return Parse.empty if s.len == 0
  return Parse.bad(at: 0) if s[0] < '0' or s[0] > '9'
  Int(s[0] - '0')

sub main()
  for s in ["7", "", "x"]
    n = digit(s) catch |e|
      print(e)
      match e
        .empty => -1
        .bad(at) => -10 - at
    print(n)
```

```output
7
Parse.empty
-1
Parse.bad(at: 0)
-10
```

`catch |e|` gives `e` the callee's set, so the `match` names every
member and needs no `_`. A failure moves its error up through `!` to
the `catch` that owns it, and a task, `par`, or an actor hands the
fields to whoever waits. `T!` alone may fail with any error,
`error L = A | B` joins sets, and a function may take its set as a
parameter, `fun total[E](f: ?fun() -> Int!E) -> Int!E`, to fail with
whatever its callback fails with.

An optional costs nothing where its value has room for `none`: a view
or handle uses address 0, an object holding a String, List, box, `Bool`,
or enum uses a value of that field no real one holds, and an object
that is an id names its own, `none id == 0`, so a `Node?` is a
`Node` or id 0. Any other `T?` is a `T` beside a flag.

### Concurrency

Concurrency is the last row of the sigil table, built on the same rules
as the rest. [SPEC §18](../../SPEC.md#18-tasks) has every rule,
[the concurrency journey](04-concurrency.md) teaches it, and
[the launch post](../launch/post.md) tells the story.

A task keeps the views of its arguments until `>t` takes its result,
and it never outlives the scope that owns it: dropping a task that was
not waited for cancels it, if it can fail, and waits for it. There are
no detached tasks and no `'static` bounds. A task's failure arrives
through `>t`, as any failure does: `>t!` passes it on, and `catch`
handles it. For a task that can fail, a cancel (`<t.cancel()`) or a
deadline (`time.within(d, f)`) arrives as an error at its next waiting
point, with no token to pass down. Ctrl-C cancels a `main` that can
fail in the same way: its `defer`s and drops run, the tasks it owns
are canceled, and the program ends with status 130.

The compiler knows, for every type, whether a value may be sent to another
core or be read from two at once, and decides where each task may run.
A task handed a `*T` handle, whose count is not atomic, runs on the
thread of the task that makes it, so a GUI program's shared state can
use `&` too. A function value, `fun(Int) -> Int`, is a named
function's address and holds nothing, so it goes to a task on any core.
A value that never changes again, `*Frozen(x)`, sits behind a handle
counted atomically, and any number of tasks read it with no copy.
Generic code states the same facts as bounds, `[T: Sends]` to go to
another task and `[T: Syncs]` to be read by several at once, and an API
object (below) names them in its braces, `^{Job + Sends}`.
`Tasks[T]` holds a set of tasks, `*Chan[T](n)` is a
bounded channel, `task.select` commits exactly one of its arms, and
`par.map` and `par.each` spread a loop over the cores.

State that many tasks change lives in an actor, `*Actor(x)`, which
runs its methods one at a time, each to its end. A call that finds the
actor idle takes it in one atomic step and runs the method on the
caller's own stack, so an uncontended actor costs about what a lock
does. Rig has no `Mutex` type. A one-word `*Cell`, such as a counter,
becomes atomic instructions.

**A deadlock is reported, not suffered.** An actor runs one method at a
time, so a call that comes back to it can never be answered:

```rig
obj Ledger
  n: Int

  sub post(!@, bank: *Actor[Bank])
    @n += bank.balance()

obj Bank
  cash: Int

  fun balance(?@) -> Int
    @cash

  sub pay(!@, me: *Actor[Bank], ledger: *Actor[Ledger])
    !ledger.post(+me)

sub main()
  bank = *Actor(Bank(cash: 100))
  ledger = *Actor(Ledger(n: 0))
  !bank.pay(+bank, +ledger)
```

Every wait records what it waits on, and the wait that closes a cycle
panics with the calls, so the program does not hang:

```text
panic: deadlock: these calls wait on each other, and none can go on: Bank.pay -> Ledger.post -> Bank.balance
```

**A panic stops at a boundary.** `task.isolate(f)` runs `f`, and a panic
in it, or in any task it started, fails the call with
`task.Error.panicked` while the program goes on. A panic in an actor's
method ends that actor; `*Actor.supervised(make)` starts a fresh value
instead.

**A small server.** `std.http` serves HTTP/1.1. Each connection is a
task, and each request runs isolated:

```rig
use std.http
use std.net

fun pick(xs: ?List[Int], i: Int) -> Int
  xs[i]

sub main()!
  hits = *Cell(0)
  l = net.listen("127.0.0.1:8080")!
  http.serve(<l, |+hits, req|
    match req.path
      "/hit" => http.text(String("hits ", !hits.add(1)))
      "/boom" => http.text(String(pick(List([1, 2, 3]), 7)))
      _ => http.not_found()
  )!
```

The compiler checks that what the closure captures is safe to share
across connections. `/boom` indexes past the end of a list, so it
panics, the request answers 500, and the server goes on. The same
server in Go and in Rust with Tokio and hyper, with what each needs, is
in [launch/examples/](../launch/examples/README.md).

**Tests that fail the same way twice.** `rig test` runs concurrent code
on one thread, with a virtual clock and a seed that picks which task
runs next. Sleeps take no time, the same seed gives the same
interleaving, `--seeds=20` runs the tests under twenty schedules, and a
failing run prints the seed that replays it
([the testing journey](09-tests.md)).

### APIs and the rest

An **API** is a named set of methods a type provides: `api Shape`
declares them, `obj Square: Shape` says that `Square` provides it, and
`add Int: Shape` gives one to a type declared elsewhere. A bound,
`[T: Shape]`, checks a generic body against the API, and each call
through it is direct, at no cost. Braces hide the type: an **API
object**, `?{Shape}`, `!{Shape}`, `^{Shape}`, `*{Shape}`, or
`~{Shape}`, holds a value of any type that provides `Shape`, viewed,
boxed, or counted as the sigil says, and calls its methods through a
table. It carries every view the value had.

```rig
api Shape
  fun area(?@) -> Float

  fun describe(?@) -> String
    String("area ", @area())

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

obj Circle: Shape
  r: Float

  fun area(?@) -> Float
    3.0 * @r * @r

fun largest[T: Shape](xs: ?List[T]) -> Float
  best = 0.0
  for x in xs
    best = x.area() if x.area() > best else best
  best

sub main()
  squares = List([Square(side: 1.0), Square(side: 3.0)])
  print(largest(squares))
  shapes: List[^{Shape}] = List()
  !shapes.push(^Square(side: 2.0))
  !shapes.push(^Circle(r: 1.0))
  for s in shapes
    print(s.describe())
```

```output
9.0
area 4.0
area 3.0
```

`describe` is a default, which each type may override. Every generic
names in its bounds what its body does with a `T`, and the compiler
says which to write. The built-in APIs (`Eq`, `Hash`, `Ord`, `Copy`,
`Print`, `Sends`, `Syncs`, and more) bound it too, `fun max[T: Ord](a:
T, b: T) -> T`, and a type names those it gives a meaning of its own,
`obj Version: Ord`
([design/apis.md](../design/apis.md)). A method's view result
may name the field it views, `fun digits(!@) -> ?String from @text`, so
the caller may use self's other fields while the view lives. After a
name, `[]` is compile time and `()` is run time, so a function with
only brackets runs in the checker: `fun cap[n: Int] -> Int` makes
`cap[8]` a constant, in an expression, a module constant, or a type
(`[cap[4]]U8`), and a failure in it is a Rig error at the call.
A closure's capture list says how it holds each outer value,
`|+total, ~clicks| ...`, or one field of it, `|?@template, k| ...`.
A `Table[T, n]` holds `n` slots, and a `Slot[n]` from it indexes any
table of that `n` with no bounds test. Rig also has enums with payloads
and exhaustive `match`, modules of one file or a directory, SIMD
vectors (`Simd[U8, 16]`), C functions through `extern` and `raw`,
`test` blocks, and a language server, `rig lsp`
([editors/](../../editors/README.md)). The
[standard library](../STD.md) is imported with `use std.NAME`.

## From Rust and Zig

Rig's ownership model is Rust's, with two differences you notice at
once: every transfer is written (write `<x` when `x` stays in scope
after the move; where `x`'s scope ends with the move, the move is
plain: `return x`, `break x` of a name the loop declares, or `x` as the
last value of the function or block that declares it), and there is no
lifetime syntax (the
checker follows where each view came from instead). Its cost model is
Zig's: the emitted program is plain Zig, with no runtime beyond a small
support file.

| Idea | Rust | Zig | Rig |
|---|---|---|---|
| binding | `let x = 1;` | `const x = 1;` | `x = 1` |
| reassignment | `let mut x = 1;` then `x = 2;` | `var x: i64 = 1;` then `x = 2;` | `x = 1`, then `x = 2` |
| typed binding | `let x: u8 = 1;` | `const x: u8 = 1;` | `x: U8 = 1` |
| shadowing | `let x = x + 1;` | not allowed | `new x = x + 1` |
| function | `fn f(a: i64) -> i64 { a }` | `fn f(a: i64) i64 { return a; }` | `fun f(a: Int) -> Int` / `  a` |
| no result | `fn f() {}` | `fn f() void {}` | `sub f()` |
| fallible, no result | `fn f() -> Result<(), E>` | `fn f() !void` | `sub f()!` |
| result views one argument | `fn f<'a>(a: &'a T, b: &T) -> &'a T` | (no check) | `fun f(a: ?T, b: ?T) -> ?T from a` |
| result views one field of self | `fn digits(&mut self) -> &str`, tied to all of self | (no check) | `fun digits(!@) -> ?String from @text` |
| call | `f(a)` | `f(a)` | `f(a)` |
| object literal | `P { x: 1 }` | `P{ .x = 1 }` | `P(x: 1)` |
| method self | `&self`, `&mut self`, `self` | `self: *const P`, `self: *P`, `self: P` | `?@`, `!@`, `<@` |
| mutating call | `v.push(x)` | `try v.append(gpa, x)` | `!v.push(x)` |
| enum variant | `Shape::Circle { r: 2 }` | `.{ .circle = .{ .r = 2 } }` | `.circle(r: 2)`, or `.circle(2)` for one field |
| match | `match x { A => .., _ => .. }` | `switch (x) { .a => .., else => .. }` | `match x` / `.a => ..` / `_ => ..` |
| optional | `Option<T>`, `None` | `?T`, `null` | `T?`, `none` |
| unwrap or | `x.unwrap_or(0)` | `x orelse 0` | `x ?? 0` |
| unwrap or leave | `let Some(v) = x else { return }` | `x orelse return` | `v = x ?? return` |
| if let | `if let Some(v) = x` | `if (x) \|v\|` | `if x as v` |
| if let, a variant | `if let Circle(r) = s` | `switch (s) { .circle => \|c\| .., else => {} }` | `if s matches .circle(r)` |
| fallible | `Result<T, E>` | `E!T` | `T!E`, or `T!` for any error |
| an error with data | `enum E { Bad { at: usize } }` | (an error holds no data) | `error E` / `  bad(at: Int)` |
| match the error | `Err(E::Bad { at }) =>` | `error.Bad =>` | `catch \|e\|` / `.bad(at) =>` |
| propagate | `f()?` | `try f()` | `f()!` |
| handle | `f().unwrap_or(0)` | `f() catch 0` | `f() catch 0` |
| view | `&x`, `&mut x` | `&x` | `?x`, `!x` |
| slice | `&v[a..b]`, `&mut v[a..]` | `v[a..b]`, `v[a..]` | `?v[a..b]`, `!v[a..]` |
| reference count | `Rc::new(x)`, `Rc::clone(&r)` | by hand | `*x`, `+r` |
| weak | `Rc::downgrade(&r)`, `w.upgrade()` | by hand | `~r`, `*w` |
| shared across threads, never changed | `Arc::new(x)` | by hand | `*Frozen(x)` |
| interior mutability | `Rc<RefCell<T>>` | by hand | `*Cell[T]` |
| heap box | `Box<T>` | `allocator.create(T)` | `^T` |
| growable array | `Vec<T>` | `std.ArrayList(T)` | `List[T]` |
| an index always in range | a newtype index, still tested | by hand | `Table[T, n]`, `Slot[n]` |
| closure | `move \|a\| a + n` | a struct with a method | `\|+n, a\| a + n` |
| capture one field | `\|\| self.a.len()` | a struct with a method | `\|?@a\| @a.len` |
| closure argument | `f: &dyn Fn(i64) -> i64` | a context pointer and a function | `f: ?fun(Int) -> Int` |
| drop early | `drop(x)` | `x.deinit()` | `<x` alone on a line |
| destructor | `impl Drop` | `deinit` + `defer` | `drop(!@)` |
| cleanup | a scope guard | `defer`, `errdefer` | `defer`, `errdefer` |
| unsafe | `unsafe { }` | (everything) | a `raw` block |
| logic | `&&`, `\|\|`, `!` | `and`, `or`, `!` | `and`, `or`, `not` |
| ternary | `if c { a } else { b }` | `if (c) a else b` | `a if c else b` |

**No implicit shadowing.** A name is never shadowed silently: a local
may not reuse the name of another local, a parameter, or a module-level
declaration, a closure parameter may not reuse a local's name, and a
generic parameter may not reuse a module-level name. Zig has the same
rule; where Rust writes `let x = x + 1`, Rig shadows on purpose with
`new x = x + 1` ([SPEC §4](../../SPEC.md#4-bindings-and-assignment)).

```rig reject
T = 3

obj W[T]
  v: T
```

```error
generic parameter `T` has the same name as the module-level declaration `T`; use a different name
```

### Generics

| | Rust | Zig | Rig |
|---|---|---|---|
| generic function | `fn max<T: PartialOrd>(a: T, b: T) -> T` | `fn max(comptime T: type, a: T, b: T) T` | `fun max[T: Ord](a: T, b: T) -> T` |
| explicit type argument | `max::<f64>(1.0, 2.0)` | `max(f64, 1, 2)` | `max[Float](1, 2)` |
| what `T` may do | what its bounds say | what each instance compiles | what its bounds say (`[T: Ord]`); with none, only move it |
| an interface | `trait Shape { fn area(&self) -> f64; }` | a set of methods each instance must have | `api Shape` / `  fun area(?@) -> Float` |
| providing it | `impl Shape for Square` | (by name) | `obj Square: Shape`, or `add Int: Shape` for a type declared elsewhere |
| a bound by it | `fn total<T: Shape>(xs: &[T])` | `anytype` | `fun total[T: Shape](xs: ?List[T])` |
| a value of hidden type | `&dyn Shape`, `&mut dyn Shape` | a pointer and a table by hand | `?{Shape}`, `!{Shape}` |
| owned, counted, weak | `Box<dyn Shape>`, `Rc<dyn Shape>`, `Weak<dyn Shape>` | by hand | `^{Shape}`, `*{Shape}`, `~{Shape}` |
| may cross threads | `T: Send`, `T: Sync`, `Box<dyn Job + Send>` | by hand | `[T: Sends]`, `[T: Syncs]`, `^{Job + Sends}` |
| generic type | `obj Wrap<T> { v: T }` | `fn Wrap(comptime T: type) type` | `obj Wrap[T]` |
| type arguments | `Vec::<i64>::new()` | `std.ArrayList(i64)` | `List[Int]()` |
| generic method | `fn map<U>(&self, f: fn(T) -> U) -> Wrap<U>` | `fn map(self: Self, comptime U: type, f: *const fn (T) U) Wrap(U)` | `fun map[U](?@, f: fun(T) -> U) -> Wrap[U]` |
| a set as a parameter | `fn total<E>(f: &dyn Fn() -> Result<i64, E>) -> Result<i64, E>` | an inferred error set, `fn total(f: anytype) !i64` | `fun total[E](f: ?fun() -> Int!E) -> Int!E` |
| compile-time value | `fn f<const N: usize>(x: i64)` | `fn f(comptime n: usize, x: i64)` | `fun f[n: Int](x: Int)` |
| its call | `f::<3>(x)` | `f(3, x)` | `f[3](x)` |
| an array of it | `fn sum<const N: usize>(xs: [i64; N])` | `fn sum(comptime n: usize, xs: [n]i64)` | `fun sum[n: Int](xs: [n]Int)` |
| its length inferred | `sum([1, 2, 3])` | `sum(3, .{ 1, 2, 3 })` | `sum([1, 2, 3])` |
| a type with a value | `obj Ring<T, const N: usize>` | `fn Ring(comptime T: type, comptime n: usize) type` | `obj Ring[T, n: Int]` |
| its instance | `Ring<i64, 4>` | `Ring(i64, 4)` | `Ring[Int, 4]` |
| a filled array | `[0; N]` | `@as([n]i64, @splat(0))` | `[n of 0]` |
| compile-time function | `const fn cap(n: usize) -> usize` | `fn cap(comptime n: i64) i64` | `fun cap[n: Int] -> Int` |
| its call | `cap(8)` in a `const` | `comptime cap(8)` | `cap[8]`, anywhere a constant goes |

After a name, square brackets give compile-time arguments, types and
values alike, and parentheses give run-time ones. Indexing is the one
familiar exception. Zig
passes types and compile-time values the same way, as `comptime`
parameters, and Rig puts them all in brackets, so a call shows which
arguments shape the code. Brackets also keep type arguments apart from
construction: `Wrap(v: 3)` builds a `Wrap`, and `Wrap[Int](v: 3)`
cannot be misread as a call. Go (`Max[float64](1, 2)`), Mojo, and
Python's type hints (`list[int]`) write them the same way.

A generic body is checked once, against its type parameters' bounds,
`[T: Ord]`, and each instance must provide them
([SPEC, Bounds](../../SPEC.md#bounds)). A body that does with a `T`
what no bound names is an error at the parameter, with the bounds to
write, like a Rust bound but written for you
([SPEC §3](../../SPEC.md#generic-bodies)).

An `api` is close to a Rust trait: required methods have no body,
defaults have one, and a type names the APIs it provides on its
header. A call
through a bound is direct, as a Rust generic's is. Braces make a value
of hidden type, Rust's `dyn`, and the sigil before them says how it is
held, as for any value: here a write view, then boxes in a List, and
one box given to a task, which its braces allow:

```rig
api Job: Sends
  fun run(?@) -> Int

  sub retry(!@)
    print("again")

obj Sum: Job
  xs: List[Int]

  fun run(?@) -> Int
    t = 0
    for x in @xs
      t += x
    t

obj Fixed: Job
  n: Int

  fun run(?@) -> Int
    @n

  sub retry(!@)
    @n += 1

fun work(j: ^{Job}) -> Int
  j.run()

sub main()
  f = Fixed(n: 1)
  r: !{Job} = !f
  !r.retry()
  print(f.n)
  jobs: List[^{Job}] = List()
  !jobs.push(^Sum(xs: List([1, 2, 3])))
  !jobs.push(^<f)
  for j in jobs
    print(j.run())
  s = ^Sum(xs: List([4, 5]))
  t = work(<s)&
  print(>t)
```

```output
2
6
2
9
```

`api Job: Sends` makes every `Job` object one that may go to another
task, and the compiler checks it where each value's type is hidden. A
`?{Shape}` keeps every view its value had, as any view does, so no
lifetime is written ([CORE §4](../CORE.md)).

### What a program becomes

`rig emit file.rig` prints the Zig a program becomes, the same Zig
for a debug build and `--release`: a build mode changes only how Zig
compiles it, and the runtime reads the mode to choose its allocator and
whether it checks for leaks. The main correspondences:

| Rig | Zig |
|---|---|
| `Int`, `U8`, `Float`, `?String`, `Static` | `i64`, `u8`, `f64`, `[]const u8` |
| `String` | `rig.String`, a growable byte buffer the runtime frees |
| `obj`, plain `enum`, payload `enum` | `struct`, `enum`, `union(enum)` |
| `U8(x)`, `Int(e)` of a plain enum | `@as(u8, @intCast(x))`, `@as(i64, @intCast(@backingInt(e)))` |
| `a +% b`, `U8.max` | `a +% b`, the constant `std.math.maxInt(u8)` |
| `error E` | an error set, each member named with its set (`error.@"E.name"`), so two sets' members never coincide |
| `obj Wrap[T]` | `fn Wrap(comptime T: type) type` |
| `fun max[T: Ord](a: T, b: T) -> T`, `max(3, 7)` | `fn max(comptime T: type, a: T, b: T) T`, `max(i64, 3, 7)` |
| `fun f[n: Int](x: Int)`, `f[3](x)` | `fn f(comptime n: i64, x: i64) i64`, `f(3, x)` |
| `fun cap[n: Int] -> Int`, `cap[8]` | no function: the value the checker computed, as a literal, or a hidden constant for an array |
| `[n of x]` | `@as([n]T, @splat(x))` |
| `T?`, `none`, `a ?? b` | `?T`, `null`, `a orelse b` |
| `[T: Shape]`, a bound by an API of the program's own | a hidden compile-time parameter, the witness `W_T_Shape`: a struct whose functions are the type's methods (`__rig_impl_Shape_Square`), so each call is direct |
| `?{Shape}`, `^{Shape}`, `*{Shape}` | `rig.ApiView`, `rig.ApiBox`, `rig.ApiShared`: the value's address and a pointer to its type's table, `__rig_table_Shape_of(Square, ...)`, one per API, type, and holding |
| `T!`, `T!E`, `f()!`, `catch` | `anyerror!T`, `E!T`, `try f()`, `catch`; every fallible function also takes a hidden `rig.ErrSlot`, which carries an error's fields |
| a `?T` parameter | a copy of a scalar or view (a number, `Bool`, `?String`, a slice, a plain enum); `*const T` for an object, an array, or a generic instance |
| `!T` | `*T` |
| `[]T`, `![]T` | `[]const T`, `[]T` |
| `*T`, `~T` | a runtime `Shared(T)` pointer, a weak handle |
| `List[T]`, `Cell[T]`, `^T`, `Signal[T]`, `Table[T, n]` | runtime generic types |
| `*Frozen[T]` | a `rig.Frozen(T)` pointer, counted atomically |
| `Slot[n]` | `rig.SlotOf(n)`, the smallest of `u8`, `u16`, `u32`, and `u64` that holds `n - 1` |
| an owning local | a `defer` that releases it, guarded by a flag if it may move first |
| a stack closure | a local struct holding its captures, with an `__rig_invoke` method |
| `?fun(A) -> R` | `rig.FnRef`: a context pointer and a call function |
| an owned closure | a counted, type-erased closure |
| `defer`, `errdefer` | `defer`, `errdefer` |
| `sub main()` | `pub fn main(__rig_init: std.process.Init.Minimal) void`, which reports a failure it propagates as `error: E.name`, with the error's fields and, in Debug, its trace, and exits 1 (130 when Ctrl-C cancels a `main` that can fail); in Debug it checks for leaks on exit |

The runtime, `src/runtime.zig`, is written next to every emitted
program; [INTERNALS](../internals/INTERNALS.md) describes it.

## From C, Python, Ruby, JavaScript, and Go

| Idea | C | Python / Ruby | JavaScript / Go | Rig |
|---|---|---|---|---|
| block | `{ }` | indentation / `end` | `{ }` | indentation |
| comment | `//`, `/* */` | `#` | `//` | `#` |
| statement end | `;` | end of line | `;` (optional) / end of line | end of line |
| function | `int f(int a)` | `def f(a):` / `def f(a)` | `function f(a)` / `func f(a int) int` | `fun f(a: Int) -> Int` |
| no result | `void f()` | `def f():` | `func f()` | `sub f()` |
| else if | `else if` | `elif` / `elsif` | `else if` | `else if` |
| absent value | `NULL` | `None` / `nil` | `null` / `nil` | `none`, in a `T?` |
| booleans | `1`, `0` | `True` / `true` | `true` | `true`, `false` |
| logic | `&&`, `\|\|`, `!` | `and`, `or`, `not` | `&&`, `\|\|`, `!` | `and`, `or`, `not` |
| increment | `i++` | `i += 1` | `i++` | `i += 1` |
| counting loop | `for (i = 0; i < n; i++)` | `for i in range(n)` / `n.times` | `for i := 0; i < n; i++` | `for i in 0..n` |
| index and element | by hand | `for i, x in enumerate(xs)` | `for i, x := range xs` | `for i, x in xs` |
| loop forever | `while (1)` | `while True:` / `loop do` | `while (true)` / `for {}` | `loop`, left by `break` (`r = loop` ... `break v` gives a value) |
| first match | a loop | `next(x for x in xs if f(x))` / `xs.find` | `xs.find(f)` / a loop | `xs.find(f) ?? d`, `xs.index_of(x)` |
| list comprehension | a loop | `[x * 2 for x in xs]` / `xs.map` | `xs.map(f)` / a loop | `xs.map(\|x\| x * 2).collect()` |
| lambda | a function pointer | `lambda x: x * 2` / `->(x) { x * 2 }` | `x => x * 2` / `func(x int) int` | `\|x\| x * 2` |
| class | `struct` + functions | `class` | `class` / `struct` + methods | `obj` with methods |
| `this` / `@` | a pointer argument | `@` (implicit in Ruby) | `this` / a method's own parameter | `@`, always written |
| switch | `switch` | `match` / `case` | `switch` | `match` |
| a name as a value | an `enum` | a string / `:width` | a string constant | `:width`, a `Symbol` ([SPEC](../../SPEC.md#symbols)); `f(width: 3)` names an argument |
| do nothing | `;` | `pass` / `nil` | `{}` | `pass` |
| exceptions | error codes | `raise` / `try` | `throw` / `error` returns | `T!`, `f()!`, `catch` |
| several results | out-parameters | `return q, r`, a tuple | an array / `return q, r` | `-> (Int, Int)`, `return q, r`, `q, r = f()` |
| string formatting | `printf` | f-strings / `#{}` | template strings / `Sprintf` | templates, `` `{a} and {b}` ``; `print(a, b)` |
| memory | `malloc`, `free` | a garbage collector | a garbage collector | owners, released where their scope ends |

A Rig program frees what it allocates at a point you can see: when its
owner's scope ends, or where a statement `<x` drops it. There is no collector, and
a Debug build reports any allocation still live when `main` returns.

### Go's multiple results and Python's tuples

A function gives several results as Go's does: `-> (Int, Int)`, given by
`return q, r`, and bound by name where they arrive, `q, r = divmod(a,
b)`, each name declared or assigned as `x = e` would. `_` discards
one. Unlike Python's tuple, the group is never a value: it is not
stored, passed, or printed whole, and `(a, b)` builds nothing. A group
that lives on is an object, which names its parts. Go's `(T, error)` is
Rig's `T!`, and its `(T, bool)` is `T?`.

```rig
fun divmod(a: Int, b: Int) -> (Int, Int)
  return a / b, a % b

obj Span
  start: Int
  end: Int

sub main()
  q, r = divmod(17, 5)
  s = Span(start: q, end: q + r)
  print(q, r, s.end)
```

```output
3 2 5
```

## Habits that trip people up

Each habit below is a compile error, and the error names the Rig
spelling.

**Tuples and parallel assignment.** `(a, b)` is no value, and `a, b =
b, a` assigns nothing in parallel: exchange two places with `swap`.

```rig reject
fun divmod(a: Int, b: Int) -> (Int, Int)
  (a / b, a % b)
```

```error
Rig has no tuple values: give several results with `return a / b, a % b`
```

```rig reject
sub main()
  a = 1
  b = 2
  a, b = b, a
  print(a, b)
```

```error
Rig has no parallel assignment: write `swap(!a, !b)` to exchange two places
```

**Another language's keywords.** Rig has `fun`, `sub`, `obj`,
`else if`, and `match`, and no semicolons:

```rig reject
def main
  print(1)
```

```error
Rig has no `def`; declare a function with `fun` (it returns a value) or `sub`
```

```rig reject
sub main()
  x = 1
  if x > 1
    print(1)
  elif x > 0
    print(2)
```

```error
Rig has no `elif`; write `else if`
```

```rig reject
sub main()
  let x = 1;
  print(x)
```

```error
Rig has no `let`; bind a name with `x = 5`
```

A block's header takes no `:`, a comment starts with `#`, and `i++`
is `i += 1`:

```rig reject
sub main()
  i = 0
  if i > 0:
    print(i)
```

```error
unexpected `:`; a block's header ends without one: remove the `:`, and indent the block below
```

```rig reject
sub main()
  i = 0 // start
  print(i)
```

```error
comments start with `#`; Rig has no `//` or `/* */` comments
```

```rig reject
sub main()
  i = 0
  i++
  print(i)
```

```error
Rig has no `++`; write `x += 1`
```

**Other languages' names.** The absent value is `none`, booleans are
lowercase, self is `@` and always written, and a line is
printed with `print`:

```rig reject
obj Counter
  n: Int

  fun get(?@) -> Int
    this.n

  fun twice(?@) -> Int
    n * 2

sub main()
  x: Int? = null
  ok = True
  println(Counter(n: 1).get())
```

```error
use of unbound name `this`; a method's self is `@`
use of unbound name `n`; did you mean `@n`?
use of unbound name `null`; Rig's absent value is `none`
use of unbound name `True`; Rig writes `true`
use of unbound name `println`; Rig prints a line with `print(...)`
```

A misspelled name, type, field, or method is answered with the nearest
one in scope: ``use of unbound name `totla`; did you mean `total`?``.

**Calls without parentheses.** Every call has them, as in Rust and Zig:

```rig reject
sub main()
  x = 1
  print x
```

```error
unexpected name `x`; `print` is called with parentheses: `print(...)`
```

**`!` is not "not".** Prefix `!` makes a write view; negation is `not`.
Where it would start a condition, or an operand of `and`, `or`, or
`not`, the habit is an error:

```rig reject
sub main()
  done = false
  while !done
    done = true
```

```error
`!` makes a write view; use `not` for negation (a `Bool` gets a write view only where a `!Bool` is expected: `f(!flag)`)
```

**`&&` and `||`.** They are `and` and `or`; for an optional's fallback,
`??`:

```rig reject
sub main()
  a = true
  print(a || false)
```

```error
`||` is not a Rig operator; use `or`, or `??` for an optional's fallback
```

**Mutation without `!`.** A call that writes a value shows it, even on
a value you own (Rust writes `v.push(x)`):

```rig reject
obj Counter
  n: Int

  sub bump(!@)
    @n += 1

sub main()
  c = Counter(n: 0)
  c.bump()
```

```error
method `bump` needs a write view of `self`
```

[Writing is marked](01-sigils.md#writing-is-marked) teaches the rule.

**Moves without `<`.** A bare name moves an owning value only where its
scope ends with the move (`return x`, `break x` of a name the loop
declares, or `x` as the last value of the function or block that
declares it); anywhere else the error names the fix:

```rig reject
obj Res
  n: Int

  drop(!@)
    print("released", @n)

sub eat(r: Res)
  print(r.n)

sub main()
  r = Res(n: 1)
  eat(r)
```

```error
`eat` takes ownership of a `Res`, and `r` can't be copied: write `<r` to move it; if `eat` only reads it, make its parameter a `?Res`
```

[Giving a value away](01-sigils.md#giving-a-value-away) and the [ownership journey](02-ownership.md) teach the rule.

**Rust's `?` on a failure.** `?` propagates `none`; a failure propagates
with `!`:

```rig reject
fun parse(s: ?String) -> Int!
  s.len

fun twice(s: ?String) -> Int!
  parse(s)? * 2
```

```error
`?` propagates `none`, and `parse(s)` fails with an error instead: propagate the failure with `parse(s)!`, or handle it with `catch`
```

**`+` on strings.** A `?String` is a view of text it does not own, so
there is nothing for `+` to write into. Rig's `?String` is Go's or
Odin's `string`; Rust's `String` is Rig's `String`. A literal is a
`Static`: a `?String` known to view only text that lives for the whole
program, so it can also be kept in a `Cell` ([SPEC](../../SPEC.md#static)).
Text is built in a
`String`, which owns its bytes: `String(a, b)` writes each value as
`print` would, and `!t.append(...)` appends more ([SPEC §10](../../SPEC.md#string)):

```rig reject
sub main()
  name = "ada"
  print("hi " + name)
```

```error
Rig has no `+` on text: build it with `String(a, b)` or `!t.append(...)`
```

```rig
sub main()
  name = "ada"
  t = String("hi ", name)
  !t.append(", you are ", 36)
  print(t)
  print(String("bye ", name).len)
```

```output
hi ada, you are 36
7
```

A String built only to be read, as that last one is, is dropped when its
statement ends.

**Inclusive ranges.** `a..b` excludes its end, as Python's `range` and
Rust's `..` do; `a..=b` includes it, and reaches a type's largest value
without stepping past it:

```rig
sub main()
  count = 0
  for 0..=U8.max
    count += 1
  print(count)
```

```output
256
```

**Index first.** `for i, x in xs` binds the index, then the element,
as Python's `enumerate` and Go's `range` do, and `for k, v in m` a
Map's key, then its value. Written the other way, the error says so
where a binding is used as the other one:

```rig reject
sub main()
  xs = ["a", "bb"]
  for x, i in xs
    print(xs[i])
```

```error
`x` is the index here: Rig writes the index first, `for i, x in xs`
```

**Unread and shadowed locals.** `x = e` both declares and assigns, so a
typo would declare a new variable silently. A local that is never read
is an error (as in Zig), and so is a local that reuses a visible name
without `new`:

```rig reject
fun total() -> Int
  0

sub main()
  count = 0
  cuont = 5
  print(count)
  total = 1
  print(total)
```

```error
`cuont` is assigned but never read
local `total` has the same name as the module-level declaration `total`
```

Some habits need no error, only a different spelling: `xs.len` is a
field, not `xs.len()`, since reading it runs no code; a constructor
names its fields, `P(x: 1)`, not `.{ .x = 1 }`; `switch`'s `else =>` is
`match`'s `_ =>`; and an allocator is never passed, because `*x`,
`^v`, `List`, and owned closures are the only things that allocate
(besides the runtime's list of the program's arguments), and the
compiler frees them.

## What the compiler guarantees

These promises are about the compiler. A program that breaks one is a
compiler bug, not a user error.

| Promise | What it means |
|---|---|
| Accept means correct | If `rig check` accepts a program, the emitted Zig compiles, runs, and does what the source says. What the compiler cannot lower correctly, it rejects with a Rig diagnostic. |
| Safe code cannot corrupt memory | Use after move, double free, use after free, dangling views, and leaks cannot happen outside a `raw` block. The test suite runs every program under a sanitizer that crashes at any use of freed memory. |
| Effects stay visible | No feature hides a move, clone, allocation, failure, or mutation. |
| Tasks share safely | A task takes only what may be sent to its core or be read from two at once; no two tasks hold a write view of one value. |
| Tasks end in scope | No task outlives the scope that owns it, or the views it keeps. |

At run time, integer overflow, out-of-bounds indexing, and a numeric
conversion that does not fit panic in every build, debug and
`--release` alike; no flag turns a check off. A program opts out only
in its source: `+%`, `-%`, and `*%` wrap, and a `raw` block reaches
Zig's builtins. Running out of stack stops with `error: rig: stack
overflow` in every mode.
Debug builds check for leaks on exit.

Some of this is machine-checked. Proofs in Lean
([formal/](../../formal/README.md)) show, for a small core of the
language, that a program the ownership checker accepts runs without a
memory fault; and, for models of the runtime, that a wait is ended by
at most one waker and that no task outlives its owner. They cover
models, not the compiler itself. [The safety journey](10-safety.md)
says how each promise is kept.

## What Rig does not have

You will reach for these and not find them:

- **a large standard library**: [the standard library](../STD.md)
  covers text and Unicode, hashing, JSON, files, time, tasks and
  parallel loops, TCP and an HTTP server, and a terminal; TLS, an HTTP
  client, and DNS are not there yet;
- **raw pointers**;
- **a loop `else`** (Python's `for` ... `else`): test first,
  `if not xs.any(f)`, or take `xs.find(f) ?? d`;
- **list comprehensions**: a chain, `xs.filter(f).map(g).collect()`,
  says the same and shows its one allocation;
- **macros**, which Rig does not plan to have.

[SPEC §19](../../SPEC.md#19-reserved-and-unsupported-forms) lists every form
the compiler rejects as reserved or not supported yet, and the
[roadmap](../ROADMAP.md) lists the plans.

## Where to go next

- [docs/learn/](README.md): the journeys, which teach the
  language from the first line
- [docs/QUICK.md](../QUICK.md): the language on one page
- [docs/BEYOND-RUST.md](../BEYOND-RUST.md): how Rig differs from
  Rust's model, for readers who know Rust
- [SYNTAX.md](../SYNTAX.md): how every form is written
- [SPEC.md](../../SPEC.md): what every form means, and the rules the compiler
  enforces
- [docs/STD.md](../STD.md): the standard library, imported with
  `use std.NAME`
- [examples/](../../examples/README.md): complete programs
- [docs/DESIGN.md](../DESIGN.md): why Rig is the way it is
- [FAQ.md](../FAQ.md): common questions
