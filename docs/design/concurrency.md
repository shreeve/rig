# Concurrency in Rig

The record of why Rig's tasks, actors, and failure rules are what they
are. The rules themselves are in [SPEC.md §18](../../SPEC.md#18-tasks),
the engine is described in [docs/internals/scheduler.md](../internals/scheduler.md),
the proofs in [formal/README.md](../../formal/README.md), and the review
of the model as built in [concurrency-panel](../history/records/2026-10/concurrency-panel/README.md).

[CONCURRENCY.md](../CONCURRENCY.md) is the overview for a reader: the
styles Rig gives through one `&`, and what happens on `f()&` and `>t`.
This page is the reference for the rules. The reviews behind the model,
its first comparison with Tokio, and the owner's decisions are in
[the record](../history/records/2026-11/concurrency-design-decisions.md).

## The model

A programmer learns three things, and the checker enforces a fourth:

1. **A task.** `f(x)&` runs a call at the same time as the code after it
   and gives an owned `Task[T]`; `>t` takes its result.
2. **A task belongs to its owner.** A task never outlives the value
   that holds it. Dropping a task that was not waited for cancels it and
   waits for it. So a scope, or a set of tasks, is the group, and a task
   may read and write its caller's data in place.
3. **An actor.** `*Actor(x)` moves a value into a task of its own and
   gives a shared handle to it. A method called through the handle is a
   message, and the actor runs one at a time, each to its end.
4. **What may cross.** The checker knows, for every type, whether its
   value may be sent to another core and whether two cores may read it at
   once. A programmer meets these facts only as error messages.

State that many tasks change is shared as Rig already shares state that
changes (CORE sentence 9): it lives behind `*`, each holder has a handle
of its own, made with `+`, and a change is a marked call through a
handle you hold. A read view, `?`, still changes nothing.

Everything else is a library on these four: sets of tasks, timeouts,
channels, atomics, and supervision.

What a programmer never writes:
- threads, fibers, or async functions;
- `await` on every call that waits, `Pin`, or locks: only a task started
  with `&` is waited for, with `>t`;
- cancellation tokens;
- `'static` bounds;
- `Arc` around data a task only needs to read.

A function that waits on a socket is an ordinary function, and calling
it is an ordinary call. Serial code is the default; concurrency is the
marked case, `&`, exactly where it happens.

`async` and `await` stay reserved and unused, and the model adds no
keyword or form: `Actor`, `Chan`, and `Tasks` are types, shared with
the `*` Rig already has.

A task can be stopped early only if its result can fail: cancellation
arrives as `task.Error.canceled`, so a `Task[Int]` runs to its end and a
`Task[Int!]` can be canceled.

## Rig and Tokio

How Rig's tasks compare with Tokio's, Rayon's, Go's, Erlang's, and
Swift's is the overview's ([CONCURRENCY.md](../CONCURRENCY.md), "Seven
styles, one mechanism"), and the numbers are in
[docs/launch/benchmarks.md](../launch/benchmarks.md) and
`bench/tasks/PROGRESS.md`. Two differences follow from the model, and
the rules below depend on them:

- **Tasks view in place.** `score(?d)&` reads `d` where it is, with no
  copy and no counted handle, because a task ends before `d` does
  ("Views and structure"). Tokio's `spawn` takes only `'static` data,
  since a future can be leaked.
- **No task is left running.** Dropping a task cancels it and waits for
  it, so every task ends inside the scope that made it. Dropping a Tokio
  `JoinHandle` detaches its task.

Where Tokio is ahead is memory for a task at rest: a Tokio task can be
a few hundred bytes, and a Rig task holds a page of its stack, 17.1 KiB
on the Mac with its share of the page tables when its stack is dense,
and about twice that on a large stack, which has a page table of its
own ([launch/benchmarks.md](../launch/benchmarks.md); [the scheduler](../internals/scheduler.md),
"Stacks").

## What a program writes

The forms are taught with running examples in
[learn/04-concurrency.md](../learn/04-concurrency.md) and shown style by
style in [CONCURRENCY.md](../CONCURRENCY.md); [SPEC §18](../../SPEC.md#18-tasks)
states each.

## Tasks

**Form.** A `&` touching the `)` of a call, with no operand touching it
on the right, makes the call a task: `parse(f)&`,
`!rooms.join(r, w)&`. It is a postfix sigil under Rig's spacing rule,
so `a & b` and `f()&b` stay bitwise and. Only a call takes `&`.

**Meaning.** The call is guaranteed to run concurrently with what
follows. Its result is a `Task[T]`, an owning value that holds the
result once it is ready. `T` may be fallible: `Task[Page!]` is the one
place a fallible type stands as a type argument.

- `>t` waits for the task and takes its result. A fallible
  result is passed on with `>t!` or handled with `catch`.
- `<t.cancel()` cancels a fallible task, waits for it, and gives what it
  returned, usually `task.Error.canceled`.
- `task.all(a, b, c)` waits for several tasks of different types at
  once, and gives each one's value, or nothing when none gives one
  (`task.all(save(?a)&, save(?b)&)!`). The first error cancels the
  others, those that cannot fail among them: their waits that can fail
  fail with `task.Error.canceled`, and they run on to their end.
- `time.within(d, |<t| >t!)` waits with a deadline: `within` calls its
  closure once (`f: once ?fun() -> R!`), so the closure may move the
  task in.
- A function may return a task (`-> Task[T]`). The task keeps the views
  its signature shows, as any result does: a task's type may hold a
  view of anything, so the result keeps the views of each parameter
  whose type could hold a view, or of those its `from` names
  (`-> Task[Int] from v`), and the caller leaves their places read-only until it waits.

**Where a task may go.** A task holds the views of its arguments, so it
goes only where a value holding those views may go:
- a task with read views only may be bound, held in a `Tasks` set or
  another owned value, and returned with `from`;
- a task with a write view may only be bound to a local and waited for,
  since no value holds a write view: no `return`, last value, `break`,
  or move takes it on;
- no task, whatever its views, is ever placed in a shared home (below):
  no Cell, channel, actor, or owned closure holds one.
  So a task cannot be leaked, and there are no orphans.

**When a task can't be made.** If the runtime cannot get a stack for a
task, the program panics, as it does when memory runs out.

**Misuse the checker rejects:**
- A task whose value is thrown away. `log(e)&` as a statement would be
  canceled at the end of that statement: bind it, add it to a set, or
  call without `&`.
- A fallible task that a name holds and some path drops without waiting,
  since its error would vanish: a path that ends the scope, leaves it by
  `return`, `break`, `continue`, or `x?`, or writes over the task (0.7.12),
  or that an error leaves with `!`, unless `errdefer <t` stands straight
  after the task is declared (0.7.13). The drop is implicit where a value that holds the task (a List, a Map, an array, an
  optional, a field, or an enum's payload) drops it: at its end, when it is
  cleared, or when something else is written in the task's place. That
  what is owed should survive being held is an open design issue
  ([ROADMAP](../ROADMAP.md#moved-to-later-and-tracked)).
- A deadline or a `wait_first` over tasks that cannot fail, since they
  cannot be stopped.

## Sets of tasks

`Tasks[T]` is the one group type. It is built in, as `Task` is, and needs
no syntax:

- `!ts.add(f()&)` adds a task. With no result (`Tasks[Void]`), a task that
  has finished is removed at once, so a long-running server loop never
  piles up finished work.
- `>ts` waits for all and gives their results in the order
  added. `<ts.wait_first()` gives the first success. A deadline for
  either is `time.within`'s, whose closure moves the set in and is
  called once: `time.within(d, |<ts| >ts!)`.
- The first error of a fallible set cancels the rest.
- Dropping a set cancels every task first, then waits for them all, so
  the costs of cancelling do not add up.
- `par.map(?xs, f, limit: n)` and `par.each(!xs, f, limit: n)` run a
  function over a list's elements, at most `n` at once. Use them in
  place of a loop of `&` over input of unbounded size.
- `par.workers(!states, ?items, f)` runs a task for each state, which
  calls `f(!s, x)` with its own state on the next item it takes until
  none is left: work whose tasks each keep a cache or a checker, with
  the heaviest items put first so the load evens out.

## Views and structure

A task keeps the views of its arguments until it ends: `score(?d)&`
makes a read view of `d` for the task's whole life. So a task reads its
caller's data in place, with no copy and no counted handle, and no other
task can change that data meanwhile. Rust cannot offer this to async
tasks, because a future can be leaked; it is why Tokio's `spawn` needs
`'static`.

It is sound because a task's drop always runs before the places it
views go. Five rules make that so:

1. **A task's drop uses its views.** A view limits its place until its
   value's last use, or until its drop when the type has a `drop` body (CORE
   sentence 6). `Task` counts as having one, and so does every value
   whose drop glue reaches a task. So after `t = f(?v)&`, `!v.push(1)`
   is rejected while `t` lives.
2. **Drops and `defer`s are checked in the order they run.** In
   `t = f(?x)&` followed by `defer clear(!x)`, the `defer` runs before
   `t` drops, so it is rejected.
3. **No shared home holds a view.** A *shared home* is a type whose value
   changes through a shared path: `Cell`, `Signal`, an owned closure,
   `Chan`, `Actor`, and any Zig-backed type that declares
   *shares*. None holds a value that may carry a view, and `Task` always
   may. A leak in Rig needs a cycle through a shared home, so a value
   that carries a view never leaks. Rig has no `forget`.
4. **A panic stops at a boundary** (see "Failure"), which cancels and
   waits for every task started under it before it gives back the
   stacks those tasks may point into: its own, and that of each task
   under it that panicked. So no task outlives a frame it views.
5. **The program's end waits for its tasks.** `main` returns only after
   every task it still holds is canceled and waited for, before the leak
   check runs. An interrupt (SIGINT) or SIGTERM cancels a `main` that
   can fail (SPEC §18, "An interrupt cancels `main`").

The principles of [formal-plan.md](formal-plan.md) change in three places:
- principle 4, "safety never rests on a drop running", becomes "safety
  never rests on dropping a value that carries no view";
- principle 6 names tasks and actors as the concurrency, with channels
  in `std`;
- the Core gains the task and crossing rules within its budget,
  counted in the change that adds them.

## Cancellation

**A request, delivered as an error.** Canceling a task asks it to stop.
The task sees the request as `task.Error.canceled` at its next *fallible*
waiting point:
- I/O;
- a channel operation;
- `sleep`;
- a timed wait;
- a wait on a fallible task;
- `task.check()!`.

Its `errdefer`s and `defer`s then run as for any failure.

**Ordinary errors.** `task.Error.canceled` and `task.Error.timeout` are errors like
any other, with no special rule:
- `std/task.rig` declares them once, in `error Error` (`canceled`,
  `timeout`, and `panicked`, which `task.isolate` gives for a panic);
- each waiting operation that can be canceled or timed out has them in
  its set, as a network set already has `.timeout`
  (`error Net = refused | reset | task.Error`);
- a function whose set is inferred (`T!`) picks them up from the calls
  it makes, with nothing to write;
- a function that declares its set (`-> Page!(Http | task.Error)`) names them,
  as it names any error its calls can raise;
- an exhaustive `match` handles them as it handles any member, and `_`
  or passing the error on with `!` stay the short forms.

A caller that matches every error by name is the caller who should
decide what cancellation means, so the set shows it.

**Sticky.** A canceled task stays canceled: every fallible waiting point
fails until the task ends. So `x = read() catch ""` cannot swallow the
request once and carry on.

**Infallible waits finish.** Waiting on a task that cannot fail, or
calling an actor method that cannot fail, is not a point where
cancellation is delivered. It passes the request on to what it waits
for, and then completes.

**Cleanup meets the cancel too.** A `defer`, an `errdefer`, or a `drop`
body runs as on any failure, and every fallible waiting point it
reaches fails, as every one after a cancel does (SPEC §18); its output
and its drops finish as they would. Shielding cleanup from the cancel,
within a grace deadline, so a canceled connection still writes its
close frame, is planned ([ROADMAP](../ROADMAP.md), "Concurrency").

**It follows ownership.** Canceling a task cancels the tasks it owns,
through the same drops. There is no token to pass along. It passes
only down: a task that cancels the tasks it owns, as a failed
`par.map` does, is not canceled itself.

**Yielding.** A task that computes without waiting would hold its core,
and would make its owner's drop wait. So the compiler counts iterations
in loops a task can reach, and checks the count once per loop nest, in
its outer loop, so inner loops still vectorize. Recursive functions
check on entry. A check only yields: it never fails, because a failure
in Rig is always written. A long computation that should stop when
canceled writes `task.check()!` where stopping is safe. That one call
both yields and delivers a cancel. A debug build's watchdog, reporting
a canceled task still running after a while, is planned.

## What may cross cores

A task or an actor may run on another core, so what it takes must be safe
there. The checker derives two facts for every type:

- **sends:** the value can be handed whole to another thread.
- **syncs:** another thread may read the value through a view while this
  one also reads it.

| Type | sends | syncs |
|---|---|---|
| plain data, `String`, `List[T]`, `^T`, objects and enums | when every part sends | when every part syncs |
| `?T` (a read view), `[]T` | when `T` syncs | when `T` syncs |
| `!T` (a write view), `![]T` | when `T` sends | never |
| `*T` and `~T` of a type that is not synchronized, `Cell[T]`, `Signal[T]` | never | never |
| a function value, `fun(A) -> R` or `sub(A)`: a named function's address | yes | yes |
| a callable view `?fun`, which may view a stack closure's captures; an owned closure `*fun` or `~fun` | never | never |
| `*Cell[T]`, for a one-word plain `T` | yes | yes |
| `*Chan[T]` | when `T` sends | when `T` sends |
| `*Actor[T]` | yes | yes |
| `Task[T]` | when `T` and its views send | never |
| a Zig-backed type | as declared | as declared |

A task's argument is given to it, moved (`<x`) or copied, when its type
sends. Otherwise it is passed as a view: a read view (`?x`) when its type syncs, and a
write view (`!x`) when its type sends. A closure called as a task follows the
same rules for its captures. What a task gives goes back to the task
that waits for it, so its type sends, as `par.map`'s values and an
actor call's result do; a local task's result stays on its thread and
need not.

A function a library calls from many tasks at once needs no mark on its
type. The checker reads the requirement from the library's body, as it
reads what a generic function needs of its type parameters, and checks
the closure where the library is called, with the closure in hand:
- `par.map`'s body gives `f` to several tasks at once, so the closure
  passed to `par.map` must sync: its captures sync, and it captures
  nothing with `!`;
- `http.serve` gives every connection's task the one handler, so, as
  with `par.map`, its captures must sync and none is a write view.

A closure that breaks the rule is rejected where it is passed:

```text
par.map(?docs, |!counts, d| tally(!counts, d))
# error: `par.map` calls the closure on several tasks at once, and
#   `|!counts|` makes a write view of `counts`, which no two tasks may hold at once
```

The checker types `par.map`, `par.each`, `par.workers`, and
`http.serve` itself: each takes a closure written in the call, whose
captures it sees, or a function's name. A general rule that reads the requirement from a
library's body is not built.

A function value stored in a field and called from many tasks later is
checked where it is stored, as a closure placed in an owned home is.

A `*T` of a type that is not synchronized never crosses, because its
count is not atomic. It is confined
to one task, not one thread, so the runtime may move a whole task
between cores. That requires the runtime to hold no per-thread state
across a point where a task may wait. Its drop queue, drop depth, and
print nesting move into each task's context (`TaskState`). Moving a `List` to another
core frees it there, so the program's allocator is thread-safe.

## Local tasks

A task given a value, or a view of one, that does not cross, where it would
otherwise be rejected, is *local*: it is pinned to the thread of the
task that makes it, and that task is pinned there too, from then on.
What stays on one thread is then shared by tasks that run on that one
thread only, so the `*T` and `~T` counts, a `Cell` of more than one
word, a `Signal`, and a function's captures are never touched by two
cores at once. The tasks take turns at their waits and yield checks, as
any tasks on one worker do. So a GUI program's `*T`, `Cell`, and
`Signal` code can use `&`.

- **Implicit.** The checker makes a task local when its arguments or
  self hold such a value (`sema.localBlocker`), and records it; nothing
  marks it in the source, as nothing marks how a `Cell` is kept safe.
  `rig check --tasks` lists each local task and what pins it: the
  argument, and the type in it that stays on one thread.
- **What still stops it.** A set of tasks, a task or a write view passed
  as a read view, and a function passed as a read view, which may make a
  write view of what it captures (a closure literal written in the task's call among them, as
  `?f` is), are not held by two tasks at once even on one thread. A
  channel's elements go to any task that holds a handle of it, so they
  must cross whoever holds the channel.
- **The scheduler.** A pinned fiber has a home worker. When it is ready
  it waits in that worker's pinned queue, never in a ring or the global
  queue, so no other worker steals it; the worker takes its pinned
  fibers and its ring by turns. A wake from another worker or thread
  puts the fiber in its home's queue and kicks the home's poller if it
  sleeps. A local task waited for at once still runs by handoff, on the
  same worker.
- **The cost.** Local tasks share one core: they give concurrency, not
  parallelism. A task that should run on another core is passed values
  that cross: a `*Cell` of one word, a `Chan`, an actor, or a copy.

## Synchronized types

A `Cell` of one word, `Chan[T]`, and `Actor[T]` are *synchronized*:
they are changed by many tasks at once. They follow CORE sentence 9 as
any `Cell` does, with one difference. (A separate `Atomic[T]` was folded
into `Cell`: a counter or a flag is a Cell of one word.)

- **The same as any `Cell`:**
  - each lives only behind `*`: `*Cell(0)`, `*Chan[Job](64)`,
    `*Actor(Rooms(...))`;
  - each holder has a handle of its own, made with `+`;
  - a change is a marked call through a handle you hold: `!hits.add(1)`,
    `!jobs.send(<j)!`, `!rooms.join(r, w)`;
  - a read view, `?hits`, only reads: `hits.get()`. `?` changes nothing
    here as everywhere.
- **The difference:** a `*` over a synchronized value counts its handles
  atomically, so the handle may cross cores. A `*Cell` of more than one
  word stays confined to one task.

So CORE sentence 9's list of what may be shared gains `Chan` and
`Actor`, and no rule changes.

A synchronized value is never a local, a parameter, or an element by
value, as a `Cell` isn't. Lowering never copies a Cell of one word into
a read view. Each of its operations is sequentially consistent, so user
code still has no data races and sees sequential consistency.

A module-level `*Cell` of one word or `*Chan` carries no view, so actors
and tasks anywhere may use it, through a handle of their own.

## Actors

**Making one** (built). `*Actor(Counter(hits: 0))` moves the value into a task
of its own and gives a `*Actor[Counter]`, a handle to it. Any object
whose fields move and carry no view can be an actor; nothing in its
declaration changes.

The handle is counted atomically:
- `+rooms` makes another, for a task or core of its own;
- `?rooms` makes a read view of one, for tasks that end before it;
- `~rooms` is a weak handle.

The actor lives until its last handle is dropped and it has answered
every message it took: the task draining its mailbox holds a handle of
its own. Its value then drops where that last handle goes.

**Calling one** (built). A method called through the handle is a
message, and the call waits for the answer.

- A `?@` method is called bare, through a handle or a read view of one:
  `rooms.count()`.
- A `!@` method is marked, and needs a handle you hold:
  `!rooms.leave(r, w)`, or `(!rooms).join(r, w)` where its `Bool` value is used.
  Through `?rooms` it is rejected, since `?` changes nothing.
- A `<@` method cannot be called through a handle.
- A method whose signature has `keeps` or `from` cannot be called through
  a handle: the actor holds no view, and a result never views its state.
- With `&`, the call gives a `Task` and the caller does not wait.
- `time.within` around the call, or the task making it, sets its
  deadline; a call has no deadline of its own.

**Arguments.** An argument moves or is copied. A call may also pass a
read view of a value that shares, `rooms.log(?line)`. A call of a method that can fail
is withdrawn when it has not started and its caller is canceled or its
deadline passes, and fails with `task.Error.canceled` or `task.Error.timeout`. A
method that has started runs to its end, and its caller waits for it.

Canceling a caller never interrupts a method partway. An actor's state
is left half-changed only by that method's own error, which its
`errdefer`s restore.

**Order.** An actor runs one method at a time, each to its end. So its
state between two lines of one method is never seen by anyone else, but
its state between two calls from a client can change: check-then-act
across two messages is a race, and belongs in one method. Messages from
one sender run in the order sent.

**Mailbox.**
- A waiting call needs no bound, because its suspended caller is the
  backpressure. Its message and reply slot live in the caller's frame.
- A call made with `&` takes a slot of the actor's bounded mailbox when
  its `Task` is made, and waits for one if none is free.

**The idle path** (built). When an actor is idle (not running, not
scheduled, and with an empty mailbox), a caller takes it with one atomic
step and runs the method on its own core, with no queue and no switch.
A supervised actor is never taken so: its methods run on its own task,
which lists the tasks a method starts apart from its caller's, so after
a panic its value is made again only once they have ended.
The method still runs as the actor:
- its cancel state, deadline, and isolate are the actor's, not the
  caller's, so a canceled caller cannot interrupt it;
- the call is made only when the caller's stack has at least the room
  the method is promised on its own task: the most stack the compiler
  proves the method takes with all it calls (the bound dense stacks
  use, recorded per call), or else the 64 MiB every task is promised,
  which a task, or `main`, has left while it has used no more than the
  1 MiB its stack holds past them. A method that keeps within its
  promise never runs short inline; one with no proven bound that needs
  more than 64 MiB may run short inline where its own task, with up to
  1 MiB more, would not;
- a call through a handle to the same actor type counts as recursion in
  the stack analysis, once there is one.

Afterwards the caller hands any messages that arrived to the actor's
own task rather than serving them itself. An idle actor called this way
is a fair mutex with deadlock detection, so Rig needs no `Mutex`.

**Deadlock** (built). Actors are not reentrant: a `!@` method holds its
write view while it waits, so a call back into the same actor cannot
run. A cycle of waiting calls is a deadlock.
- Every waiter publishes the one thing it waits on, with a sequentially
  consistent store, and then walks the chain from there. An actor whose
  method's fiber blocks leads on to that fiber's wait.
- So the call that would close a cycle finds it, even when two cores
  close it at once, and panics naming it:
  `Bank.pay -> Ledger.post -> Bank.balance`. A call that waits into a
  cycle it is not on finds and names the same cycle. A deadlock is a bug, and
  Rig's bugs panic, so actor calls stay infallible. The panic stops
  at the nearest boundary, so it fails one request, not the server,
  once a panic in an actor's method fails its caller (Failure).
- This is exact for waits on one thing: a task, an actor call, or a
  set's next result, which is stuck only when every task left in the
  set is. A wait on any of several channels is not covered; a debug
  dump of what every task waits on covers those.
- Only a program that makes actors is watched: the tasks a task waits
  on are its own, so every cycle passes through an actor.
- A lint over which actor types call each other warns before the
  program runs.

## Failure

**Errors stay values.** `Task[T!]` gives back exactly the call's error
set, with no wrapping: no `AggregateException`, no `ExecutionException`.
`task.Error.canceled` and `task.Error.timeout` are in that set when the call can meet them, as
ordinary members (see "Cancellation").

**A panic is a bug, and it ends the smallest part of the program that
holds the damage.** A panic stops at the nearest *boundary*. The
frames between stop where they stand: the tasks started under the
boundary are canceled and waited for, since they may point into those
frames, and what the frames own stays allocated, since a value one of
them moved into a shared `Cell` must stay valid. Their drops and
`defer`s do not run: Zig, which Rig compiles to, has no unwinding, and
running them would cost every owned value a record on the normal path.
A task's panic passes to its owner, at its wait or drop, up to the
boundary. Three things are boundaries:

- **`main`.** A panic that reaches it ends the program, with
  status 134. A program with no other boundary ends where the panic
  stands, with no unwinding.
- **`task.isolate(f)`** (built) runs `f` and gives `T!` with
  `task.Error.panicked` in the set; its message and location go to
  stderr, and become the error's data once errors carry data. `f` is given no write view of anything outside it, so everything a panic in `f` could
  have half-changed is `f`'s own, and is abandoned: what survives is
  either untouched or was only read. `http.serve` runs each request
  this way, so a bug fails that request with a 500, stops its tasks,
  which close their files as they end, and leaves every other request
  running. What the handler's own frames hold stays: its memory, and
  any file or socket it had open.
- **An actor** (built). An actor owns its state, so a panic in one of
  its methods kills that actor: its state, possibly half-changed, is
  abandoned, not dropped, and never served again. The caller waiting on
  that method panics too, as an Erlang link does, failing the caller's
  own request rather than handing it an error it cannot reason about.
  A method run on the actor's own task stops the panic there; one run
  inline panics in the caller as it stands, ending every actor the
  caller runs a method of. The tasks a method on the actor's own task
  started are canceled and waited for before its caller goes on, since
  they may view the method's frames or its caller's. A queued or later call to an actor that has
  died panics in its caller, naming the method that ended it. A panic
  that ends the program is the one it reports: it takes the report
  before the actors it ends answer their callers, whose own panics wait
  for it.

Why this is sound without a runtime that knows the heap: views point only
from tasks into their places, never the other way. So when a boundary's
frames are left, nothing that survives points into them, and anything
outside the boundary that the dead code touched was only read.

**Supervision** restarts what died. `*Actor.supervised(*|| Rooms(...))`
(built) makes an actor that starts again from the function when it
dies; the function is an owned closure, since the actor keeps it.
Calls that had not started wait for the new actor; the call that was
running when it died panics in its caller. `restarts: n, per: s` (seconds)
limits the restarts in a window, past which the actor dies for good.
`task.supervise(f, restarts: n, per: s)` (built) does the same for a
function: it runs `f` isolated, restarts it on an error or a panic, and
gives up past a limit of restarts in a window.

**What this does not protect.** A task that panics between two related
`!hits.add(...)` calls leaves them out of step, as in any concurrent
system. An invariant that spans several values belongs in an actor,
which a panic cannot leave half-changed.

**A panic while a boundary stops its tasks**, in one of those tasks, is
reported, and that task ends where it stands, as any under the boundary
does.

**Bad input needn't panic.** Every operation that panics on bad input
(an index, an overflow, a division) has a form that returns an optional
or an error, so a server never needs to panic on input it does not
trust. `std.http`'s pre-fork mode (several processes on one port,
restarted by a small parent) remains, as defence in depth.

## The library

**First wave, shipped with tasks:**
- `Tasks[T]`, `task.all`, `par.map`, `par.each`, and `par.workers`;
- `time.sleep`, deadlines, and `time.within(d, || ...)`, a deadline over
  a block of calls;
- `task.check()!` and `task.isolate`;
- a `*Cell` of one word, because a counter should cost an atomic add,
  not a message.

**Second wave:**
- `*Chan[T]`, a bounded channel, shared through handles as a `*Cell` of
  one word is (built);
- `select` over channel operations, which commits exactly one arm
  atomically, CML-style, so a message is never taken by an arm that then
  loses (built: `match task.select(got: !a.on_recv(), put: !b.on_send(<x), late: time.after(ms: 50))!`,
  whose value's variant is the winner's name, its body run in the enclosing scope),
  and over a task's end, `done: ?t.on_end()`, which makes a view of the task and
  leaves it to its holder, so a race of tasks is a select of their ends
  (built), and `task.poll(...)`, the same arms committed only if one can
  complete now, else `none`, which never parks (built; matching its
  `none =>` beside the arms waits on `match` of an optional);
- `task.supervise` and `*Actor.supervised`.

**Not planned:** a `Mutex`, which an idle actor already is, and a
thread-safe counted handle. Each is added only if a program shows the
need.

## The engine

The reviews agree on what makes a runtime fast and solid: Tokio is fast
because of its scheduler, not because its tasks are stackless. Rig's
tasks are fibers, each on a stack of its own, run by one worker thread
per core. The workers keep ready tasks in rings and steal from each
other; each sleeps in a poller of its own, kqueue or epoll, which also
serves its timers; a long loop or a recursive function yields to the
tasks waiting behind it; and a call that blocks its thread runs on a
blocking pool. What each mechanism is, how the increments built it, and
what it measures are in [docs/internals/scheduler.md](../internals/scheduler.md);
the numbers against Tokio and Go are in
[docs/launch/benchmarks.md](../launch/benchmarks.md).

**How a long computation is stopped.** Each target has one way, and
the compiler chooses it; a program never does. On x86-64 Linux and
arm64 macOS, a signal from a monitor thread stops a task that has run a
slice while other work waits, so loops run with no checks
([records/2026-11/preempt/](../history/records/2026-11/preempt/design.md)).
Elsewhere the compiler puts yield checks in every loop and on every
cycle of recursive calls. The seeded runs of `rig test` and `rig run`,
and a program that makes local tasks, keep the checks everywhere, since a
seed's interleavings must not depend on time and local tasks take turns
at the checks.
*Planned:* the signal on every target that can interrupt a thread
(Linux arm64, Windows by suspending the thread), and the checks only
where none can, as in WebAssembly and freestanding code
([ROADMAP](../ROADMAP.md), "Concurrency").

**One `&` for every kind of task.** A connection handler, an actor's
method, a pipeline's stage, and a divide-and-conquer split are all
`f()&` and `>t` on one scheduler. Fork-join at no cost under the same
`&`, an unstarted awaited task run on its waiter's stack, is planned
([ROADMAP](../ROADMAP.md), "Tasks as small and as cheap as the best
runtimes'").

Rig has its own scheduler, since Zig 0.17's evented backends are not a
foundation ([the record](../history/records/2026-11/concurrency-design-decisions.md),
"Why Rig has its own scheduler"). Zig code that a program calls runs on
a `Threaded` instance of `std.Io` on the calling thread, which runs no
tasks.

**The memory model.** User code has no data races, and the operations
of a Cell of one word are sequentially consistent, so a program sees sequential
consistency. The edges that order it:
- a task's start after the call that made it;
- a task's end before the `wait` that returns its result;
- a message's send before the method it starts;
- a method's return before its caller resumes;
- taking an idle actor before its method runs inline;
- a cancel request before the `task.Error.canceled` it causes.

**The target** is measured, not assumed, on Linux and macOS, against
Tokio and Go (bench/tasks, bench/actors, bench/net, bench/http):
- an HTTP server's requests per second and p99 latency;
- an actor round trip;
- fan-out and fan-in of CPU-bound work;
- memory for idle tasks and idle connections.

Rig trails in memory per task, and the design says so: a task holds at
least a page of stack, against Tokio's hundreds of bytes. An HTTP
connection that waits for its next request holds no buffer (its worker
hands it one per request) and waits on a dense stack, so on the Mac an
idle connection costs less than hyper's or Go's, page tables included.
Smaller committed stacks and io_uring buffer rings are measured work
beyond that, not a promise. Where else Rig trails, loopback round trips
and fork-join against Rayon, is on the
[benchmarks page](../launch/benchmarks.md).

## Proof obligations

These fit the existing λRig work in `formal/`, in this order:

1. data-race freedom of the crossing facts and synchronized types, with
   threads in the machine and fork as a step;
2. no value that carries a view is leaked;
3. no orphans: live tasks form a tree rooted in live frames;
4. deadlock detection is exact for waits on one thing;
5. after a cancel, every fallible waiting point fails;
6. stopping at a boundary frees nothing a surviving task can reach, and
   nothing outside the boundary that its code could change.

What is proved, what is model-checked, and what is next, with the names
of the theorems, is in [formal/README.md](../../formal/README.md),
"Tasks and waits" and "Model checks of the runtime".

## Decisions

The model's fourteen decisions, each answered *Yes* by the owner, are
in [the record](../history/records/2026-11/concurrency-design-decisions.md),
"Decisions". Each is stated above as a rule.
