# Concurrency without async

Here is a function that waits on the network, and one that calls it:

```python
async def fetch_user(id):
    return await db.get(id)

def report(id):
    user = fetch_user(id)
    print(user.name)
```

`report` breaks. `fetch_user` is `async`, so calling it gives a
coroutine, not a user, and `report` must become `async` too, and then
everything that calls it. Rust, JavaScript, and C# split their programs
the same way.

Threads avoid the split, and bring other trouble: two threads write one
map, a lock is forgotten on one path, two locks taken in the wrong
order hang the program.

Rig has no `async` and no locks. This chapter runs work at the same
time with two sigils, shares state through actors, and shows what
happens when it goes wrong.

## Send it off, take it back

`&` after a call, the dispatch sigil, runs it as a task. `>`, the wait
sigil, takes its result back:

```rig
fun total(xs: ?List[Int]) -> Int
  xs.sum()

fun sq(x: Int) -> Int
  x * x

sub main()
  xs = List([3, 4])
  t = sq(5)&
  u = total(?xs)&
  print(>t, >u)
```

```output
25 7
```

`sq(5)&` starts `sq` and gives at once a `Task[Int]`, which holds the
result when the task ends. `>t` waits for that end and takes the
result. The wait uses the task up, so `t` is gone after it.

`total` and `sq` are ordinary functions, and so is one that sleeps or
reads a socket: calling it is an ordinary call with no mark. Only a
task started with `&` is waited for with `>`.

A task has to be waited for somewhere. One started and forgotten is a
mistake the compiler names:

```rig reject
sub log(n: Int)
  print(n)

sub main()
  log(1)&
```

```error
this task is dropped as soon as it starts
```

## A task belongs to its owner

`total(?xs)&` makes a read view of `xs` for the task. It lasts until `>u`
takes the result, so the task reads the list in place, with no copy and no
lock. Nothing may change the list meanwhile:

```rig reject
fun total(xs: ?List[Int]) -> Int
  xs.sum()

sub main()
  xs = List([3, 4])
  u = total(?xs)&
  !xs.push(1)
  print(>u)
```

```error
cannot change `xs` while a read view of it is still in use
```

That is the rule for every view, and it holds because a task never
outlives the scope that owns it: dropping a task that was not waited
for cancels it if it can fail, and waits for it. So there are no
detached tasks, and a task may even write its caller's data:

```rig
sub fill(xs: !List[Int], n: Int)
  for i in 0..n
    !xs.push(i)

sub main()
  xs = List[Int]()
  t = fill(!xs, 3)&
  >t
  print(xs)
```

```output
[0, 1, 2]
```

A task that can fail carries its error back. One the program forgets
would lose that error. So where a name holds the task, the compiler asks
for the wait on every path that ends the scope, leaves it by `return`,
`break`, `continue`, or `x?`, or writes over the task (`<t` throws a
task away on purpose). Two things still drop a task unasked, and its
error with it: an error passed on with `!`, until 0.7.13, and a value
that holds the task (a List, a Map, an array, an optional, a field, or
an enum's payload), whenever that value drops it: at its end, when it is
cleared, or when something else is written in the task's place.
Here `main` forgets `t`:

```rig reject
error Parity
  odd

fun half(x: Int) -> Int!
  return Parity.odd if x % 2 == 1
  x / 2

sub main()
  t = half(3)&
  print("done")
```

```error
the task `t` can fail, and it is dropped where its scope ends without being waited for
```

An error that leaves the function drops the tasks it still holds, so the
compiler asks there too, at the `!`. The answer is one line, right after
the task: `errdefer <t` says that `t` is given up if the function fails.
It runs nothing; the task is canceled and waited for, as it would be
anyway.

```rig
error Parity
  odd

fun half(x: Int) -> Int!
  return Parity.odd if x % 2 == 1
  x / 2

fun both(a: Int, b: Int) -> Int!
  t = half(a)&
  u = half(b)&
  errdefer <u      # `>t!` may fail while `u` still runs
  x = >t!
  x + >u!

sub main()
  print(both(2, 6) catch -1, both(3, 6) catch -1)
```

```output
4 -1
```

## Many tasks at once

`Tasks[T]` holds a set of tasks of one type. `>ts` waits for all of
them, and `<ts.wait_first()` takes the first to succeed:

```rig
use std.time

error Mirror
  down

fun fetch(mirror: Int, ms: Int) -> Int!
  time.sleep(ms: ms)!
  return Mirror.down if mirror == 1
  mirror * 100

sub main()!
  all = Tasks[Int!]()
  !all.add(fetch(2, 20)&)
  !all.add(fetch(3, 1)&)
  print(>all!)
  any = Tasks[Int!]()
  !any.add(fetch(1, 1)&)
  !any.add(fetch(2, 5)&)
  !any.add(fetch(3, 60_000)&)
  print(<any.wait_first()!)
```

```output
[200, 300]
200
```

`!all.add(...)` moves a task into the set, which keeps its views.
`>all` gives the results in the order the tasks were added, not the
order they ended. When one fails, the rest are canceled and the wait
fails with its error.

`<ts.wait_first()` is a word, not a sigil, because it is a policy: it
returns the first success and cancels the rest, so mirror 3's minute of
sleep ends at once. It needs tasks that can fail, since the losers must
be stopped.

## A counter many tasks share

State that many tasks change needs one home, behind `*`. A `*Cell` of
one word, such as an `Int`, is the simplest:

```rig
sub work(hits: *Cell[Int])
  for 0..1000
    !hits.add(1)

sub main()
  hits = *Cell(0)
  ts = Tasks[Void]()
  for 0..8
    !ts.add(work(+hits)&)
  >ts
  print(hits.get())
```

```output
8000
```

`+hits` makes another handle to the same cell for each task. Each
change is a marked call, `!hits.add(1)`, and one atomic instruction,
so no count is lost. Rig needs no
separate atomic type: a counter or a flag is a `*Cell` of one word.

## An actor for anything larger

A list cannot change in one instruction. State larger than a word goes
in an actor:

```rig
obj Ledger
  entries: List[Int]

  sub post(!@, n: Int)
    !@entries.push(n)

  fun count(?@) -> Int
    @entries.len

sub work(ledger: *Actor[Ledger])
  for 0..100
    !ledger.post(1)

sub main()
  ledger = *Actor(Ledger(entries: List[Int]()))
  ts = Tasks[Void]()
  for 0..4
    !ts.add(work(+ledger)&)
  >ts
  print(ledger.count())
```

```output
400
```

`*Actor(x)` moves a value into an actor and gives a shared handle to
it. Nothing in `Ledger` changes. Its methods run one at a time, each to
its end, so the ledger is never seen half-changed. A `?@` method is
called bare, `ledger.count()`, and a `!@` method is marked,
`!ledger.post(1)`.

A call that finds the actor idle takes it in one atomic step and runs
the method on the caller's own stack, with no message. Only a call that
finds it busy is queued. So an idle actor costs about what a lock does,
about 5 ns a call on an Apple M5, and Rig needs no `Mutex` type.

## A value many tasks read

Data that never changes once made, such as the settings a server read
at start, can be read by many tasks with no copy and no actor. Freeze
it:

```rig
obj Settings
  name: String
  limit: Int

fun check(s: *Frozen[Settings], n: Int) -> Bool
  n <= s.limit

sub main()
  s = *Frozen(Settings(name: String("prod"), limit: 3))
  ts = Tasks[Bool]()
  for n in 1..6
    !ts.add(check(+s, n)&)
  oks = >ts
  print(s.name, oks)
```

```output
prod [true, true, true, false, false]
```

`*Frozen(x)` moves a value behind a handle counted atomically, so `+s`
goes to any task, and each reads `s.limit` as through any `*T`. Nothing
changes a frozen value again, so it holds only what never changes: no
`Cell`, actor, channel, plain `*T`, closure, or view. Freezing one is
checked where it happens; a value that cannot be frozen is a compile
error, never a race.

## A map many tasks fill

A frozen value is made once. A table of names that tasks find as they
go, such as the ids of the files they read, needs a map they can all
add to. `std.shared` has one:

```rig
use std.shared

sub load(ids: *shared.Map[String, Int], w: Int)
  for i in 0..10
    _ = !ids.ensure(String("file", i), w * 100 + i)

sub main()
  ids = *shared.Map[String, Int]()
  ts = Tasks[Void]()
  for w in 0..4
    !ts.add(load(+ids, w)&)
  >ts
  print(ids.len(), ids.contains("file3"), ids.contains("file10"))
  print((ids.get("file3") ?? -1) % 100)
```

```output
10 true false
3
```

Each task holds its own handle, `+ids`. `!ids.ensure(k, v)` puts `v`
under `k` when `k` is new and gives a view of the value under `k`:
`v`, or the one another task put first. A key keeps its first value,
so nothing a task views is ever replaced, and `get` reads it with no
lock. A put locks one of 64 shards, chosen by the key's hash, so tasks
putting different keys rarely wait for one another. Its keys and values
go to any task: text, numbers, and objects of them, but no view.

## Channels

Tasks that hand values along a line use a channel. `*Chan[T](n)` holds
up to `n` values:

```rig
sub numbers(out: *Chan[Int], n: Int)!
  defer !out.close()
  for i in 1..n + 1
    !out.send(i)!

sub squares(src: *Chan[Int], out: *Chan[Int])!
  defer !out.close()
  while !src.recv()! as v
    !out.send(v * v)!

sub main()!
  a = *Chan[Int](2)
  b = *Chan[Int](2)
  p = numbers(+a, 5)&
  errdefer <p
  q = squares(+a, +b)&
  errdefer <q
  while !b.recv()! as v
    print(v)
  >q!  # before `p`, which may wait for room forever if `q` failed
  >p!
```

```output
1
4
9
16
25
```

`!out.send(i)!` waits for room, then sends. `!src.recv()!` waits for
a value and gives it as `Int?`, or `none` once the channel is closed
and empty, which ends each `while`. Both change the channel, so both
are marked with `!`, and both can fail, because a canceled task stops
there. `task.select` waits on several channels and commits exactly one
arm, giving a value named for it that a `match` takes apart, and
`task.poll` takes the same arms without waiting, giving `none` when no
arm is ready ([SPEC, Channels](../../SPEC.md#channels)).


## Deadlocks that report themselves

An actor runs one method at a time. So a method that calls back into
its own actor, directly or through others, waits for itself:

```rig
obj Ledger
  n: Int

  fun post(!@, bank: *Actor[Bank]) -> Int
    @n += 1
    bank.balance()

obj Bank
  money: Int

  fun pay(!@, ledger: *Actor[Ledger], me: *Actor[Bank]) -> Int
    @money -= 1
    !ledger.post(<me)

  fun balance(?@) -> Int
    @money

sub main()
  bank = *Actor(Bank(money: 10))
  ledger = *Actor(Ledger(n: 0))
  print("paying")
  print(!bank.pay(+ledger, +bank))
```

`Bank.pay` calls `Ledger.post`, which calls `Bank.balance`, which
cannot run while `pay` does. Written with locks, this program would
hang. In Rig it prints `paying`, then panics with the cycle:

```text
panic: deadlock: these calls wait on each other, and none can go on: Bank.pay -> Ledger.post -> Bank.balance
```

Every wait records what it waits on, and the wait that would close a
cycle walks the chain and finds it, through tasks and sets too. Waits
on channels are not followed, since any task holding the channel could
end them.

## A panic stops at a boundary

A deadlock is a bug, and a bug in Rig panics. A panic ends the program,
unless a boundary stops it first. `task.isolate(f)` is one:

```rig
use std.task

fun pick(xs: ?List[Int], i: Int) -> Int
  xs[i]

sub main()
  xs = List([10, 20, 30])
  print(task.isolate(|?xs| pick(?xs, 1)) catch -1)
  r = task.isolate(|?xs| pick(?xs, 7)) catch |e|
    print("stopped:", e)
    -1
  print(r)
  print("still running")
```

```output
20
stopped: task.Error.panicked
-1
still running
```

The panic's report still goes to stderr, the tasks started inside are
canceled and waited for, and the isolate fails with
`task.Error.panicked`. Nothing outside `f` is passed to it as a write view, so
what a panic half-changed is abandoned with `f`. `http.serve` runs
each request this way.

An actor is a boundary too. A panic in one of its methods ends the
actor, since its state may be half-changed, and every later call
panics, naming the method that killed it:

```text
panic: Seats.book: the actor died from a panic in Seats.seat
```

`*Actor.supervised(make)` starts a fresh value instead, and
`restarts: n, per: s` limits how often, `s` in seconds.


## Stopping a task

Only a task that can fail can be canceled, because cancellation arrives
as an error, `task.Error.canceled`. It arrives at the task's next
waiting point, such as `time.sleep`, `task.check()`, or a wait on a
task:

```rig
use std.task
use std.time

fun nap() -> Int!
  defer print("nap stops")
  time.sleep(10)!
  1

fun stubborn() -> Int!
  time.sleep(10) catch print("caught once")
  task.check()!
  2

sub main()
  u = nap()&
  v = stubborn()&
  print(<u.cancel() catch -1)
  print(<v.cancel() catch -2)
```

```output
nap stops
-1
caught once
-2
```

`<t.cancel()` takes the task, cancels it, waits for it, and gives what
it gave. `nap` fails in its sleep, and its `defer` runs. `stubborn`
catches the first failure, but the cancel stays: its next waiting
point fails too.

A task that cannot fail runs to its end, and the compiler says so:

```rig reject
fun sq(x: Int) -> Int
  x * x

sub main()
  t = sq(3)&
  print(<t.cancel())
```

```error
`Task[Int]` cannot fail, so it cannot be canceled: it runs to its end; wait for it, `>t`
```

## Deadlines

`time.within(d, f)` runs `f` with a deadline. A duration, here and in
`time.sleep`, is a bare number of seconds, `2` or `0.5`, or counts of
units, from `ns:` to `hours:`, which add up: `ms: 50`, or `seconds: 1,
ms: 500`. Every waiting point reached
past the deadline fails with `task.Error.timeout`, in `f` and in every
task `f` starts:

```rig
use std.time

error Mirror
  down

fun fetch(mirror: Int, ms: Int) -> Int!
  time.sleep(ms: ms)!
  return Mirror.down if mirror == 1
  mirror * 100

fun both(slow: Int) -> List[Int]!
  ts = Tasks[Int!]()
  !ts.add(fetch(2, 20)&)
  !ts.add(fetch(3, slow)&)
  >ts!

sub main()
  print(time.within(1, || both(1)!) catch List[Int]())
  r = time.within(ms: 50, || both(60_000)!) catch |e|
    print(e)
    List[Int]()
  print(r)
```

```output
[200, 300]
task.Error.timeout
[]
```

`both` knows nothing about deadlines. The slow fetch sleeps only until
the deadline, then fails, and the set's wait fails with it. There is no
context object to pass down. A loop that reaches no waiting point is
not stopped, so a long computation calls `task.check()!` where
stopping is safe.



## Stopping the whole program

The user who presses Ctrl-C is canceling `main`. A `main` that can
fail, `sub main()!`, takes an interrupt or a request to end as the
same cancel `<t.cancel()` sends: its `defer`s run, its values and
tasks drop, and the program ends with status 130 (143 for SIGTERM).
No signal handler is written, because cleanup is the code that already
runs on failure.

## Each element on several tasks

`par.map` and `par.each` of `std.par` spread a loop over the cores:

```rig
use std.par

fun square(n: Int) -> Int
  n * n

sub main()
  xs = List([1, 2, 3, 4])
  k = 10
  print(par.map(?xs, |+k, x| x * k))
  print(par.map(?xs, square, limit: 2))
  par.each(!xs, |x| x += 1)
  print(xs)
```

```output
[10, 20, 30, 40]
[1, 4, 9, 16]
[2, 3, 4, 5]
```

`par.map` gives its results in the order of `xs`, and `par.each` hands
each task a write view of its own elements. `limit:` caps how many
tasks run at once. To size it to the machine, `task.cpus()` of
`std.task` counts what the program may run on:

```rig
use std.task

sub main()
  cpus = task.cpus()
  print(cpus.fast_cores <= cpus.cores, cpus.cores <= cpus.threads)
  quota = cpus.quota ?? Float(cpus.threads)
  print(quota > 0.0)
```

```output
true true
true
```

`threads` counts the logical CPUs, `cores` the physical cores,
`fast_cores` the cores of the fastest kind, such as an Apple chip's
performance cores, and `fast_threads` their threads. `quota` is a container's CPU quota,
`none` outside one. Each count keeps within the process's CPU mask and
its quota, and `limit: cpus.fast_cores` runs no more tasks at once
than the machine has fast cores.

Every task calls the same closure, so a capture of a write view is
rejected:

```rig reject
use std.par

sub main()
  xs = List([1, 2, 3])
  total = 0
  par.each(!xs, |!total, x| total += x)
```

```error
`par.each` calls the closure on several tasks at once, and `|!total|` makes a write view of `total`
```

## What may go to another core

The compiler knows, for each type, whether its value may move to
another core, and whether two cores may read it at once. A plain `*T`
handle may do neither, because its count is not atomic. A task given
one still runs:

```rig
obj Node
  v: Int

fun val(n: ?*Node) -> Int
  n.v

sub main()
  n = *Node(v: 1)
  t = val(?n)&
  print(>t)
```

```output
1
```

This task is *local*: it runs on the thread of the task that made it,
so no count changes on two cores at once. Local tasks take turns on one
core, which is what a GUI program's `*T`, `Cell`, and `Signal` code
needs. Nothing marks one; the compiler picks.

A function value, such as `fun(Int) -> Int`, is a named function's
address and holds nothing, so it goes to any core:

```rig
fun double(x: Int) -> Int
  x * 2

fun square(x: Int) -> Int
  x * x

fun apply(f: fun(Int) -> Int, xs: ?List[Int]) -> Int
  n = 0
  for x in xs
    n += f(x)
  n

sub main()
  xs = List([1, 2, 3])
  ts = Tasks[Int]()
  for f in [double, square]
    !ts.add(apply(f, ?xs)&)
  print(>ts)
```

```output
[12, 14]
```

A closure is different: its type does not show what it captured, so
it goes to no task. Name the work as a function instead, and pass what
it needs as arguments.

## Objects cross by their braces

An API object, `^{Job}`, holds a value whose type is hidden
([journey 08](08-apis.md) builds them). So the compiler decides where
the type is still known, and the braces carry the answer: `Sends` may
be given to a task, `Syncs` read by several at once.

```rig
api Job
  fun run(?@) -> Int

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

fun work(j: ^{Job + Sends}) -> Int
  j.run()

sub main()
  ts = Tasks[Int]()
  jobs: List[^{Job + Sends}] = List()
  !jobs.push(^Sum(xs: List([1, 2, 3])))
  !jobs.push(^Fixed(n: 7))
  while !jobs.pop() as j
    !ts.add(work(<j)&)
  print(>ts)
```

```output
[7, 6]
```

Each `^Sum(...)` is checked where it becomes a `^{Job + Sends}`: a
`Sum` holds a List of numbers, which may move. A value holding a plain
`*T` would be rejected there, naming the field. An object without the
bound goes to no task, a local one included:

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

`api Job: Sends` puts the bound on every `Job` object at once.

## Summary

| To | Write |
|---|---|
| run a call as a task | `t = f(x)&` |
| take its result | `>t`, or `>t!` when it can fail |
| run many, take them all | `!ts.add(f(x)&)`, then `>ts` |
| take the first success | `<ts.wait_first()` |
| count across tasks | `*Cell(0)`, `!c.add(1)` |
| share larger state | `*Actor(x)`, `!a.method()` |
| share what never changes | `*Frozen(x)`, `+f` to any task |
| fill one map from many tasks | `*shared.Map[K, V]()`, `!m.ensure(k, v)` |
| pass values along | `*Chan[T](n)`, `!ch.send(<v)!`, `!ch.recv()!`, `task.select` |
| stop a bug at a boundary | `task.isolate(f)`, `*Actor.supervised(make)` |
| stop a task | `<t.cancel()` |
| give work a deadline | `time.within(d, f)` |
| end cleanly on Ctrl-C | `sub main()!`, with `defer` |
| hand a task a function | a `fun(A) -> R` value, never a closure |
| hand a task an object | `^{Job + Sends}`, or `*{Shape + Syncs}` to many |
| spread a loop over cores | `par.map(?xs, f)`, `par.each(!xs, f)` |
| count the cores | `task.cpus()`, then `.cores`, `.fast_cores` |

A task is a call whose views last until its result is taken, so the
views of the earlier chapters keep tasks from racing.

**Concurrency is marked where it happens, and nowhere else.**

## What is not there yet

A task holds at least one page of stack, about 17.1 KiB on the Mac
with its share of the page tables, against about 300 bytes in Tokio and
2.9 KiB in Go. A cycle through a
channel, or through a full mailbox, is not reported. Networking has no
TLS or HTTP client yet.

## Where to go next

- [Text done right](05-text.md) is the next journey: what a character
  is, and how Rig keeps text both fast and correct.
- [Tests that fail the same way twice](09-tests.md) runs concurrent
  code on one thread under a seed, `rig test --seeds=20`, so a failure
  replays.
- [SPEC §18](../../SPEC.md#18-tasks) states every rule of tasks, sets,
  isolates, deadlines, actors, channels, and `par`.
- [The launch post](../launch/post.md) measures what tasks and actors
  cost against Tokio and Go.
