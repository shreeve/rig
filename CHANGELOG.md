# Changelog

What changed in Rig in every release, from v0.1.0 to the latest, newest
first. An entry "Unreleased",
when there is one, lists what `main` carries beyond the last tag; each
release's notes, its summary, are in [docs/releases/](docs/releases/)
(from v0.3.0),
0.7.3's in [docs/releases/v0.7.3.md](docs/releases/v0.7.3.md). The
"Breaking" and "Upgrading" sections go with the migration guide,
[docs/MIGRATING-0.3.md](docs/MIGRATING-0.3.md), whose last section,
"From 0.4 to 0.5", takes a 0.4 program to 0.5.0 with
`tools/migrate-0.5.py`, and [docs/MIGRATING-0.6.md](docs/MIGRATING-0.6.md)
takes a 0.5 program to 0.6.0 with `tools/migrate-0.6.py`, and
[docs/MIGRATING-0.7.md](docs/MIGRATING-0.7.md) takes a 0.6 program to
0.7.0 with `tools/migrate-0.7.py` (a dry run unless `--apply` is given;
`--once-steps=off` skips its once-only rewrites, and `--rig BIN` names
the `rig` to check with).
[HANDOFF](HANDOFF.md) says where the work stands, and
[docs/ROADMAP.md](docs/ROADMAP.md) keeps what was planned and not built.

## Unreleased

The version stays 0.7.14. Rig is in maintenance ([ROADMAP](docs/ROADMAP.md)), and no release is planned for what follows: it changes the reference checker and tests, and nothing in `rig`.

### Tests and checks

- The reference checker sees three things it missed in 0.7.14, all of which the compiler refuses: a change of what a `for` walks, or of what the elements it gives view, except where a `break` follows the change; the same for an array walked through a view or a handle; and, in `k.r[0]` or `m[0].r[0]`, the read of the view `r` out of `k` or `m`.
- `test/search/` holds the generators and judges that searched 0.7.14 for wrong verdicts, with the faults that try the judges ([its README](test/search/README.md)). The suite doesn't run them. The smallest programs are eleven refusals and their accepted twins in `test/rig/ownership-same-storage.rig.test`.

## v0.7.14 (2026-12-25)

The summary is in [docs/releases/v0.7.14.md](docs/releases/v0.7.14.md).

> **Safety release.** 0.7.14 closes one memory-safety hole. After a line that moves a name to itself, `t = <t`, a program could read what `t` viewed once that was
> changed or gone ([advisory](docs/advisories/2026-12-25-name-moved-to-itself.md)). Every release from 0.4.0 through 0.7.13 has it.

### Breaking

- **What a name views stays viewed up to a line that moves the name to itself.** `t = <t` counted as if `t` first got a new value, so the old `t` was unused before the line, and what it views could be changed, replaced, moved, or dropped there. Now the line is a use of the old `t`, as the SPEC says of every assignment: it evaluates its value first. The error is the usual one, "cannot reassign `s` while a read view of it is still in use". The same holds for `t = (<t)`, for the line with a type written, for the line in a branch, an arm of a `match`, or a loop, and for every name that is a view or holds one. Delete the line; [MIGRATING-0.7](docs/MIGRATING-0.7.md#from-0713-to-0714) has the rewrites.

### Tests and checks

- The reference checker, our second one, counts a slice that a call's value holds as a view of what the call was given, also where a part of the slice is viewed again. Since 0.7.0 or earlier it did not. No program is newly refused by `rig`: the reference is no part of it.
- Six tests hold two lines of the compiler that no test held: what a wait gives, `>t`, is a view that the rest of its statement still uses, and where a wait fails, only the views that its value held end. The compiler was right; with either line broken on purpose, no test had failed.
- Three tests of `std.net` and `std.http` wait for the operating system itself, no longer for a seeded clock that runs ahead of it. Under load they could fail with no fault in Rig.

## v0.7.13 (2026-12-25)

### Breaking

- **An error passed on with `!` does not drop a task that can fail unasked.** Where a `!` left the function, each task still held was canceled and dropped, and its own error with it, with no message. Now the `!` is an error: "the task `u` can fail, and an error passed on by this `!` drops it, so its own error would be lost". Write `errdefer <u` on the line after `u` is declared; the message names the line. A set, `Tasks[T!]`, is held to the same, and so is a `T` of a generic body. A task made or moved before a `!` of the same statement, `pair(<t, g()!)`, has no such line: bind `g()!` first. A task held in a List, an optional, a field, or an enum's payload drops with its holder, unasked, as before.

- **A task that gives a write view stays where it is bound, inside a closure too.** A closure that is called once may take `t` of `t = pick(!x)&`, `|<t|`, and waits for it there. 0.7.12 also let it move the task on, `u = <t` or `[<t]`, and let a closure that is not known to be called once take it, `f = |<t| 1`. Both are errors now, in a generic body too, where an associated type makes the task's value a write view. In such a body a List that is made with the task in it, `[o.same(<v)&]`, was accepted as well, and is an error now. We know of no unsafe program that 0.7.12 accepted here; the rule is written down now, and the compiler holds to it.

### Added

- **`task.all` takes one task that gives a write view.** `w, n = task.all(pick(!x)&, count(?y)&)` was refused. Now `w` is the write view, and keeps every view that the call's tasks were given until its last use.
- **`errdefer <u` gives `u` up where an error leaves the function.** Alone on its line, straight after `u` is declared, it names the drop that comes there anyway. It runs nothing, adds nothing to the program, and changes no order. It answers for a `!`, and for a `return` whose every value is surely an error; a `return` that may succeed asks for `<u` or `>u!` as before. It covers the parameters of a function too, as its first lines, and the names a loop, an `as`, or a match arm binds, as the first line of their block. An `errdefer` with any other body that moves or drops a name of the function is refused as before, and the message offers this line.

### Fixed

- Where the wait for a task that gives a `(!X)!` fails, `w = >t catch |e| ...`, the handler may use what the task was given: it has ended, and gave no view. It was refused.
- A `defer` or `errdefer` refused for moving a name is one error. Where the name was moved by the end of the scope too, a second one said that it "was moved" there.
- **`task.select` and `task.poll` take ready arms by turns, whatever else the program does.** One counter picked the arm to try first, and every send, receive, and other select of the program moved it on too. In a loop that also sends once a round, one of two arms that were always ready could win every time, and the other was never taken. Now each task keeps the turn of each of its selects: an arm that is ready is passed over at most once for each other arm before it is taken. There are no strict turns where a program starts a new task for each select, nor where one task runs a select on more than 32 different sets of channels in turn.
- **Of the tasks a `task.select` waits for, the first to end wins**, as SPEC says. Where several had ended before the selecting task ran again, the arm named first won.
- A type such as `List[Task[Int!]]` or `Tasks[Int!]` in a body is no way out of the function. Its `!` was counted as one, so where an `errdefer` reads a value, a change of that value after the last real `!` could be refused. A `?` in a type, `$size(Int?)`, is no way out either: where a `defer` reads `s`, and `s` is moved and given a new value after the last real `?` or `!`, such a type between the two made it a use after move.

### Documented

Nothing changes in what a program does; the SPEC says now what it left out.

- **What a deferred body may take with `<`:** `defer <u.a` and `defer <l[0]` take an optional out of a field or an element, which leaves `none`; out of a parameter or a captured name that the body owns they take nothing.
- **A List or an array that is dropped drops its elements last first,** and so does `!l.clear()`.
- **Which of several waiting tasks gets a channel's next value is not said:** it may be any of them.
- **The order of a channel's values:** they come out in the order they were sent, also where different tasks send them one after the other. No task is promised a fair share of a channel.

## v0.7.12 (2026-12-25)

The summary is in [docs/releases/v0.7.12.md](docs/releases/v0.7.12.md). [docs/MIGRATING-0.7.md](docs/MIGRATING-0.7.md#from-0711-to-0712) has a
program and the rewrite for each thing under "Breaking".

> **Safety release.** 0.7.12 closes three memory-safety holes. A task that was given a `(!X)?`, or an associated type that is a write
> view, could write to a value while other code still read it ([advisory](docs/advisories/2026-12-25-task-that-writes.md)). Generic code
> could read a value beside an item of it that is a write view, `type Item` as `!X` ([advisory](docs/advisories/2026-12-25-item-that-is-a-write-view.md)). And an `errdefer` that
> assigns to a name was counted on ways out that succeed, so a `defer` could read or write freed memory ([advisory](docs/advisories/2026-12-25-which-ways-out-fail.md)).
> The same advisory has a failure that was reported as success, a wrong result that harms no memory by itself.
> The first two are in every release from 0.3.0, the third in every release from 0.1.0.

### Breaking

- **A task that can fail, held by a name, is settled on every path** that ends its scope, leaves it by `return`, `break`, `continue`, or `x?`, or writes over it. That covers a task or a set of tasks that the name holds itself. Two things still drop one with no message: an error passed on with `!`, until 0.7.13, and a value that holds the task (a List, a Map, an array, an optional, a field, or an enum's payload), whenever that value drops it: at its end, when it is cleared, or when something else is written in the task's place. A `Task[T!]` or `Tasks[T!]` dropped where its scope ends was an error only where every path dropped it. With a wait in one branch, one `match` arm, a loop's body before a `break`, or the right side of `and`, `or`, `??`, or `catch`, the other path dropped the task. Its error was lost with no message. Now it is an error where the task is made, with a note at the wait: ``the task `y` can fail, and some path drops it where its scope ends without waiting for it, so its error would be lost there: wait for it there too, `>y!`, or throw it away there, `<y` ``. A `select` with a time limit is the common case: `.late => -2` becomes a block with `<t` and `-2`. A generic body is held to the same for its `T`, and the call is refused. A view of the task neither settles it nor owes anything.
- **A task that can fail is not written over while it is held.** `y = f(2)&` over a `y` that was not waited for dropped the first task and its error. It did so through a write view of `y` too. Wait for the first (`>y!`) or throw it away (`<y`) before the new one. A task held inside another value (a List, a Map, an array, an optional, a field, or an enum's payload) is asked about only once it is taken out as a task by itself, by a name, a call, a loop, an `as`, a `match`, or `??`.
- **A `return`, `break`, `continue`, or `x?` does not drop a task that can fail.** It is an error where the path leaves: ``the task `t` can fail, and this `return` drops it without waiting for it, so its error would be lost: before the `return`, wait for it, `>t!`, or throw it away, `<t` ``. `<t` cancels the task, as leaving did. Two hidden ways out count too. A later part of a condition fails, `if <o as t and n > 0`: ask the second part inside. An argument leaves after a task was made for an earlier one, `f(g()&, x?)`: give `x?` a name first.
- **A task that can fail and has no name is not dropped.** `_ = f(9)&`, `_, n = pair()`, and `look(?mk())` dropped the task with no message. So did a `_` that takes one: in a loop over a list the loop takes, `for _ in <l`; in `if <o as _`; and in a `match` or `matches` that takes its subject and leaves out the field with the task, `.one(:n)` or `.one`. Name it, then wait for it or throw it away. Only `<` throws a task away: `<mk()`, `<t`, or `_ = <t`.
- **A last value that is an error is rejected in a function that gives an optional error too.** In a function that gives `(Bad?)!`, the last line `Bad.no` was checked as a result, and the program left with a failure. It is an error now, as for every other `T!` and as the SPEC says: ``an error value meets `Bad?!` only as the operand of `return`: write `return Bad.no`; to give it as the result, hold it first, `x: Bad? = Bad.no` ``. A bare `.no` as the last value is refused in the same way: ``name its set, `return Bad.no` ``.
- **In such a function, three forms of `return` that did fail are rejected, as they are in every other `T!`.** `return .no` names no set: write `return Bad.no`. `return w ?? Bad.no`, with a `w: Bad?`, has the error deeper inside: give it a name first, `e = w ?? Bad.no`, then `return e`. `return e`, with an `e: ?Bad`, returns a view of an error: write `return +e`, a copy.
- **What a task may write through, and what an associated type may be, is asked at any depth.** A task that is given a `(!X)?`, or an associated type that is a write view, stays where it is bound, as one given a `!X` does: ``this task holds a write view while it runs, so it stays where it is bound: `t = opt(some(!a))&`, then `>t` ``. An actor's method takes no `(!X)?`. A generic body that views `m` while it holds a write view that came from `m` is refused where it is called.
- **An `errdefer` counts only where the function fails.** A function that was right only if its `errdefer` had run on a way out that succeeds is refused, with the error that the way out has without it: ``cannot reassign `a` while a read view of it is still in use``, ``cannot drop `a` while a read view of it is still in use``, or ``use of `a` after move``.
- **Safe forms that are refused with these.** We found them by trying forms one by one, and there may be more. A task that is given a `(!X)?` and is put in a field, a list, or an optional, taken from `x if c else y`, moved, or given to a call, though it is waited for before anyone reads the value: write `t = opt(some(!a))&`, then `>t`, or give the task the value itself; where it only reads, give it a `?a`. Any call to an actor that is given a `(!X)?`, `!c.grow(some(!a))`: write a method that takes the value and gives it back, `a = !c.grown(<a)`, or one that takes a `?X`. A task that only reads, through a write view that a function passed on, `l = rd(ident(!p))&`: write `l = rd(?p)&`. A generic body that looks at `m` while it holds a write view that came from `m`, and is done looking before it uses that: look first. And a value that is moved only where the `return` fails, `return 1 if ok else gone(<a)`, in a function whose `errdefer` assigns to a name: write `if ok` with `return 1`, and then `return gone(<a)`.
- **A function type is a level of nesting too.** An instance whose type arguments nest more than 24 deep was refused only where Lists, optionals, handles, and generic types nest. Now each function type counts as one level, as the SPEC says of any type, with the same error: "leads to instances of generic types whose type arguments nest more than 24 deep". Without it, a generic that names itself at `fun(T) -> T` never reached the limit.

### Added

- **A task that writes can be thrown away.** After `t = fill(!xs)&`, a statement `<t` was refused, "only waited for or canceled where it is bound", though it is what the message for a lost error says to write. Now `<t`, alone on its line where `t` is bound, ends the task as the end of its scope does: one that can fail is canceled, any is waited for, and `xs` is free again after it. The task still goes nowhere else: `u = <t`, `f(<t)`, and `return <t` stay errors, and a deferred body drops only a task it started itself.
- **A method may bound its type's parameters by any API.** `fun Bag[T: Copy].out(?@) -> T`, declared outside the type's body, was an error for `Copy`, `Clone`, `Owned`, `Sends`, and `Syncs`. Only the type could ask for them, and then no `Bag` could hold what lacks them. Now a `Bag[String]` is a type like any other, and only a use of `out` on it is refused, where it is written: `` `Bag[String].out` needs `T: Copy`, and `String` cannot be copied ``. Nothing else about the type changes. An error that a type lacks a bound also offers the method's own: ``or bound this method alone, `fun Bag[T: Copy].out` ``. Such a method meets no API, and is no loop's `next`; `add Bag[T: Copy]: Shape` gives an API under a bound.
- **What such a method asks of a type is told where the method is used,** and no more at every instance of its type. So is an array of `T`s, or a frame that holds one, that is too large for the stack.

### Fixed

- **Each way out of a function is checked for what runs on it.** `errdefer v = "failed"` counted as done on `return 1 if ok else Bad.no`, on a `return` that cannot fail, and on `o?`, so what `v` viewed could be freed and then read by a `defer`. Where a `return` may do either, both are checked.
- **A failure is never reported as success.** In a function that gives an optional error, `(E?)!`, `return e` with an `e` of a set with a payload, of a union that holds one, or of type `error` gave the caller the error as a good result: also `num() catch |e| return e`. It fails now, as the SPEC says.
- `return e` with an `e: Bad?` in a function that gives `(Bad?)!` succeeds, and the check takes it so: it was refused where only a failure would have harmed.
- **The compiler stops where it has no answer.** A question about a type that finds none is never answered "no". Where a careful answer is safe by itself, the compiler takes it. Anywhere else the program is an error in every build, with a text of its own, seven in all. Before, two of these questions could go unnoticed, or stop with "internal error: a `$plain` that is not known". No program is known that shows one of the new errors.
- **A method with a bound of its own that asks `$plain(M.Item)` builds,** wherever the function it asks through is declared. New in 0.7.10, a known limit of 0.7.11.
- **A closure written in a call by an API's name builds,** `Go.go(x, |q| q + 1)`, also for another module's API, `lib.Go.go(...)`, and in a generic body. `rig check` accepted it, and Zig stopped the build. A known limit of 0.7.11.
- **`rig check` ends for a generic that names itself at a type growing fast.** `next: *Grow[Pair[T, T]]?` in a `Grow[T]`, a call of `f[Pair[T, T]]` in `f[T]`, or an associated type that names another twice doubles the type at each level, and the check ran on without end before it reached the limit of 24. Each is refused at once, with the error that `*Grow[T?]` always had. A known limit of 0.7.11.
- `task.isolate` and `task.supervise` say why a closure's value has no type. A release build stopped with an internal error, though `rig check` had accepted the program.
- `x[nowhere]` and `x[Task[Int!]]` on an `x` that has no elements are errors: ``cannot index a value of type `Int` ``. `rig check` accepted them, and Zig stopped the build.
- A pattern that names a member its error set does not have is an error also where the subject is a union of sets, or any `error`: ``no variant `badq` on enum `E` ``. With fields, `E.badq(at)`, `rig check` accepted it, and Zig stopped the build.
- A method that does not fit an API of another module has that error. A call that then asked for the API's associated type stopped `rig check` with an internal error.
- A call that can fail and is not handled has that one error. What uses its result has none that only follows from it.
- Text over several lines left open in a slot of a template, ``print(`a{size("""``, has its error. `rig check` crashed.
- No message names a type `invalid`: a type made with a part that is not known is not known itself.
- Bounds of the type's parameter in the brackets of a method in its body, `fun out[T: Copy](?@)`, are one error, which shows the method declared outside the body.
- Where several instances with two type parameters or more break a rule of a generic body, each is reported, not the first alone.
- **Two additions to one type are judged alike in either order.** Where `add Int: First` takes `First`'s default `f` and `add Int: Second` writes its own `f`, the two were refused with `First` first and accepted with `Second` first. Both are accepted now, and each API runs its own `f`. `1.f()` stays an error, since it could mean either.
- `rig check` ends for a type that contains itself by value, with the error that says so. It ran out of stack, or never ended, where such a type is also in a module's constant, laid out by `exact`, a function's options, or viewed as a call's result. The error about an error set that contains itself stands once, and names the field: ``write `cause: ^E` ``.
- The channel examples of the SPEC and the guides close the channel with `defer !ch.close()`, the producer's first line. They closed it on the last line, so where the producer failed before it, the consumer waited forever. In the guide's line of two tasks, `main` now waits for the last one first, for the same reason. And the two echo examples, in STD and CONCURRENCY, stop reading where the connection has ended: where `echo` failed after its read, their loop went round and round, and its error was not seen.

### Release gates

- `wrong` is new: it breaks each program of the repository three ways, and each with an associated type in every place in turn too, and holds `rig check` against the last release's.
- `guards` is red where it could not time every pass on a quiet machine. It could end green without.
- `proj` holds the programs whose emitted Zig differs from the last release's against a list with the exact lines, `tools/release/proj/emitted`. A named program still turns it red, and only the owner accepts it, in their own words. 0.7.12 names one, `examples/generics.rig`: three added lines and none changed, a check while Zig compiles of the types that `larger` is built with. No code that runs comes from them.

## v0.7.11 (2026-12-24)

> **Safety release.** 0.7.11 closes six memory-safety holes. A task that
> can fail, given to a generic function that takes a `Task[T]`, made `T` a value
> or an error, `String!`, which the compiler took for plain data: a text could be
> freed twice, and an error's fields read through a pointer that was never set.
> This one is in every release, 0.1.0 through 0.7.10
> ([advisory](docs/advisories/2026-12-24-task-that-can-fail-as-t.md)). Tasks could share
> a `*Cell` of an error set, of a generic enum, or of an enum with a variant
> written `b()`, whose handles are not counted in one step, so the Cell could be
> freed while a task used it. And where an API builds on two others that each
> declare a method of one name, a type's method was held against the first of the
> two only: a call through the second could read freed memory, or free it twice.
> Where a type writes a method that an API declares with two bounds,
> `go[M: Mk + Mj]`, a call through the API could run the other bound's method, and
> give a wrong result or read freed memory. And where an API's body asks `$plain`
> and a type writes that method itself, a call could take the answer about one
> associated type for that about another, and free a value twice. These five are in
> every release, 0.3.0 through 0.7.10
> ([advisory](docs/advisories/2026-12-24-two-apis-and-shared-cells.md)).

The summary is in [docs/releases/v0.7.11.md](docs/releases/v0.7.11.md).

### Breaking

- **A type parameter never becomes a value or an error, `X!`.** `fun wait[T](t: Task[T]) -> T?`, called with a task that gives `String!`, made `T` a `String!`, which stands only where a call's result is named (SPEC §13), and which the compiler took for plain data. The text in it could then be copied, under `[T: Copy]` and `$plain(T)` too, and was freed twice; and an error with fields came out without them, and was read through a pointer that was never set ([advisory](docs/advisories/2026-12-24-task-that-can-fail-as-t.md)). The call is an error now: ``argument 1 would make `T` of `wait` a `String!`; a type parameter stands for a value, never for a value or an error: declare `Task[T!]` where `wait` declares `Task[T]` ``. So is a function value given as a `fun(Int) -> T`, a list or a set of such tasks, a method that an `add Task[T]` gives, called on a task that can fail, and a type's method that gives an associated type `Item` as an `Item!`. **This refuses programs that worked, not only harmful ones:** where the task gives an `Int!` and its error has no fields, 0.7.10 ran them right. A function that takes a `Task[T!]` takes no task that can't fail; where one is used for both, write it twice ([docs/MIGRATING-0.7.md](docs/MIGRATING-0.7.md#from-0710-to-0711)).
- **Tasks that share a Cell of an error set, of a generic enum, or of an enum with a variant written `b()` run on one core.** Where no variant of such a type holds a value, its Cell was taken for one of one word, which tasks on several cores may share. But the type is not stored so: the Cell's value and the count of its handles were changed in steps that another task can come between, and the Cell could be freed while a task used it ([advisory](docs/advisories/2026-12-24-two-apis-and-shared-cells.md)). Tasks may still share such a Cell, but they then run on one core, as with a `*Cell[String]`, with no message. Only sending it to another core is an error: a channel of them given to a task, `take(+ch)&` with a `ch: *Chan[*Cell[K]]`; a closure `par.map` calls that captures one; and an object that holds one, erased to `^{Flip + Sends + Syncs}`. The error says what is not one word: "`K` is no such enum, since its variant `b()` is written with parentheses: declare and make it without them". Put a plain enum in the Cell to share it between cores.
- **A type's method is held against every API that declares it.** Under `api Both: First + Second`, where both declare a method of one name, a type's method was held against `First` alone. A call through `Second` could then give back a view of memory already freed, or, where the two ask different `$plain` questions, copy a value that owns memory, which is freed twice. A result of another type could also leak, or read freed memory ([advisory](docs/advisories/2026-12-24-two-apis-and-shared-cells.md)). We found it where the method has a type parameter of its own in both APIs, or takes a `Self`; most other such programs stopped in Zig. It is an error now, where the method stands, also where every call goes through `First`; [docs/MIGRATING-0.7.md](docs/MIGRATING-0.7.md#a-method-meets-every-api-that-declares-it-0711) has the ways out.
- **`compare_swap`, `add`, and `sub` on a `Cell[T]` are asked of what `T` is.** In a generic body `(!c).compare_swap(<a, <b)` was accepted for every `T`, though it is a Cell of one word's (`Int`, `Bool`, `Float`, or a plain enum), and `add` and `sub`, a `Cell[Int]`'s. At a handle such as `*Int`, `compare_swap` leaked the value it stored over; at a `String` or an object, Zig stopped the build. The call that makes such an instance is now an error, `` `put[*Int]` cannot use `T = *Int` ``, and so is one at a type where it happened to work, as `compare_swap` at a `U8` or `add` at a `Float`, which the same code without a type parameter was refused already: use `set` or `swap`. Where tasks share a `Cell[Float]`, add to it with `compare_swap` in a loop, since a `get` and then a `set` can lose a change. A method no code calls is not asked, nor is what `$plain(T)` keeps out of an instance. On a `Cell[T?]` the body itself is refused, called or not, since no optional is one word; at a `Cell[Int?]` it could run right.
- **`compare_swap` on a `Cell` of an error set is an error,** as on a Cell of a generic enum or of an enum with a variant written `b()`, for which `rig check` said nothing and Zig stopped the build. On an error set it ran. The error says why the type is not one word. Use a plain enum of the same variants, or `set` or `swap`.
- **A task that can fail, given to a generic body as a `T`, is refused where the body never waits for it or drops it by name.** `sub eat[T](x: T)` that only lets `x` go out of scope dropped a `Task[Int!]`, and its error with it, with no message; written out for that type, the same body was refused. Now the call is, `` `eat[Task[Int!]]` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail ``, and so for a set of tasks; a generic type's method that loses one is refused where it is called. A name that only reads a task where a list, an object, or an enum still holds it (`for x in xs` of a `?List[T]`) loses nothing. Wait for the task before the call and pass what it gives, or throw it away in the body, `<x`, which drops it at once (`_ = <x` means the same). **`eq`, `order`, `hash_into`, and `print` are judged earlier, on purpose:** where the type is made, `Kk[Task[Int!]](...)`, used or not, when it names `Eq`, `Ord`, `Hash`, or `Print` on its header. Rig calls these four by itself, with no call written. A program that made such a type and never compared two of its values ran right before; write `<y` in the method. Every other method is judged where it is called, those of a program's own APIs too, and `next` where something iterates. A generic object can't have a `drop` body, and that of an ordinary object is checked as any code is. A body that waits for the task or drops it on some paths only is still accepted, as code that is not generic is, and on the other paths the error is lost ([known limits](docs/releases/v0.7.11.md#known-limits)); 0.7.12 will refuse it.
- **An API's default no longer gives a method that another API requires.** Where `A` requires `area` and `B` gives it a default, `obj X: C` with no `area` of its own was an error under `api C: A + B`, and took `B`'s default under `api C: B + A`. That built only where the method has a type parameter of its own or takes a `Self`; otherwise Zig stopped the build. Both are the error now, as `obj X: A + B` was. Write `area` in the type ([docs/MIGRATING-0.7.md](docs/MIGRATING-0.7.md)).
- **An API declares no associated type that one it builds on gives it already.** `api Mb: Mk` with a `type Item` of its own, where `Mk` declares one, compiled until a type provided it, and `api Mb: Iter` with one compiled and left `M.Item` ambiguous. Both are rejected where the second is declared. Drop it, or give it another name.
- **A literal that branches is computed in the type it stands beside in a generic body, which can change a result.** Beside an `a: T`, a literal is a `T`, but one chosen when the program runs stayed an `Int` or a `Float`. At `F32`, `a * (0.1 if c else 2.5)` with `a` of 3 printed `0.30000000000000004`, a `Float`'s product, and prints `0.3`, an `F32`'s, as the same line written for an `F32` always did. At `U8`, `(1 if c else 2) * (1 if c else 2) - a` with `a` of 4 printed `-3`, which no `U8` holds, and stops with "integer overflow". A constant that wraps, `a * (255 +% 1)` at `U16` with `a` of 300, printed `76800` and stops too, and one that wraps or stops at a limit partway does so in `T`, not in `Int`: `a + ((4 -| 9) + 6)` at `U64` with `a` of 1 printed `2` and prints `7`. Each value such a literal may give must now be one that `T` holds, as a literal alone must: `a + (3 if c else 300)` and `a + (-1 if c else 2)` are refused at `U8`, `` the literal `300`, which `U8` cannot hold ``. So are a constant that `T` does not hold once a part of it wraps, `a + ((5 -% 7) + 10)` at `U64`, one shifted by `T`'s width or more, `a * (1 << 9 >> 8)` at `U8`, and a divisor that is 0 in `T`, `a / ((255 +% 1) / 64)` at `U8`. Give the function a type that holds the value, or write the other branch as one it holds ([docs/MIGRATING-0.7.md](docs/MIGRATING-0.7.md)).

### Fixed

- **A call through an API runs each bound's own methods, and gives each `$plain` question its own answer.** Where `api A` declares `go[M: Mk + Mj]` and a type wrote the bounds as `Mj + Mk`, a call through `A` ran `Mj`'s method for `Mk`'s where both have one of that name. The result was wrong, with no message, and where the two give different things it could read freed memory. And where the type's method asked two `$plain` questions in another order than the API's default, each was given the other's answer, so a value that owns memory could be copied and freed twice. One bound is enough for that, where its API has two associated types; and where the bounds on those types were in another order, `[M: Mk, M.Item: Copy, M.Key: Print]` for `[M: Mk, M.Key: Print, M.Item: Copy]`, the answers changed places with the questions in one order too. One question in each body is enough as well, the API's about `M.Item` and the type's about `M.Key` ([advisory](docs/advisories/2026-12-24-two-apis-and-shared-cells.md)). These programs are accepted and right now, with nothing to rewrite, but for a type's method that does not ask the questions its API's body asks: the build stops there and says so, and `rig check` still accepts it. That refuses some programs that worked, not only harmful ones: where both answers happen to be equal, 0.7.10 ran them right. A program that ran with the wrong API's method gives another result, so look at what it printed before.
- `[M: Gc + Ga]` in one place and `[M: Gc]` in the other, with `api Gc: Ga`, are the same bounds, and a type's method may write either where its API writes the other; and a `Q[X]` made in a generic bounded by `Gc` builds where `obj X: Ga + Gc`. `rig check` accepted both, and Zig stopped the build.
- **`rig check` no longer crashes on a hint about another module's type parameter.** Where a call through a type of another module gives another type than the place it goes to expects, the hint names the type parameter an argument filled. Its name was looked up among this module's names: `if Map.remove(<m, 2)` with a `Map[Int, Int]` stopped `rig check` with an internal panic, and `w: lib.Wrap[U8] = lib.Wrap.make(n)` could say that `lib.Wrap.make` takes `main = Int`. It now says `Elem = Int`, the name `lib` gives it.
- A generic type that only names one whose `Signal[T]` lacks its bound is no longer told to write a bound of its own. With `obj Fore[T]` holding a `*Signal[T]` above `obj Back[T]` holding a `*Fore[T]`, `rig check` also asked for `Back[T: Copy]`, which it doesn't need once `Fore[T: Copy]` is written. With `Back` first it did not ask.
- An enum may stand after what names it. A compile-time parameter of its type, an object's `none kind == .empty`, and a type's size worked out from one of its variants were refused where the enum, plain or generic, was declared later in the module. A compile-time parameter may also be of an enum with a variant written `b()` that holds nothing, wherever it stands.
- A call of another module's compile-time function in this module's own declarations could stop the compiler with an internal error, or not, by how many types were declared before.
- An object may name as its none a variant of an enum with a variant written `b()`, or of a generic enum, where no variant holds a value. `rig check` accepted it, and Zig then refused the program.
- The error for a call through a generic type that takes another type argument than its place wants no longer offers a call that is refused. With `n = 5`, `w: lib.Wrap[U8] = lib.Wrap.make(n)` was told to write `lib.Wrap[U8].make(...)`, which is refused too: `n` is an `Int`, and `lib.Wrap.make(U8(n))` is what works. The error now says which argument gave the type.
- **A branching value builds as an operand, an element, and a range's end in a generic body.** Whoever reads a value that branches records whether it is read or taken, since the emitted code for a `T` that may or may not move depends on it. An operator, an array literal whose type nothing states, `[n of x]`, and a range recorded nothing. So with `a, b: T` and `T: Copy`, `(a if c else b) + a`, `z = [(o ?? b), a]`, `z = [2 of (o ?? b)]`, and `0..(a if c else b)` stopped the build with "internal error: cannot emit a value whose use no context recorded". They are safe programs, and each now builds.
- A literal that branches builds in every place a literal does beside a `T`: `z += (1 if c else 2)`, `max(1 if c else 2, a)`, one beside `==`, and one in a `Float`'s arithmetic failed in Zig. So did a constant whose own parts a `T` does not hold, as `a + (300 - 250)` at `U8`.
- `a + -(1 if c else 2)` with `a: U8` is refused where it is written: `rig check` accepted it, and Zig refused the program.
- **Advice to write a loop's header another way keeps the loop's index.** Over a List the header makes, `for i, x in ?names()` was told to write `for x in names()`, which has no `i`; it is now told `for i, x in names()`. Where the body writes an element, `p.n = i` under `for i, p in ps`, it said `for p in !ps`, and now says `for i, p in !ps`.
- `api Mb: Mk + Mj`, where each declares a `type Item`, means what `M: Mk + Mj` means. A type that provided `Mb` passed `rig check` and did not build, a known limit of 0.7.10. The same goes for two APIs that each declare a method of one name with no type parameter of its own.
- `obj X: A + B`, where `B` builds on `A` and `A` declares a `type Item`, builds in two places where it failed in Zig, a known limit of 0.7.10: a call of a function bounded by `B + A` that names `M.Item`, and a default of `B` that uses `Self.Item`.
- Where two APIs declare a method so differently that no one method meets both, the error names both. It said to write what one of them asks for, which broke the other.
- The error for an `M.Item` that could be either of two names both APIs, with a note at each declaration, and says how to name one.

## v0.7.10 (2026-12-23)

> **Safety release.** 0.7.10 closes nine memory-safety holes. A view could be
> used after the value it views was changed, moved, or dropped: an optional
> view of a value made in the same statement (since 0.7.5), a value read
> through a view while a later part of the same expression changes it, and
> what a method added to a `List`, a `Cell`, or a number gives back. An array
> chosen by `if` or `??` was read after its index had changed or freed it. In
> generic code, a type with a field of an associated type could be taken to
> hold nothing, and such a field could store a write view. A `drop` body could
> read what was gone. Most are in every release, 0.3.0 through 0.7.9
> ([advisory](docs/advisories/2026-12-23-views-of-gone-values.md)).

The summary is in [docs/releases/v0.7.10.md](docs/releases/v0.7.10.md).

### Breaking

- **A call that could mean an API's method or one its type has already is rejected, and the error names both.** With `add List[T]: Tk` giving `sum`, `xs.sum()` ran the chain, and `n.abs()` the compiler's `abs`, while `Tk.sum(xs)` ran the addition; which one a reader got depended on which kind of name it was. Now the call is an error, whose fix is `List.sum(xs)` for the type's own or `Tk.sum(xs)` for the API's, so a name std gains never changes what a call means. An API's default is the same: on an iterator whose header names `Tk`, `!i.sum()` ran the chain and `i.hash()` the compiler's, and a default beside a field of its name ran by itself; a method the type writes is still its own. On a value of a type parameter, a method its bound's API declares is always the API's, `hash` and `order` too: `x.hash()` under `X: Tk` ran the compiler's, or was an error, though SPEC gives it to `Tk`. An addition may in turn name a method its type has (`contains`, `push`, `len`), which was an error at the `add`. No program in std, the docs, examples, bench, or Trig is newly rejected ([MIGRATING-0.7](docs/MIGRATING-0.7.md)).
- **An iterator's own method wins over a chain's word wherever it stands.** On a type with a `next` and its own `take`, `!it.take(1)` called the type's, and `(!it).take(1).sum()` ran the chain's `take` without a word; so did every stage that more of a chain followed. Now both call the type's own. A field that holds a function does the same: with `count: *fun() -> Int`, `it.count()` calls it, where it was an error; `(!it).count()` ran the chain, and is now an error that says to write `it.count()`. A field that holds anything else changes nothing. Where the type's own method takes the same arguments, no error marks the change: a program whose type has its own `take(!@, n: Int)` compiles as before and gives another result, and the migration guide has the search that finds one. Where it takes others, the call is an error about them. A function over `[I: Iter]` is as before. For the chain's meaning, write the loop, or rename the method ([MIGRATING-0.7](docs/MIGRATING-0.7.md)).
- **An `eq`, `order`, `hash_into`, or `print` with the very signature `Eq`, `Ord`, `Hash`, or `Print` fixes is rejected where `==`, `<`, hashing, or `print` would pass it by.** It has three forms. In an addition, `add List[T]: Tk` with such an `eq`: give the method another name. As an API's default that a type takes: name Rig's own API on the type's header and write the method there. Under a bound, on a type whose header does not name the API: `sub Stack[T: Print].print(?@, out: !Printer)` on an `obj Stack[T]` compiled, and `print(s)` showed the fields as though the method were not there; the error gives the header to write, `obj Stack[T: Print]: Print`, and the method's own line, `sub Stack[T].print`. The same method with no bound was already an error. Nothing in std, the docs, examples, bench, or Trig declares one ([MIGRATING-0.7](docs/MIGRATING-0.7.md)).
- **A `for` names its variable, or writes `_`, unless its source is a range written there.** `for 0..8` repeats its body 8 times, as before. `for xs`, `for ?xs`, `for <v`, `for !it`, and `for mk()` were `for _ in` the same source; each is now an error that names the loop to write, and for a name also `for x in xs`, since the variable may have been forgotten. The fix, `loop.unnamed`, writes `_ in`, and `tools/migrate-bare-for.py --write PATH...` rewrites a whole project; the loops mean the same. Nothing in std, the docs, examples, bench, or Trig wrote the form ([MIGRATING-0.7](docs/MIGRATING-0.7.md)).
- **No value stores a write view through an associated type.** A write view is never a field, an element, or what an optional or a handle holds (Core §5), and that was asked only of the types a declaration writes. With `obj H[M: Mk]` and a field `x: M.Item`, used at an `X` whose `Item` is a `!String`, `H[X]` stored one, and each read of `h.x` gave another write view of the same text: one could free what the other read. Such an instance is an error where it is made or named, in one module or across several, and the error names the field and the type. A generic body that makes a handle of such an item, `*(!m.make())`, is refused at that instance too. Passing one along is as before: a parameter, a result, a local, and an optional local. And a `!T` no longer meets the bound `Clone`: with `[M: Mk, M.Item: Clone]`, `+y` gave a second write view of what `y` sees. No program in std, the docs, examples, or bench is newly rejected ([MIGRATING-0.7](docs/MIGRATING-0.7.md)).
- **A type whose field is an associated type holds the right one where two bounds declare it.** With `obj Q[M: Mk]` and a field `x: M.Item`, a generic body under `[M: Mk + Mj]`, where `Mj` declares a `type Item` too, took `Q[M]` to hold nothing. So it could use an owner twice, which freed it twice, `$plain(Q[M])` was true at an item that is not plain, and an instance whose item views its base was not refused where the body holds one past a change of the base. It is judged now as under `[M: Mk]` alone. 0.7.9 fixed the same for one bound; every release with associated types has it, 0.3.0 through 0.7.9. A type the compiler can't name in such a field now holds anything until it is named, and is an internal error where it never is.
- **A type whose field is an associated type holds the right one under a method's own bound.** With `obj Q[M: Mk]` and a field `x: M.Item`, and a method that adds the bound its type's header does not have, `fun Bg[M: Mk].q(?@) -> Q[M]` of `obj Bg[M]`, a `Q[M]` named in such a method's signature was taken to hold nothing. So a body could use an owner twice, or give out an element of a `?List[Q[M]]`, which freed it twice, or left it undropped, and one that holds a view of `@g` past a change of `@g` was accepted. It is judged now as with the bound on the type, `obj Bg[M: Mk]`. Every release with associated types has it, 0.3.0 through 0.7.9.
- **A `drop` body is found whatever numbers the types on the way to it have.** Whether dropping a value runs a `drop` body, which may read what the value views, is looked for in the types of its fields, module after module, and the ones already met were remembered by their number in their own module. Where a type of the program and a generic type of an imported module it holds had the same number, or two types further in, the search ended there: a value dropped after what it views was accepted, and its `drop` body read freed memory. Which programs that is depended on how many types each module declares before them. A type is now told apart by its module and its number. Every release from 0.4.0 through 0.7.9 has it.
- **A `?` on a part of a value a loop's header makes is rejected** (Core §3), also where the value copies: `for x in ?mk().xs` is `for x in mk().xs`, which means the same. The mark did nothing, and read as if it could keep a view past the loop. The error's fix, `loop.made_part`, removes it. A `?` on a place, on a view a call returns (`?first(?ls)`), on a method's self (`?t.rows().xs`), or on a whole value made there that copies (`?[1, 2]`) is accepted as before. Nothing in std, examples, or bench changes ([MIGRATING-0.7](docs/MIGRATING-0.7.md)).
- **A method named `drop` that takes only self is rejected**, in a type or an API. A cleanup body is written `drop(!@)`; with `sub` in front, `sub drop(!@)` compiled as an ordinary method, which never ran by itself. On an object, write `drop(!@)`; a generic object, an enum, an API, and an addition have no `drop` body, so name the method something else, such as `close`. A `drop` that takes more than self is as it was.
- **A `$plain` a generic body cannot answer is rejected: a wrong `false` is now an error.** With `obj Tag[T]` that has a count and no field that holds a `T`, `Tag[String]` is plain data. Asked directly, `$plain(Tag[String])` said `true`; asked through a generic, `$plain(Tag[V])` where `V` is a `String` said `false`, with no message, and the code for a type that is not plain ran. So it was for `Tag[M.Item]`, and for `$plain(Self)` in a method of `Tag`. The error is at the call that makes the instance: "`$plain(Tag[V])` depends on more than whether `V` is plain, so the generic body that asks it has no answer for `Tag[String]`: ask it where the type is known". Ask `$plain(V)` where that is what the code needs, or ask where the type is written out and pass the answer on as a `Bool`. `$plain(V)` answers as before, and so does `$plain` of a type with a field that holds its `V`. A body that passes such a type on to a generic that asks `$plain` was rejected already.
- **A view that a method an `add` gives a List or a Cell returns keeps it viewed.** With `add List[T]: Head` giving `fun head(?@) -> ?T from @`, `r = ?xs.head()` was taken for one of the List's own methods, which give values alone, so `xs` could be cleared, reassigned, or moved, or its view returned, while `r` was still used, and `r` read freed memory; two write views of one element could live at once. A Cell held in an object behind a handle was the same, and so was a method that `keeps @`. Such a program is now rejected, as it was through the API (`Head.head(?xs)`) and for a method of the program's own type. A method an `add` gives a Cell that only reads a view it is passed, `!c.note(?s)`, is now accepted. No program in std, the docs, examples, or bench is newly rejected.
- **A number or a `Slot` that a method writes through `!@` stays viewed too.** With `add Int: Edge` giving `fun edge(!@) -> !Int from @`, `r = !c.edge()` was not taken for a view of `c`, so a function could return it for its own `c`, two write views of `c` could live at once, and a task (`(!c).spin()&`) could write `c` while the program did. Such a program is now rejected, as it was through the API (`Edge.edge(!c)`) and for any other type. A method that reads self (`?@`) takes a number by value, as before.

### Added

- **A call through the type's name reaches every method Rig gives a type.** `List.sum(xs)`, `Int.abs(n)`, `String.trim(s)`, `List.filter(xs, f).count()`, and `List.push(!xs, 4)` are `xs.sum()`, `n.abs()`, `s.trim()`, `xs.filter(f).count()`, and `!xs.push(4)`, and never an API's method. `List.push(!xs, 4)` and a declared method, `It.take(it, 1)`, could be called so before; a chain's words and the methods of a number or a text could not. The type may come from another module, `lib.It.count(!it)`, or be another module's name for a Map, `lib.Table.count(m)`.
- **A `for` walks a List of owners a call makes** (Core §3): `for x in names()` over a `List[String]`, which had to be bound to a name first. The List is consumed, as one of plain elements is: `x` owns its element, may write it or move it on, and otherwise drops it at the end of its turn; a `break`, `return`, or error drops the rest. `for x in mk().xs` walks such a List in a value made there, which the loop holds and drops whole at its end: `x` views its element, so moving it out, writing it, or keeping it past the loop is an error. An array of plain data in such a value, `for n in mk().counts`, is walked there too; it also had to be bound to a name first. `for x in ?names()` and `for x in ?mk().xs` stay errors, which say to drop the `?`.

### Fixed

- Too many or too few arguments for a generic type of an imported module, `lib.G[Int, Int]`, always give the error that says how many it takes; the compiler could stop with an internal error instead, or call a type argument a compile-time one, as the number of types before it had it.
- **A value made where `is_empty()` or `==` only reads it is dropped.** `(+s).is_empty()`, `mk().is_empty()`, and `is_empty()` of any other String, List, array, box, handle, or Cell made there forgot the value, and so did `==` and `!=` between an array and an array literal that own something (`mk2() == [+s, +s]`), or between a `String?` made there and a `(?String)?`: its memory leaked, and its `drop` body did not run. Each is now a temporary of its statement.
- **`get` on a branching value builds in a generic body.** With `a, b: [2]T` and `T: Copy`, `(a if c else b).get(0)` and `(o ?? b).get(0)` are safe programs that stopped the build with "internal error: cannot emit a value whose use no context recorded".
- **A `?` of a value that is itself an optional view keeps what that view views.** With `text(?@) -> (?String)?`, `r = ?mk().text()` was accepted, and `r` still viewed the text of `mk()` after the statement had dropped it; so was `r = ?(?b.text())` with `b` changed while `r` was in use. The same holds of a Map's `get`, of a `(?T)?`, of `?r.v` where `v` is such a field of a view, and where the view goes on through a call, a field, a payload, or an element. Each is rejected as it is with the type written, `r: (?String)? = ?mk().text()`: bind the value to a name first, `t = mk()`, then `r = ?t.text()`. `r = ?b.text()` and `r = ?m.get(k)` of a name stay as they are.
- **What a read through a view reaches is held until its reader has run.** With `y = ?z`, the left side of `y == next(!z)` was read after `next` had changed `z`, where `y` is not used again; so were `y.s` in `print(y.s, num(!z))`, `String(y.s, num(!z))`, `first(?y.s, num(!z))`, and `y.s[num(!z)..]`, and `(?z) == next(!z)`. Each is now an error, `` cannot change `z` while a read view of it is still in use ``, as `z.s` in the same place is: run `next(!z)` in a statement of its own. So is an index that changes what the indexed value is reached in through a view: with `y = ?ds[0]`, `y.k[grow(!ds)]` read the element after `grow` had freed it, as `view(?z).k[num(!z)]` did. A change of another part (`y = ?t.a` beside `num(!t.b)`) stays accepted, and so does a number or plain data read through the view, outside a generic body. In a generic body the value of a type parameter is held, though `T: Copy + Owned` copies: with `v = ?z`, `two[T](v, set(!z, y))` and `Mi.into(v, set(!z, y))` are now errors, `` cannot change `z` while an earlier argument's read of it is still in use ``, and so is `v == set(!z, y)` on an array or object of `T`. They were safe; copy the value first, `v = +z`.
- **A branching value is copied before the index that follows it runs.** `(z.k if c else q)[num(!z)]` and `(z.o ?? d)[num(!z)]`, on arrays of plain data, read the element after `num` had changed `z`; they now read what `z` held where the value stands, as every other operand does.
- Calling one default of an API, or one method of an addition, no longer asks of the type what the others make. With a default that makes a `Table[Item, 10]`, `a.ok()`, another default, was refused at an `Item` that no slot of a `Table` can hold.
- `<b.unbox()` takes the value out of a `b: ^T` in a generic body also where `T` has a bound; it was refused with "gives no method `unbox`".
- Where a generic body returns a view of what a function value it holds gives, the note that says what to write after `from` names what the signature says already too: `-> T from @, p`, where it said `from @`.
- A chain whose stages end in a word its iterator's type has a method for, `(!it).filter(f).sum()` with an own `sum`, is that chain; it was "a chain is not a value". A method that another module keeps private no longer stands in the way of a chain's word.
- **A `for` that takes its elements and names none of them drops them.** `for _ in <v`, `for i, _ in <v`, `for <v` (now `for _ in <v`), and `for _ in` over an array made there took each element and forgot it: its `drop` body did not run, and its memory leaked. In every release since v0.1.0. Each element is now dropped at the start of its turn, as `_ = <e` drops it, and those a `break`, `return`, or failure leaves are dropped as before. A `_` anywhere else drops what it takes, and did.
- A generic type's method that asks `$plain(T)` can be called through an API: under a bound, as `Go.run(x)`, and on an API object. So can an addition's method that asks it, and an API's default that asks it of `Self` or of an associated type. `rig check` accepted such a program, and Zig then stopped the build ("expected 3 argument(s), found 2").
- A method that asks `$plain` of a type parameter of its own, called through an API whose method does not ask it, stops the build with an error that names the method and says what to write instead; so does an API's default that asks where the type's own method does not. No such call could be built before, and the error was Zig's, about a number of arguments. `rig check` still accepts one, since it does not know which calls a program reaches, and a program that never makes the call builds as before. (Corrected in 0.7.11: some such calls could be built before, and some still build in 0.7.10. Where the API's body asks one question and the type's method another, the method could take the one answer for the other, and free a value twice: see [the advisory](docs/advisories/2026-12-24-two-apis-and-shared-cells.md).)
- A generic of another module that gives a type its own type parameter, where that type asks `$plain` of it, can be used at a type that is plain data. `lib.Out[Int]`, whose field is a `Box[V]`, was refused with "`lib.Box[Int]` cannot use `T = Int`: `$plain(V)` depends on more than whether `its type parameters` is plain"; the same code in one file was accepted.
- **An API's method with a type parameter of its own is checked at the types it is called at, and at no other.** With a default `go[I: Iter]` that holds what `u.next()` gives past another call of it, which only a view breaks, a safe program was refused where it made an object that takes the default an API object, or called it at a type that owns what it gives: "`P.go`, which an API gives `P`, breaks a rule in the generic body". Such a program now compiles, and a call that gives the method a type whose items are views is refused as before.
- **Deferred code may change what a temporary viewed.** With `defer change(!x)`, `return !mkh().keep(?x)` was refused with "cannot change `x` while a read view of it is still in use", though the temporary is dropped first; so was one made in a part that runs only sometimes, `opt(k) ?? !mkh().keep(?x)`.
- A generic object that holds only views of its `T`, as `vs: List[?T]`, may be declared before the `T`; it was refused with "`k` is dropped before `v`, whose `drop` body could still read it through this view".
- `(v if c else w)?` hands on the place it names, as `v?` does, where the value owns something; it was "can't be copied out by `return`: write `<v` to move it".
- Calls through a type's name that `rig check` accepted and Zig stopped: `M.update(!m, f)` with `type M = Map[String, Int]`, `Task[Int!].cancel(<t)`, and `Tasks[Int!].wait_first(<ts)`.
- The error of a generic body that copies, clones, or keeps an `M.Item` no longer says to write a bound that the program cannot write. Where two bounds of `M` each name an `Item`, and where the bound is a method's own (`fun Bg[M: Mk].copy`), `[M.Item: Copy]` is itself an error. It says there to move the value (`<a`), and gives the header to write, `obj Bg[M: Mk, M.Item: Copy]`, or the bounds a body that needs one of the two can have.

## v0.7.9 (2026-12-23)

> **Safety release.** 0.7.9 closes memory-safety holes. A value could keep a
> view of memory that is no longer valid: in a generic body, in a field of an
> associated type, through a call by a type, a handle, an API, an operator, or
> `Iter`, in a closure, and in a method of a generic enum. Code with no `raw`
> could change C's data. A generic body could be used at a type it cannot work
> with, and then, in a release build, write outside a `Table` with no message.
> Most are in every release, 0.3.0 through 0.7.8. Five parts are regressions of
> ours, since 0.7.0, 0.7.1, 0.7.2, 0.7.5, and 0.7.8
> ([advisory](docs/advisories/2026-12-23-generic-and-called.md)).

The summary is in [docs/releases/v0.7.9.md](docs/releases/v0.7.9.md).

### Breaking

- **A value holds what an associated type in its fields stands for.** With `obj Hold[J: Mk]` and a field `it: J.Item`, `Hold[M]` was taken to hold no view and own nothing, whatever `M`'s `Item` is. So a program could return one that views a local, change what it views, or leave it to a `drop` body that reads what is gone, and could copy one that owns, which leaked. `Hold[M]` was also called `Copy`, `Clone`, `Owned`, `Sends` or `Syncs` where its `Item` is not. Such programs are rejected now, as the same type with its fields written out was. In every release with associated types, 0.3.0 through 0.7.8.
- **A generic body is checked at each instance whose types matter to it.** A body was checked once, with a value of a type parameter's type taken to hold no view, and a few requirements were asked of each instance. A body that kept a view in such a value, and then dropped, changed or returned past what it views, was accepted, and an instance whose type holds views read freed memory. Such a body is now walked with what the instance's types hold, and the error names the instance and the line in the body: `` `go[K]` breaks a rule in the generic body, where `T = K` can hold a view: ... ``. An instance whose types hold no view is accepted as before. Some safe programs are refused too: a holder declared before what it views, in a body used at a type whose `drop` body may read a view (declare the text first); a value read through a function on a local holder (read it from the parameter or the field); and a method that returns `@f(p)` of a function in a field but says only `from p` (write `from @, p`). So are two kinds of safe method in an addition or an API's default: one that holds an item of an iterator while it takes the next, and a default that lets a call keep a view in a copy of `Self`; 0.7.10 is to accept them. Each has its rewrite in [MIGRATING-0.7](docs/MIGRATING-0.7.md#a-view-is-tracked-in-generic-code-calls-and-closures-079).
- **A built-in type's rule is asked at every instance.** What `Table`, `*Frozen`, `Cell`, `Signal`, `Chan`, `Map`, and `Set` ask of the type they hold, and what a task may be given, was not always asked: not where that type is an associated type (`M.Item`), not where an API's default makes the value, and not in a body reached from another generic body through a method of an API (a call through a bound, `Run.run(?w)`, a default, an item of a `Set` or a key of a `Map` or `HashMap`, which are hashed, or `for`, directly or further down). So a `Table` or a `*Frozen` value could keep a view of freed memory. We know of no unsafe effect of the missed rule for tasks alone. 0.3.0 through 0.7.8 accept programs of the last two kinds, a default's and a body reached so; for the hashed items it is a regression, 0.7.1 (a513a11d0) through 0.7.8. A default that no code calls can still refuse a type, where it makes a `Table` of `Item` or `Self` that has no default value: make it a generic function.
- **C data needs a `raw` block.** `extern name: T` declares a C variable, and code with no `raw` could read it, write it, and view it: `n += 1` through a `!name` changed C's memory, which only `raw` code may do. Any use of the name outside `raw` is now rejected, as a call to a C function always was. Every release so far accepted it. Put the statement in a `raw` block, or read the value in a function whose body is one ([MIGRATING-0.7](docs/MIGRATING-0.7.md)). Nothing in std, the docs, examples, bench, or Trig declares C data.
- **A view of C data does not leave its call.** A function could return `!name` from a `raw` block, or keep `?name` in a value, a `List`, or a closure, and code with no `raw` then read or changed C's memory through it. A view of C data is now only a call's argument or self, inside `raw`, where the call keeps no view of it and gives none back; anything else is rejected, and so is giving one to a task. Copy the value and use the copy. 0.3.0 and 0.7.8 accept such a view.
- **A call is checked the same however it is written.** `Cell[?String].set(!c, ?s)` and `Signal[T].set` stored a view that `!c.set(?s)` is refused for, and `Map[K, V].update`, `HashMap[K, V].update`, and `G[S].go(x)` of any generic type were not asked what the method's body needs of the type's arguments. Nor was a call through a handle or through an API, a type's own `print`, `==`, hash, or order, a type's own `next` run through `Iter`, or a method with type parameters of its own. All of them now are. 0.3.0 through 0.7.8 accepted each ([MIGRATING-0.7](docs/MIGRATING-0.7.md)).
- **A method of a generic enum is checked against its signature.** In an `enum E[X]`, a method could store a view with no `keeps`, or return one that its `from` does not name, and was not asked anything at an instance whose type holds a view. A method of an object or of an enum with no type parameter always was. 0.3.0 through 0.7.8.
- **A closure stores no view of a captured value in that value.** `f = |!p| !p.slot.put(?p.text)` was accepted, where `!p.slot.put(?p.text)` was refused. A regression: 0.7.0 (e3b2f1913) through 0.7.8.
- **A closure in a generic body stores no view the body does not track.** With `h` a `T`, `f = |!h, ?s| !h.keep(?s)` let `h` outlive `s`. A regression: 0.7.0 and 0.7.1 refuse it, and 0.7.2 (548470abf) through 0.7.8 accept it. 0.3.0 through 0.6.0 accept it too, but not where the `T` is a field of a holder. In deferred code only 0.7.8 accepts it, since its own fix for deferred code (0efcc4937).
- **A value in a hash table whose `drop` body reads a view keeps that view, in a generic body too.** A regression: 0.7.5 (ed968b66a) through 0.7.8 let what it views go before the `Map` or `HashMap`.

- **A method of an addition or a default is asked what its body needs of its type.** That holds where it is called directly, through a bound, through an API object, and through a function value or a closure. A method of an addition, `add List[T]: Gives`, was not asked what its body needs of `T` in a call through an API object, and an API's default was not asked some of it, for its `Self` or an associated type, in any call. So a frozen value could keep a view of freed memory, and `extend_from_bytes` could make a `Slot[n]` that is not below `n`, an enum with a tag it does not declare, or a `Bool` that holds a byte not one of its two; in a release build, a store at such a slot changed another value, with no message. 0.3.0 through 0.7.8.
- **A method has the bounds of its API on an associated type too.** For the API's `sub show[U: Source](?@, u: !U)`, a method could declare `[U: Source, U.Item: Copy]`, and a call through the API then copied an item that cannot be copied: a `String` was freed twice. The bounds must now be the same, in any order; more or fewer is an error ([MIGRATING-0.7](docs/MIGRATING-0.7.md#a-method-has-its-apis-bounds-on-an-associated-type-079)). 0.3.0 through 0.7.8.

### Fixed

- A method of an addition may be called where another method of that addition cannot work at the type: `a.ok()` of an `add List[T]: Gives` was refused for what `bad` needs of its `T`.
- A method that calls itself back through a generic function's bound builds, unless both are marked `inline`. 0.7.8 stopped with Zig's "inline call is recursive". The same recursion through an `Iter` bound still does not build.
- `Cell.get(?c)`, the method called through its type, is accepted. Its `?c` was taken for a view stored in the Cell.
- `+h` of a `Hold[M]` whose `Item` owns and can be cloned is accepted, and so is one in a `Cell`, as for the type written out.

## v0.7.8 (2026-12-22)

> **Safety release.** 0.7.8 closes four memory-safety holes, in every release
> tested, 0.3.0 through 0.7.7 (0.5 was not tested, nor 0.4 for the first two). In two, a temporary's `drop` body reads a view
> after what it views has gone: a temporary made in a part of a statement that
> runs only sometimes, and one in the last value of a function or a closure
> ([advisory](docs/advisories/2026-12-22-branch-temporary.md)). In the other
> two, a `drop` body or deferred code does: where deferred code leaves a scope
> inside it or gives a name a new value, and where a value is moved on some
> paths only ([advisory](docs/advisories/2026-12-22-deferred-and-moved.md)).

The summary is in [docs/releases/v0.7.8.md](docs/releases/v0.7.8.md).

### Breaking

- **A temporary whose `drop` body reads a view after what it views has gone** is rejected in the two places the first advisory names, the first entry under "Fixed" below. So are some safe programs, where such a temporary is made in a part that runs only sometimes, the statement leaves the function, and a `defer` or `errdefer` changes what is viewed: bind the value to a name in a statement before ([MIGRATING-0.7](docs/MIGRATING-0.7.md)).
- **A value that views another must not outlast it in deferred code, or where it is moved on some paths only.** Programs of the second advisory are rejected: one where a `break`, `continue`, or `return` in deferred code, or a new value given there, drops a value whose `drop` body reads what is already gone; and one that moves such a value on some paths and lets its scope drop it on the others. So is a program where the paths that keep the value never run: the compiler does not know that. Declare what is viewed before the value that views it ([MIGRATING-0.7](docs/MIGRATING-0.7.md)).
- **A generic that names or makes a `Signal[T]` states `T: Copy`**, unless its surroundings already establish it: another type in its signature or fields that has the bound, or a condition that tests `$plain(T)`. A Signal's value copies, which a generic's signature did not say: an instance at an owner failed where it was made. Now the declaration is rejected, `` `fun mk[T: Owned]` names `Signal[T]`, which needs `T: Copy`: write `[T: Copy + Owned]` ``, and the error's fix writes the bound. `Cell[T]` still asks for no bound: a Cell may hold an owner. The bound is the whole type's, even where a single method names the Signal; a function beside the type keeps it off. Nothing in std, the examples, bench, Trig, or loco named one ([MIGRATING-0.7](docs/MIGRATING-0.7.md)).

### Added

- **`?` and `+` before a block that gives a value** (design "propagation"): `k = ?match n`, `?if c`, and `?loop` put the `?` on each value the block may give, and `+match n`, `+if c`, and `+loop` the `+`, as `?(a if c else b)` and `+(a if c else b)` do over the one-line forms. The Zig is the per-leaf spelling's. A kept block's message offers the short form (`` `match n` may give `a` or `b`: write `?match n` to view it or `+match n` to clone it ``), and `<` or `!` before a block is an error that says to put it on each value.

### Fixed

- **A temporary made in a part of a statement that runs only sometimes keeps its views to the statement's end.** The parts are the right side of `and`, `or`, and `??`, a value of a one-line `if`, and a `catch` handler. Such a temporary is dropped where its statement ends, as any other, but the checker forgot what it views where the part ended, so its `drop` body could read freed memory. These are now rejected: `yes(k) and !mkh().keep(?mk(1).t) > 0`, whose `mk(1)` is dropped before `mkh()`; `print(o ?? !mkh().keep(?x.t), eat(<x))`, which moves `x` while `mkh()` still views it; and `(!mkh().keep(?v.t) if o as v else 0)`, whose `v` ends with the part. The error names the value that goes too soon, and the fix: bind a value to a name first, or write the part as an indented block. So is a function's or a closure's last value whose temporary keeps a view of a younger one with nothing to drop: `both(!mkk().keep(?mkp("p")), 0)`. Rig's own code and Trig have no instance ([advisory](docs/advisories/2026-12-22-branch-temporary.md)).
- **Deferred code is checked where it leaves a scope inside it, and where it gives a name a new value.** A `break`, `continue`, or `return` in a `defer` or `errdefer` body skipped the check of the order its values are dropped in, and the check of the `defer`s it runs: a `defer` with `h = mkh()`, `s = text()`, `!h.keep(?s)`, and `break` in a loop read freed text. `defer h = mkh()` dropped the old `h` after a value it views, declared later, had gone. Both are now rejected ([advisory](docs/advisories/2026-12-22-deferred-and-moved.md)).
- **A value moved on some paths only is still dropped on the others, and checked there.** With `h` declared before `s`, `!h.keep(?s)`, then `hand(<h) if k > 0`: where `k` is 0, `h`'s `drop` body read `s` after it was dropped. The compiler took `h` as moved. Now rejected; so is a task given a view of a younger value, waited for or moved on some paths only ([advisory](docs/advisories/2026-12-22-deferred-and-moved.md)).
- **Two kinds of safe program that were rejected are accepted:** deferred code whose own values view each other (`defer` with `s = text()`, `h = mkh()`, `!h.keep(?s)`, `print(h.lines.len)`), and a use of a name after a `match` with no `_` arm, each of whose arms gives the name a new value.
- A value a nested `catch` handler makes is no longer said to be made before the parts it is made of: `(e() catch hold(?mk(2).t)).n()` inside another handler is accepted.
- Text reached through a write view meets a `?String` in a join: with `w: !P` and `v: ?String`, `+(w.name if c else v)` and `print(w.name if c else v)` compile, as with a `w: P`, where they were "incompatible types `String` and `?String`". So does a `!String` itself.
- **A method written outside its type may use its option group or a spread:** `fun Bag.opt(?@, ..o: Opts)` that reads `o.add`, or a body that calls `f(..x)`, stopped the build with an internal or a Zig error, where the same method written inside `obj Bag` built.
- **A `raw` block's name moves out of a branch that is a value:** `y = if c`, then a `raw` block whose last line is a name it declares, stopped the compiler with an internal error. A `raw` block gives what its last statement gives, as any block does (SPEC §15), so the name now moves out.
- `Float(x)` of a `BigInt` field or element reached through a read view counts toward the inlining size rule as the place it reads, as `x.f()` does: it counted one operation too many, which could keep a function at the size limit from being inlined. No program's behavior changes.
- A statement whose `+` over a join is accepted only whole (`+(h.t if c else h.xs[0]).tag(s)`) is checked as it was written: the check of the form with a `+` on each leaf no longer leaves anything in it, where it could leave a view of a view (`??h.t`) or a chain already made a loop. No program's result changes.
- The reference ownership checker, which checks the compiler's own ownership checker in the test suite, decides `raw` blocks, rejects a generic body that copies a `T` no bound says copies, keeps the loan of a view stored in a generic value (`!m.put(1, ?x)` of a `Map[Int, ?Int]`), and lets a branch's own name leave through `?` and `!`. 17 listed differences from the compiler are gone. The compiler is unchanged: no program's result changes.

### Changed

Error messages only: no program's verdict changes.

- **A keyword used as a name is reported at the name.** `type`, `drop`, or `panic` as a parameter says `` `type` is a keyword and cannot name a parameter `` at the parameter, not at the body's first use of it; as an error's name it says what it cannot name, as a variant's did; and `panic = 10` says `panic` is a keyword.
- **A view kept from a header over a chain** (`if m.values().find(f) as v`) quotes the chain, from its source, where it quoted the file from its top.
- **A `for`'s element returned bare** is no longer said to belong to the function when the caller owns the List: the message asks for `?x`.
- **`for v in ?f(m).values()`** offers the loop without the `?`, which compiles; the binding it offered did not.
- **`+x` of a type with no clone** offers `<x` only where a move is allowed: not for a capture, nor in a loop for a name from outside it. A join written over several lines is quoted on one.
- **A `<` over a branching value** (`x = <(a if c else b)`) offers a fix that fits how each name is used later. A use in the same statement counts (`two(<(a if c else b), ?a.name)`); only a name used later is cloned (`` write `+a if c else <b` ``); and a name beside a field that cannot move is cloned in its branch, not moved.
- **A field or element before `?` that would be copied** (`x = b.o?`) is offered its move in parentheses, `(<b.o)?`, as a name is: `<b.o?` is rejected.
- **A "bind it to a name first" hint gives the whole fix** (#1595): a view of a temporary kept past its statement, a view reached through a temporary view, a `match` that reads a view into a header's temporary, and a `for` whose source must be a name (an iterator, a Map, a List of resources) now end with the binding and the statement written again, the name marked as the view the statement needs: `` bind the value to a name first: `t = mk()`, then `r = keep(?t)` ``, `` `t = mk().a`, then `for n in !t` ``. A temporary inside the bound one that it views is bound before it (`` `t1 = String("a")`, `t = mkg(?t1)`, then `match pickf(?t)` ``); the name is one the program does not use (`t`, `t1`, ...), and a template is quoted between double backticks. The hint named only the binding, and the bound name, then used bare, was rejected. A bare variant is bound with its type (`t: E = .a(n: 1)`). A hint never suggests code that is rejected or that behaves differently, so the binding is offered only before a statement that starts its own line of a block (not out of a `while` header, a loop's condition, the right side of `and` or `or`, a postfix `if`, an `else if`, or deferred code), only where all the statement runs before the temporary is a name, a literal, a field path or a view of one, whose variable the temporary does not name (a call, or a `!` or `?` that may return, would run after it; a temporary held by one made before it is dropped too early because of that order, so there the binding is the fix), and only where no name the view flows into (by assignment, a call that writes it, a header's binding) is declared outside that block, leaves by `break` or `return`, or is read by a `defer`, and where the statement does not give the view as its block's value; elsewhere the error no longer says to bind it, or, for a `for` whose source must be a name, names the temporary alone. A loop's temporary (0.7.6 item 6) and the chain message take the same rule.

### Tools

- `test/hints.py` runs a binding a hint offers, applied, within a time limit (60 s), and a fix that is still running fails; a `fail` case with a `test "NAME fixed"` twin also has the fixed program's output compared with the twin's.
- `tools/migrate-select.py` reads the text between a test case's `'''` lines as one string, so an apostrophe in it no longer hides the names after it.

## v0.7.7 (2026-12-22)

> **Safety release.** 0.7.7 fixes three memory-safety bugs. Each let a program
> that uses freed memory compile: a labeled `loop` at the end of a body that
> gives a view of a local (0.4.0 through 0.7.6,
> [advisory](docs/advisories/2026-12-22-labeled-loop-value.md)); an owner
> declared inside a value and named with no mark on the left of `??` or before
> `?` (0.3.0, the oldest tested, through 0.7.6,
> [advisory](docs/advisories/2026-12-22-fallback-owner.md)); and an owner a
> `raw` block's last line gives with no mark (the same releases,
> [advisory](docs/advisories/2026-12-22-raw-block-value.md)).

The summary is in [docs/releases/v0.7.7.md](docs/releases/v0.7.7.md).

### Key points

- `task.select` takes named arms alone; `tools/migrate-select.py` rewrites the old closure arms.
- `RIG_PROJECTION=0` is gone; no program's verdict or Zig changes.
- A loop of text appends, a long comparison, or a large Map's rebuild no longer holds its worker past its turn.

### Breaking

- **`task.select` takes named arms alone.** An arm that gives a function, `!ch.on_recv(f)` or `!ch.on_send(<v, f)`, the old spelling, is rejected; the error names the arm and the `match` that runs what `f` did (`x = match task.select(a: !a.on_recv(), b: !b.on_send(<s))!` with `.a(v) => f(v)` and `.b => 0`). `tools/migrate-select.py` rewrites a program ([MIGRATING-0.7](docs/MIGRATING-0.7.md)). Nothing in std, the examples, bench, Trig, or loco used it.

### Removed

- **`RIG_PROJECTION=0`, the switch that turned the read-view projection off.** 0.7.4 kept it for users to compare and to bisect. A place reached through a read view is now always a read view, and the variable is no longer read (`test/cli/projection_always.sh`). No program's verdict or Zig changes: with the switch unset, 0.7.6 did the same. `RIG_PROJECTION_STATS=1` and `RIG_PROJECTION_VERIFY=1` stay. The off mode is only in a self-check build of the compiler (`-Dself-check=true`, which a debug build is by default; a plain or release build never is), under the internal name `RIG_SELF_CHECK_PROJECTION=0`: Rig's own suite compares the Zig, the frame accounts, and the `inline` decisions of both modes with it (`tools/emit-equal`).

### Fixed

- **Soundness: a labeled loop that is a body's last line is checked as the body's value** (CORE §2, §3): `$out: loop` with `break $out ?b` may no longer return a view of the local `b`.
- **Soundness: a name declared inside a value follows the copy rule where `??`, `e?`, and `catch` pass it through** (CORE §2): `.b(v) => v ?? x` of an owning `v` needs `<v` or `+v`, as `o ?? x` of an outer `o` does. The last line of a branch, an arm, or a block there still moves out, and a later use of it, a `defer`'s too, is reported.
- **Soundness: what a `raw` block gives follows the copy rule** (CORE §2, SPEC §15).
- **An error between two named arms of `task.select` or `task.poll` says why.** Two arms that each make a write view of one place, or one that takes what another views, are reported with the select, which makes every arm before it runs one, as two closure arms were; named arms gave only "still used here, by the call".
- **A long text computation stops where the scheduler asks** (#1619). `String`'s appends, a long comparison of bytes, and a large Map's or Set's rebuild ran where a signal stops nothing, so a loop of them could hold its worker until it ended: a 20 ms sleeper beside a loop that appends Ints woke up to 395 ms late on two loaded CPUs. They run in the program's section now, or pay the yield they owe as they return. What is left is a large allocation's page mapping on Linux, 6 to 13 ms.
- **Scheduler tests that failed under heavy load but passed alone are reliable** (#1619).

## v0.7.6 (2026-12-22)

> **Safety release.** 0.7.6 fixes the two memory-safety advisories of
> 2026-12-19: a view of a `for` loop's element that outlives a temporary
> the loop's header made (0.7.2 through 0.7.5,
> [advisory](docs/advisories/2026-12-19-loop-temporary.md)), and a generic
> function whose `from` or `keeps` clause leaves out the parameter a
> view-typed `T` comes from (0.3.0 through 0.7.5,
> [advisory](docs/advisories/2026-12-19-generic-view-source.md)).

### Key points

- Fixes both safety advisories: a generic body's `from` and `keeps` now cover a `T` read through any view of a parameter, closures and function values included, and a view of a loop's element no longer outlives the header's temporary.
- A generic function that leaves such a parameter out of its clause is rejected at every `T`; name the parameter, or bound `T` by `Owned`.
- A by-value parameter's `T` counts only where it is read (item 6's flow-precise taint), and a bare owner's loop binds in place as over `?xs`.
- `?` and `+` over a join (`if`, `match`, `??`, `catch`) go on each leaf; `+` of an optional of a view clones what it reaches.
- Unwrapping through a read view is a read, and `_ = w` of a write view reads as `x = w` does.
- The reference checker's 563 blind spots of 0.7.5 are closed, and a debug build's panic trace reads the debug information once.

### Added

- **A read match copies a payload that is itself a read view** (CORE §2 sentence 4, decision 7b): under `match w` or `match ?w` of a `w: G[?List[Int]]`, or of a `w: G[?T]` in a generic body, `.a(r)` binds a copy of the field's view, which views what `w` views, so `r` may be returned or kept past `w` (`w = gwrap(x)` / `match w` / `.a(r) => r`, `if w matches .a(r)` / `return r`, and `w => match w` of a catch-all). It still may not outlive what `w` views. `match !w` is unchanged. Non-breaking: 0.7.5 rejected every such program.
- **`<s` of a match payload binding moves its view** (CORE §2 sentence 2, decision 7a): `y = <s` of a `match !e` binding moves the write view into `y`, and of a `match ?e` binding the read view (a bare `match e` binding stays for use); `y` then limits `e` as the binding did until its last use, so a write or reassignment of `e` while `y` lives is rejected. `break <t` moves the view out of a loop, and a statement `<s` ends the view. Where an owner is expected (`y: List[Int] = <s`, an owning parameter) and `e` is a place the function owns, a `match ?e` binding is rejected with "`s` is a view of `e`; write `+s` to copy it, or `match <e` if nothing uses `e` after (no view, closure, task or `defer` of it)"; elsewhere with "it is a view of `e`". Every hint on a payload binding names a fix that compiles: the copy `+s` only where the value clones, `match <e` only where no `drop` body is on the way and the field is no view (`a(r: ?List[Int])`, which `match <e` gives again), conditioned on nothing using `e` after (a view, closure, task or `defer` of it, or a loop's next turn), and the for-use hint of a bare `match x` of an `as` binding names `match ?x`. A `match !` whose subject is itself a write-view binding (`match !`, `if !o as`, `for t in !v`) is planned. Non-breaking: 0.7.5 rejected every such program.
- **Unwrapping through a read view is a read** (0.7.6 item 4, design "propagation" §2.3): `??` and `e?` over a read view of an optional whose value does not copy give a read view of the value, one level per unwrap (`?o ?? ?d` of an `o: R?` is a `?R`; `(o?).name` returns `none` or a view), which loans the whole optional while it is used; plain data is still copied out (`n = ?oi ?? 0`). A `?` written over `??`, `catch`, or `e?` goes on each leaf, as over a branch: `?(o ?? d).name`, `?(oi ?? 0)`, `?(x if c else 0)`. A value made in the statement on either side (`mk() ?? r`, `mk() catch r`, `m.get(k) ?? String("none")`) is viewed for the statement, so the form is usable there, and kept it gets one message naming the `+(…)` fix that clones the value it gives (or, for a type with no clone, the `if … as` split). A generic `o ?? d` of an `o: ?(T?)` is a `?T`. Every literal is static data: `?0` views a constant. Programs 0.7.5 rejected (a view cannot give up the resource inside it; a view of the temporary outlives its statement) now build; none that built changes meaning.
- **A join is used and kept leaf by leaf** (0.7.6 item 1, design "propagation" §1–§2): an `if` or `match` value, a `loop`'s `break` values, `??`, and `catch` whose leaves mix owners, views, and literals no longer stop at "incompatible types": `T`, `?T`, and `!T` meet at `?T` when `T` does not copy (a generic `T` not bound `Copy` included), and `String`, `?String`, and `Static` meet at `?String`, so `print((a if c else b).name)` with `a: ?P`, `b: P`, and `m.get(k) ?? "guest"`, need no mark. Kept, the join takes its one `?` (`k = ?(a if c else b).name`) or `+`, and `+` always clones, as in 0.7.5: over a join, each leaf (`+(a if c else b)` is `+a if c else +b`). `+` of a value made there of a type with no clone says it is a value of its own already: drop the `+`. A join kept bare gets one message naming the leaves an owner holds and only fixes that compile (`` `(a if c else b).name` may give `b.name`, which `b` owns: write `?(a if c else b).name` to view it or `+(a if c else b).name` to clone it ``), in place of one error per leaf; a handle beside a view of what it holds says to view the field on each branch. A `?` over a join emits the same Zig as one on each leaf; a `+` over it clones the value it gives, only the selected leaf, once, with the same result as `+` on each leaf. A call that never returns is no leaf, as `return` is (`?(o ?? die())`), a loop's `break ?x` values keep a view as a block `if`'s do, a string literal beside values made there is a `String` (`u = <s if c else "lit"`).
- **A join's messages name fixes that compile** (0.7.6, the cleanup after the join PR): `<` over a join moves each branch (`` move each branch: `<a if c else <b` ``, `<o ?? <b`, `mke() catch <b`), where the hint named one leaf, and where a name it would move is used later (a later use, a view, a capture, a `defer`, a loop's next turn) it copies the value (the `<` removed), clones each branch (`+a if c else +b`), or offers no fix; a write view over a join with a value made there offers no `!` on each branch, which could not compile; a handle beside a view of what it holds, with no field after the join, binds a view of the value first (`v: ?P = ?h`); a leaf a branch declares as a view of a place outside the join (`w = !dp`) is offered the `?` beside the clone; and a write through a name M1 reported, or a write view of it (`set(!k)`), is no second error, until the name is assigned again. No verdict changes.
- **`_ = w` of a write view reads as `x = w` does** (0.7.6, CORE sentence 1): of a value that copies (`!Int`, `!Static`, `!Point`), it copies what `w` sees and discards the copy, and `w` stays a write view, written through after; a parameter, a loop's `for t in !v`, a result taken out of several, and a branching value (`_ = (w if c else v)`, `_ = e catch d`) do the same. Of a value that does not copy (`!List[Int]`), it is rejected as `x = w` is, and the message names `_ = <w`, which ends the view. The hint for an owned result an `as` binds names `_ = <name` too. Owners' `_ =` is unchanged; programs 0.7.5 rejected now build, and none that built changes meaning.
- **`+` over a join emits as `+` on each leaf** (0.7.6, CORE §3): `+(a if c else b)` is checked and lowered as `+a if c else +b`, so only the leaf chosen is cloned, in its branch, and the Zig is the per-leaf spelling's byte for byte, debug and `--release`, with no drop flags for the leaves read in place: an `if` value, `else if`, nested joins, `??`, and `e?`, wherever the join stands (a binding, an argument, a field, a function's last value). A made leaf is cloned as `+` on it would be; a jump, a call that never returns, and `none` take no `+`. A string literal leaf takes no `+` and is a `String` beside the others (`+(t if c else "lit")` is `+t if c else "lit"`), and a path from an `if` or a `match` goes on each leaf (`+(a if c else b).name` is `+a.name if c else +b.name`, a nested path and a method call too). `catch`, `e!`, and `??` or `e?` over an optional of a view (`m.get(k) ?? d`) keep the clone over the whole join, since no `+` is written on the value they take, and so does one with a made value that holds views. A statement rejected as written keeps its `+` whole, so its messages are unchanged: `+` over made values that hold views (`+(mkq(?t) if c else mkq(?u))`) is still rejected with main's message, and binding each to a name first compiles.
- **A by-value parameter's `T` counts where it is read** (0.7.6 item 6, CORE sentence 7): in a generic body, a parameter taken by value whose type holds a `T` (`mk: W[T]`) carries what its caller's argument viewed, and that now goes with its value through `l = <mk`, a copy, a call, an object, or a List; the parameter counts as returned or stored only where a `T` is read out of what holds it, at any depth of locals. A body that moves `mk` into a local and returns only what `a` and `d` view, `from a, d`, now builds, where any read of `mk` named it before; one that returns a `T` of `l`, of `?l`, or of a chain of holders of `l` is still rejected. Non-breaking.
- **A plain object copied through a read view holds what its holder views** (0.7.6 item 6, CORE sentence 7, SPEC "Views": a value that copies is copied): with `r = ?rr`, `k: H = r.h`, bare `k = r.h`, `H(hv: r.h.hv)`, and `r.h.hv[1..]` of an `h: H` that holds a `?String` copy the view the field holds, so `rr` may be changed or replaced while they live, as after `k: H = rr.h`; they still may not outlive what that view views. `k = ?r.h` and `?r.h.hv` still view `rr`. Non-breaking: 0.7.5 rejected every such program.

### Breaking

- **A generic function that returns or keeps a `T` from a parameter its `from` or `keeps` leaves out is rejected, whatever `T` its callers use** (0.7.6, the g25 fix, CORE sentence 7): `fun pick[T: Clone](a: ?W[T], mk: W[T]) -> T? from a` whose body returns `+x` of a `T` read through a holder of `?mk` (`w = deep(?o)`) was accepted, and ran right for an owned `T`; a generic body is checked once for every instance, and for a view `T` `+x` is a view of what `mk` views, so it is now rejected with "`pick` returns a view of `mk`, but its signature says it views only `a`" (or, for a store, "say so: `keeps a, mk`"), as the same body reading `?mk` directly already was; so is a `T: Copy` copied out of `p` through a local holder and a call chain (`deep(?h1).v`, `-> T from a`) at an `Int` instance (SPEC "Generic bodies": in an instance a `T` may hold a view unless its bounds give `Owned`). The message offers both fixes: name the parameter, `from a, mk` or `keeps a, mk`, and the program builds and runs as before; or, if `T` never holds a view, add `Owned` to its bounds (`[T: Clone + Owned]`), which a caller with a view `T` then may not use. A closure value carries every capture's loans, as it already did for a call of it, `g()`, and as a body over `?String` does: so a generic body whose closure captures a holder of `mk` beside the views its `T` comes from, and gives that `T` through `call(?g)` or stores it through a write capture, is rejected the same way; so is `call(?fn)` of a plain function value `fn: fun() -> T` whose `from` leaves out `fn`. A body that stores what a callable parameter gives, through a helper that calls it (`neighbors_of(?jobs, j, neighbors)`), now keeps that parameter, as a direct `neighbors(n)` already did: Trig's `breadth_first_search_parallel_ex` (core/bfs.rig) was the one hit, `keeps get_key` → `keeps neighbors, get_key`, which checks on 0.7.5 too. A generic body that gives a function value a write view parameter (`f(!w)`, `T` result) now asks each instance's `T` to hold no view, as one given `!@` did, and so does one given a write view of a value that holds a `K` beside a view of the body's memory (Trig's `breadth_first_search_parallel_ex` instances hold none). The same two rules now cover a function value that views the body's memory, passed beside the write view (`prep(!ks, ?g)` with `g = |?t| t`, or a method that `keeps g`), and a function value called inside a closure (`g = |?mk, ?t| mk(t)`); the rule for a write view parameter asks only of a body that writes through one, or hands one on, so a callback that only reads (`r = f(w)` then `print(w.n)`) is accepted at a `?String` instance. A view of what a write view parameter sees, passed beside (`prep(!ks, ?w.name)` then `w.name = …`), and a result that holds a view of its own beside a `K` (`mk(?t).k` of a `Pr[K]` with `s: ?String`, or `-> (K, ?String)`) are refused at a view instance the same way. So is a bound API method's result that carries a type parameter or an associated type, given a view of memory the body owns (`m.make(?t)` with `fun make(?@, s: ?String) -> Item from s`, at an `M` whose `Item` is a `?String`), and a function value's result that reaches an associated type (`f: ?fun(?String) -> M.Item`). An API's default method that gives such a result (`fun dflt(?@) -> Item from @` returning `@make(?t)`) is checked at each type the program calls it on. None in std, the docs, examples, bench, or loco.
- **A join of `?`-written views keeps the view** (0.7.6, join split rule 2): `k = ?oi ?? ?0`, and a block `if` or `match` whose every leaf is written `?`, now keep the view as `k = ?(oi ?? 0)` does, so the viewed place is loaned while `k` is used; 0.7.5 copied plain data out. Two test cases pinned the copy; nothing in std, the docs, examples, bench, Trig, loco, or test/views changes. A program that reassigns the place while `k` lives drops the `?`s to copy ([MIGRATING-0.7](docs/MIGRATING-0.7.md#joins-076)).
- **A write view a branch binds, kept through a join that meets as a read view, is written `?w`** (0.7.6 item 1, cause C, owner-approved): `keep = if c` / `w = !dp` / `w` / `else ?dp` was accepted with no mark; it is now an error with the `?w` fix, and the marked program emits the same Zig. None in std, the docs, examples, bench, Trig, loco, or test/views.
- **`+` of an optional of a view has the owned type** (0.7.6, Core sentence 2): `+o` of a `(?T)?` is a `T?`, not a `(?T)?`, and `+m.get(k)` of a `Map[K, String]` a `String?`. A program that took the copied view where a `(?T)?` goes (`keep: (?T)? = +o`) writes `o` there instead, or `?` on what the new `T?` holds; a `+o` of a `(?T)?` whose `T` has no clone is rejected, and so is a `(?U)?` given where a type parameter bound by `Clone` goes (`dup[T: Clone]`), when `U` has no clone.
- **A view of a loop's element in a temporary its header makes is not kept past the loop** (0.7.6, Core §3): `for x in ?mk(v).arr` of plain data, and in a generic body `for x in ?mkb(v).arr` or `for x in mkb(v).arr`, then `k = ?x` read after the loop, or `?x` returned, stored, pushed, or left with by `break`, is rejected with "a view of the temporary `mk(v)` outlives the loop, which drops it at its end; bind it to a name first". 0.7.5 accepted it and kept a pointer into the header's temporary. Bind the made value to a name first (`m = mk(v)`, then `for x in ?m.arr`), or keep a copy (`k = +x`). None in std, the docs, examples, bench, or Trig ([MIGRATING-0.7](docs/MIGRATING-0.7.md#a-loops-header-temporary-076)).

### Fixed

- **Soundness: a generic function's `from` and `keeps` now cover a `T` read through any view of a parameter** (affects v0.3.0 through v0.7.5; [advisory](docs/advisories/2026-12-19-generic-view-source.md)): a `T` read through a view of a by-value (`mk: W[T]`) or view (`mk: ?W[T]`) parameter that reached it through a local, a call or nested holders (`o = R(r: ?mk)`, `w = deep(?o)`, `match w.o` / `.some(x) => x`) did not count as coming from `mk`, so a clause that left `mk` out was accepted, and when `T` was a view type the caller could free what the result viewed (the sanitizer stopped each debug run; `--release` printed overwritten strings and stale slices). The same held for a closure that stores such a `T` through a write capture (`g = |!dst, ?h| !dst.push(h.r.v)` with `h = R(r: mk)`), for a closure that gives one through a generic call (`call(?g)`, `call(|?h| h.r.v)`, `run(?g)`) or to a callee that stores what it returns, for a callable parameter passed on (`call(fn)` of `fn: ?fun() -> T`), and for a function value given a write view parameter (`r = f(!w)` of `f: ?fun(!P) -> T`, then `w.name = ...` while `r` lives), which at `T = ?String` read freed memory, and for a function value given a write view of a value of the body's that holds `K`s beside a view of the body's memory (`prep(!lvl)` with `lvl = Lvl(ks: List(), src: ?jobs)`, then `level = swap(!lvl.ks, List())` while `jobs` is dropped), where a `prep` that pushed `?l.src[0].s` at `K = ?String` left `level` viewing freed bytes (v0.3.0 through v0.7.5): such instances are now refused at the call, as one given `!@` already was; adding `Owned` to the type parameter (`go[T: Owned]`, `bf[K: Owned, N]`) does the same on 0.7.5. The checker now follows such a view through every local it passes, at any depth, and where a closure is made, and marks the parameter, so the clause must name it (`from a, mk`, `keeps a, mk`). Of a sweep of 360 programs, main and v0.7.5 accepted 58 unsafe ones and v0.3.0 through v0.7.4 68; all 68, and the 58 written with `+x`, are rejected by the compiler and the reference checker (`bin/rig-oracle`, which shared the gap, and now also rejects 42 bodies it had left to the compiler) and are tests now (test/rig/ownership-generic-held.rig.test), with the view-route audit's 8 deep copies (`deep(?h1).v` at depths 1, 3, 16 and 17, which printed freed bytes), beside the safe neighbours, which run as before. The emitted Zig is unchanged. A bound API method's result, or a function value's result that reaches an associated type, given a view of memory the body owns, is refused at a view instance the same way, as is an API default method that does so through `@` (#1620).
- **Soundness: a view of a loop's element in a temporary its header makes no longer leaves the loop** (affects v0.7.5 for plain data, `for x in ?mk(v).arr`, and v0.7.2 to v0.7.5 in a generic body, `for x in mkb(v).arr`): such a loop binds its elements in place in the header's temporary, and a view of one could be kept past the loop, returned (`return ?x`, `return ?x.l`), stored in a field or a List the caller reaches, given to a `keeps` call, or left with as a `break` value, each pointing into a temporary that had ended; a returned or stored one read another frame's memory (wrong values in debug and `--release`; the sanitizer sees only the heap). The elements now carry a loan on that temporary, which the loop's end drops, as a part of a held value's already did; a view used within the loop (by a holder declared before it too, which is not read after the loop or on its next pass), and a copy kept past it, are unchanged, and so is the emitted Zig. Found by the reference checker (C5, C6); the 19 cases of the escape grid that 0.7.5 accepted are tests now (test/rig/ownership-header-temp.rig.test). See the [advisory](docs/advisories/2026-12-19-loop-temporary.md).
- **`+` of an optional of a view clones what the view reaches** (0.7.6, Core sentence 2: `+` always clones): `+cache.get(1)` on a `Map[Int, Rec]`, and `+o` of a `(?Rec)?` anywhere (a local, a parameter, a field, an argument, a return, a closure's `|+o|`), give a `Rec?` of their own, `none` staying `none`; a `((?Rec)?)?` gives a `(Rec?)?`, and a `(?String)?` a `String?`. Before, `+` copied the view and kept the type `(?Rec)?`, so the Map stayed viewed (`!cache.put` after it was rejected) and `fun pick(o: (?Rec)?) -> Rec?` with `+o` did not type-check. `+` of an optional of a view of a type with no clone is now rejected, as `+` of the view itself is.
- **A loop over a bare owner keeps `?x` as over `?xs`** (0.7.6 item 6, SPEC "Names a header binds": `for x in xs` and `for x in ?xs` make the same program): `for x in xs` over a local array or List, a field of a local, an array parameter taken by value, or an array field reached through a read view (`h.arr` of an `h: ?H`) binds a plain-data element where it stands when the body writes `?x` or a view of a part of it, so `k = ?x` or `best = ?b.hit()` kept past the loop views the source, as over `?xs`, where it was rejected ("`x` is dropped here … while a read view of it is still in use"). The source stays read-only while the view lives, and a view of a source the function owns still may not leave it; over a value the header makes (`for x in mk(v).arr`), the element carries the loan on that temporary that `?mk(v).arr` gets (#1594), so a view of it still cannot leave the loop. A view of a name a header binds of the element is a view of the element: `match row` then `[_, ..r] => k = ?r`, and `for x in row` then `k = ?x` inside `for row in grid` over a matrix, bare or `?` at either level, which every form rejected before; the inner loop's element views `grid`, which stays read-only while `k` lives. The emitted Zig is the `?xs` program's. A false rejection: nothing that built changes.
- **A generic `match` arm gives its payload as a view where a `?T` goes** (#1611, CORE sentence 4): `fun pick[T](a: ?W[T], p: ?V[T]) -> ?T from a, p` whose arm `.one(x) => x` ends the body was rejected with "copies a `T`: write `[T: Copy]`", though `return x` in the same arm was accepted. A bare view at the tail of a block, branch, or arm is now given as the view it is. The view-route audit's 12 false rejections of this shape are accepted and run right; a clause that leaves `p` out, a `p` taken by value, and a clobber of what the result views stay rejected. Nothing that built changes.
- **A caught panic's trace reads the debug information once** (#1617, debug builds only): each trace read every site table's files again and walked the compile unit for inlined calls, about 0.3 to 0.5 s a panic in a large binary, so a test that catches many panics could pass its time limit under load (concurrency-isolate.024 took 14 to 18 s of its 30). `runtime.TraceMemo` keeps each frame's place and inlined calls by address (at most 4,096 frames), and the trace text is unchanged; isolate.024 now takes about 1.2 s. Release builds do not compile it.

### Tools

- An `# oracle: FUNCTION unknown` line pins an abstention the reference checker (`bin/rig-oracle`) is known to make, such as a generic instance at an owner or a view, whose instance check it does not model, so one that turns into a verdict shows. The seven bodies the compiler checks at the instance (test/rig/ownership-generic.rig.test, `poke`) pin theirs.
- `test/rig.rip` names each case's Ripsaw run, `ripsaw run -l rig:unit --name std-text.042r`, so `ripsaw status` and `ripsaw history` show which case a task is (one that ran away with memory, one that waits), while every case shares the job `rig:unit`, whose memory need Ripsaw learns (#1590, then #1615: a job per case reserved the full 2.5 GiB each, and jammed pup's memory twice); a launcher under `--max-label` (`rig:build`, `rig:views`, `rig:oracle-trig`) gets no name. `test/cli/runner_labels.sh` tests both.
- test/views/traps.py holds the 0.7.3 projection review's use-after-free traps (section 18): a call or method through a `?T` result of a value made in the statement, kept by a name, a push, or a header (`k = first(mkrs(?t)).inn.nam()`, `k = ?pass(mkr(?t)).name`, `for x in pass(mkr(?t)).xs`), 13 programs main rejects: 6 that v0.7.2 accepted and that read freed memory (`first_mth`, `first_get`, `first_getq`, `push_mth`, `pass_inn_nam` with and without the `?`), and 7 it already rejected, which the projection rule must keep rejected; with three safe neighbors (each used in its statement, kept through a value a name holds, and `k = first(mkrs(?t)).hv`, a view of `t` the temporary carries) that main accepts and runs.
- test/views: a `part.while` row that returns no longer writes `while`'s `break` after the `return`, which made each of its 132 programs unreachable code (the `twins.py` generator; `gen.py` already dropped it); the 104 lines of `known.txt` that cause gave (52 class 3, 52 class 9) are gone, and their programs take the verdicts of `part.if`'s.
- `swarm test/rig.rip --grep REGEX` runs every area that has a case whose source matches the regex (test files, `examples/`, `test/torture`, the docs, the scripts of `test/cli`), and those alone; `--list` prints the areas and their matching cases without building; a regex that matches no area is an error. The gates rule: before a completion stop, run every area that tests a changed construct, plus `errors-*` (`docs/internals/process/gates.md`).
- The reference checker (`bin/rig-oracle`) views a bare place wherever a read view of its type goes (Core s4), and a binding seen in place goes as the view it is (s1): a result (`return v`, `return k, d`), an object's or a payload's field by name or by position (`Holder(x: v)`, `Holder(v)`, `Ret.got(v)`), a field a type parameter declares at a `?T` instance (`Box[?T]`), a generic receiver's parameter (`!m.put(1, v)` of a `Map[Int, ?T]`), a field stored (`h.x = s`), and a name declared one (`k: ?T = s`). A generic body that returns such a view of a local is now C5, as the compiler's sema error says; over a parameter's view it is still accepted (the reviews of #1534, L2, and #1587). Its verdicts are `# oracle:` tests in test/rig/ownership-oracle-returns.rig.test.
- The reference checker closes the 563 blind spots 0.7.5 listed, where only the compiler stood between a program and a view of changed memory, and the compiler was right in each: a view through a chain over a read view's slice (468, #1560), a rest of a call's result or a held write view (87, #1564), and a Map's value reached in a `for` over a read view (8, #1566). It also gives a named rest a loan of its own (#1568, where it was too strict), keeps a write loan through a call's result over a held write view (#1570), a loop's `break <t` (#1571), and a closure that captured `?hw` or a view of one (#1572, #1573), and decides read views of joins (`?(a if c else b)`, `?(o ?? d)`, `?(f() catch d)`, `?o?`, a header's subject) where it abstained (#1578). Only test/oracle/ and tests changed.
- `test/hints.py` applies every fix an error's messages offer and checks the program again, and `test/hints-allow` lists the wrong ones by family, with `test/cli/hints_count.sh` holding the counts of fixes it cannot place or that are not one edit to their record (#1580).
- `test/rig.rip` tells Ripsaw a views shard's memory need and the disk need of builds and views sample shards, takes a task's exit code as its verdict (Ripsaw's notices are not deaths), and gives unmarked unit cases 2,560 MiB (#1561, #1565, #1575, #1600); the projection gate scripts fail on an empty or short comparison (#1581); judge words class M3 as a loan-check error (#1577); `cli.runner_notices` has a stand-in `tools/no-swap` on Linux (#1569).
- The bench guards: text's is recorded again at 0.7.5, and the guards run on the Mac (#1559), json's builds std.json as a std module again (#1606), and slow-rows row 10 (std.json's 0.2-1.7% more instructions since 0.6) is closed as a trade the owner accepted (#1616).

## v0.7.5 (2026-12-18)

### Key points

- A stabilization release: fewer false rejections of views, and a few checker and code-generation fixes.
- The keeps that 0.7.4's rule missed now take their `?`, each with an exact fix; `tools/migrate-marks.sh` writes them.
- A loop over a read view can keep a view of a plain-data element, and a module constant's name in a payload tests the field.
- A Map or Set of views keeps them only until its last use, and a view read through a view field outlives a move of its holder.
- The read-view projection no longer changes which functions are inlined, and a call's view of its own arguments takes no statement slot.
- The reference ownership checker is closer to the compiler, and a crash that passes on rerun no longer leaves a gate green.

### Added

- **A loop over a read view keeps a view of a plain-data element** (SPEC "Names a header binds", owner-approved for 0.7.5): `for x in xs` over a `?[3]Int`, a `[]Int`, a `?List[Int]`, or `?xs` binds a concrete element that copies (a number, a plain object, an array, an optional of one, a mask) where it stands when the body writes `?x` or a view of a part of it, so `return ?x`, `return ?x.v`, `k = ?row[1..]` past the loop, and `!out.push(?x)` are accepted at `Int` as they already were at a generic `T: Copy`. Bare uses still read the value; a source the header makes, a by-value or local array, an iterator, and a bare keep stay rejected. Non-breaking.
- **A module constant's name in a payload tests the field:** `.circle(K)` and `.circle(r: K)` match a circle whose `r` holds `K`'s value, in `match`, in `matches`, and under `match !s` and `match <s`, as `.circle(2)` does; the constant is held to a constant pattern's rules (an integer, a `Bool`, or an enum value Rig knows when it checks the program, of the field's type) and binds nothing. `.circle(:K)` still names the field. 0.7.4 rejected every such program, so none that built changes meaning.
- **Fewer false rejections of views** (0.7.5 item 6, part 2; each accepted program has a test that runs it under the sanitizer and with `--release`):
  - a literal, range, or `.at(3)` payload pattern matches a `?Int` or `?Bool` as the value it views (`match at(?xs)` / `0 => ...`), and a constant of literals goes where a `?Int` goes (`f(4 + 1)`, `f(-1)`), as `f(4)` and `f(y + 1)` do;
  - a field declared as a read view, read through a read view (`k = r.hv` or `?r.hv` of an `r: ?R`), counts as the view it holds, not as a view of `rr` (CORE sentence 7), as `k = rr.hv` already did; so does one of a call's read view walked by a loop (`for x in firstv(?vs).l` with `!vs.clear()` in the body);
  - a slice of a call's read view walked by a loop (`for v in ?first(rs).xs[0..]`), a `?` on a call's read view in an `as` header (`if ?first(rs).xs.find(f) as v`), a view through a call's read view stored in a field (`hh.hv = ?pass(r).name[1..]`), and a loop over a part of a name another loop binds over a read view (`for r in rs` / `for v in ?r.ins` / `!l.push(v)`) are accepted as their bound forms are.

### Breaking

- **The keeps the header-names rule missed take their `?`** (CORE §2, "When a header reads something you own or can write with no `?`"): a text element a chain's `find`, `min`, `max`, `min_by`, or `max_by` gives over an owner, a field, a slice, or a held write view (`if xs.find(f) as v` / `k = v` of an `xs: List[String]`); a part of a call's view of an owner kept in a name declared before the header (`match pass_xs(xs)[0]` / `v => k = v`); a `!` header's name as a branch of a value that meets as a read view (`keep = if !op as v` / `v` / `else ?dp`); and a header over a name another header bound that owns what it took (`if mko() as v0`, `while !xs.pop() as v0`, `for v0 in <xs`) or is a write view (`if !o as v0`, `for v0 in !xs`), read bare as a local is (`match v0` / `v1 => k = tail(v1)`, `v0.find(f) as w`). 0.7.4 accepted each with no mark; each is now an error with an exact fix, and the marked program emits the same Zig. Of test/views's programs, 256 are newly rejected. Over a read view the names are read views and stay accepted: `@xs.find(f)` in a `?@` method, `qb.xs.find(f)` of a `qb: ?Box`, `match pass_xs(vw)[0]` of a `vw = ?xs`. std, the docs' examples, examples/, bench/, Trig, and loco need no change. `tools/migrate-marks.sh --apply PATH` writes the `?`s ([MIGRATING-0.7](docs/MIGRATING-0.7.md#the-keeps-074-let-stand-bare-075)).

### Fixed

- **A Map or Set of views keeps them only until its last use** (CORE sentence 6): a `Map`, `Set`, `HashMap`, or `HashSet` counted as running a `drop` body, so the views it held stayed in use until its scope ended, and `s = mkm(?t)` / `r = f(?s)` / `clr(!t)` was rejected though `r` is an `Int` (the views generator's `part.get:own:int:ret:chgt`). A table's drop drops each entry and frees memory, as a List's does, and reads no view, so it now runs a body only where a key or value does. A table used later, one whose key or value has a `drop` body, and a call's result that could hold a view still keep the views. Non-breaking.
- **A view read through a view field outlives a move of the field's holder** (CORE §5, "A view reached through a read view that a value holds counts as that view"): `k = v0.hv` or `keep = v0.hv[1..]`, with `v0` an element of `ms` and `hv: ?String` a view of `t`, is no longer rejected when `ms` is then replaced; the view is of `t`.
- **Nested closures check in time that grows with their depth** (SCOUT row 29): a closure given to a generic call, in a `??` fallback, or to `reduce`, `par.map`, or `task.isolate` is checked quietly to learn its type and then for real, and each check did the same for every closure inside it, so 24 levels took minutes to years. A quiet check of a closure body that reported nothing is now kept and answers the next one with the same inputs, while the program has no error; 24 levels of each shape check in about 0.02 s. A program that already has an error, a closure that captures a field path, and a std form's closure that uses `!` still check in exponential time ([INTERNALS](docs/internals/INTERNALS.md#closures-checked-quietly)).
- **A closure checked before its parameters have types:** a closure given to a generic call is checked to learn its type, sometimes before the call's other arguments bind its parameters, and then for real. What that first check found was kept: the types of its calls' arguments, and a chain it rewrote. So `ap3(|c| id(c.len + 1), |b| String("q"), n)` and `ap3(|c| [c].map(|x| x + 1).sum(), |b| 5, n)` passed `rig check` and failed to build with an internal error, and `ap3(|c| [c].map(|x| x.len).sum(), |b| String("q"), n)` was accepted though `[c]` copies an owner. Each check of a closure body now keeps what it finds to itself, and a rewrite is made only by a check that knows the parameters' types; the last program is rejected as `[c]` is anywhere.
- **A projected part of a call's view of its arguments may leave the statement** (#1542): with the rule on, `?x.pragmas()[1].name` returned from a function `from x`, `?@f.pragmas()[1].name` from a method `from @`, a match arm's value, and a closure's return are accepted, and so, rule on and off, is a task's argument (`t = count(f.pragmas()[1].name)&`). They were rejected as views of a temporary (`f.pragmas()`), which holds nothing to drop. A view of a local, of a temporary self or argument, or of a parameter not named in `from` is still rejected, now naming the place it views (`l`, `make(3)`).
- **A chain inside a `new`, or inside another chain's source, is checked as written:** in `new k = xs.map(|+k, x| x + k).sum()` the capture `+k` and in `new xs = xs.map(f).collect()` the root `xs` found the binding being declared (rejected: "used before it has a value"); and in `two(xs.map(|x| x).sum()).map(|y| y + 1).sum()` the inner closure's parameter was left untyped (an internal error in emit, or in a self-check build). Both found by the review of #1532–#1533 and its fuzz (f0708). Also accepted now, each correct: a `new j` inside a block-valued `new j` (it reads the earlier `j`, with no chain involved), and a stage's argument naming the `new`'s own name (`new k = xs.take(k).sum()` reads the earlier `k`); and the false "`List()` needs its element type" rejection of `new xs = xs.map(f).collect()` and of a `collect` nested in another chain's source is gone. A chain in a `new` that reads the name with no earlier binding now says "use of unbound name `s`", as `new x = x + 1` does.
- **A written `+(?place)` of a String clones the place, as `+place` does** (zig.py's twins): `+(?r.name)` made `rig.String.of(.{ r.name.bytes() })` where the projected `+r.name` makes `r.name.clone()`; a written `?` of a String member, element, or name now emits the same, so a written and an implied `?` make one code.
- **The read-view projection no longer changes which functions are inlined** (slow-rows row 9b): the inlining size rule counted each `?` the projection makes as an operation, so 11 of Trig's functions changed `inline` status with the rule on. It now counts the place, as the rule-off build does, and a projected body's frame account (its operations, bytes and reach) is the rule-off one; no ownership verdict changes. Trig's rule-on Zig equals its `RIG_PROJECTION=0` Zig but for 4 temporaries whose drop does nothing.
- **A call's view of its own arguments takes no statement slot** (slow-rows row 9b closed): an element read from a call whose result is a `[]T`, `?T`, or `?String` its `from` ties to its arguments (`@pragmas()[i].name == name`, with `pragmas(?@) -> []Pragma from @`) is read in place, not held in a slot whose drop does nothing (rule on and off). What the view points into still lives to the statement's end. Trig's rule-on Zig now equals rule-off's.
- **A call's view with no `from`, an optional view, or a view returned through a function value takes no statement slot** either: `?first(rs).inn.get()` (with `first(rs: ?List[R]) -> ?R` and `get(?@) -> ?String`, no `from`) is a view of `rs` and may be returned, and `m.get(k)` (`(?String)?`) holds nothing of its own. Each temporary argument and self still lives to its statement's end. A written `?call().f` now emits the same Zig as the bare form: zig.py's 108 `tmp` and 2 `blk` differing twin pairs on main become identical.
- **A chain in a `for` body over a chain, capturing the loop's name, is typed again after the outer rewrite** (#1547): `for y in xs.map(|b| b * 2)` / `t += xs.map(|+y, c| c + y).sum()` was accepted and its Zig did not build, and with `.collect()` it was falsely rejected ("`List()` needs its element type"). A rewrite's rollback now also undoes what was written to the symbols it made, so the statement is checked again whole; the same fix goes to a `for` over an iterator and over a Map or Set.
- **The actor panic tests no longer abort when a task is late** (#1557): concurrency-actor 029 and 056-059 and `dense_actors`' four programs used a 5 ms sleep to put a task inside an actor's method before the caller's isolate called the actor; on an oversubscribed machine the task came late and called the actor its panic had killed, which aborts as SPEC says (about 1 run in 500). Each now waits for a channel the method sends on once it holds the actor, and concurrency-actor.061 tests the late order itself. Isolation was never broken, and the runtime is unchanged.

### Changed

- **Less peak memory for parallel work on Linux** (slow-rows row 3): the first segment of a heap that does not lead (a parallel checker's, a server worker's) keeps small pages for its first 2 MiB, as a worker started ahead of the work already did, so a heap that writes little of it no longer faults in 2 MiB at once. Trig's peak RSS is 1.8% lower on Compiler at 4 checkers and 1.2% at 8, with no slower cell (pup, 40 rounds).

### Tools

- A crash that passes on rerun no longer leaves a burst gate green: `tools/burst-core` keeps each first-pass death whole (stdout, stderr, command, seed, load, `bin/rig`'s sha256) in `~/gate-logs/flaky/SHA10-PID/JOB/`, which nothing deletes, and exits 3 (NEEDS TRIAGE) with a `FLAKY-CRASH` line for each job that died by a signal it did not ask for (a `bomb`'s other panic among them), a fault, or a sanitizer finding and then passed, and a `FLAKY-HANG` line for each that hit its own time limit and then passed; a plain failure that passed, or a Ripsaw queue deadline (`capacity`), is listed (`FLAKY`). `tools/gate-flaky` decides, `test/rig.rip` keeps each died job's runs in `.swarm/kept/`, and `test/cli/gate_flaky.sh` tests it (docs/internals/process/gates.md, "A crash that passes on rerun"; #1556).
- `tools/emit-equal` builds programs with the projection on and off, debug and `--release`, and compares their Zig, each function's `inline` status, and every frame owner's account in every module (`rig check --facts=frames`, which now prints each owner's operations, and `--facts=frames-all`, every module's); `test/cli/projection_emit.sh` runs it over bench/shared, examples/, and std's and the projection tests, and `projection_emit_trig.sh` over Trig.
- The reference checker (`bin/rig-oracle`) rejects a generic body that returns a `match` binding read in place over a view of a local (`lv = ?l; match lv.o` / `.some(v) => return v`, a branch with `?l`, `getw(?l).o`: the final 0.7.4 review's M1), as the compiler does: the binding leaves by the declared `?T`, carrying the view's loans. It accepts a name a header binds over a slice of a `?String` a call returns (`match ?pass1(?t)[1..]` / `v => k = v`), as the compiler does. Its three known gaps for M1 are gone from `test/oracle/differences`.
- `tools/migrate-0.7.py --only=RULES` makes only the fixes of those rules; `tools/migrate-marks.sh` runs it with `--once-steps=off --only=view.kept,view.returned`.
- test/views takes the projection's wants: a place reached through a read view (`@xs` in a `?@` method, `qb.xs`, `match vw[0]`, an owned part of a name a header binds over a read view) wants no mark, and a `part.*` row's `ret` over its `?` parameter wants OK, or OWN where the owner changes after; the traps the projection changes are relabelled so (the 0.7.4 review's corrections, classes A and B).
- The reference checker closes four of its gaps where Rig was right (#1549, B1-B3, B8): a `for` over a List of views holds the List, a rest `..r` carries the loan of what its header reads, a `?String` an arm binds keeps its loans when matched again, and a `match` on a call's read-view result holds it as a view.
- The reference checker: a slice of a read-view field carries that view's loan, not its holder's, and only a named rest un-points a header's loans (#1552, A1).
- test/views (#1551): every line of `known.txt` carries a reason its header names (a reviewed list), and `--apply` adds a line only with one; the oracle is compared both ways; a comparison that does not run fails. `tools/emit-equal` fails when a comparison does not run.
- `cli.preempt` and `cli.raise_workers` build their programs apart from their timed runs (#1548): their timeouts on burst were cold compiles against the whole script's limit, not the scheduler.
- `lsp_check` skips a fail case the core lists as accepted for now (#1553).

## v0.7.4 (2026-12-15)

### Key points

- A place reached through a read view is itself a read view, so `k = p.name` of a `p: ?Person` needs no mark.
- Nothing 0.7.3 accepts is rejected, and each program behaves the same.
- The rule: use a value without a mark; write `?` to keep a read view; a read view flows through later reads.
- The cost the projection added in generated code (clones, inlining) was left for 0.7.5 to remove.

The [release notes](docs/releases/v0.7.4.md) summarize it.

### Added

- **A place reached through a read view is itself a read view** (CORE sentence 4): use a value without a mark, write `?` to keep a read view, and once established a read view flows naturally through subsequent reads. A read view is established where its `?` is written, in a type (a `?T` parameter, field, or element, a name declared `?T`, `@` of a `?@` method) or on a value (`?rr`, `for p in ?ps`, `first(?rs)`), and what is read from it is one too: a name bound to it; a field, element, or slice of it, through any handle or box on the way; a name a header binds from it; a call's view result when every input it may view is established; and an `if`, `match`, or `??` value whose every value is. So `k = p.name` and `return p.name` of a `p: ?P`, `k = @name` in a `?@` method, `for p in ?ps` with `k = p.name`, `for v in vs` of a `vs: List[?P]` with `k = v.name`, `k = first(rs).name` of an `rs: ?List[P]`, `k = r.h.name` through a field `h: *In`, and `k = (a if c else b).name` of read views each keep a view with no other `?`, where 0.7.3 asked for one. A kept read view has one `?` between it and its owner. Each such place means exactly its `?x`: the same checks, loans, and Zig. Plain data is still copied (`n = p.age`), and where an owner is expected the place is still a view: `s: String = p.name` is rejected, offering `+p.name`. Of the projection corpus's 100,247 programs, 14,837 that 0.7.3 rejects are accepted; in Trig's sources, 1,946 written `?` marks are now redundant and stay valid ([SPEC, Views](SPEC.md#views)).
- **A call given an owner takes its `?` where the owner is read:** `k = first(?rs).name` is accepted, the canonical spelling. `?first(rs).name` is accepted too, the same view with the same Zig wherever what is kept is not plain data; with plain data they differ, `first(?rs).age` copying the `Int` and `?first(rs).age` keeping a `?Int`. Both compile with no warning.
- **A `?` over a join is a `?` on each branch:** `k = ?(a if c else b).name` and `s = ?(a if c else b)` of owners, of read views, or of one of each, where 0.7.3 asked for `?(?a if c else ?b).name`. The view loans every branch's source; a branch made in the statement is a view of a temporary, "a view of the temporary `mk()` outlives its statement".
- **A join of owners given bare where a read view goes is viewed branch by branch:** `ln(a if c else b)` is `ln(?a if c else ?b)`, as `ln(a)` is `ln(?a)`. A call that keeps a view of it asks for the `?`s: "`id(a if c else b)` keeps a view of `a` while `k` lives; write `id(?a if c else ?b)`", and so does a call that stores it, `!vs.push(?a if c else ?b)`.

### Changed

- **A cell reached through a read view is a read view of it:** `k = r.c` of an `r: ?R`, a `*Cell` field, `r.i.c` through a handle, an optional handle, and an element handle keep `?r.c`, where 0.7.3 said "write `?r.c`"; a change through another handle shows through the view, as with `?r.c`. Nothing reaches inside a cell in any spelling (`r.hc[0]` of a `hc: *Cell[List[String]]`, bare, `?`, `+`, through any handle, box, or view), and a cell field of an owner or a local handle still takes its `?`.

### Fixed

- **The length of a read view of a String place** (#1510): `?@value.is_empty()` with `value: String` emitted `rig.lenOf(self.value)`, which did not build; the length is the place's own.
- **An optional of a read view of a type parameter** (#1511): `(?T)?` did not build at a one-word object; it is routed as `rig.Opt(rig.ReadView(T))`, a concrete `(?W?)?` is written the same way, and a Map's, a HashMap's, and a shared Map's `get` give `rig.Opt` of the value's view. A view of an optional where a generic optional view goes, `n(?o)` with `o: List[String]?`, infers its element.
- **Ownership messages show a branch in parentheses:** `?(a if c else b).name`, where they wrote `?a if c else b.name`, which is other code.

### Tools

- **`tools/drop-redundant-views`** removes the `?` marks the rule makes redundant: a dry run by default, `--write` applies. It finds them with `RIG_PROJECTION_STATS=1`, removes them in a work copy, and emits every program that reads each tree, debug and release, before and after; a file whose removal changes any package file (beyond the debug site table's columns, moved exactly by the edit) or makes a program fail its check, with the rule on or with `RIG_PROJECTION=0`, is put back whole, named with why. It skips `test/`, `*_test.rig` files and `test` blocks, where both spellings are checked, and edits only the emitted ```` ```rig ```` blocks of Markdown files. On this tree it removed 36 of 83: std 14, bench 10, examples 8, docs 4; in Trig's sources, counted with the rule on alone, 1,918 of 1,946 (two files put back, where the bare form does not check); Trig keeps its marks for now.

### Unchanged

- Nothing 0.7.3 accepts is rejected, with the same output: the projection corpus, its traps, the core suite, the examples, the benchmarks, and Trig. On the final commit: the core suite on x86 (14,844 jobs) and arm64, the generated ownership tests (18,309 findings, 0 new, 0 gone), a 2,000-pair corpus sample (0 runs differ), and Trig's light gate and unit tests (150 jobs).
- The runtime, and what programs do: a bare form and its `?` twin behave identically; their generated code is identical except where the twin holds a call's result in a temporary first (34,235 of 34,370 pairs identical, debug and release; the other 135 are twins like `?pass(r).name.trim()`; 62,210 runs, 0 differ). `rig check` costs 0.515 ± 0.005% more instructions on Trig's checker (1,881 ms of task-clock, within noise) and 0.128 ± 0.004% more on the workload; with `RIG_PROJECTION=0`, 0.044% and none (pup, 15 rounds, A/A arm, 95% CIs).
- Against 0.7.3, generated code differs where a place reached through a read view is now read as that view: a clone of such a String is built from its bytes (`rig.String.of(.{ x.bytes() })`, not `x.clone()`), and the implicit `?` counts toward the inlining size rule. Trig: 133 clones, 8 functions no longer inline and 3 now do, 0.065% more instructions, the same output and memory. Found by Trig's pin gate after the tag; 0.7.5 removes both ([slow-rows row 9b](docs/internals/slow-rows.md)).
- Still needing `?`: a new view of something you own or can write (`?p.name` of an owner, `?w.name` of a `w: !P`, `?s.name` of a handle, `for p in ?ps`, `first(?rs).name`); a bare join of an owner and a read view (a type error; `?(a if c else b).name` is accepted); a `?` over a `match` (no spelling yet); and `??`, `e?`, `e!`, `catch` over an owned optional or result. The last three are 0.7.5's.

## v0.7.3 (2026-12-15)

### Key points

- Every combination of header, value, and keep that 0.7.2's rule came from is now a generated test: about 324,000 programs, each built and run with freed memory detected.
- Two more kinds of program that read freed memory are errors: a method or `for` through a view a call returns, and a write through a held write view in an arm over it.
- Some programs that were wrongly rejected, or that passed `rig check` and then failed to build, are fixed.
- No safe program needs a change.

The [release notes](docs/releases/v0.7.3.md) summarize it.

### Breaking

- **A method called through a view a call returns keeps what that view views.** v0.7.1 and v0.7.2 accepted a method's result, `Map.get`'s included, through a field or an element of a call's view result and dropped what that view views, so `k = first(mkrs(?t)).inn.nam()`, `k = pass(mk()).m.get(1) ?? "none"`, `!l.push(first(mkrs(?t)).inn.nam())`, and `if first(mkrs(?t)).m.get(1) as z` read the freed `mkrs(?t)`, and `k = first(?l).inn.nam()` let `<l` run while `k` viewed it; each is now an error ("a view of the temporary `mkrs(?t)` outlives its statement", "cannot drop `l` while a read view of it is still in use"), and the same used within its statement, `print(first(mkrs(?t)).inn.nam())`, or kept while its owner lives stays. So does a `for` over such a part: `for x in first(?rs).ins` with `!rs.clear()` in the body, or `k = x.nam()` kept past the loop, read the freed `rs` and is now an error ("cannot change `rs` while a read view of it is still in use"), with the `?` on the header too; a loop over a part the header copies (plain data) holds only what the copy holds.

### Fixed

- **A write through a held write view in an arm over it is an error.** With `hw = !t`, `match hw` with `v => !hw.append("…")` and then `print(v)` was accepted and read the freed text; so did `hw = String(..)` in the arm, `!hl.clear()` in a `[x, ..]` arm, a `hw: !String` parameter, and `hw2 = !hw`. `v` views `t` now, so each is "cannot change `hw` while a read view of it is still in use".
- **A name a header binds over a held write view is kept with a `?` in either place.** With `hw = !t`, `match hw` with `v => keep = ?v` said "a view of `v` does not outlive the `match` that reads `hw`", while `match ?hw` with `keep = v` was accepted. `hw` given bare is only read, so the `match` reads `t` where it stands: both keep the same view, with the same Zig, and a change of `t` or `hw` while `keep` lives is still an error.
- **A name a header binds over a call that holds only views is a view, forwarded bare.** `for v in pass(?m).values()`, `for v in vw.values()` with `vw = ?m`, and `for v in pass(vw).values()` with `k = v` said "`v` is for use", though the first is the header fix the error for `for v in pass(m).values()` offers. What the call makes holds only the views it was given, so its names are views (Core sentence 4); a change of `m` while `k` lives is still an error.
- **A type parameter's value a header binds over a view is forwarded bare.** `for x in xs` over `xs: ?List[T]` with `return x`, the same over `?xs`, `if o as v` over `o: ?(T?)` with `return v`, and `k = x` over `?xs` said "cannot return a view of `x`, which belongs to this function" or asked for `?x`. Their names are views of their places, as they are for a concrete type; over an owner (`for x in xs` of `xs: List[T]`) the `?` is still asked for.
- **`?bs[..].len` checks.** A length read through a slice made with no `?` stopped a self-checking build with "an implicit view the ownership checker never walked".
- **Two programs that passed `rig check` failed to build.** A `none` handler read in place, `((f(?a, 0) catch none) ?? z)[0]` (also `catch |_| none` and a `for` over it), and a copy an `if` or a `match` chooses inside a block that yields a view, `r: Q = y if t else z` there; both build and run.
- **`tools/migrate-0.7.py`** reads `rig check`'s loop-order warnings where they are, so a 0.7 file is no longer swapped back with no word; holds a swap only for errors on the swapped loops' own lines; and puts its files back when it is stopped during the check.

### Tests

- **The generated ownership tests are in the suite.** `test/views/` generates every combination of header, value, and keep that 0.7.2's rule was written from, about 324,000 programs, each with the verdict the rule gives it: checked, built, and run with freed memory detected, its Zig compared with its twin's, and compared with the reference ownership checker. A sample runs in the core suite (`swarm test/rig.rip views`) and all of them before each release (`views-full`); `test/views/known.txt` lists what is known and not yet fixed, and refuses any safety finding.
- **The reference ownership checker (`rig-oracle`) follows CORE in six more places** where it was too strict, and keeps a slice's loans on its elements, which it lost.

## v0.7.2 (2026-12-15)

### Key points

- One rule for views: write `?` to keep a view, leave it out to use one.
- Nine kinds of program that read memory after it was freed or changed are now errors, found by tests written from the rule before the code existed.
- Fewer marks: a `?` may be left out wherever a view is only used.
- `-> Never` for functions that never return, and `reverse()` to walk a List, array, slice, or range from its end.
- `os.exit` never returns, and `Never` is a reserved name.
- `tools/migrate-0.7.py` writes the `?` marks most programs need.

The [release notes](docs/releases/v0.7.2.md) summarize it and say what to
look for when upgrading.

### Breaking

- **A view kept from a held write view is written `?`**, wherever one kept from an owner is. With `q: !List[Int]`, each of these kept a view of what `q` writes with no mark, and is now an error with an exact fix: a call's result or what a call stores, `r = head(q)`, `!h.keep(q)`; a task's argument, `sum(q)&`; a field, a payload, or an element, `H(v: q)`, `E.a(q)`, `[q]`; a typed binding or an assignment, `r: ?List[Int] = q`; what a function returns, `return q`, on each branch; and what a method of a `!String` gives, `r = q.trim()`. A `![]T` and a `!{A}` are held to it too. Used within its statement it needs none: `print(head(q), q.trim())`. `tools/migrate-0.7.py --once-steps=off --apply PATH` writes the marks (`--once-steps=off`, as the code is already 0.7's: the `loops` step would turn `for i, x` back into `for x, i`).
- **A name a header binds over an owner is kept by a `?`.** When a header reads an owned value with no `?`, the names it binds are for use: to keep one, or a part of one, write the `?` there (`best = ?line`) or on the header (`for line in ?text.lines()`). The header is a `for`, a `match`, a `matches`, or an `if` or `while ... as`, over a place, a slice, a call, or a chain: `.named(n) => return n`, `[a, ..] => r = a`, `if t.split_once(":") as k, _` with `key = k`, `for x in xs` with `!out.push(x)`, `H(v: x)`, or `w = tail(x)` each kept a view with no mark, where `return t.name` was already an error. The error stands at the keep and names both fixes, the keep's exact: "`line` is for use: the `for` that binds it reads `text` with no `?`; to keep it in `best`, write `?line`, or `for line in ?text.lines()`". Names over a value that is already a view are forwarded bare, and plain data is copied. It replaces the rule for a `match` over a slice alone, `r = match ?s[1..]`, which still holds. `tools/migrate-0.7.py --once-steps=off --apply PATH` writes the marks ([MIGRATING-0.7](docs/MIGRATING-0.7.md#a-name-a-header-binds-is-kept-by-a-), [SPEC](SPEC.md#names-a-header-binds)).
- **A chain's `reduce` that may give an item keeps its source written `?`**, as a List's own `reduce` does: `r = ?a.filter(f).reduce(start, |acc, s| s)`. So does what a `zip` pairs with it: `r = ?xs.zip(?ys).map(f).collect()` where `f` may give a part of either.
- **A function's last statement is held to the same rule as any `return`.** `return head(b.l)` as the last statement kept a view unmarked where the same line earlier in the body was an error; write `return head(?b.l)` (the same fix; no known program has one).
- **`os.exit` never returns.** It is declared `-> Never` (below), so code after it in its block is an error, "unreachable code: this statement follows `os.exit(1)`, which never returns", whose exact fix (`never.after`) deletes the rest of the block, such as the `0` a function's type asked for; `defer os.exit(3)` is an error, as `defer panic(...)` is; and it stands only as a statement or as a branch's value, so `ok or os.exit(1)` is written `os.exit(1) if not ok`. As a value it is still a `sub(Int)`. `Never` is a reserved name: a type, an API, or a type parameter of that name is an error ([MIGRATING-0.7](docs/MIGRATING-0.7.md#osexit-never-returns)).
- **Nine programs that read what was freed or changed are errors.**
  - A view of a part of a value a header makes, kept past the header: `match mk().name` with `v => keep = v`, and the same of a payload, an element, a slice, or a chain, through `match`, `matches`, `as`, and `for`, wherever the `?` is written. Bind `mk()` to a name first.
  - A read view of a held write slice, used after its owner changes: `r = !xs[..]` and `k = ?r`, or `match !xs` with `[_, ..r] => k = ?r`, then `!xs.clear()` and `print(k[0])`.
  - The rest an array's pattern binds, kept past the array or beside a write of it: `match a` with `[_, ..r] => return r` of a local `a: [3]Int`.
  - A place viewed bare beside an operand that writes it by another name: `w = !s`, then `show(s, grow(!w))`, which read the text `grow` freed. `show(?s, grow(!w))` already was one. Run the write first: `n = grow(!w)`, then `show(s, n)`.
  - A `match` or a `matches` that compares text a call returns from a temporary, in the subject or in a payload: `match tail(?mk())` with an arm `"abc"`, `match tok(mk())` with `.name("abc")`, and the same under `match <...`. Bind `mk()` to a name first. `.name` and `.num(3)` read no such text, and stay.
  - A `match` guard that changes the subject by another name: `match w[0]`, where `w = !l`, with a guard `clear(!l)`. One that only reads `l` there is an error too, as it is under `match ?w[0]`; read it as `w`.
  - What a chain gives, beside an operand that moves or changes its source: `show(t.find(f) ?? "", eat(<t))`. So is a view a List's `reduce` gives, there or kept in a name. Run the other operand first, or copy the item.
  - A `for` over a made List of views into a temporary of its header: `for w in words(?mk())`. Bind `mk()` to a name first.
  - A held `![]T`, or a branch of held write views, read bare beside an operand that writes it: `print(q, wr(!q))`, which printed what `wr` wrote. `print(?q, wr(!q))` already was one.

### Added

- **Write `?` to keep a view; leave it out to use one** (CORE sentence 4). A `?` was needed in some places that only use a view. It may now be left out of every place a `for` header's call or chain reads, its self, its arguments, and a nested call's (`for line in body.lines()`, `for a, b in xs.zip(ys)`, `for w in words(d.body)`); of a chain used within its statement (`n = body.lines().count()`); and of a slice read where it stands (`for x in xs[1..]`, `s[1..].len`, `match s[1..]`). A held write view goes bare wherever a read view does: a `!String` to a `?String` or a `(?String)?`, and a `!List[T]` or `![N]T` to a `[]T`. A view that is kept, by a name, a field, a `return`, or a call that stores it, is still written, and a `?` may be written anywhere it may be left out: both spellings get the same checks and make the same program ([SPEC, Views](SPEC.md#views)).
- **`reverse()`, a chain's first stage**, walks a List, an array, a slice, or a range from its end and leaves it as it is: `for x in xs.reverse()`, `for i in (0..n).reverse()`, `xs.reverse().take(2).collect()`. It is the loop that counts down, right at a type's limits too (`(0..=U8.max).reverse()`). `!xs.reverse()` is still the List's method that reverses it in place; `for x in !xs.reverse()`, `0..n.reverse()`, and a `xs.reverse()` nothing uses are errors that say which to write ([SPEC, Chains](SPEC.md#chains)).
- **`s[i]` of a `String` is its byte `i`**, a `U8` copied out, through a `!String`, a box, a handle, or a field too. It needed a view first, `t = ?s` then `t[i]`, and costs the same. A byte is never assigned, so the text stays UTF-8.
- **`-> Never`: a function that never returns.** `fun fail(msg: ?String) -> Never` declares that no path of the body returns, fails, or reaches its end, which the checker proves ("`fail` is declared `-> Never`, but it returns here; ..."). A direct call of one, or of a method, ends its path as a `panic` does: it fits any branch's type, `n ?? fail("no n")`, `.red => fail("red")`, the moves and views on its path count for nothing where paths meet, an index tested on the way to it is proved after it, and code after it is an error. It stands where `panic` may. As a function value, a task, or a method called through an API or an actor, it is a `sub`. `Never` stands only as a function's whole result: `Never!`, `T!Never`, `Never?`, `List[Never]`, a parameter, a function type, an API's method, and an `extern fun` each get one error that says what to write ([SPEC, Functions that never return](SPEC.md#functions-that-never-return), [CORE](docs/CORE.md) sentence 3). The check for tasks that can fail and are never waited for counts only the paths that reach their scope's end. A `match` whose arms cover every value and all leave ends its path too, as an `if` and `else` that both leave did.

### Fixed

- **A kept view of a name a header binds is accepted wherever it is sound**, marked at the keep or on the header, with the same program either way.
  - An element of a viewed List of owners: `for x in ?xs` with `keep = x`, `return x`, `H(v: x)`, or `!out.push(x)`, which was "bare use of loop view `x` ... would carry the viewed handle past the loop".
  - `?v` of a `v` that is a view of text or a `[]T`, which views what `v` does: `v => return ?v`, `w = v` then `return ?w`.
  - A payload found through two matches: `match t` with `.open(item) => match item` and `.named(n) => return n`, of a `t: ?Out`.
  - `?x` of an element of type `T` in a generic body, which views it where the List holds it, where it viewed a copy that ended with the pass.
  - A read view made through a held write view, `if !o as w` with `r = ?w.name`, or of a field that is a view, which views what that does and may outlive the name it was made by.
- **`if ?o as v` and `if o as v` make the same Zig.**
- **A held write view passed bare to be read makes a read view.** `size(p, p)` with `p: !List[Int]` was "cannot change `p`", since each bare `p` made a write view, though `size(?p, ?p)` passed.
- **A returned view's missing `?` has an exact fix.** `return @names[i]` where a `?String` goes says "returning a view of `@names[i]` keeps it, so it is written `?@names[i]`", on each branch of a returned `if` or `match` too, and a view of what the function owns says so at once, "cannot return a view of `s`, which belongs to this function", not to add a `?` that could not help.
- **A module constant returned bare as a view names its `?`.** `return KK` where a `?K` goes is fixed by `return ?KK`.
- **A String stored or returned bare where a `?String` goes has an exact fix**, `h = H(v: ?s)`, `u: ?String = ?s`, where the error said to pass it as an argument, or to move it. So has a `for` over a String: it walks the bytes by index, `c = t[i]`.
- **A range takes the type of its typed bound.** `(0..n).map(f)` with `n: U8` was "operator `<` operands have different types".
- **Nested fallbacks check fast.** The time to check `a ?? (b ?? (c ?? d))`, or the same with `catch`, grew two to four times with each level, so a chain of thirty did not finish. A fallback's type is now found once, and the work grows with the square of the depth.
- **An increment of `round` and `floor` is a constant or computed by what it names, not by where it stands.** A module constant, `STEP = 15` or an imported `lib.STEP`, is a constant: `t.round(minutes: STEP)` of a `Time` builds, and a constant the method does not take, `BAD = 7`, is an error as Rig compiles. A local, `k = 7`, is checked as the program runs. Which it was depended on the rest of the statement, since one checked again, beside a call the compiler rewrites (`s.trim()`), in a generic call's argument, or in a fallback, saw values the first check did not. A module constant that always failed with `invalid` as the program ran is now rejected.
- **Bytes as the fallback of text are one error.** `count(text ?? ?bytes)`, where a `[]U8` goes, reported the bytes and then the whole argument, "type mismatch: expected `[]U8`, got `?String`".
- **A pattern tests the value a payload field views.** With `at(s: ?Shape)`, where `Shape` has payloads, an arm `.at(.dot)` passed the check and Zig rejected the program, "incompatible types"; so did the same in a `matches`, in a nested pattern, and in a generic enum whose field is a `?T`.
- **The fallback of `??` and of `catch` may be a name that holds a view.** With `z: ?List[Int]`, `(f(q) ?? z).len` passed the check and Zig rejected the program, "expected type '*const T', found 'T'"; so did an element, a field, or a method of one, and a fallback that is a field or an element holding a view.

## v0.7.1 (2026-12-14)

### Key points

- A panic in a debug build shows the `.rig` file, line, and function of each call it stands in.
- A literal takes its place's type, so `name: String = "ada"` needs no `String("...")`.
- Tables in module constants, patterns that test a field, and `_` in an `as` list.
- Bytes: `file.write` and stream `write` take a `[]U8`, and `!xs.push[T, e](v)` appends a number's bytes.
- Text that leaves `raw` must be UTF-8, which a debug build checks.
- Bug fixes, among them a leak in `read` of a List a call returns.

The [release notes](docs/releases/v0.7.1.md) summarize it and say what to
look for when upgrading.

### Breaking

- **A String is always UTF-8, and debug builds check the text leaving `raw`.** Code in `raw` may write text's bytes, but must leave every String UTF-8, as Rust's `unsafe` must leave a `str` UTF-8 (0.7.0 let such text leave "at its writer's risk"). A debug build checks, for the outermost `raw` block of a function, the block's value, a value a `return` or labeled `break` inside it gives, and each `String` or `String?` declared before it that it writes by name, a local, a field path of one, or text reached through a `!T` parameter (`!out.push(b)`, `!@text.append(...)`), where it reads only what the block wrote, and panics "text leaving `raw` is not UTF-8 (byte N)" after the block's `file.rig:line:column` (`rig.rawText`, `rig.rawTextAt`). It evaluates nothing again and reads no place the block may have moved, dropped, or viewed, so it never stops a program whose text is UTF-8 as it leaves; [SPEC, Strings](SPEC.md#strings) lists what it does not see (elements reached by an index, writes through another name or a call, the middle of a view longer than 4 KB, a whole object assigned, a local's text on a `return`, all text on a failure). A release build does not check. std has no `raw` block; std's I/O still gives text as it reads it, unchecked, until 0.8. Text that is not UTF-8 stays in a `List[U8]` or a `[]U8`, or inside `raw`. Programs whose `raw` blocks leave other bytes in a String, as Trig's prebuilt writer and its JavaScript string cooker do, now panic in debug builds there, until each is changed.

### Added

- **`text.find_any` finds a set's runes whole, and `starts_with` takes `at:`.** `text.find_any["\n\r\u{2028}\u{2029}"](s, i)` stops at a line feed, a return, or either separator, and at no other rune that shares their first byte, `E2`, so a search for them needs no raw byte `\xe2`; a set of ASCII alone is searched as before. `s.starts_with(prefix, at: i)` tests the bytes from `i`, in place of a `raw` slice compare, `s[i..i + p.len] == p`.
- **Module constants hold tables of plain-data objects.** A module constant may be an object built from constants, `ONE = Item(weight: 5, value: 7)` or `.(...)` where its type is known, and arrays, fields, and ternaries of them: `ITEMS: [_]Item = [.(weight: 1, value: 1), .(weight: 3, value: 4)]`. Every field is a value known at compile time (a number, a `Bool`, a plain enum, `.variant`, a `Static` or a `Symbol` literal, a nested plain object, or a constant), and a constant may now name another module constant that is an array or an object, this module's or another's (`GRID = [ROW, ROW]`, `ALL = geo.ITEMS`). The table is a Zig `const`, never built as the program runs; `for it in ITEMS`, `ITEMS[i].value`, and `?ITEMS[..]` as a slice read it where it is. An object that owns memory, views it, holds a handle, or is unique is rejected, naming the field: "an object in a module constant must be plain data, known at compile time, and field `name` of `User` is a `String`, which owns memory: make the value in a function"; so is a constant that holds an optional of an object that names its none (`NodeId?`), which Zig rejected as it compiled, unless it is `none` itself (`NONE: NodeId? = none`): "a module constant cannot hold a `NodeId?`: ...". The message for a value not known at compile time lists plain objects. Before, any constructor was "a module-level constant needs a value known at compile time" ([SPEC, Constants](SPEC.md#constants)).
- **A payload pattern tests a field's value.** A literal, an enum value, a symbol, or a range stands where a name would bind the field, by the pattern a `match` on the field would take: `e matches .bad_char(at: 2)`, `.paint(color: .red)`, `.tag(kind: :red)`, `.run(pri: 0..3)`, and, in a variant of one field, by position, `.circle(0)`. It works in `match` arms (beside names, a guard, and alternatives, `.circle(1), .circle(2)`), in `matches`, on errors that carry fields, and under `match !e` and `match <e`. The field is an integer, a `Bool`, a `Symbol`, text, or an enum, and not optional; any other is rejected with the guard to write (`if f == 2.5`). Such an arm covers none of its variant, as a guarded arm does, so a `match` still needs an arm or `_` for it ("it misses `.run` (its arm tests a field's value)"); an arm after arms that cover its variant, or after an unguarded arm whose tests take in its own (`.circle(5)` after `.circle(0..10)`), never runs, and alternatives that test a field to one value are reported. A variant with fields inside a payload is rejected: nested variant patterns come later. Before, "unexpected `2`; expected a name".
- **`_` in an `as` list.** `if s.split_once(",") as a, _` and `while f() as _, b` discard a result that owns nothing, plain data or a view, as `q, _ = f()` does. A result that owns a value, or whose type names a type parameter that is not `Copy`, is still named, now with "`as` binds a result that owns its value to a name, and this one is a `String`: ...", since a header's temporaries end before its body.
- **A literal takes its place's type.** A string literal where a `String` goes, the one type its place has, is the `String` it makes, written and allocated as `String("…")` is: `name: String = "ada"`, a field in a constructor (`User(name: "bob")`), an argument (`size("hi")`, `!xs.push("a")` of a `List[String]`, `!m.put("k", 1)` of a `Map[String, Int]`), a returned value (`-> String`, `-> String!`), an element or field assigned (`xs[0] = "b"`, `p.name = "c"`), a `String?` (`o: String? = "x"`, an argument to a `String?` parameter), and the right of `??` after a `String?` (`<o ?? ""`). A field's default written as a literal, or as `String("…")`, which 0.6 rejected, is made for each value that leaves it out: `role: String = "guest"`, also in another module, in a generic object, and in a field's default `T()` of an object that has one, and a table's slots each get their own. A parameter's default, and so a group's field's, is never a `String`, which a call would make before the arguments after it (a leak when one of them fails): "take a `?String`, which a literal views". Number literals already took their place's type (`w: Float = 2`); tests now hold them to it. A local's type is fixed where it is first bound: `s = "a"` is a `Static`, and a later `s = String("b")` is rejected, "declare it `s: String = ...` to own its text". Where the place has two candidates the literal keeps its type, `Static`, and the error names the conversion: a type parameter that another argument binds to a `String` ("make the literal a `String`, `String(\"lit\")`"), and a branch beside a `String` with no type given ("give the place its type, `x: String = ...`"). Additive: a program that compiled before compiles to the same Zig. `http.text`, `json`, `html`, and `status` still take a `?String` and copy it: a `String` parameter would reject the `?String` they are given today (`http.text(req.path)`). A string literal as a field's or a parameter's default where a `U8` goes (`b: U8 = "x"`), which hung the checker or wrote a string where a byte goes, is now its byte; where a `[N]U8` goes it is rejected plainly, as no array written out is a default. A literal where a module constant's `String` goes says to keep the literal's text, `NAME = "x"`, or view it, `NAME: ?String = "x"`, and `!["a", "b"]` where a `![]String` goes says to write each element `String("a")`.
- **`!xs.push[T, e](v)` of a `List[U8]`** appends the bytes `!bs.write[T, e](at, v)` would store: of an integer, a float, or a vector, in byte order `e` (a one-byte `T` takes none), in one write. It needs no `raw`, as `push[T, e]` on a String does.
- **A panic's trace names the program's places** ([SPEC §17](SPEC.md#a-panics-trace)). In a debug build a panic, `panic(...)` or a runtime one (an index out of range, a text slice inside a rune, an overflow), is followed by a line `  file.rig:L:C in NAME` for each frame it stands in, innermost first: the `panic`, or the call or statement whose check failed, then the call of each function out to `main`, the function a task runs, or the test, the functions named as in a failure's trace (`Box.take`, `a closure in main`, `test "name"`). A function the compiler inlined shows as called; std's frames show under std's file, `std/text.rig:139:5 in first_chars`; the runtime's and Zig's are left out. It was Zig's trace of the emitted Zig, after the runtime's panics alone; `RIG_ZIG_TRACE=1` still adds it. Panics that stop at isolates on several threads at once show one after another, each report with its trace. In a debug build each module carries the Rig place of each statement, call, and `panic` of its Zig beside its failure sites, and the runtime reads each frame's line, and each inlined call's, from the debug information. A panic in a `drop` names it, `Res.drop`, as a failure there now does. On macOS an executable whose debug information a later `--units` build replaced says so in the place of a panic's or a failure's trace, which named places of the later program. A release build and a stripped one write the report alone, as before, carry no table of places (they carried the failure sites'), and their machine code is the same, byte for byte, in the programs measured (`hello`, `json_tour`, the task benchmark). In a debug build `panic(...)`, which had no trace, has one now.
- **A template passes where a `[]U8` argument goes**, as it does where a `?String` goes: `count(`n={n}`)` of a `fun count(b: []U8) -> Int` builds the text as a temporary of the statement, in 256 bytes of its stack and then on the heap, for a call that keeps no view of it. In a branch of the argument, `` "x" if c else `{n}` ``, it passes only as fixed text (every slot constant), as where a `?String` goes. `$embed(path)` in a branch is the file's bytes, also beside a `[]U8`, and a branch of text beside one of bytes is rejected with an error that says so.
- **std.file and std.net write bytes.** `file.write`, `file.append`, `File.write`, and the `write` of a `net.Stream` and a `net.Writer` take a `[]U8`, where they took a `?String`, so a `List[U8]` or an array is written as it is, `file.write("a.bin", ?bytes)`, and so is `$embed("x.bin")` of a file that is not UTF-8. Every text that could be written still is, as before, with no copy. As a function value `?file.File.write` is now a `?sub(!file.File, []U8)!`, so passing it as a `?sub(!file.File, ?String)!` no longer compiles: declare the parameter with `[]U8`.

### Fixed

- **Bytes read from a List a call returns are no longer leaked.** `made().read[U16, .little](0)` of a `List[U8]` never dropped the List; its statement now does.
- **An error beside a call that is rewritten is reported.** Four errors were lost, and the program accepted, when the same statement held a call of a text method (`t.trim()`) or another form the compiler rewrites: a view of a branch that may be a value a name holds, `two(?(t if k == 1 else u), t.trim())`, and the same with `!`, which Zig then rejected; a value of more than 8 MiB, `[9000000 of 0].len`; and a type parameter that does not state a bound its body needs, `Map[T, Int]().len` in a `fun g[T]`; and an instance that stacks one heap holding on another, `Wrap(v: *3, h: none).v` of an `obj Wrap[T]` with a `(*T)?` field. One error was false: `big(1, t.trim()[0])` of a `fun big[T: Copy](a: T, b: T)`, whose `T` is `U8`, was checked at `T = Int` too, and rejected where only that instance is too large.
- **Text a method returns passes where a `[]U8` argument goes.** `count(s.trim())`, and any other call of a method of text or a List (`s.replace(a, b)`, `xs.join(",")`), was "type mismatch: expected `[]U8`, got `?String`", though the same text bound to a name passed.
- **`rig test std.file` and `rig test std.net` build.** A module of the standard library tested as the root (`rig test std.NAME`) names its errors and types by its name, `error.@"std.file.Error.not_found"`, as its Zig shim does, where the root's own are unqualified; the two modules whose shims fail were rejected by Zig ("returns `error.std.file.Error.not_found`, which is not an error of module `std.file`"). Its errors print as its users see them, `datetime.Error.range`. `test/cli/test_std_module.sh` runs `rig test` on every module of the library.
- **A module constant of an optional kept in its object's bytes builds, or is rejected by Rig.** An optional of an object that names its none (`none id == 0`), or that holds such an object, a `Bool`, an enum, or text, keeps `none` in the object's bytes, and a module constant of one was rejected by Zig ("expected type 'rig.runtime.Niche(...)', found '@TypeOf(null)'"). `none` now builds wherever it stands in a constant, `NONE: NodeId? = none`, `[none, none]`, `Link(to: none, n: 1)`, a generic's field, and a field's default that reads one: the runtime lays it out as Zig compiles, `rig.pack(rig.Opt(NodeId), null)`. A value of one, `W(a: ONE, c: 1)` where a `W?` goes, cannot be laid out then, so Rig rejects it, at the value, in a module constant and in a field's default: "a module constant cannot hold a `W?` that is not `none`: the optional keeps its `none` in the bytes of the `W`, which Zig does not write at compile time; make the value in a function". This takes the place of a check that rejected an optional of an object naming its none, `none` too, and missed the others. An optional of any other object, `Item?` of numbers, holds any constant as before.
- **An embedded file's bytes print.** `print($embed("f.txt"))`, `String(...)`, `!s.append(...)`, and a template of one failed in Zig, "unable to evaluate comptime expression", for any value of the file that Zig knows as it compiles (a constant, a local, a field's default in a constructed value, `Page(n: 1).body`, an `inline` function's argument), wherever the build places the bytes at 16 bytes (an LLVM build: release builds, and debug builds on macOS): the runtime joined each constant text into the text around it as Zig compiled, and the assembler places these. The runtime now joins a constant text only where Zig can read its bytes then, and writes any other as the program runs. A template of them is a `String`, not fixed text. A module constant that compares them, `EQ = G == "x"`, which failed in Zig too, is rejected by Rig: "compare it in a function".
- **An `$embed` of more than 8 MB builds on arm64 macOS.** It failed to assemble, "addend too big for relocation": the embed lay in `__TEXT,__const`, where the assembler reached a constant of the compiler's after it from the embed's symbol, by an offset past the 8 MB an arm64 relocation's addend holds. Each embed now lies in `__TEXT,__rig_embed`, which holds only embeds. On ELF each was in a section of its own already. `test/cli/embed_large.sh` builds a 9 MB one in release.
- **A field std adds to a member of an open error set has a default, checked.** SPEC says a field std adds later to an open set's member has one, so a program that builds the member by name keeps building; a unit test of the compiler (src/modules.zig) now holds std to it: every field without a default of a member of std's open sets is one of those it had at 0.7.0, which the test lists.
- **An embedded file is checked as UTF-8 text** (0.7.1 item 17c). `$embed(path)` gives a `Static`, which is text, but its bytes were never checked, so a program could embed bytes that are not UTF-8 as text outside `raw`, where its methods could print half a rune. The compiler now reads the file and rejects one that is not UTF-8, at the path, naming the first byte that is not: `$embed: "data.bin" is no text: text is UTF-8, and byte 2 (0xff) starts no rune` (also a file that ends inside a rune, a rune cut short, an overlong rune, a surrogate, and a rune past U+10FFFF). This rejects programs that embedded such files as text. An `$embed` written where bytes go is bytes and is not checked: the argument of a `[]U8` parameter (of a call that keeps no view of it) or of `extend_from_bytes`, which reads binary data into a `List[U8]` or a List of records, and inside `raw`, where text may hold any bytes; elsewhere a module constant, a binding, a `Static` parameter, or a `List[Static]` is text. The check runs once, when the program is compiled: the emitted program is unchanged, and `rig build` writes the bytes it read rather than read the file again.

## v0.7.0 (2026-12-13)

### Key points

- The syntax and errors release, and it is breaking; `tools/migrate-0.7.py` rewrites what it can.
- `for i, x in xs` binds the index first, and `for k, v in m` walks a Map's keys and values.
- Format specs in template slots (`{n:>8}`, `{x:.2}`), checked against the slot's type.
- Every generic is checked against its bounds alone.
- Text is UTF-8: byte escapes past `\x7f` and bytewise `for` over a String are rejected; `raw` is where text may hold any bytes.
- std's deferred renames are done, std's errors carry context, `=!` is gone, and unused `use` is an error.
- `rig check --fixes=json` prints every exact fix.

The [release notes](docs/releases/v0.7.0.md) summarize it, and
[docs/MIGRATING-0.7.md](docs/MIGRATING-0.7.md) takes a 0.6 program to
0.7.0 with `python3 tools/migrate-0.7.py --apply PATH...`.

### Breaking

- **An unused `use` is an error.** A `use` whose module its file never names is rejected, "`text` is imported but never used; delete `use std.text`", and its fix, exact (`use.unused`), deletes the line with its line ending. A name counts wherever the check meets it: under the name `as` gives, in an expression, a type, a test block, a generic body, and either branch of an `if` on the target, which Rig checks for every target alike. A local that hides the module's name (`new text = ...`) does not use it. The error is a lint, judged only when the module's check met no error but lints and fixes it went on past; a later pass's errors, such as ownership's, may come with it. A comment after the `use` stays. std.file's and std.net's `use std.task`, named only in their comments, and std.http's `use std.net` are gone. `tools/migrate-0.7.py` deletes each, and checks a directory module with its `_test.rig` files (`rig check --tests`).
- **Hidden characters are errors.** A bidirectional control (U+202A to U+202E, U+2066 to U+2069, U+200E, U+200F, U+061C) is rejected anywhere, comments included, and so is every other character that shows nothing: a format character but the Prepended_Concatenation_Marks, which show, a control past ASCII, a line or paragraph separator, and a default-ignorable code point (U+200B, U+00AD, U+2060, U+FEFF past the file's start, ...). Three kinds stay where they join the code points around them, so emoji sequences and Persian or Indic text stay: a zero-width joiner or non-joiner between two visible code points, one variation selector right after a visible code point (Mongolian's free ones among them), and tag characters only in an emoji tag sequence (U+1F3F4, one to six tag letters a-z and digits, the cancel tag U+E007F). The error names the character, "hidden character U+200B in text; write it as an escape, `\u{200b}`": in double-quoted text, a template, or text over several lines, its fix is exact (`hidden.text`; a suggestion inside an invalid escape, `"\<U+200B>"`, whose escape would write a backslash), the lexer reads on, and every such character is reported in one check; in single-quoted text (`hidden.raw`), a comment (`hidden.comment`), or code (`hidden.code`), it is a suggestion. The ranges are src/hidden_tables.zig, which tools/gen-unicode.py generates from the Unicode Character Database. A template's raw bidirectional control, rejected before, now gives this error.
- **`=!` is gone: a binding is `x = e`.** 0.6's fixed binding, `x =! e` (with `x: T =! e`, `new x =! e`, and `q, r =! f()`), read as `!=` and gave `!` a meaning that was neither a view nor a failure; 0.7 has one spelling, `x = e`, and adds no `let`. A module-level binding is still a constant, as it was. `x =! e` is rejected with "Rig has no `=!`; a binding is `x = e`", an exact fix-it (`token.=!`) that `tools/migrate-0.7.py` applies, and `x =!y` with "write `x = !y` to make a write view of `y`"; any other `=!` (`if x =! y`, likely `!=`) gets a suggestion, "a binding is `x = e`, and not equal is `!=`" (`token.=!.other`). What a fixed local did, a local that never changes does: one never reassigned and never written through a view, whose value is known at compile time (and is no float), is a compile-time constant, an array length and a compile-time argument (`k = 3`, then `show[k]()`), and Zig compiles only the branch of `if os == .linux` the target takes after `os = target.os` (emitted as a Zig `const`); one that changes is rejected there with "`k` changes at line N". A local's handle or value may be reassigned and given a write view. `const x = e` now says "bind a name with `x = e`; one at module level is a constant".
- **`math.pow` takes Floats; an integer's exact power is `n.pow(k)`.** `math.pow(base: Float, power: Float) -> Float` replaces the generic `pow[T]`, with C's answers; an integer literal is a Float there, so `math.pow(2, -1)` is 0.5 (it was 0, truncated) and `math.pow(2, 10)` is `1024.0`. `n.pow(k)` is a method of every integer type, with no `use`: exact, of `n`'s type, found by squaring, for a power of any integer type; it panics on overflow as `*` does, and on a negative power at run time ("the power is negative"). A power of constants is checked at compile time, as constant `*` is: one that does not fit, `2.pow(64)`, is "this constant expression overflows", and a constant negative power (`-1`, `0 - 1`, `K` of `K = -1`, `Int.min`) is rejected with a suggestion, `math.pow(2, -1)` (`int.pow.negative`). `math.pow(n, k)` of Ints is one error that names both powers, `n.pow(k)` and `math.pow(Float(n), Float(k))` (`math.pow.int`); of an `F32`, which 0.6 took, it names `math.pow(Float(x), y)` (`math.pow.float`), a Float; `**` names both too. `math.powf(x, y)` is now `math.pow(x, y)`, its literal arguments kept as written and others made `Float(x)`; a template's `{float0}` and `{float1}` say so. docs/MIGRATING-0.7.md has the table.
- **Loops: the index first.** Two names in a `for` are a key, then its value: `for i, x in xs` binds each element's index, then the element (0.6 wrote `for x, i in xs`); `for k, v in m` walks a Map's keys and values, read where it stands (`Map` in the order its keys were put, `HashMap` in no set order); `for e in m` binds each entry, an `Item` with `key` and `value`; `for x in s` walks a Set's members; and over an iterator, a chain, or a Set, two names count the items from 0, `for n, line in s.lines()`, `for i, p in ps.filter(f)`. A chain over a Map walks its entries, `m.filter(|e| e.value > 1).count()`, and one over a Set its members. A `zip`'s two names are its two items, in order, as before. A range has no key. `enumerate()` is no stage ("`enumerate` is no stage; a `for` with two names counts any source's items: `for i, x in xs`"), its fix exact where it ends a `for`'s source, and a loop over a Map's or a Set's `items()` is written over the table (`loop.items`, exact but for a Map's with two names). A Map loop reads: `for k, v in !m`, `for k, v in <m`, and a Map made where it stands are rejected. On a bare Map or Set a stage named as one of its methods is an error (`m.take(2).count()`: `take` takes out a key; the stage is `?m.items().take(2)`), and two names over a chain of a Map's entries are one (`for e in m.filter(f)`, with `e.key` and `e.value`). `tools/migrate-0.7.py` swaps every 0.6 two-name loop once per file by its ledger, but leaves one whose source holds a `zip` anywhere (MANUAL), and its fix loop then drops a last `.enumerate()` (not after a `zip`) and the `?m.items()`, in no file whose loops it did not swap. Because an old loop whose two names are both `Int` still checks, run the script before building old code on 0.7.
- **Format specs in a template's slots, checked when the program compiles; `text.format_int` is gone.** A `:` at the top of a slot starts its spec, `[[fill]align][+][0][width][.precision][type]` (SPEC "Format specs"): `{n:>8}`, `{s:<10}`, `{s:*^9}`, `{n:+}`, `{n:08}`, `{x:.2}`, `{x:e}`, `{n:x}`, `{n:X}`, `{n:o}`, `{n:b}`, and `{x:>{w}.{p}}`, a width and a precision the program gives, each an `Int` (a negative one panics). A width counts characters, Rig's `char`, not bytes, and a fill is one (`é`, `👍🏽`); a width or precision is at most 1048576, and a run-time one past it panics; a number goes right and anything else left unless an align says; a Float's precision rounds its exact value, ties to even; a negative integer's base digits follow a `-`, `-ff`; a NaN is `nan`, with no sign. The spec is read and checked against the slot's type: a fill, an align, and a width pad any value; `+` and `0` are a number's; a precision and `e` a Float's; a base an integer's; anything else is an error that names the specs there are ("`{s:.2}`: a `Static` takes a fill, an align, and a width, ..."). A show slot takes one too, `{=x:.2}`. It reverses 0.6's rule that a `:` in a slot is reserved (that error is gone; a `:` inside a run-time part, `{x:>{a:b}}`, now says the part is a width or a precision). A slot with a spec is written as the program runs, never folded into fixed text. `text.format_int(n, base: b, upper: u)` goes with it: its error carries an exact fix (`text.format_int`) that writes the call as `` `{n:x}` `` (`X` for `upper: true`, `o` for base 8, `b` for 2, no spec for 10): as an argument, a binding's value, or a `return`'s, the template; as the whole of a slot, the spec joined to it (`` `x{n:x}` ``); elsewhere, in `String(...)`, which `tools/migrate-0.7.py` applies; another base, a base or `upper` the program gives, and a literal number are `MANUAL`. A program that pads text to a width writes std's `char.zig` into its package, as a std module that counts characters does.
- **Four std error members renamed, and crypto's sets folded.** `text.ParseError.overflow` is `text.ParseError.range`, `file.Error.exists` is `file.Error.already_exists`, and `net.Error.address` is `net.Error.invalid` (0.6 decision 6); std.crypto's `Forged` and std.crypto.x25519's `KeyError`, which no caller told apart, are one set, `crypto.Error`, with members `forged` (was `Forged.tag`) and `low_order`. Each old member's error carries an exact fix (`text.ParseError.overflow`, `file.Error.exists`, `net.Error.address`, `crypto.Forged`, `crypto.Error.tag`), and the check goes on as the new name, in `e == E.old`, a `match` arm, `E.old =>`, and a bare `.old` where any error goes; `x25519.KeyError` is a suggestion, since its new name needs `use std.crypto`. As `open` and `share` now fail with one set, an exhaustive `match` over either's error needs an arm for the other member, or `_ =>`. Such errors print under their new names. `String.from_utf8`, whose failure was to become `utf8`, is not in std yet, so nothing of it changes.
- **Fixed values are constants, not calls.** `Float.nan`, `Float.inf` (and `F32.nan`, `F32.inf`), `time.Duration.min` and `max`, `datetime.Date.min` and `max`, the same of `Time`, `DateTime`, and `Timestamp`, and `datetime.TimeZone.utc` are read with no call, as `Int.max` is (0.6 decision 9). The calls are rejected, "`Float.nan()` calls a constant; it is read with no call: `Float.nan`", with an exact fix that deletes the parentheses (`constant.call`), and the check reads each as the constant. An object declares a constant of its type in its body, `pub origin = Point(x: 0, y: 0)`, read `Point.origin`: a read is exactly a call with no arguments, each a new value, checked, held, and dropped as a call's result is, so a write through it (`Point.origin.x = 5`) is rejected. Called, it gets the same fix, read through a value (`p.origin`) it is rejected, and a constant that reads itself, directly or through others, is an error. Only `pub` declares one: `count = 0` is still a field missing its type. A generic object declares none.
- **Text is UTF-8: what would put other bytes in it is rejected** (0.8's UTF-8 String starts here). A byte escape past `\x7f` in text, a string or a template, is rejected: a run of them whose bytes are UTF-8 is written as its runes, "`\xc3\xa9` is no text: text is UTF-8; write its runes, `\u{e9}`" (`utf8.escape`, exact), and any other is a suggestion naming bytes and `String.from_utf8`; where a `U8` or a `[N]U8` goes, the literal is bytes and takes any. `!t.push(b)` of a byte on a String, and `!t.push[U8](b)`, are rejected: an ASCII constant's fix is exact, `!t.append("!")` (`utf8.push`), any other byte gets a suggestion (`append`, `append_rune`, or a `List[U8]` and `String.from_utf8`); `push[T, e](v)` and `push(v, keep: k)` on a String are rejected too, with a suggestion: bytes go in a `List[U8]`, or, where code keeps the String UTF-8 itself, the `push` goes in `raw`. A `for` over text, `for b in s` or `for b in ?t`, is rejected (`utf8.loop`): over a `?String` or a `Static`, a name or a literal, the fix is exact, the index loop `for i in 0..s.len` whose body starts `b = s[i]`; any other gets a suggestion naming `s.chars()`, `s.runes()`, and the bytes' forms. A slice of text whose start or end falls inside a rune panics in every build mode, "slice of text at byte N, inside a rune" (`rig.textSlice`). Inside `raw` text may hold any bytes; text `raw` made that is not UTF-8 may leave it, at its writer's risk, and every operation on it outside stays memory-safe: `runes()` reads each bad byte as U+FFFD, and a slice ending on a byte that continues a rune panics, except at an end the compiler proved a rune boundary (untested in release; debug says the bytes were made in `raw`). The standard library keeps writing and walking bytes where it keeps text UTF-8, and its I/O gives text as it reads it until 0.8. `s[i]` stays a byte read, a `U8`. docs/MIGRATING-0.7.md has the table.
- **Every generic states its bounds.** A generic function or type, private as well as `pub`, is checked against its type parameters' bounds alone: a body that does with a `T` what no bound names (`==`, `<`, arithmetic, a number literal beside a `T`, a copy, a method call) is rejected at the parameter, "`fun same[T]` compares `T`s with `==` and orders `T`s: write `[T: Ord]`", with a note at each body line. One error names everything the body does with one parameter. Its fix (`bounds.write`) is exact and writes the bounds in place, the weakest the body needs and in order (`[T: Copy + Num]`); `<` asks for `Ord` where no instance is a float and `Num` where all are numbers; where a generic orders both text and floats, or is `pub`, the fix is a suggestion naming both. A fix on a `pub` declaration is a suggestion, since importers may pass what an added bound rejects. A copy is found by the ownership check, so its fix comes in the round after the others. A method called on a `T` is called only through an API bound: 0.6's per-instance method call is rejected, "`fun total[T]` calls `area` on a `T`, which a generic does through a bound: write `[T: Shape]`" (or "declare an API with `area`, and bound `T` by it"), a suggestion (`bounds.method`). An addition's type parameters (`add List[T]: Shape`) are checked the same way, and so is a generic type a body makes at its parameters (`Box(v: x)` where `obj Box[U: Print]`), which was not checked before even in a `pub` generic: "`sub boxed[T]` names `Box[?T]`, which needs `U: Print`: write `[T: Print]`". A body that only moves, stores, and gives back a `T` needs no bound. `tools/migrate-0.7.py` writes each exact fix; on Trig it wrote 8 bounds. std.crypto's `aead.long` now bounds its MAC by a private API, `Poly`. docs/MIGRATING-0.7.md has the table.
- **std's deferred renames.** The names 0.6 kept for one more release are gone, each an old spelling the compiler answers with a fix-it (37 more rows), exact unless the meaning changes: `has` is `contains` on every map and set; a Map's `take` is `remove` (`V?`), and a Set's `take` is `remove`, now a `Bool` (exact only where the value is discarded); `m.at(i)` is `m.entry_at(i)`; a List's `insert`, `remove(i)`, `keep`, and `fit` are `insert_at`, `remove_at`, `truncate`, and `shrink_to_fit`, and `copy` is `copy_from`; a String's `add` is `append`; `a.max(b)`, `a.min(b)`, and `x.clamp(lo, hi)` are the functions `max(a, b)`, `min(a, b)`, `clamp(x, lo, hi)`; `b.not()` is `not b`, and an integer's or a mask's `x.not()` is `x.bit_not()`; `text.parse_int` and `text.parse_float` are `Int.parse` and `Float.parse`, with no `use`, failing with the prelude's `ParseError` (which `std.bigint` shares); `text.cut` is `s.split_once(sep)`, two results (a suggestion); `utf8.Decoded.size` is `len`, `file.Stat.link` and `file.Entry.link` are `is_link`, `http.Response.type` is `content_type` (a constructor's field too), json's `doc.next` is `doc.after`, `random.Random.next` is `u64`, `Duration.times` is `mul`, and blake2s's `Hasher.add` and `done` are `update` and `finalize`. A habit's fixes follow: `xs.prepend(x)` is `!xs.unshift(x)`, `xs.delete_at(i)` `!xs.remove_at(i)`, `s.push_str(x)` `!s.append(x)`, `m.contains_key(k)` `m.contains(k)`. docs/MIGRATING-0.7.md has the table.
- **std's deferred renames, part 2.** The rows part 1 left, each exact but `utf8.rune_size`'s, a suggestion: a Map, a Set, and a shared map are made by a type call, `Map[K, V](capacity: n)`, `Set[K]()`, `*shared.Map[K, V](capacity: n)`, where 0.6 called `new` (`Map(capacity: n)` takes its type arguments from the type expected); a BigInt is `bigint.BigInt(n)`, converts as `Float(a)`, copies as `+a`, and prints in base 10 (it provides `Print`), where 0.6 had `from_int`, `to_float`, `clone`, and `text`; `text.parse_bool` is `Bool.parse`; `utf8.rune_size(s, i)` is `utf8.rune_at(s, i).len`, which is 1 for a bad byte where `rune_size` gave `none`; a stream's `batch(on)` is `set_no_delay(not on)`; and `l.port()` is a `U16` (`Int(l.port())` where an `Int` is expected). `if text.cut(x, "sep") as c`, its block reading only `c.before` and `c.after`, is now an exact fix to `if x.split_once("sep") as before, after`.
- **std's errors carry their context, std's sets are open, and an error's member is tested with `matches`.** Every member of `file.Error` carries `path: String`, the file a call was about (for a `File` method, the path the system gives for its descriptor, `/dev/stdin` for 0 to 2, "" when it gives none), and every member of `net.Error` carries `address: String`, the address given (`listen`, `connect`, `Ip.parse`, `Addr.parse`) or a socket's (the other end's for a `Stream`, a `Listener`'s own for `accept`); every member of `json.Error` keeps `at`, the byte offset, and gains `line` and `column`, from 1, counted only when a read fails: `json.Error.eof(at: 5, line: 1, column: 6)`. An error prints its fields, `file.Error.not_found(path: "/etc/x")`, and so does an uncaught one leaving `main`. std's functions declare their sets: std.file's and std.net's fail with `file.Failure` and `net.Failure`, each the module's `Error` joined with `task.Error` (they are waiting points), and std.text's, std.bigint's, std.time's, and std.datetime's with their module's set, so `catch |e|` gives `e` that set, not any error. A set may be declared `open error E` (`open` is a keyword only there), and every std set is: a `match` on one, or on a union that joins one, needs `_ =>`, since a later version may add members, and a pattern binds an open member's fields by name, `.not_found(:path)`, since it may add fields. A field an open set's member gains later has a default, and the member is built by name, `file.Error.not_found(path: root)`: one built by position is fixed exactly (`error.open_by_name`), and one with fields written bare draws a suggestion naming them (`error.fields`). Each break carries a fix: a `match` whose value goes nowhere gets `_ => pass`, exact (`match.open.pass`), and any other a suggestion (`match.open`); a positional binding, `.refused(a)`, is rewritten by name, `.refused(address: a)`, exact (`pattern.open_by_name`). `e == E.name`, which read as a test of the member but compared no fields, is rejected for every error, `e matches E.name` (`!=`: `not e matches E.name`) its exact fix (`error.matches`); `==` of two errors compares them whole, as before. The fields are kept out of line: an error's fields are made on the heap only as a call fails, and the error a handler holds is two words, so `Int!file.Error` is 16 bytes and a held `file.Error` 16, where an inline `String` field made it 40; an error of a set with any fields now owns them and moves (a copy, `a = e`, is rejected with a suggestion, `error.moves`: `<e`, or `+e` where `e` is read after), as `error` and unions with fields did, even when its fields are plain data (`json.Error`'s `at`, `line`, and `column`). A function a Zig shim backs fills a member's one `String` field with `rig.failText(out, code, text)`. `tools/migrate-0.7.py` applies the exact fixes.

### Added

- **`rig check --fixes=json`, and one table of fix-its.** Every old spelling the compiler knows a new one for is a row of one table, `src/fixits.zig`, with a stable id, a kind, and its key: a name std gave up (`m.put_new`, `math.PI`, `text.trim(s)`), a type std moved into a module (`FileError`), another language's name for a Rig value (`nil`, `True`, `println`), a task bound's old name (`Moves`), or a method the compiler renamed (`xs.swap_remove`). An **exact** row keeps the meaning, and its fix renames the old spelling; a **suggestion** explains, and the writer chooses. The error that meets one carries its fix, and its message is the same as before. `rig check --fixes=json PATH` prints every error of the program's own modules as one JSON document on stdout, with no cap: under `fixes`, those that carry a fix, each with its rule, kind, place, message, and edits as byte ranges of its file as it is on disk; under `errors`, the rest. Notes are left out, and the exit status is `rig check`'s. Of the table's 144 rules, 52 are exact. A new test verb, `fix "RULE", "LINE"`, holds each rule to one error with no cascade and to a fix that checks (docs/internals/tests.md); test/rig/fixits.rig.test has one for each, and test/cli/fixits.ids lists every id ever shipped, never dropped or reused.
- **`tools/migrate-0.7.py`, the 0.7 migration.** It checks each program under its paths with `rig check --fixes=json` (a directory module, a file of a program's directory, a case of a `.rig.test` file, a `rig` block of Markdown, each as test/rig.rip runs it), applies every exact fix, and checks again until none is left, at most 10 rounds (a directory module is checked with its `_test.rig` files, `rig check --tests`); it prints each suggestion as a `MANUAL` line and each error with no fix as an `ERROR` line, and exits 1 while any is left. A `fail` or `fix` case and a `rig reject`, `pending`, or `fragment` block are left, and so is a line that ends with `# migrate: keep`. Its once-steps rewrite, by tokens, what 0.7 would read another way without an error, the first `for x, i` to `for i, x`, each file once: `migrate-0.7.ledger`, committed at the git top level of each migrated repository (outside git, where `--ledger` puts it), records each file a step has visited with its hash, and is deleted at 1.0. After a step's first run in a repository, a file the ledger has not seen, or holds with other bytes, is reported (`UNSEEN`, `CHANGED`) and left, whatever path names it, until `--swap FILE` runs the step on that file or `--mark` enters it as it is (printing each change not made); a form a step leaves in a string, a comment, or a `fail` case prints a `CHECK` line. The ledger is written before any check and locked while a run holds it; a link out of the paths given is never written through. It exits 2 on a usage error and 3 when it fails. A dry run, the default, prints the diff and changes nothing; `--apply` writes. docs/MIGRATING-0.7.md starts the guide.

- **One `rig check --fixes=json` gives every fix of a program.** An old spelling an exact rule renames is checked as its new one, and its error then reported, with `"resolved": true` in the JSON: `m.put_new(k, v)` is typed as `put_if_absent`, `math.PI` as `math.pi`, `println(x)` as `print(x)`; a word whose new spelling is a literal (`nil`, `True`) still carries its fix, but the check does not go on as it. Errors after it are real, not cascades of it. `&&` is read as `and`, and `||` after a value as `or`, and the file parses on; `**`, `++`, `--`, and `//` stay errors, now carrying a suggestion. A module's errors are reported in order of position. A module whose only errors are resolved fixes lets the modules that import it be checked, so a fix in a leaf module no longer hides every error above it. Neither the ownership checker nor the proofs run on such a module or below one, and nothing is built while any fix is pending: ownership errors come in the round after the fixes are made. Messages are unchanged, but a program with a resolved fix may now also report the real errors the old spelling hid, and the lints (an unread local) of the code around it.

- **Fix-its for other languages' habits.** 36 more rules (src/fixits.zig), 20 of them exact. A method another language has on a built-in type is answered with Rig's: `xs.append(x)` is `!xs.push(x)`, `xs.prepend(x)` `!xs.insert(0, x)`, `xs.delete_at(i)` `!xs.remove(i)`, `s.push_str(x)` `!s.add(x)`, `s.strip()` `s.trim()`, `s.startswith(x)` `s.starts_with(x)`, `m.insert(k, v)` `!m.put(k, v)`, `m.contains_key(k)` `m.has(k)`, `x.unwrap()` `x ?? panic("unwrap")`, `x.expect("m")` `x ?? panic("m")`, `x.unwrap_or(0)` `x ?? 0`, `x.is_some()` `x != none`, `n.to_string()` and `n.to_s` `String(n)`, `n.to_float()` `Float(n)`, and `xs.len()` `xs.len`, on any value whose length is a field, a Map's too; each of these fixes is exact. `math.powf(x, y)` is now exact too, as `math.pow(x, y)`, a literal argument kept as written and any other made `Float(x)`, so `math.powf(2, -1)` stays 0.5. A module named with no `use`, `text.count(s, x)`, is fixed by adding `use std.text`. Suggestions answer `s.chomp()`, `s.chop()`, `s.upper()`, `x.map(f)`, `f().ok()`, `m.setdefault(k, v)`, `m.entry(k)`, `m[k]`, a negative index of an array, and `pair.0` (Rig has no tuples). An exact fix that writes a node again keeps its self as written, read once, and parenthesizes what it writes where the code around would read it otherwise; one that would read an argument only when the self is `none` (`x.unwrap_or(f())`) is a suggestion unless the argument is a literal, and so is one that would move out of an optional that does not copy (`o.unwrap()` with `o: String?`), one with a comment or a sigil in the way, and `xs.delete_at(-1)`. An added `use` goes above the first code and its doc comment, and `rig check --fixes=json` lists an edit two errors share once. The errors are those of before, with the fix's text at their end: `s.len()` on a `String` now says `len` is a field, as on other text, and `f().ok()` gives the one error that the call's failure is not handled, carrying the fix. The `fix` test verb takes `prints: "TEXT"`: the program fixed runs and prints TEXT, the meaning the old spelling had.
- **Thirty-one reserved words, final for 1.0; the rest are contextual.** `raw`, `pass`, `test`, and `zig` are keywords only in their one place (`raw` and `pass` alone on a line at a statement's start, `test` before a module-level test's name, `zig` after `extern`), and `const`, `async`, `await`, `impl`, `trait`, `when`, and `where` start no form, so each may name a local, a parameter, a field, or a function: `raw = read(path)`, `for pass in 0..3`. A statement that starts with one as another language does (`const x = 5`, `trait Shape`, `x = await t`) is still rejected with Rig's spelling. `try` and `yield` stay reserved. SPEC §1, "Keywords", lists them.

- **Warnings, and two for loops in 0.6 order.** A diagnostic may be a warning: printed as an error is, labelled `warning`, it never fails `rig check`, `build` or `run`, takes none of the error cap, and `rig check --fixes=json` lists it under `warnings` (`"severity": "warning"`, with its fix when it carries one); the editor shows it as one. Through 0.9 a `for` over a List, an array, a slice or text warns where its second name, the element, indexes the loop's own source (`for p, i in perm` with `perm[i]`, `loop.indexes_source`; not where the first name is an index's and the second is not), or is named as an index (`i`, `j`, `idx`, `index`, `pos`, `*_i`, `*_idx`) where the first is not and the element is an integer, or the body uses it only where any type goes, `print(i)` or a template's slot (`loop.index_name`, exact where the swapped loop checks too); both go at 1.0. Two names over a chain of a Map's entries are an error with `items()` written too (`for k, v in ?m.items().take(2)`). test/rig.rip gains a `warn` verb. migrate-0.7's UNSEEN and CHANGED lines name `--once-steps=loops --swap FILE`.

- **List `shift`, `unshift`, and `retain`; String `truncate`, `trim_prefix`, `trim_suffix`, and `split_once`.** `!xs.shift()` hands over the first element as `T?`, `!xs.unshift(x)` puts `x` at the front, and `!xs.retain(f)` keeps the elements `f` passes, in order, dropping the rest. `!s.truncate(n)` keeps a String's first `n` bytes, panicking unless byte `n` starts a char; `s.trim_prefix(p)` and `s.trim_suffix(x)` remove one `p` or `x`, or give `s` unchanged; `s.split_once(sep)` gives the parts before and after the first `sep`, two results, or `none`.
- **`String.from_utf8(bytes)`, and text where bytes go.** `String.from_utf8(bytes: []U8) -> String!` makes a new String of a copy of `bytes` when they are UTF-8, and fails with `TextError.utf8` when they are not: the one way bytes become text. A `?String`, a `Static`, or a String (`?t`, or bare) passes where a `[]U8` parameter goes, the same bytes, to a call that keeps no view of it.

### Fixed

- **A generic body's `copy_from` and `fill` keep their source, and a closure keeps no enclosing view in its parameter** (soundness). `sub cp[T: Copy](d: ![]T, s: []T)` with `!d.copy_from(s)` (or `!d.fill(s[0])`) was accepted without `keeps s`, so at `T = ?String` its caller's `d` viewed what `s`'s elements viewed with no loan, and dropping that text left `d` reading freed memory. A built-in element method at a type parameter now stores what reaches its elements as `!out.push(x)` does, and the body asks for `keeps s`. A closure that puts a view of an enclosing function's value in what one of its own parameters leads to, `f = |+s, dd: ![]?String| dd[0] = s[0]` called as `f(!d)`, is rejected, as it was for the enclosing function's locals, even where the enclosing function says `keeps s`, since the closure's caller may give `dd` any place: "cannot store a view of `s` in `dd[0]`: a call of this closure keeps no view of the enclosing function's `s` in what it is given; capture the place it goes into as a write view instead". A captured write view, `|!d, +s|`, still takes it, by a method (`!d.copy_from(s)`, `!d.fill(s[0])`, `!@items.push(s[0])`) as by an assignment, where a method on it was refused as storing `d` in itself, and the enclosing signature's `keeps` says so. A closure body is checked with its type parameters as read views, as a `?String` is, so at a type parameter what came from the enclosing value is refused there wherever it passed (a local, a loop element, a closure-local List), and a closure that stores a parameter of a type parameter's type through a captured write view, `|!acc, x: T| acc = x`, is refused as `x: ?String` is; `!xs.swap(i, j)` stores nothing. A closure that stores what a capture views in a local of a type parameter's type it captures as a write view, `f = |!l, +u| !l.push(u[0])`, makes that local carry it, so storing from the local in `d` asks for `keeps u`, as it does with no closure; tools/generic-diff.py checks every generic body of the tests against its copy at a view instance.
- **The "drop the sigil" hint** of a view of a branch, `g(?(a if c else b))`, is given only where the parameter is a read view of plain data, `?T`; where it is an optional view, `(?T)?`, or a slice, `[]T`, the bare branch is still rejected, and the hint is to put the sigil on each branch, `?a if c else ?b`.
- **A fix's edit renames a module's member, not the module,** where the program names the module as the member is spelled (`use std.math as E`, `[E.E]U8`).
- **A value of plain data passed bare where a read view goes** is viewed as a temporary, as a call's result is, whatever form makes it: `m.get(Symbol.from_text(k) ?? :other)` for a `Map[Symbol, Int]`, `m.get(o ?? 2)`, `f(a if c else b)`, `f(e catch d)`, `f(o?)`, and `f((p if c else q).x)` were rejected ("type mismatch: expected `?Int`, got `Int`"). A sigil written on the branch, `?(o ?? 2)`, still views it in place, and is rejected where a leaf is a name's value; for plain data passed to a call the error says to drop the sigil. Elsewhere it names the fix of each leaf a name holds, and a leaf that `??` unwraps is viewed in a header, `if ?o as x`, where it said `?o ?? 2`, which views the optional and none of its value.
- **`x = x ?? return 1` on a `T?` local is explained:** the assignment wraps the value again, so `x` stays a `T?`, and the first later error about `x` as one gets a note, "`x` is still an `Int?`: `x = x ?? return 1` keeps its type; write `new x = x ?? return 1` to bind the `Int`".
- **`a ?? return 1` as a statement names the binding:** "to go on with `a`'s value, write `new a = a ?? return 1`", an exact fix (`stmt.unwrap`) where `a` is a local's name, where it said only that the expression does nothing.
- **`rig run f.rig a b` names `--`:** "unexpected argument `a`; a program's arguments go after `--`: `rig run f.rig -- a b`", where it said only "unexpected argument".
- **A payload pattern named like a module names the binding to write:** `.missing(:file)` under `use std.file` is "bind the field under another name, `file: f`, or import the module under another name", where it offered `new file = ...`, which a pattern cannot write.
- **A compile-time value parameter before a bounded type parameter** (`fun long[ip: Bool, M: Poly](...)`) no longer drops the witness of `M`'s API from the emitted call, which Zig rejected ("expected 4 arguments, found 3").

## v0.6.0 (2026-12-10)

### Key points

- The names release: std's names take their 1.0 spelling, so a name changes once. Nothing is added to the language.
- Every old spelling is gone, with no alias; the error for each names the new one.
- `tools/migrate-0.6.py` rewrites the renames, and [MIGRATING-0.6](docs/MIGRATING-0.6.md) lists each one.
- Each module's error set is its `Error` (`file.Error`, `net.Error`), and text and List functions are methods (`s.trim()`, `xs.sort()`).
- `std/prelude.rig` can declare methods on built-in types, in Rig.
- Time and datetime types are renamed (`time.Stopwatch`, `datetime.Timestamp`).

The [release notes](docs/releases/v0.6.0.md) summarize it, and
[docs/MIGRATING-0.6.md](docs/MIGRATING-0.6.md) lists every old name
beside its new one. `python3 tools/migrate-0.6.py --apply PATH...`
rewrites each form below. A line it cannot settle alone it prints as
`MANUAL` or `CHECK`. A line that ends with `# migrate: keep` it leaves
as it is, and so it leaves a call that runs over several lines when one
of them is kept.

### Breaking

- **std's names for 1.0, first part.** The old spellings are gone, and each one's error names the new one:
  - std.http: `http.ok(s)` is `http.text(s)`; the enum `http.Type` is `http.ContentType`.
  - std.crypto: `ChaCha` and `XChaCha` are `ChaCha20Poly1305` and `XChaCha20Poly1305`, which print so, made by `new(key)` (was `of(key)`); the parameter `header:` of `seal`, `open`, `seal_into`, and `open_into` is `aad:`; `crypto.random(!b)` is `crypto.fill_random(!b)`. In std.crypto.x25519, `Secret.new()` is `Secret.random()`, and `Secret.of(key)` is `Secret.new(key)`.
  - std.random: `Random.new()` is `Random.from_os()`, and `Random.seeded(s)` is `Random.new(s)`.
  - std.bigint: `bigint.parse(s)` is `bigint.BigInt.parse(s)`, whose base is 10 unless `base:` gives another (it was 0, which reads a prefix; the migration writes `base: 0` where no base was given).
  - std.task: `task.workers(n)` is `task.set_worker_count(n)`.
  - std.target: `target.debug` is `target.is_debug`, and `target.has(f)` is `target.has_feature(f)`. The enums `Arch`, `Os`, and `Feature` are std.target's, `target.Arch`, `target.Os`, and `target.Feature`: a bare `Os` is unbound ("it is std.target's: write `use std.target`, then `target.Os`"), and a module may declare its own.
- **Each module's error set is its `Error`.** `file.FileError` is `file.Error`, `net.NetError` is `net.Error`, `json.JsonError` is `json.Error`, and `task.Stop` is `task.Error`; each old name's error names the new one through the program's name for the module ("no type `FileError` in module `f`; it is `f.Error`"), and a bare `FileError` names its module ("it is std.file's: write `use std.file`, then `file.Error`"). Such an error prints with its module's own name, `file.Error.not_found`, `task.Error.canceled`, `json.Error.eof(at: 5)` (it printed `FileError.not_found`), whatever alias the program gives the module, and so does a set named `Error` in any module but the program's root (`lib.Error.late`); in the module that declares it, the set is plain `Error`. The members are as they were. The migration does not rewrite text: it prints a CHECK for a string or a test's expected output that still says `FileError.not_found`.
- **Time's names for 1.0.** `time.TimeError` is `time.Error` and `datetime.DateTimeError` is `datetime.Error` (plain `Error` inside std.time and std.datetime), which print as `time.Error.range` and `datetime.Error.unknown_zone`; a bare `TimeError` names its module as a bare `FileError` does. A reading of the monotonic clock is a `time.Stopwatch` (was `time.Monotonic`), started by `time.Stopwatch.start()` (was `time.monotonic()`), with `sw.elapsed()` the time since; `Stopwatch.at`, `since`, `add`, and `<` are `Monotonic`'s, unchanged. Each old name's error names the new one through the program's name for the module ("no member `monotonic` in module `time`; a stopwatch on the monotonic clock is `time.Stopwatch.start()`, ..."), and the migration prints a CHECK for a string or an expected output that still says `TimeError.range`.
- **Datetime's names for 1.0.** `datetime.Instant` is `datetime.Timestamp`, read from the wall clock by `datetime.Timestamp.now()` (was `datetime.now()`); `datetime.today(tz)` is `datetime.Date.today(tz)`; and a zoned value's `z.instant()` is `z.timestamp()`. The members of `Timestamp` are `Instant`'s, unchanged. Each old name's error names the new one through the program's name for the module ("no member `now` in module `dt`; the wall clock is `dt.Timestamp.now()`"). The migration rewrites `.instant()` on any receiver, a chain's line too, and prints a MANUAL at each call instead in a program that declares an `instant` of its own (a function, a method, or an enum variant) or uses a module of the run that does, and a CHECK where the program uses a module the run does not hold.
- **Text's methods for 1.0, first part.** std.text's `contains`, `starts_with`, `ends_with`, `trim`, `trim_start`, `trim_end`, `split`, `lines`, `words`, `chars`, `char_count`, `replace`, and `replace_first` are methods of text, std's prelude's, with no `use`: `text.trim(?s)` is `?s.trim()`, `text.split(line, ",")` is `line.split(",")`, `text.replace(s, old, new)` is `s.replace(old, new)`, on a `String`, a `?String`, a `Static`, or a box of one. Each behaves as the function did. Their iterators, `Split`, `Lines`, `Words`, and `Chars`, are walked and not named: `text.Split` is gone, and a program's own `Split` is its own. Each old name's error names the method ("no member `trim` in module `text`; it is a method of the text, with no `use`: `s.trim()`"). The migration moves the first argument to the front, keeping `?` there only before a method whose result views it, on a place or a chain after its root (`?r.get().split(",")`, with a CHECK when the root is a call), and on a slice (`?w[1..].trim()`, `(?mk()[1..]).trim()`), putting a receiver that is not a name, a literal, or a chain in parentheses (`(?a if c else ?b).trim()`) and a template in `String(...)`, and dropping a `use std.text` nothing reads any longer; `stdtext.trim(s)` moves for `use std.text as stdtext`, and a function value `text.trim` with no call is MANUAL. The rest of std.text stays.
- **Text's methods for 1.0, second part.** `text.find(s, x)` is `s.index_of(x)` and `text.find_last(s, x)` is `s.last_index_of(x)`; `text.upper_case(s)` and `text.lower_case(s)` are `s.ascii_upper()` and `s.ascii_lower()`; a byte's `text.to_upper(b)` and `text.to_lower(b)` are `b.ascii_upper()` and `b.ascii_lower()`, and `text.is_digit(b)`, `is_alpha(b)`, and `is_space(b)` are `b.is_ascii_digit()`, `b.is_ascii_alpha()`, and `b.is_ascii_space()`, methods of a `U8`; `text.join(parts, sep)` is `parts.join(sep)`, a method of a List, an array, or a slice of values that print; and std.utf8's `utf8.push_rune(!s, r)` is `!s.append_rune(r)` and `utf8.runes(s)` is `s.runes()`, whose iterator is walked and not named (`utf8.Runes` is gone). All are std's prelude's, with no `use`, and each behaves as the function did. Each old name's error names the method ("no member `find` in module `text`; it is a method of the text, with no `use`: `s.index_of(x)`"). The migration moves the first argument to the front as for the first part, makes a literal byte a `U8` (`text.is_digit('7')` is `U8('7').is_ascii_digit()`, since `'7'` alone is text and `55` an `Int`), and drops a `use std.text` or `use std.utf8` nothing reads any longer, with the blank line after a run of them. std.text keeps `count`, `cut`, `strip_prefix`, `strip_suffix`, `chunks`, the char tools, the parsers, `format_int`, `edit_distance`, and `Interner`; std.utf8 keeps its readers, `len` (was `size`), and `Decoder`.
- **A List's names for 1.0.** std.slices is gone: `slices.contains(xs, x)` and `slices.index_of(xs, x)` are `xs.contains(x)` and `xs.index_of(x)`, and `slices.reverse(!xs)` is `!xs.reverse()`. std.sort's sorts are methods too: `sort.sort(!xs)` is `!xs.sort()`, `sort.sort_by(!xs, less)` is `!xs.sort_with(less)`, and `sort.sort_by_key(!xs, key)` is `!xs.sort_by(key)`; std.sort keeps `lower_bound` and `search`. Each is a method of a List, an array, and a slice, std's prelude's, with no `use`, and behaves as the function did, the sorts with the same algorithms and the same Zig; a List's `index_of`, which the compiler implemented, is the prelude's too, so an array and a slice have it. `!xs.swap_remove(i)` is `!xs.swap_remove_at(i)`, and a Map's, a HashMap's, and a shared.Map's `!m.put_new(k, v)` is `!m.put_if_absent(k, v)` (shared.Map's is atomic, as it was). Each old name's error names the new one ("no member `sort_by` in module `sort`; it is a method of the List, with no `use`: `!xs.sort_with(less)` sorts by a comparator, and `!xs.sort_by(key)` by a key", "no method `put_new` on type `Map`; it is `put_if_absent(k, v)`", "the standard library has no module `slices`; ..."), and a float sort's error names `!xs.sort_with(|a, b| a.total_order(?b) == .less)`. The migration moves the first argument to the front, rewriting `sort.sort_by` and `sort.sort_by_key` in one pass so that no call is renamed twice, reads a closure's `|a, b|` as one argument, and drops a `use std.slices` or `use std.sort` nothing reads any longer; it renames `swap_remove` and `put_new` on any receiver, with a MANUAL at each call in a program that declares one of its own, and a `sort.sort(!mk())` of a temporary is MANUAL.
- **Number and rune names for 1.0.** A number's magnitude and a float's whole parts are its own methods, with no `use`: `math.abs(x)` is `x.abs()`, of a signed integer type or a float, and `math.floor(x)`, `math.ceil(x)`, and `math.trunc(x)` are `x.floor()`, `x.ceil()`, and `x.trunc()`, of a float; each gives self's type and behaves as the function did, and a float's `abs` clears the sign bit (`-0.0` gives `0.0`). A float's `x.to_bits()` is `x.bits()`. std.math's constants are `math.pi` and `math.e` (were `PI` and `E`), and its natural logarithm is `math.log(x)` (was `math.ln`). In std.utf8, `rune_after(s, i)` is `rune_at(s, i)`, `size(r)` is `len(r)`, and `REPLACEMENT` is `replacement`; `RUNE_SELF` is gone, for the literal `0x80`. In std.utf16, `size(r)` is `len(r)`, and `rune_from_pair(hi, lo)` and `pair_from_rune(r)` are `decode_rune(hi, lo)` and `encode_rune(r)`. std.unicode's `VERSION` and `ID_VERSION` are `version` and `id_version`. Each old name's error names the new one ("no member `abs` in module `math`; it is a method of the number, with no `use`: `x.abs()`", "type `Float` has no method `to_bits`; it is `bits()`", "no member `RUNE_SELF` in module `utf8`; a byte below `0x80` is a whole rune: `b < 0x80`"). The migration moves `math.abs(x)` and the rest as it moves the text functions, putting a receiver that is not a name, a literal, or a chain in parentheses (`(a - b).abs()`, `(-x).abs()`, `(-3).abs()`) and an integer literal before a float's method in `Float(...)` (`math.floor(3)` is `Float(3).floor()`); it renames `.to_bits()` on any receiver, with a MANUAL at each call in a program that declares a `to_bits` of its own, writes `0x80` for `utf8.RUNE_SELF`, and drops a `use std.math` nothing reads any longer. A generic body bounded by `Signed` gets no method `abs` from the bound: `math.abs(x)` of a `T: Signed` moves to `x.abs()`, which is rejected there.

### Added

- **std's prelude declares methods of built-in types in Rig.** In std/prelude.rig, `pub fun String.trim(?@) -> ?String`, `pub fun U8.is_ascii_digit(?@) -> Bool`, `pub fun Float.floor(?@) -> Float`, `pub sub List[T: Ord].sort(!@)`, and `pub fun List[T: Print].join(?@, sep: ?String) -> String` are methods of every value of the type, called as the compiler's own are: `s.trim()` and `"a b".trim()` on a String, a `?String`, or a `Static`, `!xs.sort()` on a List, an array, or a slice. Self's mark, the type's bounds, and the arguments are checked as an object's method's are ("method `sort` needs a write view of `self`; write `!xs.sort()`", "`sort[Pt]` cannot use `T = Pt`: `Pt` cannot be ordered"), and a call emits the same Zig as a call of the same function in a std module. Only the prelude may declare one, and not by a name the compiler implements on the type; a program's own `fun String.m` stays an error. No language change: 0.6's std methods are declared this way (docs/internals/INTERNALS.md, "Methods of built-in types written in std"). A prelude method is the type's own, as a built-in one is: a program's `add String: Api` that declares `trim` is rejected, so `s.trim()` means one method however it is called.

### Fixed

- **A variant named through a type alias is a constant**, as one named through its enum is: with `type Hue = Color`, `X = Hue.red` at module level and `h[Hue.red]()` for a compile-time parameter, and `lib.Hue.red` through another module's alias.
- **An addition that adopts an API's default by the name of a method its type has** is rejected, as one that declares it is: with `api Clr` giving `clear` a default, `add String: Clr` made a generic `!x.clear()` run the default while `!s.clear()` ran String's own. "`add String: Clr` adopts the default `clear`, which `String` has already: an addition neither adopts nor replaces a method of its type".
- **A member read on a value no longer stops a module's function of that name from being inlined.** `s.len`, `xs.len`, and `x.name` on any object but a module counted as a use of every function of that name as a value, so renaming `utf8.size` and `utf16.size` to `len` would have cost both their inlining. Such a read now reaches only methods; `utf8.len` and `utf16.len` are inline, as `size` was.
- **`__rig_prelude`, the compiler's name for std's prelude,** is rejected in a program: `__rig_prelude.Lanes` and the like reached the prelude's types by a path no program was meant to have.
- **A stack trace through a preempted fiber names the stopped instruction's own line.** The preemption trampoline, on arm64 and x86-64, is a signal frame (`.cfi_signal_frame`), so an unwinder looks up the stopped address as it is; it looked up the byte before, as for a return address, which on a loop's back edge named the inlined function before it (`turn`) instead of the loop's own (`waiter`).
- **A write view's text and List methods from std's prelude read it**, as an object's method reads its self: with `s: !String` and `xs: !List[Int]`, `s.contains("a")`, `s.trim()`, and `xs.join("+")` said "expected `?String`, got `!String`".

## v0.5.1 (2026-12-09)

### Key points

- A small release after 0.5.0.
- `.(fields)` builds the object its place expects: `area(.(w: 2, h: 5))`.
- `[_]T` is an array that takes its length from its value.
- One message for an array literal where a List goes, and a fix for another module's object that reserves a field value for `none`.

The [release notes](docs/releases/v0.5.1.md) summarize it. Nothing to
migrate.

### Added

- **`.(fields)` builds the object its place expects.** Where an object type `T` is expected, `.(args)` is `T(args)`, and `T?` and `T!` build a `T`: `items: [2]Item = [.(weight: 1, value: 1), .(weight: 3, value: 4)]`, `area(.(w: 2, h: 5))`, `return .(x: 0, y: 0)`, `.(3.5)` where a `Meters` goes, `.(pos: .(x: 1, y: 2), tag: .red)`, `.(a: 1, b: 2.5)` where a `Pair[Int, Float]` goes. It takes the arguments `T(...)` takes, by its rules and with its messages (fields by name, defaults left out, one field by position, `name:`, `..p`), resolves where `.red` and `.rect(...)` do (beside `==` too, and as a field's default `.()`), and lowers to the same Zig as `T(...)`. The type comes only from where the value goes, never from the fields named or a spread; a generic's `T` gives it once something fixes `T`, as it gives `.red` one. With no type, "`.(...)` needs a known object type; write `Type(...)` or annotate the binding"; where an `Int`, an enum, or a built-in such as `List` goes, the message says so, and a `^Pos` or `*Pos` names `^.(...)` or `*.(...)` ([SPEC, Objects](SPEC.md#objects)).
- **`[_]T`, an array whose length is its value's.** In a binding's annotation, local or module-level, `items: [_]Item = [.(weight: 1, value: 1), .(weight: 3, value: 4)]` is a `[2]Item`, its rows typed `Item`; the length is an array literal's count, `[n of x]`'s `n`, or another array's length, and `[_][_]Int` takes both. In a parameter, a field, or a result it is rejected: "`[_]Int` takes its length from the value given it, and a parameter has none: take a slice, `[]Int`, or name the length" ([SPEC, Arrays](SPEC.md#arrays)).

### Diagnostics

- **An array literal where a List goes** gives its elements the List's element type, so `.red` and `.(...)` in it are typed, and its one error names the List's maker: "type mismatch: expected `List[Pos]`, got `[2]Pos`: an array literal is an array, not a List; make the List with `List([...])`, which shows its allocation". Bound to a name, `items: List[Item] = [...]` or `items: []Item = [...]`, it names both forms that hold the rows: "keep it on the stack, `items: [_]Item = [...]`, or make the List, `List[Item]([...])`". A nested literal, `[[.red], [.green]]` where a `List[List[Color]]` goes, is one error, not one per level.

### Fixed

- **Another module's object that names its none** is checked as the program runs, as this module's is, named directly or through an alias (`type N2 = lib.Id`): `lib.Id(n: k)` with `k` 0 panics, "a `Id` never holds `n` 0", where it made a value that read as `none`.
- **`name:` alone in a variant's fields and in a generic constructor given its type** needs a local or a parameter, as in any other call: `.rect(w:, h:)` with `w` a module constant is rejected (0.5.0 accepted it, as `w: w`; Rig's std, examples, and Trig have no such line).

## v0.5.0 (2026-12-09)

### Key points

- `max`, `min`, and `clamp` are built in, and std.math no longer has them.
- Every match arm takes `=>`.
- Slice patterns: `[]`, `[x, y]`, `[first, ..rest]`, `[..init, last]`.
- std.text builds strings: `join`, `replace`, `upper_case`, `lower_case`.
- Clearer messages, and a fix for Mac builds past 128 MiB of code.
- `tools/migrate-0.5.py` rewrites both breaking changes; Trig migrated with no hand edits.

The [release notes](docs/releases/v0.5.0.md) summarize it. Each form 0.4.1
accepted that 0.5.0 rejects is under "Breaking", and
`python3 tools/migrate-0.5.py --apply PATH...` rewrites them.

### Breaking

- **`max`, `min`, and `clamp` are built in, and std.math no longer has them.** `max(a, b)`, `min(a, b)`, and `clamp(x, lo, hi)` need no `use`, as `print` needs none, and take two (or three) values of one type that provides `Ord`, or of one float type, where a NaN loses to a number, as the float's own `x.max(y)` does. Ties give `a`; a result of views views either argument; `clamp` panics when `hi < lo`. A generic body may call them on a `T: Ord` or a `T: Num`. Numbers compile to Zig's `@max` and `@min`; other types compare with `<`. The same three are now methods of every type that provides `Ord`, `a.max(b).max(c)`; a type's own member by one of these names keeps its meaning (`Int.max`, `time.Duration.max()`). A local or parameter named `max` is still allowed, and a call of it says it hides the built-in; a module's own `fun max` hides the built-in in that module. `math.max(a, b)` is now rejected: "no member `max` in module `math`; `max` is built in, with no `use`: `max(a, b)`". **Migrating:** `python3 tools/migrate-0.5.py PATH...` shows the rewrite, `math.max(` to `max(` (and `min`, `clamp`), with each `use std.math` it leaves unread removed; `--apply` writes it ([docs/MIGRATING-0.3.md](docs/MIGRATING-0.3.md), "From 0.4 to 0.5").
- **Every match arm takes `=>`.** An arm is `pattern => body`, and its body is a statement on the arm's line or a block indented below it: `.plus =>` with its block below, `k if k < 0 =>`, `.a, .b =>`. An arm with its block below and no `=>` is rejected, at its pattern: "an arm takes `=>` after its pattern: write `.plus =>`"; an arm whose `=>` ends its line with no deeper line below says "an arm's `=>` needs a statement after it, or a block indented below it". VS Code indents the line after one that ends in `=>`. Only the syntax changes: every program's Zig is the same, but for a capture's name that emit takes from its source position (`tools/emit-diff --base-root`). **Migrating:** `python3 tools/migrate-0.5.py PATH...` shows where ` =>` goes, after each such arm's pattern and guard and before a comment, reading Rig's own tokens so strings, templates, and comments are never touched; `--apply` writes it ([docs/MIGRATING-0.3.md](docs/MIGRATING-0.3.md), "From 0.4 to 0.5").

### Compiler

- **A count over a List's or a slice's elements adds without an overflow test** (`proofs.countFacts`). A counter `c` that is 0 as a `for x in s` starts, and whose one write in the loop is `c += 1` or `c = c + 1` run at most once an iteration (in the body, through blocks, `if` branches, and `match` arms; not in a nested loop, a closure, or a `defer`), is at most the iterations done, so `c + 1 <= s.len` as each iteration starts. The proof pass now knows that, and emit writes the add as `rig.addProven`, which a debug build still asserts; with the add unchecked, LLVM vectorizes the loop. The loop must read `c` nowhere else: a pure count, which is what LLVM vectorizes. A counter the loop also reads gains nothing, and LLVM may then turn the branch around its write into selects the reads wait on, which made bench/hash/map.rig's `str16 remove` 20% slower. A chain's `count` over a List or a slice is that loop (`xs.filter(f).count()`). On the Mac, release, 50 million Ints, `x % 3 == 0`: the hand loop takes 7 ms where it took 96, and `filter(...).count()` 7 ms where it took 98; a range's count, which this does not cover, is unchanged (16 ms). Trig's emitted Zig proves 25 more counters, and bench/hash/map.rig two.

### Diagnostics

- **A keyword as a variant's name** is named: "`sub` is a keyword, so it cannot name a variant; choose another name" (it was "unexpected end of block; expected a name").
- **A name and its type with no `:`** (`x Int` in an object, a parameter list, or a binding) gets the `:` put in: "missing `:` between `x` and its type: write `x: Int`" (it was "expected `==`" or "unexpected name `Int`").
- **A string literal where another type goes** says what it is: "expected `Int`, got `Static` (a string literal)".
- **An optional, or a view of one, where its value goes** says how to unwrap it: "expected `?String`, got `?String?`; `src` may be `none`: unwrap it first, `if ?src as s`, and use `s`".
- **A missing field or method of a built-in type** gets the "did you mean" a declared type's gets, over the members no declaration lists: `len` (near `length` and `size` too), `is_empty`, a String's `add`, `push`, `reserve`, `clear`, and the element methods, each offered only on a type that has it: "type `String` has no field `lenght`; did you mean `len`?"; a method near `len` is shown read with no call, `s.len`.
- **An assignment's target written with a sigil**, `!h.label = s`, is reported with the target unmarked: "an assignment's target takes no `!`: write `h.label = s`" (it was "cannot assign to this expression").
- **An `if` with no `else` that ends a function returning a value** says so: "this `if` ends a function that returns `Int`, and gives no value when no branch is taken: add an `else` branch, or a value after the `if`", the value offered only where every branch ends with `return` (it was "`if` used as a value requires an `else` branch", at the last branch).

### Added

- **Slice patterns.** A `match` arm, or a pattern after `matches`, may take a slice, an array, or a List apart by its length: `[]` matches length 0, `[a, b]` length 2, and `[first, ..rest]`, `[..init, last]`, and `[first, .., last]` at least the elements they name. Each element is a name or `_` (test one in a guard), and at most one rest, `..rest` or `..`, spans the elements between. Under `match xs` an element is a copy of plain data or a read view, and the rest a `[]T`; under `match !xs` the pattern binds one name, an element as a `!T` or the rest as a `![]T` (a write view of an element covers its whole array or List, CORE sentence 5); `match <xs` with one is rejected for `!xs.pop()` or `match ?xs`. Coverage is by lengths: a match that misses one names it ("it misses length 1"), an arm whose lengths earlier arms cover never runs, and on a `[N]T` an arm of another length never runs; a generic `N` is any length, and a match with no `_` is checked at each instance for a length no arm matches. A subject that makes a write view (`match !xs if c else !ys`) binds as `match !xs` does, one name. `[..]`, `[.._]`, `[..rest]`, `.._`, two rests, a rest outside `[ ]`, and `[x ..rest]` are each rejected with their spelling. A match on a slice tests its length, then reads the elements at the indexes the test proved, with no bounds check of their own (`rig.patElem`, `rig.patRest`) ([SPEC, Slice patterns](SPEC.md#slice-patterns)).
- **std.text builds strings**: `text.join(parts, sep)`, `text.replace(s, old, new)`, `text.replace_first(s, old, new)`, `text.upper_case(s)`, and `text.lower_case(s)`, each returning a new `String`. `join` is the inverse of `split` and takes a List of `String`s or of `?String`s, or an array, through one type parameter, `join[T: Print](parts: []T, sep: ?String)`, so it also joins any values that print, as `print` writes them; a generic body cannot read a part's length, so its String grows as it goes. `replace` finds each occurrence with `find`, from the left and without overlaps, and sizes its String once (counting first when `new` is the longer); an empty `old` occurs at every rune boundary (`"-a-b-c-"`), as in Go, Python, and Rust, a byte that is not UTF-8 being one rune, as in Go. The case copies change ASCII letters only and copy every other byte; the byte functions `to_upper` and `to_lower` stay. The rows of Go's `strings.Join`, `Replace`, `ToUpper`, and `ToLower` tables that fit are checked against Go's answers in test/rig/std-text-go.rig.test, which tools/text_go.py writes.

### Fixed

- **A value known at compile time whose type has its own `print` prints its line whole, with no lock held** (`piecesRunCode`). Emit writes a constructor of constants, `print("outer", P(n: 1), "end")`, as a piece known at compile time, and `print` passed over such pieces when it asked whether printing may run the program's own code, so the method ran under the output lock, in the middle of the line. Its own `print` came out inside the line (`outer inner line` / `P1 end`), a method that printed in a program with tasks, or waited for a task, hung, and one that panicked under `task.isolate` left the lock held, so the next `print` hung. Every piece is now asked; such a line is rendered first, as one of a value made at run time is.
- **std.shared's `Map` runs no key's `eq` under a shard's lock** (`put`). An insert that missed the key took the shard's spin lock and looked again, calling the key's own `eq` under it: an `eq` that panicked under `task.isolate` left the lock held, so every later put to the shard spun, and one that put into the same map spun at once. A key whose `eq` may be its own is now compared only by the look before the lock; under it the shard counts its entries of the key's hash, and when more are there than the look compared, one was put meanwhile, and it lets go and looks again. Integer and text keys, compared by their bits, are as before.
- **A `Signal` whose subscriber panics under `task.isolate` notifies again** (`rt.Reset`). `set` marked the signal "notifying" and cleared the mark in a `defer`, which a panic that an isolate stops never runs: every later `set` was queued and never delivered, and every later `subscribe` panicked as if nested. A round of notifying is now a step on the running task's list, which the panic runs for each frame it abandons, ending the round, so a later `set` reaches the subscribers. At the end of a debug run, what an allocation left by a panic leads to is left too, though put there after the panic, as a subscriber added to a signal the abandoned frames still hold.
- **A panic that `task.isolate` stops puts back the task's state as it was before the call** (`rt.backTo`). The deadline of a `time.within` the panic left stayed, so every later wait of the task failed with `task.Stop.timeout`; an actor's method run inline set aside the task's cancel and deadline, and after it panicked the task could no longer be canceled; each panic in a print method left the depth of nested prints raised, so after enough of them every nested value printed as `...`; and a panic in a drop deep in a chain of `*T` releases left the release depth raised and the queue full, so a later chain of more than 256 was never released. The isolate marks them as it begins, and puts them back; a release queued and never reached is left by the panic, as what the frames own is. A free the debug leak checker does not match now panics with its lock let go, which the panic's own steps take.
- **`rig test` on arm64 macOS no longer notes that it could not write where the program's code lies** (`PackageKind.tests`). Its driver asks the runtime for no preemption, as `rig test` runs deterministically, so the runtime never reads the word the Mac's link writes (`linkSealed`, below), and the linker dropped it: a test of a program that makes tasks printed the note, naming its own build directory, and test/cli/units.sh failed. A `rig test` package is now emitted as a seeded run's is, its code not kept apart, as no signal stops its tasks.
- **A debug build asserts each proven add inline** (`rt.addProven`). A debug build checks every add the compiler proved cannot overflow, and did so by calling `std.math.add`, which a debug build keeps as a call returning an error union, on every such add: a range chain's cursor steps by one, so `(0..n).filter(f).count()` called it once per item and ran three to four times slower than its hand-written loop. It now tests `@addWithOverflow`'s flag, destructured, as a debug build copies a whole tuple through the stack to read one field. A debug build of 50 million items, `i % 3 == 0`: on the Mac the chain takes 198 ms where it took 341 (the hand loop 108); on pup (x86-64, LLVM, one P-core) 191 ms where it took 676 (the hand loop 158 to 170). The proof is still asserted, with the same panic; a release build, which asserts none unless built with `RIG_VERIFY_PROOFS=1`, emits the same code. test/cli/proven_add_call.sh checks a debug range chain calls no `std.math.add`.
- **A preempted program on arm64 macOS is linked with its code in `__text`, and preempted at any size** (`linkSealed`, src/macho_seal.zig). `bin/rig` links the objects as Zig wrote them, so Zig's linker makes the stubs that carry a call past 128 MiB, then writes the ranges of the program's code into the executable (`sched.CodeWord`, as after BOLT; up to 64 ranges, where it held 8): one for each object, found by the names its `__rig_text` defined, cut where a group of stubs fell, and the one page that holds them hashed again in the linker's signature. The runtime reads them as `main` starts. No copy of the objects, no `dsymutil` (8 s and 232 MB a debug build of Trig): the program's functions get ordinary stabs. Trig's 16-unit debug build, which spanned 139 MiB with its section apart (18 MiB of constants between), has 121 MiB of `__text`, 17 ranges, and is preempted. A `--strip` build, whose functions have no names, keeps the section apart, under the rule below.
- **A debug build on arm64 macOS whose code spans more than 128 MiB builds, without preemption** (`pastReach`). A program that makes tasks is built there to be preempted, its code kept in a section of its own (`__rig_text`) that Zig's linker makes no range-extension stubs for, so past the 128 MiB an arm64 call reaches (measured from the first code to the end of that section, the constants between included) `rig build`, `rig run`, `rig test`, and `rig batch build --preempt` failed. A debug build is now linked again from its objects as Zig wrote them, one more link and no recompile, only past the reach: Zig folds the section into `__text` and makes its stubs, and a note says the program is built without preemption. The runtime finds no section, so a signal never stops a task mid-computation; it leaves the yield check owed, which the task pays at its next waiting point. If the second link fails, no executable is left. A release build past the reach is still rejected. Trig's debug packs, 139 MiB at 16 units, build again. `RIG_TEST_CALL_REACH` lowers the reach, and only lowers it, for test/cli/preempt_reach.sh; a build under it is never reused by another.

## v0.4.1 (2026-12-04)

### Key points

- A patch release: float literals, a lost minus sign in std.json, and task faults.
- Tasks start sooner: 9 microseconds on the Mac, where they waited 3 ms.
- Printing floats is 3 to 40% faster.
- Nothing to migrate; one `F32` form past the type's range is rejected.

`v0.4.1` follows `v0.4.0` (Zig 0.17.0, Nexus 2.4.0); its summary is
[docs/releases/v0.4.1.md](docs/releases/v0.4.1.md).

### Runtime

- **A Table gets a huge page for each piece past its first just before the program writes it, made on the preemption monitor's thread** (`alloc.keepTables`, Linux under `enabled=madvise` with a `defrag` that compacts, in a program with a preemption monitor). A reserved Table asks for no huge pages, from a region of Tables that is never advised. On the monitor's thread a keeper finds each growing Table's frontier with one `mincore` of the page past what it filled and faults the next pages in ahead of the program (an eighth of what it wrote, 16 to 256 KiB, `MADV_POPULATE_WRITE`). A Table's first 2 MiB keep small pages and are filled ahead by an eighth of what is written up to 32 KiB a step, or by what it was written in a turn up to 64 KiB, none before 64 KiB is written. Once the frontier comes within 512 KiB of a later 2 MiB piece, that piece alone asks for huge pages (`MADV_HUGEPAGE`), which commits no memory; once within 32 KiB, the keeper faults it in, one huge fault that zeroes it on the monitor's thread; both while a reading of `/proc/buddyinfo` has free blocks for it and 8 more. A Table that stops between the two holds no page it never wrote, and a program that reaches the piece first faults it in huge itself. A piece that falls back to small pages (the host's `anon_fault_fallback` rose meanwhile), or takes over 2 ms, starts a back-off of 4 ms, doubling with each failure up to 1 s. Meanwhile the keeper fills small and turns each piece wholly written, one piece behind the frontier, into a huge page (`MADV_COLLAPSE`), one a turn and none within 2 ms of the last, never the first piece; a Table's pieces become a mapping of their own (`MADV_DONTDUMP` on the gap past them) only just before its first collapse, not as each Table is reserved. `push`, `alloc`, and `free` are unchanged. On pup, against Tables that ask for huge pages, Trig's 64-cell board on prepared memory takes 2.3% less wall time at four checkers, 1.5% less at two, 2.4% less at eight, and 0.3% more at one (1.0% less summed), with 0.9% more CPU time summed; peak memory is 0.2% less at eight checkers and 0.2% more over the board; every cell passes against main, and none is lost to tsrs. On fragmented memory an earlier form of the keeper (each piece faulted in 512 KiB before it) ran Trig's mikro-orm at two checkers 7% faster; this form was not measured there. A program with no monitor, every other mode, and the Mac keep the rule before.
- **A task made into an empty "run next" slot wakes a sleeping worker** (`sched.wakeForMade`), as Go's `newproc` calls `wakep`: when a worker sleeps and none looks for work, at most once in 1 to 2 ms for each maker, by the monitor's clock, until it sleeps in a wait. A searcher that already passed the maker's slots reads the maker's notice, left whether or not the bound lets it wake one, as it stops, or as it goes to sleep, and looks again while a slot holds a fiber (`sched.made_owed`). The woken worker takes the task from the slot after 3 µs, so a task made and waited for at once still runs by handoff. Before, a task made by a fiber that computed on, with the other workers asleep, waited for its maker to wait or for the monitor's stop: on the Mac, `bench/tasks/wake.rig` (new) has such a task start 9 µs after it is made, median, where it started 3 ms late, as its maker waited; Trig's early bind task started 0.1 to 1.8 ms late; and a `par` call on four workers, whose helpers all fit in the slots, ran on one worker until its maker waited (3.3 ms against 0.86, of 0.8 ms of work a worker). A maker that took back a task it waits for, before any worker started it, is quiet until it next sleeps in a wait: its tasks wake no one and leave no notice, on the guess that it waits for them soon and runs them itself. Where no worker is woken, a task waits as before, for the first of its maker's wait, its maker's next yield check, or the monitor's stop (about 1 ms while workers run, up to about 10 ms just after every worker idled), as `wake.rig`'s new `strand` row shows (3 ms). The stop does not reach a maker blocked in a foreign call, as a C function that waits: the monitor then wakes a sleeping worker, which takes the task (`sched.watchSlices`). Before, the task waited until the call returned, as it still does while no worker sleeps, with one worker for instance. A fork run inline is quiet by its own tasks, not its waiter's; `pair`, two tasks made back to back, starts the second 16 µs after its making on the Mac. While no worker sleeps it costs two loads and their branches. On the Mac, produce, yield, fanout and the par benches measure as before; `spawn`, `chain` and `hog`, the actors rows, and `wake.rig`'s loops of tasks waited for at once (`moved`, `call`) vary there more than any change. A task made and waited for at once runs fewer instructions: what a maker's next task does is one byte, which the wait writes once (`Made`); queueing a task skips the tests only a woken fiber needs; when no cancel can end its maker's wait, as in a `main` that cannot fail, the task marks that wait asleep and awake by plain stores, where each was a compare-and-swap (`sched.movePlain`); and every task's end finds its worker without a check (`meAtEnd`). On pup, against the runtime before this wake, `call` runs 3 to 7% faster and `moved` 5 to 9% faster. A fork (a task whose record the compiler keeps in its maker's frame: `t = f(x)&` waited for only by `>t`, a record of 1 KiB or less, never an actor's method) and a fiber woken into a slot still wake no worker. On pup's E-cores `fanout` (bench/tasks) is 4.3% slower, as its loop, the same code, now crosses a 4 KiB page; padded back to its place it is level.
- **The Table keeper looks at fewer Tables a turn, collapses no piece already huge, and counts huge pieces in its fill budget** (`alloc.keepOne`). A Table whose end the keeper reads before for the program's writes is looked at in 2, then every 4 turns while the read finds none (every other turn while its next piece asks), where it was looked at every turn for the rest of the run; so is one whose read finds writes while no piece may be made huge ahead. While a reading has no free blocks for a collapse, a Table with pieces to collapse backs off as an idle one, and is due again once blocks return. Pieces that need no collapse are passed over at once, in any turn, where each waited for a turn that may collapse; once Linux refuses a collapse (before 6.1, or under `PR_SET_THP_DISABLE`) every piece is passed over, where every Table written past 4 MiB stayed due every turn. Pieces made huge ahead are marked from the first piece not yet collapsed, not from piece 0, so those of a Table past 128 MiB and those of an earlier `grow` are not collapsed again. Each piece faulted in huge counts 2 MiB against the turn's 2 MiB of fill; once that is spent, the piece asks and waits for a later turn. `RIG_SCHED_STATS=1`'s keeper line adds `turns`, `looks`, `reached` (asked pieces the program faulted in whole first), and `deferred`.
- **Advice for huge pages is withdrawn when the free 2 MiB blocks run out** (`alloc.withdrawHuge`, Linux under `enabled=madvise` with a `defrag` that compacts): a reading of `/proc/buddyinfo` the allocator already takes that finds 8 free blocks or fewer (`huge_floor`, at which no range may ask) advises the segments' region and every Tables region `MADV_NOHUGEPAGE`, whole but for their holes, once for all the ranges that asked since the last such reading. A reserved Table, a span segment, or a segment that asked while blocks were free no longer faults in 2 MiB at a time, compacting memory in each fault, after they are gone; huge pages already faulted in stay. On pup with its free blocks run low, Trig's mikro-orm at two checkers stalls on compaction 0.5 times a run, where it stalled 25.5 times, and takes the same time. Under `always`, `never`, or a `defrag` of `defer` or `never` nothing changes.
- **Floats are printed by Zig's coming `fp`, vendored in `src/fp/`** (`rig.fp`). Zig after 0.17 (ziglang/zig PR #37793) replaces its Ryu and `parse_float` with `std/fmt/fp.zig` (research.swtch.com/fp) and deletes the `std.fmt.float.binaryToDecimal` and tables that `print`'s `writeFloat` and std.math's `shortest_bits` called, so Rig would not have built on that Zig. Rig now carries upstream's four files unchanged but for the MIT notice and `fp.shortest`, the shortest digits its `render` keeps private, written beside the runtime as `rig/fp/`; `writeFloat` and `shortest_bits` use it. `std.text.parse_float` stays on Zig 0.17's `parseFloat`: `fp.parse` is vendored but unused, 3-17% faster on nine of ten inputs and 3-9% slower on citm_catalog's integer text on the Mac (on pup 1-24% faster on all ten), and it moves over when it is at least as fast as Zig 0.17's `parseFloat` on every row, or at the Zig upgrade, with the integer rows fixed. The output is the old one byte for byte: every F32 (4,294,967,296), 17.2 billion random F64s and 16.8 million chosen ones print the same text and give the same `math.shortest`, and `fp.parse` gives the same bits or error as `parseFloat` on 1.28 billion random texts. On the Mac, a float formats 3-4% faster for random bits and 31-33% faster for short decimals and integers (into a String: 44.8 to 43.2 ns, 38.9 to 29.2 ns), `math.shortest` 33-127% faster; on pup (a P-core), 7.6% faster for random bits, 29-40% for short decimals and integers, `math.shortest` 9-82% faster, and a program printing floats 6% faster on random doubles and 27% on short decimals. A `--release` program is the same size, within 8 bytes; `bin/rig` is 148 KB larger for the embedded text. std.json keeps its own Eisel-Lemire, 1.6-2.5 times as fast as `fp.parse` on its float-heavy files and the same bits on 4.5 million numbers; its guard is level, and std.json is within 0.9% of main on every file on pup ([records](docs/history/records/2026-12/fp-floats/README.md)).

### Fixed

- **A seeded `rig run` no longer hangs in a loop that never waits** (`emitPackage`). Where a signal stops a long task (x86-64 Linux, arm64 macOS), a program is built without yield checks, and a seeded run (`--seed`, `RIG_SEED`) starts no monitor to send the signal, so a loop waiting on another task without waiting itself, as one that calls `task.select` on a closed channel while the sender of another has yet to run, ran forever under the seeds that ran it first. `rig run` now builds a seeded program with its yield checks, as `rig test` does, in a directory of its own. An executable from `rig build` started with `RIG_SEED` still has none.
- **A fiber that made a local task stays on its worker when a task it waits for moves** (`handoff`). A task run by handoff that itself waited by handoff, for a task that stopped on the way, could go on and end on another worker, and then switched straight to the fiber that had handed it its worker. When that fiber was pinned, the program panicked with "a pinned task resumed on a worker other than its own"; its end now wakes that fiber the usual way.
- **A stack overflow in a task always says `error: rig: stack overflow`** (`onOverflow`, `flushInHandler`). On Linux, up to 2 in 1,000 overflowing runs ended by SIGABRT with no message, and any run whose stdout was a full pipe could. The handler runs on the thread's alternate signal stack, and to write what `print` had buffered it moved to the worker's stack; a signal that came meanwhile (SIGURG, which preemption sends a busy worker every millisecond) was given the top of the alternate stack, over the handler's own frames, and the handler returned to a garbage address. It now writes in place, as does the sanitizer's report of a use of freed memory. Two tasks that overflowed at once could end the program before either's message was written, and so could a panic; only the first is now reported, and the rest wait for it. With stdout a full pipe, an idle worker wrote the program's last output a second time; it is now written once. Over 51,200 runs each, the message was missing in 53 before and in none after.
- **A float literal beside a type parameter's value is of that type in every instance** (`requireHoldsLiteral`), as SPEC says ("A literal becomes a `T` only as an operand beside one, and must fit every instance's `T`"). In a comparison it was a Float: in `fun eq[T](x: T) -> Bool` of `x == 0.1`, `eq(a)` for an F32 `a` of 0.1 was false, and `x > 0.1` true; beside an optional `T?` the same; and `y += 0.1` on a `T` did not compile for an F32 instance. It is now a `T`, in comparisons, beside an optional, in compound assignment, and as constant arithmetic (`x <= 0.1 * 3.0`), as it already was in arithmetic.
- **An F32 instance of a generic body is rejected when the body gives a `T` a float literal past F32's range** (a new requirement, `wide_float`), as `x: F32 = 1.0 + 1e39` is: `fun g[T](x: T) -> T` of `x + 1e39` printed `inf` for `g(F32(1.0))` and is now ``g[F32]` cannot use `T = F32`: the generic body applies `+` to a `T` and a float literal past `F32`'s range, which `F32` cannot hold``. A Float instance is unchanged. This rejects programs 0.4.0 accepted: an F32 instance of a body that combines a `T` with such a literal or constant (none in std, the examples, the benchmarks, or Trig, whose emitted Zig is unchanged).
- **A float literal is the float nearest it, wherever it is written** (`sema.floatLiteralValue`, `sema.zigMisreadsFloatLiteral`, emit's `writeFloatValue`). Zig reads a literal as a comptime_float, 113 bits, and rounds that again to `f64` or `f32`, so a literal closer to the half-way point between two floats than 113 bits tell apart landed on it and rounded to the even float: `9007199254740993.0000000000000000000000001` was 9007199254740992.0 (it is 9007199254740994.0), also negated, in arithmetic (`1.0 + ...` was 9007199254740992.0, it is 9007199254740996.0), of a type parameter, as a field's or parameter's default, and as an F32 (`16777217.000000000000000000000000000001` was 16777216.0); `2.4703282292062327208828439643411068618252990130716238221279284125033775364e-324`, just over half the least subnormal, was 0.0 (it is 5e-324); and a literal just below the half-way point past `Float.max`, which the checker took as finite, was infinite. Zig's parseFloat also misreads a long literal with `_`: `9_007_199_254_740_993.000_000_000_000_000_000_000_1` was 9007199254740992.0. Every reader of a literal's value, the checkers and emit, now takes it from one place, which drops the `_`s first, and emit writes a literal Zig would read otherwise as the exact hexadecimal form of that value (for a type parameter, chosen by the type); every other literal is written as before. Whether Zig could misread a literal is decided without the slow f128 parse for a literal of 17 or fewer decimal places once its trailing zeros are dropped (26 for an F32), or one exact in f128. Found by `tools/fp-diff.py`, which read 2,480 of 21,050 chosen literals wrong, all of 35 or more digits.
- **std.json reads a negative number that Eisel-Lemire leaves undecided with its sign** (`Doc.number`). Of the numbers of 19 digits or fewer, two mantissa-exponent pairs, 9495784171365944765e-329 and 9724429689633648307e292, are left undecided by both of std.json's Eisel-Lemire forms (an exact search, `tools/json-undecided.py`); for those it read the text with its minus sign through `std.text.parse_float` and then negated the result again, so `-9495784171365944765e-329` parsed as positive. It now reads the digits without the sign. The second is out of range either way.
- **An F32 literal fits when it rounds to a finite F32** (`checkFloatConstant`). The range check compared the literal read as a Float with F32.max, so `x: F32 = 3.4028235e38`, the text `print` writes for `F32.max`, was rejected as out of range though it rounds to F32.max. A literal is now out of an F32's range when it rounds to infinity: at or past 3.40282356779733661637539395458142568448e38, the half-way point to 2^128. Found by `tools/fp-diff.py`, reading printed F32s back as literals.

## v0.4.0 (2026-11-29)

### Key points

- A release candidate, v0.4.0-rc1 (2026-11-27), came before it; Trig on that line had no losing cell against tsrs.
- Lengths of time are a type, with a date, time, and zone library (std.time and std.datetime).
- A parameter with a default is an option, given by name; `loop` is the one loop that gives a value.
- Templates, text over several lines, groups and spreads, and exact objects.
- A view ends at its last use on the paths the code runs, and the ownership holes found since 0.3.0 are closed.
- The compiler was rebuilt in place: `rig check` of Trig is about twice as fast, in about 40% less memory.
- Trig, on this Rig, beats tsrs in all 64 cells of its board.

`v0.4.0` follows `v0.3.0` (Zig 0.17.0, Nexus 2.4.0); its summary is
[docs/releases/v0.4.0.md](docs/releases/v0.4.0.md).

### Upgrading from v0.3.0

**A parameter with a default is an option, given by name**
([SPEC "Functions"](SPEC.md#functions), [design/options.md](docs/design/options.md)).
The required parameters come first, by position, and the options after
them by name, in any order; no parameter is exempt, the first included.
`tools/migrate-options.py PATH`, run with a `rig` that has the rule,
names each option a call gives by position, as the compiler's own error
says to ([docs/MIGRATING-0.3.md](docs/MIGRATING-0.3.md), "Options by
name"); the named form compiles under 0.3.0 too. These are rejected now,
each with its fix in the message:

- an option given by position, `connect("db", 5432, 5)`: "`timeout` has
  a default, so it is an option, given by name: `timeout: 5`; to pass it
  by position, remove its default". std's are `text.parse_int(s, base:
  16)`, `text.format_int(n, base: 16, upper: true)`, `bigint.parse(s,
  base: 10)`, `text.CharBreak.new(tailored: true)`,
  `terminal.Terminal.new(cols, rows, scrollback: n)`, and the clock of
  `datetime.DateTime.new(y, m, d, hour: 8)`;
- a closure written last now fills the parameter that takes a function
  where its position would give an option, so `repeat(|i| ...)` fills
  `f` of `repeat(times: Int = 1, f: ?sub(Int))`;
- a default on `_`: "`_` cannot have a default: an option is given by
  name, and `_` has none";
- a required parameter after an option, unless it takes a function: "`c`
  has no default but follows the option `b`, so it could only be given
  by name: move it before `b`, or give it a default";
- a function with options taken as a value: "`area` has options, given
  by name, so it is not a value: write a closure that calls it". A
  method with options called in a generic body, whose calls go by
  position, is refused the same way, and so is a default on a method
  that meets an API's: "`Square.area` meets `area` of `Shape`, so `scale`
  has no default: a call through the API gives each argument by
  position".

Whether an argument is written by name never changes code generation:
the inliner counts a keyword argument as its value, not its label, which
moves 41 inlining decisions in Trig.

`datetime.Time.new(hour, minute, second, ns = 0)` takes its second, so
`Time.new(8, 30)` is `Time.new(8, 30, 0)` and `Time.new(8, 7, 3, ns:
500)` says nanoseconds (the script writes both), and a `DateTime`'s
`add` names its duration `duration`, `dt.add(duration: span)` or
`dt.add(hours: 2)`. The checks std.datetime made of its own calls'
positions (`dt.add(1, 2)`, `with(2024)`, `d.add(1)`, `round(5)`) are
the rule's now, with its message; `round` and `floor` still take one
unit and an increment it allows.

Trig gives 67 options by position, on 49 lines, and loco 24, on 22;
`trig.patch` and `loco.patch` in
`docs/history/records/2026-11/named-options-rule/` name them.

**A length of time is a `time.Duration`, and a reading of the
monotonic clock a `time.Monotonic`** ([design/datetime.md](docs/design/datetime.md), phase 1). What a
clock gives back, `t.elapsed()`, `t.since(u)` and `time.since_start()`,
is a `Duration`, its whole seconds and nanoseconds, which prints as
`1ms 234us`, where 0.3.0 gave an `Int` of nanoseconds; `d.ns()` gives
them as an `I128`, `Int(d.ns())` where an `Int` is wanted. `tools/migrate-datetime.py
PATH` rewrites a program so that it means what it meant and prints what
it printed ([docs/MIGRATING-0.3.md](docs/MIGRATING-0.3.md), "`time.Duration`
and `time.Monotonic`"); on a 0.3.0 program run
`tools/migrate-durations.py` first. These are rejected now, each with
its fix in the message:

- `time.now()`: "for timing, `time.monotonic()` reads the monotonic
  clock, and `start.elapsed()` gives a `time.Duration`; for the date and
  time, `datetime.now()` reads the wall clock";
- `time.unix_ns()`, the wall clock, which is std.datetime's: "the wall
  clock is std.datetime's: `datetime.now()` reads it, and
  `datetime.now().unix().ns()` gives its nanoseconds since 1970".
  `tools/migrate-datetime.py PATH` rewrites each to
  `datetime.now().unix().ns()` and adds `use std.datetime`;
- `time.Instant`, for `time.Monotonic` (`Monotonic.at(d)!` and
  `m.add(d)!`, which fail with `time.TimeError.range` past 146 years or
  below zero, and `m.since(u)` and `m.elapsed()`, each giving a
  `Duration`), and a reading's `add` or `at` without `!`;
- the constants `time.NS`, `US`, `MS`, `SECOND`, and `MINUTE`, for
  `time.duration(ms: 1)`, or a unit where a duration is taken;
- a reading used as an `Int`: `t.elapsed() < 5 * time.MS` is
  `t.elapsed() < time.duration(ms: 5)`, `print(t.elapsed())` that
  meant nanoseconds is `print(t.elapsed().ns())`, and one kept in an
  `Int` is `Int(t.elapsed().ns())`;
- a `Float` known only as the program runs given to a wait, which 0.3.0
  converted and which panicked when it was not finite: "a wait takes no
  `Float` known only as the program runs, which may not be finite: make
  the duration first, `time.duration(x)!`";
- `days:` or `weeks:` where a duration is taken, since a day is not
  always 24 hours: "write `hours: 24`, exactly 24 hours a day";
- a negative constant given to `time.sleep`, `time.within`,
  `time.after`, or `per:`, which 0.3.0 waited as zero:
  `time.sleep(ns: -1)` is "a wait of `-1` is negative";
- a parameter named `ns`, `us`, `ms`, `seconds`, `minutes`, or `hours`
  in a function that takes a `Duration`;
- `time.Duration.round` or `floor` taken as a value;
- a number given to `time.sleep` or `time.within` through a function
  value, `s = time.sleep` then `s(1)!`, which slept a nanosecond: a
  function value takes a `Duration`, `s(time.duration(ns: 1))!`.

Trig times its checker's bench with `time.now()` on two lines of
`tools/checker/bench.rig`, which the patch in
`docs/history/records/2026-11/datetime-phase1/trig.patch` rewrites, and
reads the wall clock with `time.unix_ns()` in `tools/trig/main.rig`,
which `docs/history/records/2026-11/datetime-phase3/trig.patch`
rewrites, and `docs/history/records/2026-11/datetime-tov/trig.patch`
reads as an `Int`; loco uses none of these. `tools/migrate-tov.py PATH`,
run with this `rig`, rewrites a program's calls for the rule below
("Total or visible").

**`loop` is a keyword, and the one loop that gives a value**:
`loop` repeats its block until a `break` leaves it, and
`r = loop` ... `break v` gives `v`. `tools/migrate-loops.py PATH`
rewrites `while true` and `while (true)` to `loop`, and flags each of
the others below, and each name `loop`,
with a suggested rewrite (it changes no other code). These are rejected
now, each with the Rig spelling in the message:

- `while true` or `while (true)`: "write `loop`: `while` takes a
  condition that can end it". Only the literal `true`; `while cond` is
  unchanged;
- an `else` on any loop: "a loop has no `else`; to act when nothing
  matched, test first, as in `if not xs.any(f)` or `xs.find(f) ?? d`";
- a `for` or `while` used as a value, and `break v` in one: "a `for` or
  `while` loop gives no value; use `loop` with `break v`, a chain such
  as `xs.find(f) ?? d`, or `return` from a function";
- `loop` as a name, and `file.FileError.loop`, which is
  `file.FileError.link_loop`. A keyword written as a name says so:
  "`loop` is a keyword; choose another name".

Trig has no loop `else`, no loop used as a value, and no `break v`; its
`while true` lines are what the script rewrites. loco has one `while
true`. A labeled `loop` may be a binding's or `return`'s value,
`r = $found: loop`, left from an inner `for` by `break $found v`: the
search that a `for` ... `else` wrote.
`List.index_of(x)` gives the index of the first element equal to `x`,
or `none`, as `slices.index_of` does. A block after `??`, a list
comprehension, `x => ...`, `lambda`, `if let`, `o or 0` for an
optional, `range(3)`, and `enumerate(xs)` are rejected with the Rig
spelling, where each got a parse error or an unbound name.

**A `Signal` is a cell, kept only behind a shared handle** (accepted
by 0.3.0). A `Signal[T]` by value is rejected wherever a channel or an
actor by value is: as a parameter or a result (`sub show(s:
Signal[Int])`), a local's type (`s: Signal[Int]? = none`), an element
(`List[Signal[Int]]()`), a type argument (`Wrap[Signal[Int]]`), or
inside an object kept by value (`sub show(u: Ui)` where `Ui` has a
`Signal[Int]` field). The message is the one a channel gets: "a value
of `Signal[Int]` holds a Cell, so it lives only behind a shared handle:
write `*Signal[Int]`". No `Signal` could be made by value, so no such
program ever held one; the fix is the handle, `*Signal[Int]`, or a view
of the Signal, `?Signal[Int]` or `!Signal[Int]`. Trig, loco, std,
examples, and bench hold no `Signal` by value; no migration is needed.

**An actor is reached only through its handle** (accepted by 0.3.0).
A view of an actor's value, `?Actor[T]` or `!Actor[T]`, is rejected
wherever a type is written: a parameter (`sub poke(a: !Actor[C])`), a
result, a local's type (`w: !Actor[C] = !a`), a field, an element, a
type argument (`List[?Actor[C]]()`), or a function type. So is a field
of the value itself, `a: Actor[C]`, and a view of the value as an API
object (`look(?a)` where `look` takes a `?{G}`, even when the actor's
object provides `G`). Such a view had no methods: `!w.add(1)` and `w.get()`
were rejected with "no method `add` on type `Actor`". The message is
"an actor is reached only through its handle, so a view of one views
the handle: write `?*Actor[C]`" (or `!*Actor[C]`); a value of
`Actor[C]` elsewhere now gets "an actor is reached only through its
handle: write `*Actor[C]`" in place of the Cell's message. The fix is
the handle's view, `?*Actor[C]` or `!*Actor[C]`, or the handle,
`*Actor[C]`; `?a`, `!a`, `!a.add(x)`, and `a.get()` are unchanged.
Trig, loco, std, examples, and bench hold no view of an actor's value;
no migration is needed.

**`add` gives an actor no API** (accepted by 0.3.0). `add Actor[T]:
G` was accepted and could never take effect, since no value of
`Actor[T]` reaches a `?{G}`, `!{G}`, `*{G}`, or `~{G}`; it is rejected
at the `add`, and so are `add Actor[C]: G` for one object `C`, an
addition through an alias (`type A = Actor[C]`, then `add A: G`), and
`add *Actor[T]: G` or `add ~Actor[T]: G`, whose message named `add
Actor[T]: G` as the fix. The message is "an actor is reached only
through its handle, whose methods are messages, so `add` gives
`Actor[T]` no API". The fix is to delete the addition, or to give the
API to the actor's object, `obj C: G` (or `add C: G` in the API's
module when `C` is another module's), for values of `C`. `add Chan[T]: G` and `add Signal[T]: G`
are unchanged: a read view of a channel or a Signal views its value,
which an addition makes an API object. Trig, loco, std, examples, and
bench write no addition to an actor; no migration is needed.

**`swap` exchanges no Cell, and `!s` of a `*{A}` lends only the
handle** (both accepted by 0.3.0). `swap(!a, !b)` of two `Cell`s, a
`Cell` reached through a `!Cell[T]`, a `*Cell[T]` that may not be
written, a field, a branch, or a `=!` binding, or a `Cell` with itself,
is rejected: "`swap` moves values whole, and a `Cell[Int]` changes only
by its marked calls, which every handle shares: exchange its value with
the Cell's own `old = (!c).swap(v)`". It read and wrote the Cell as
plain memory, so a change another task made between was lost. Handles
themselves still swap (`swap(!x, !y)` of two `*Cell[Int]` locals). And
`!s` of a `*{A}` where a `!{A}` goes, which `rig check` accepted and Zig
rejected, is a type mismatch: a `*{A}` only reads, as any handle. Trig,
loco's sources, std, examples, and bench swap no Cell and lend no
`*{A}` so; no migration is needed.

**`extend_from_bytes` and `$embed` records read only `exact` objects**
(a change to main since 0.3.0, which had neither): an object made from
bytes, a literal's, a `?String`'s, or an embedded file's, is declared
`obj Name exact`, which holds its fields in
declaration order with no padding, so its bytes are the record's. Any
other object is rejected with the fix: "`Span` is not `exact`, so Zig
may lay out its fields in an order of its own: add `exact` to `obj
Span`". `tools/migrate-exact.py PATH` adds the word where `rig check`
asks for it.

**A duration's bare number is seconds now, where 0.3.0 read
nanoseconds:** `time.sleep(5)` sleeps five seconds, and 0.3.0's
`time.sleep(5)` is `time.sleep(ns: 5)`. `tools/migrate-durations.py
PATH` rewrites a 0.3.0 program's durations so that each means what it
meant; run it once ([docs/MIGRATING-0.3.md](docs/MIGRATING-0.3.md),
"From 0.3.0 to 0.4.0"). It changes the meaning of every `time.sleep`,
`time.after`, `time.within`, `time.Instant.at`, and Instant `add` given
a bare number, and of `per:` of `task.supervise` and
`*Actor.supervised`. 0.4.0 rejects these, which 0.3.0 accepted:

- a bare duration that names one of std.time's constants, which count
  nanoseconds: `time.sleep(5 * time.MS)`, `time.sleep(time.SECOND)`,
  `time.within(2 * time.SECOND, f)`, `late: time.after(time.MS)`,
  `t.add(3 * time.SECOND)`, rejected for `ms: 5`, `1`, `2`, `ms: 1`,
  and `3`; and `per: time.MINUTE`, for `per: 60`;
- a duration more nanoseconds than an `Int` holds, as a constant:
  `time.sleep(10_000_000_000)` (ten billion seconds);
- a name of a several-result binding, `if f() as a, b`, that reuses a
  visible local's name: "optional binding `a` shadows the local `a`",
  as `if g() as a` already said. It holds in an `if`, an `else if`, a
  `while`, and a ternary (`x = a + b if pair() as a, b else a` gave
  `a` two meanings). Rename the binding.

**Seven ownership holes are closed**, each rejecting programs 0.3.0
accepted:

- a receive or send arm of `task.select` through a read view of a
  channel's handle, `got: !ch.on_recv()` or `put: !ch.on_send(3)` of a
  `ch: ?*Chan[Int]` (and the older `(!ch).on_recv(f)`), which received
  or sent through a view that promised nothing changes, is rejected, as
  `!ch.recv()` there was: "cannot lend to write through a read view
  `?*Chan[Int]`; take a write view, or share a handle of your own with
  `+h`". So is one through a field of a `?W`, an element of a
  `?List[*Chan[T]]` or of a `[]*Chan[T]`, a read binding, or a `|?h|`
  capture. Pass a handle of your own, `+ch`. Neither Trig nor std has a
  select arm;
- a `[]T` is a read view of its elements, so a handle in one changes
  nothing through it, as through a `?List[T]`: `!s[0].set(5)` on a
  `[]*Cell[Int]`, `!s[0].c.set(5)` on a `[]*Node`, a `Signal`'s `set`,
  an actor's `!@` method `!s[0].add(1)` on a `[]*Actor[Box]`,
  `(!s[0]).recv()`, and a select arm, each also through `s = ?xs[..]`
  of a `?List`, which laundered the read view away, are rejected:
  "cannot lend to write through a slice; a `[]T` is read-only", or,
  for a Cell behind a handle the element holds, "cannot lend to write
  through a read view `[]*Node`". Take a write slice, `![]*Cell[Int]`,
  or a handle of your own. Trig, std, examples, and bench have no
  slice of handles;
- a channel or an actor made in a generic body, `*Chan[T](n)`, or
  `*Actor(Box(v: v))` and `*Actor.supervised(...)` of a value holding a
  `T`, is checked when it is made, whether or not the body puts a `T`
  in it, as a `T` stored in a Cell is. At an instance whose `T` may
  hold a view (`mk[?String]()`) it is rejected: "`mk[?String]` cannot
  use `T = ?String`: the generic body makes a channel of `T`, which
  carries no loan". A generic checked by its bounds, a `pub` one or one
  with bounds (`[T: Sends]`), that makes such a channel or actor is
  rejected where it is declared, even with no instance: "`pub fun
  mk[T]` keeps a `T` where no loan is tracked: write `[T: Owned]`".
  Add `Owned` to its bounds. Such a channel held a view of text that could be
  freed while the channel held it (a use of freed memory under
  `RIG_SANITIZE=1`), which a send arm, `put: !ch.on_send(?s)`, put in
  unchecked; a send arm's value is now checked as `send`'s is, "cannot
  store a view of `s` in a `Chan`". Use an owning type, `String`. Trig
  makes channels and actors only of concrete types that hold no view;

- a write view of a read view, `x` of `for x in !vv` over a
  `List[?T]`, reaches its value only to read it: `for n in !x.ns`,
  which built and wrote through the view, is rejected, "cannot
  write-iterate through a read view", as are the writes and lends
  through `x` that Zig rejected. Write through the values' owners;
- a box of a read view, `^?T`, reaches its value only to read it, as
  the view does: a consuming method through it (`(^<b).eat()` or
  `<x.eat()` of an `x = ^?b`, which freed the value `b` viewed), a
  write method, a write lend (`!x.v.push(1)`), an assignment (`x.n =
  2`), and a `match !x` are rejected: "method `eat` consumes `self`;
  cannot consume through a view", "cannot lend to write through a read
  view". Take a write view, or own the value;
- a `defer` body that moves an outer binding and assigns it again,
  `defer head = ^Node(v: 1, next: <head)`, is rejected, as one that
  only moves it was: "a `defer` body cannot move or drop `head`". Write
  the deferred code in a block that owns what it moves;
- a one-line `defer` that binds several results to new names, `defer
  _, z = two()`, is rejected, as `defer z = one()` was ("a deferred
  statement runs at scope exit and cannot declare `z`"), where `rig
  check` crashed.

**Programs `rig check` accepted and Zig then rejected** are rejected
now, each with a Rig diagnostic; but for a builtin alone as a statement,
none of these ever built:

- `&` on a constructor typed by where it goes, `v: List[Int] =
  List()&`, `m: Map[K, V] = Map()&`, `p: P[Int] = P(x: 1)&`, `e: E =
  .v(x: 1)&`: "a task runs a call of a function or a method", as
  `List[Int]()&` already said. Drop the `&`.
- `defer defer s`, `errdefer defer s`: "a deferred statement cannot
  itself be a `defer` or an `errdefer`". Write one.
- a builtin alone as a statement, `$plain(T)` (which Zig rejected) or
  `$size(T)` (which built and did nothing): "this expression does
  nothing as a statement". Remove it, or use its value. Neither Trig
  nor loco has one.
- a box where a type parameter bounded by `Iter` goes, `show(!w)` of a
  `w: ^Words`: name the iterator's type, `show[Words](!w)`.
- a closure literal with an untyped parameter where a generic
  parameter that is no function goes, `app(|x| x)` for `xs: ?List[T]`:
  "closure parameter `x` needs a type", or "cannot infer `T`", where
  `rig build` reported an internal error.

**A write call whose `Bool` value is used is judged with self's type
arguments applied:** `!flags.remove(0)` on a `List[Bool]`, or `!b.take()`
on a `Box[Bool]` whose `take` returns `T`, is a `Bool`, so where its
value is used (`if !flags.remove(0)`, `x = !b.take()`) it is rejected
now, as `if !seen.add(k)` is: "`!` lends `flags` to write and never
negates: write `(!flags).remove(0)` for what `remove` returns, or `not
(!flags).remove(0)` for its opposite". 0.3.0 judged the result the
method declares, `T`, and accepted the short form, which a reader of
C, Rust, or Go takes for `not`. Inside a generic body, where `T` is a
parameter, the short form stays. Write the long form, or `not` before
it where the negation was meant. Trig has no such site.

**A fallible `sub` returns no value**: `return say(1)!`, `return ok()`,
and `return f() catch ...` in a `sub` marked `!`, whose value is
nothing, are rejected, as in a `sub` that cannot fail: "a `sub`
returns no value, and fails only by returning an error: write
`say(1)!` on its own line, then `return`". `return E.bad` and
`return e` stay. Neither Trig nor the repository has such a `return`.

**A generic body that discards several results holding a `T`**
(`task.all(<a, <b)` as a statement, a call of `-> (T, T)` alone) makes
`T` plain data, as discarding one `T` does: an instance whose `T` owns,
`both[String](...)`, is rejected with "the generic body discards a
value that holds a `T`", where it leaked. Bind the results and drop
them, or give the body plain data.

**A float type's limits named through an alias are constants of it**
([SPEC "Primitive types"](SPEC.md#primitive-types)): `R.max * 2.0` for `type R = F32`, an
alias of an alias, or another module's `lib.R.max`, is rejected when it
overflows, as `F32.max * 2.0` was: "this constant expression overflows
`F32`". 0.3.0 accepted it and the program computed an infinity. So is
a constant duration from one, `time.duration(D.max)` or `ns: D.inf()`
for `type D = Float`: "`D.max` seconds is beyond a `Duration`'s range,
about 292 billion years either way", "a duration is a finite number,
and `D.inf()` is not". Write a constant that fits. Neither Trig nor loco has an alias of a float type.

**`http.Response`'s `type` is an `http.Type`:** `.text`, `.html`,
`.json`, `.css`, `.js`, `.csv`, `.xml`, `.svg`, `.png`, `.jpeg`,
`.gif`, `.webp`, `.pdf`, `.wasm`, `.bytes`, or `.other(text)` for any
other content type, written as given. A response built with text,
`http.Response(status: 200, type: "image/png", body: b)`, is rejected,
with "type mismatch: expected `http.Type`, got `Static`"; write `type: .png`, or
`type: .other("image/x-icon")` for a type not named, and `.other("")`
for none. `text`, `json`, `html`, `status`, and `not_found` are
unchanged. Trig and loco have no such site.

**`http.serve` frames a request's body as RFC 9112 says, and answers
a head it refuses 400:** a request whose body a proxy in front could
frame otherwise is refused, where 0.3.0 read it. These are answered
400, `bad request`, and the connection closes:

- a `Transfer-Encoding` whose last coding is not `chunked`
  (`gzip`, `chunked, gzip`, `none`): 0.3.0 read no body, and on a GET
  took the body's bytes for the next request;
- a `Content-Length` that is not digits alone (`+3`, `1_0`, `-0`),
  which 0.3.0 read as a number;
- a CR, LF, or NUL that ends no line in the head, as
  `X: a\nTransfer-Encoding: chunked`, which 0.3.0 kept in the header's
  value, and a head ending in a bare `\n\n`;
- a header line with no colon, or whose name is no token, as one with
  a space or a tab before its colon (`Content-Length : 5`, RFC 9112
  §5.1): 0.3.0 passed the line by, read no body, and took the body's
  bytes for the next request, where a proxy that drops the space reads
  a length;
- every other head that does not parse, which 0.3.0 closed with no
  answer.

A request's body is read by the headers that frame it, whatever its
method (RFC 9112 §6.3): a GET, HEAD, DELETE, OPTIONS, TRACE, or CONNECT
with a `Content-Length` or chunked on a connection kept alive ended the
whole server, by a failed assertion, and so did a chunk size of
2^64 - 1, by an overflow. The server reads chunks itself now, as strictly
as it reads a head: a chunk's size is 1 to 16 hex digits, then nothing
or `;` and its extensions; every line ends in CRLF; a chunk's data is
followed by CRLF; and a trailer is a header line, up to the empty line
that ends the body. Every other form is answered 400, where Zig's
reader took a bare LF, no digits at all, letters past `f`, and a space
before or after the size, and ended the trailers at a first line of two
or three bytes, reading the rest as the next request. Extensions count
against the body's limit as data does. A body that ends before its
`Content-Length` says, the client having closed, is not whole and gets
no answer: it was handed to the handler as complete. An HTTP/1.0
request that is chunked closes after its answer, and an `Expect` on
one is passed by.

A request with neither a `Content-Length` nor chunked has no body,
whatever its method: 0.3.0 panicked, ending the whole server, on a
POST, PUT, PATCH, or QUERY with neither on a connection kept alive. A
request with both is read as chunked and its connection closed after
the answer, where 0.3.0 kept it open and read what followed as the
next request. A handler's status below 200 is answered 500: 0.3.0
panicked on 100 or less, and sent 101 to 199 as an interim answer
followed by a body. A 204 or a 304 is sent as its status line alone:
0.3.0 sent a length and the handler's body after it, which a client,
reading no body after either, took for the start of the next answer.
A `.other` type holding a NUL is answered 500, as
one holding a CR or LF is. Up to two empty lines before a request
line, which some clients send after a body, are skipped (RFC 9112
§2.2), where 0.3.0 closed the connection, and a coding is named in any
case (`Chunked`). Trig and loco serve no HTTP; no migration is needed.

**`http.serve` refuses a request that does not name its host once,
and CONNECT, and reads `Connection` as a list:** these were served,
and are refused now, each closing its connection:

- an HTTP/1.1 request with no `Host` line, and a request of either
  version with more than one, is answered 400, `bad request` (RFC 9112
  §3.2). An HTTP/1.0 request needs none. A client written by hand
  sends `Host: x` after its request line;
- `CONNECT` is answered 405, `method not allowed`, before the handler
  runs: a handler that answered every request gave it a 200, which a
  client and a proxy in front take for a tunnel (RFC 9110 §9.3.6);
- a body that is not whole 5 minutes after its head
  (`RIG_HTTP_BODY_MS`) gets no answer: a client that sent a byte of it
  within every idle time held its connection, and the body read so
  far, for as long as it liked.

`Connection` is a list of options, each named in any case, on every
line of it (RFC 9110 §7.6.1): an HTTP/1.1 request with
`Connection: close, TE` or `keep-alive, close`, or with `close` on a
line before another, closes after its answer, where only a value of
`close` alone, on the last line, did. An HTTP/1.0 connection stays
open only when an option is `keep-alive` and none is `close` (RFC 9112
§9.3), where any value but `close` kept it, `Upgrade` among them, and
its answer says `connection: keep-alive`, without which a 1.0 client
reads to a close that comes only after the idle time. Accepting goes
on after a network error pending on one connection (`ENETDOWN`,
`EPROTO`, `ENOPROTOOPT`, `EHOSTDOWN`, `ENONET`, `EHOSTUNREACH`,
`EOPNOTSUPP`, `ENETUNREACH`), which Linux hands back from `accept`,
as after a connection its client gave up: one ended `serve`, and
`listener.accept()` failed with it. No migration script: Trig and loco
serve no HTTP.

**Four more forms 0.3.0 accepted are rejected,** each described under
"Compiler" below, with its fix in the message:

- a `for` over a chain whose binding hides a local, `x = 1` then `for x
  in xs.filter(f)`: "`for` binding `x` shadows the local `x`; use a
  different name". Rename the loop's binding;
- `for x in !out` where `out` holds a read view (`out = ?a`, a call
  that returns one, a `?List` field or element): "cannot write-iterate
  through a read view (`?T`)". 0.3.0 wrote through the read view, so a
  String another view still read could be dropped and then read. Write
  through the owner, `for x in !a`;
- a name of `as a, b` that is a module-level declaration's, `K = 3`
  then `if pair() as K, b`: "optional binding `K` has the same name as
  the module-level declaration `K`". Rename the binding;
- an object holding a generic of another module whose fields name the
  generic's parameter as an optional, `w: w.W[Node]` in `Node` where
  `W[T]` has `kids: List[T?]`, even one never made: "`Node?` in `w` is
  laid out from `Node`'s layout, which needs `w` first". Hold an
  optional view, `(?Node)?`, or a box, `^Node?`, as the message says.

No script rewrites these; Trig and loco have none.

### Removed

- **`--release=fast`**, Zig's fast mode, from `rig run`, `rig build`,
  `rig test`, and `rig batch build`. Every build keeps Rig's checks
  (overflow, conversions, shifts, bounds, vector lanes), so "accept
  means correct" holds in every mode. The flag is a usage error that
  names the opt-outs: "`--release=fast` is gone: every build keeps
  Rig's checks; write `+%`, `-%` or `*%` for wrapping arithmetic, or
  `raw` for Zig builtins". To migrate, drop the flag (`--release` is
  Zig's safe mode, and `--release=safe` stays its synonym), and write
  `+%`, `-%`, `*%`, or a `raw` block where unchecked code is meant. No
  program is rejected. The benchmarks build Rig with `--release`
  alone; their `rig-fast` variants are gone, and tables measured with
  them say so.

### Added

- **`!v.fit()` on a List** ([SPEC "List"](SPEC.md#list)): the buffer
  cut to the elements the List holds, freed when it holds none, and for
  a List with inline room moved back into the List when they fit there.
  A large buffer is cut where it lies with no copy (below); a small one
  is copied into the smallest block that holds it. A List built in a
  scratch buffer can so be kept at its length without a clone.
- **`task.poll(name: arm, ...)`, a select that never waits**
  ([SPEC "Channels"](SPEC.md#channels), [std.task](docs/STD.md#stdtask)).
  It takes the named select's receive, send, and task-end arms, commits
  whichever can complete now, and gives the select's value as an
  optional, `none` when no arm can: `if task.poll(got: !ch.on_recv()) as
  r`, then `match r` with arms `.got(v?)` and `.got(none)`. A `match`
  on the poll itself is rejected with a message that names `none` and
  says to take the value out first; matching `none =>` beside the arms
  waits on `match` taking an optional subject. It parks no task, so it is no waiting point and cannot fail:
  a canceled task's poll takes what is ready, and the task stops at its
  next waiting point. A deadline arm, which could never complete in a
  poll, is rejected. The arms are checked as a select's; a send arm
  that does not complete drops its value. It lowers to `rig.pollValue`,
  which tries the arms under their channels' locks from a place that
  turns, as a select does before it would park, and gives an optional
  of the select's union. A loop takes each result that is ready and
  does other work between them, as Trig's file loader interns names
  between results.
- **`!t.grow(k)` pushes `k` slots of a Table at once**
  ([SPEC "Table"](SPEC.md#table), [STD "Table and Slot"](docs/STD.md#table-and-slot)),
  each holding what it reads as, `T()` unless written by slot, and gives
  nothing. It panics as `push` does when `len + k` would pass `n`
  ("a table of 4 slots is full"), and on a negative `k`; `k = 0` does
  nothing. On Linux a reserved table then faults in the grown slots'
  pages for writing with one `MADV_POPULATE_WRITE` (Linux 5.14; ignored
  where refused), so a slot read before it is written finds a page of its
  own rather than the shared zero page, whose first write copies it and
  flushes every other core's TLB of it. Trig grows its link indexes this
  way when it makes a checker.
- **`cost:` on `par.map`, `par.each`, `par.workers`, and `par.push`**
  ([SPEC "Each element on several tasks"](SPEC.md#each-element-on-several-tasks),
  [std.par](docs/STD.md#stdpar)). It gives each element's cost, an
  `Int`: a closure, `cost: |f| f.text.len`, or a function's name, which
  the calling task calls on each element before the tasks start (on
  each run's index for `par.push`), or the costs themselves, `cost:
  ?weights`, one for each element, computed once for several calls. A
  negative cost counts as 0, and listed costs of another length panic
  ("par.map's `cost:` gives 2 costs for 3 elements: give one for each
  element"). With it, the runtime sorts the elements costliest first
  and hands out claims of each task's share of the cost left, about the
  cost left over four times the tasks, so the giants go out one at a
  time and cheap elements together at the end; a claim is one atomic
  add. Results stay in the order of the elements, and each element is
  still written by one task. Without `cost:`, every call runs as
  before. A closure that gives anything but an `Int`, or a list of
  anything else, is rejected: "`cost:` gives an `Int` for each element;
  this closure gives a `Float`". Six giants among 2,000 small items take
  27% less time with it, 50.2 ms against 69.0 ms on the Mac
  ([bench/par](bench/par/README.md)).
- **`RIG_UNIT_LAUNCHER` runs each unit's compile under a command.** Set
  to a command, split on spaces, it goes before each unit's `zig
  build-obj` in a split build (`--units=N`, N above 1), so `cpuq run --`
  runs `cpuq run -- zig build-obj ...`, and a pool that gives each
  process one CPU gives one to each unit. The link, and a build of one
  unit, run Zig directly; unset or empty, a build runs as before
  ([INTERNALS "Split builds"](docs/internals/INTERNALS.md#split-builds)).
- **Groups, spreads, object update, and the `name:` shorthand**
  ([SPEC "Functions"](SPEC.md#functions), [design/options.md](docs/design/options.md),
  sections 2 to 4). `..net: Net` among a function's parameters makes an
  object's fields its name-only options, which the body reads as
  `net.timeout`; a field without a default is a required argument, given
  by name. `..v` among a call's arguments gives a stored value's fields to
  the group of exactly its type, a field named beside it winning in any
  order, and `Point(x: 3, ..p)` is a copy of `p` with `x` set. `name:`
  before `,` or `)` on its line is `name: name`, for a local or a
  parameter. A call lowers to the code written by hand: a spread is field
  reads as arguments, defaults filled at the call. A group's fields, and
  an updated object's, may own and view: a spread gives each field as its
  keyword written out would, `..<v` moving the fields that move, `..+v`
  cloning them, and a bare `..v` giving only fields that copy; the body
  reads a group as an object parameter, and `from net` and `keeps net`
  name those of its fields that could hold the view. A type with a `drop`
  body or a `unique` type is neither updated nor a group's type. A function with a group is not a value; a unit's
  keyword never fills a group's field, nor does a closure written last;
  and a spread's operand is a name or a field path, read where it is
  written, one per group.
  std.datetime's `add` takes its calendar amounts as the group `period`,
  a `Period`, and `with` its fields as `date`, a `DateFields`, and
  `clock`, a `ClockFields`, with the parameters they had, so a program can
  keep a period and apply it, `start.add(..monthly)!`. No released program
  changes.
- **`std.datetime`'s `ZonedDateTime`** ([design/datetime.md](docs/design/datetime.md) §6.3 to §6.8, §8.1 to §8.3, phase 5): an instant in a time zone, plain data of 24 bytes, which prints in RFC 9557, `2026-11-17T08:07:03.512094-07:00[America/Denver]`. `i.in_zone(tz)` shows an instant in a zone; `dt.in_zone(tz, resolve:)!` places a date and time, a skipped or repeated time chosen by the new enum `Resolve` (`.compatible`, `.earlier`, `.later`, `.reject`, failing with the new `DateTimeError.skipped_or_repeated`); `d.in_zone(tz)!` is a date's first instant. The readers, `offset()` and `offset_text()`; `add` with the calendar amounts as the group `period` on the clock and a duration on the timeline, keeping the instant when the calendar amounts come to zero; `with`, taking the groups `date` and `clock`, which keeps a repeated time's own offset; `start_of_day()!`; `round` and `floor`, to `days: 1` by the starts of days; `since`; the counts on the earlier value's calendar, also across two zones; `==`, `<` and `Hash` by the instant alone; `ZonedDateTime.parse(s, default_zone:, resolve:, conflict:)!`, where the new enum `Conflict` says what to do with an offset that no longer fits the zone (`.reject`, failing with the new `DateTimeError.offset_conflict`, `.keep_instant`, `.keep_clock`); and `datetime.today(tz)`. Each `add`, `round`, `floor`, and `start_of_day` returns `!`, and nothing panics. The Jiff oracle compares every zoned case, `with` about each transition of every zone among them: 2,187,579 answers the same as Jiff's, none different.
- **`std.datetime`'s `format` and `try_format`** ([design/datetime.md](docs/design/datetime.md) §8.4, phase 6): `x.format("%A, %B %-d, %Y")` on a `Date`, `Time`, `DateTime`, or `ZonedDateTime` writes the value by a small strftime with Jiff's meanings, `%Y %m %d %e %A %a %B %b %j %F %u %G %V %H %M %S %I %p %T %R %f %.f %z %:z %Z %s %%`, the flag `-`, and a precision, `%.3f`. Its string, a literal or a module constant bound to one, is checked against the type where it is called: a directive the type lacks (`%H` on a `Date`), one not in v1 (`%y`, `%c`), another flag, or a width is a compile error naming the directive and the type, a string made as the program runs is refused with `try_format` as the fix, and a call that passes gives a plain `String`. `x.try_format(s)!` takes a string made as the program runs and fails with `DateTimeError.invalid` exactly where `format` would not compile. `%Z` is the zone's abbreviation from the zone data, in capitals, a fixed zone's short offset, or `UTC`. A test runs every directive on every type both ways, and the Jiff oracle compares 158,079 format cases and every zone's abbreviation about each transition: 2,345,658 answers the same as Jiff's, none different. A new journey, [Dates and times that mean what they say](docs/learn/12-dates.md), teaches `std.datetime`.
- **`std.datetime`'s `TimeZone`** ([design/datetime.md](docs/design/datetime.md) §7.4 to §7.7, phase 4): a named zone of the zone data compiled into the program, IANA `2026f` as Jiff 1.0.0 bundles it, never read from the system, or a fixed offset in whole minutes; plain data of four bytes. `TimeZone.named(name)!` finds a name in any ASCII case, failing with the new `DateTimeError.unknown_zone`, and a string literal is checked as Rig compiles and takes no `!`, a name that is no zone being a compile error that offers the nearest, "the zone data has no zone named `America/Denvr`; did you mean `"America/Denver"`?"; `TimeZone.fixed(hours:, minutes:)!` within ±25:59, of one sign, checked as Rig compiles with constants; `utc()`; `TimeZone.parse(s)!` of a name or `+05:30`, `+0530`, `+05`, `Z`; `name()`, which `print` writes; `offset_at(i)`, a `Duration` with a historic offset's seconds; `==` and `Hash` by primary identifier, so `Asia/Calcutta` equals `Asia/Kolkata`, and `utc()`, `fixed(hours: 0)`, and `named("UTC")` are one value; `datetime.zone_names()` and `datetime.tzdb_version()`; and `datetime.local()!`, the system's zone from `TZ` (a name, a path, or a rule with no daylight saving), the link `/etc/localtime`, or `/etc/timezone`, failing with the new `DateTimeError.no_system_zone`. A program that uses a named zone carries about 100 KB of tables; one that uses only dates carries none. The Jiff oracle compares every zone's offset an hour either side of each transition, 174,086 answers the same and none different.
- **`file.read_link(path)`** of std.file gives what a symbolic link holds, as written in it and unresolved, where `realpath` follows every link: `none` when nothing is there, and `FileError.invalid` for a path that is not a link.
- **A maker called with constants is checked as Rig compiles** ([SPEC §13](SPEC.md#13-errors)): a call of `Date.new`, `Time.new`, `DateTime.new`, `Instant.from_unix_s`, `from_unix_ms`, or `from_unix_us` of `std.datetime`, or `Duration.from_parts` of `std.time`, whose every argument is an integer Rig computes as it checks the program (a literal, a constant, a compile-time function's value, a type's limit, a binding of the same function that never changes and holds one, and operators and ternaries over these) cannot fail, so it gives the plain `Date`, `Time`, or `DateTime` and takes no `!`: `datetime.Date.new(2026, 1, 31)`. A constant the maker refuses is a compile error naming why and the fix, a task of the call too, "`datetime.Date.new(2023, 2, 29)` always fails, its arguments being constants: February 2023 has 28 days; write a day from 1 to 28"; `!` or `catch` on a call that cannot fail is rejected, as on any such call; with any argument known only as the program runs, the call is fallible as declared, and the error that asks for its `!` names that argument. The check is std's, held a second time in the compiler, and a test runs each value either side of every boundary through both. `std.datetime` came after 0.3.0, so no released program changes; `tools/migrate-constant-makers.py PATH` drops the `!` from a program's calls whose arguments are integer literals, reached through the names `use std.datetime` binds, and names each literal call it leaves for a person; a call whose constants are names it leaves to the compiler's error.
- **A failure's trace in debug builds.** A failure that leaves `main`
  writes `error: E.name` as before, then a line `  file.rig:L:C in
  NAME` for each site it passed, innermost first, naming the function
  each is in (`Box.take`, `a closure in main`): the `return` where it began,
  then each `!` that passed it on, out to `main`. `rig test` shows a
  failing test's trace after its `FAIL` line. A failure a `catch`
  handled leaves no site, one made in a handler keeps the sites of the
  one it handled, and one a task, `task.isolate`, or `par` passes to its
  waiter keeps the sites it passed there. It comes from Zig's error
  return traces and the debug information, with a table of each
  module's sites it carries, so an executable's places are its own. A
  release build leaves Zig's traces
  out, as they would cost std.json 0.2 to 5.0% more instructions, and
  writes the `error:` line alone; its std.json, table, and std.text
  guards, and `rig check`'s, are level with main (SPEC §13, "A
  failure's trace").
- **Total or visible** ([design/datetime.md](docs/design/datetime.md), "Total or visible", §7.2): every call of `std.time` and `std.datetime` is total, giving an answer for every value of its argument types, or returns `!`; none panics on any value, and nothing saturates. `add`, `round`, and `floor` of a `Date`, a `DateTime`, and an `Instant`, `Monotonic.at` and `add`, and `Duration`'s `add`, `sub`, `times`, `div`, `round`, and `floor` return `!`, failing with `range` past the range and `invalid` for `div(0)` and a computed increment `round` does not take; their `checked_` twins are gone, and a `Time`'s `add`, `round`, and `floor` wrap and do not fail, so a `Time`'s increment is a constant. `since` and `unix()` are exact for any two values; `Date`, `Time`, `DateTime`, `Instant`, and `Duration` have `min()` and `max()`, so a program that wants an end asks for it by name, `d.add(days: n) catch datetime.Date.max()`. A duration form whose number is known only as the program runs and can leave the range, a `Float`, an `Int` of seconds or more, or several units summed, joins the failure of a call that returns `!`, with the callee's own `range` or `invalid`; a wait clamps it; anywhere else it is a compile error whose fix makes the conversion visible, `time.duration(minutes: n)!`; `time.duration` of a form that cannot fail gives the plain `Duration`. A test finds no `panic(` in std's time code, and the Jiff oracle compares every case within Jiff's range, 920,982 the same and none different. `tools/migrate-tov.py PATH`, run with this `rig`, rewrites a program for it, driven by the compiler: `!` on each call that now fails, or `catch panic("...")` where the function cannot pass the failure on, printed as `MANUAL`; the `checked_` names; `from_unix` as the maker of its unit; an `I128` reader read through `Int` where an `Int` is wanted; and a refused duration form made visible.
- **`std.datetime`'s `Date`, `Time`, `DateTime`, and `Weekday`** ([design/datetime.md](docs/design/datetime.md), phase 2): a day on the proleptic Gregorian calendar from -9999-01-01 to 9999-12-31, a time of day to the nanosecond, a date and a time with no zone, and a day of the week, each plain data that compares, orders, hashes, and prints as ISO 8601. `Date.new(y, m, d)!`, `Time.new(h, m, s, ns)!`, `DateTime.new(…)!`, `d.at(t)`, and `parse(s)!` of each type's own form only, failing with `datetime.DateTimeError`; the readers, `weekday()`, `day_of_year()`, `days_in_month()`, `iso_week()`, and `iso_week_year()`; `add(…)!`, the calendar amounts by name (years and months first, clamped to the month's end, then weeks and days, then a `DateTime`'s duration), with a `Time`'s `add` wrapping past midnight; `days_since`, `weeks_since`, `months_since`, and `years_since`, counted forward from the earlier value; `since` on a `Time` and a `DateTime`; `with(…)!`; `first_of_month`, `last_of_month`, `nth_weekday(n, w)!`, `nth_weekday_of_month(n, w)!`; `round` and `floor` on a `Time` and a `DateTime`; and `min()` and `max()`. The calendar math is Jiff 1.0.0's. A date's `add(1)`, `add(hours: 1)`, a `DateTime`'s `add(1, 2)`, `with(2024)`, an increment of `round` that does not divide the next larger unit, and any of these checked methods called in a generic body, where its arguments go by position, are compile errors, each with its fix.
- **`std.datetime`'s `Instant` and `datetime.now()`** ([design/datetime.md](docs/design/datetime.md), phase 3): an exact point on the shared timeline from -9999-01-02T01:59:59Z to 9999-12-30T22:00:00.999999999Z, plain data of 16 bytes that compares, orders, hashes, and prints as RFC 3339 in UTC. `datetime.now()` reads the wall clock, the real one under the deterministic scheduler too. A Unix time makes one: `Instant.from_unix_s(s, ns: 0)!`, `from_unix_ms(ms)!`, `from_unix_us(us)!`, each failing with `range` beyond the range and taking no `!` with constant arguments, `from_unix_ns(ns)`, which does not fail, and `from_unix_float(s)!`, failing with `invalid` for a NaN; `unix()` gives the exact `Duration` since 1970, and `unix_s()`, `unix_ms()`, and `unix_us()` the whole seconds, milliseconds, and microseconds, floored, exact at any instant; `add(…)!` takes a duration form; `since` is exact; `round(…)!` and `floor(…)!` take one unit's increment that divides a day, a half going to the later value before 1970 too; `Instant.parse(s)!` reads RFC 3339 with any offset, and a zone in brackets after it, read and not used. `i.add(days: 1)` is a compile error whose fix is the exact hours, `hours: 24`, and an increment of `round` that does not divide a day is one too; and `round` or `floor` on a `Time`, a `DateTime`, or an `Instant` given two units offers one increment the type takes, never one it refuses.
- **`time.Duration`** ([design/datetime.md](docs/design/datetime.md) §5): an exact, signed length of time, its whole seconds, an `Int`, and its nanoseconds, in 16 bytes: about 292 billion years either way, a symmetric range. Any parameter typed `Duration`, or `Duration?`, in any module takes the duration forms: a bare number of seconds, units' keywords from `ns:` to `hours:` (`seconds:`, `minutes:`, and `hours:` are new), which add up, each unit at most once and of any sign, `time.sleep(hours: 1, minutes: 30)`, or a `Duration`. Its totals, `hours()`, `minutes()`, and `seconds()` as `Int`s and `ms()`, `us()`, and `ns()` as `I128`s, and `float_seconds()`; `subsec_ns()` and `Duration.from_parts(s, ns)!`; `add`, `sub`, `times`, `div`, `round`, and `floor`, each returning `!`, and `neg` and `abs`, which do not fail; `min()` and `max()`; `round` and `floor` to one unit's increment, checked where they are called; `print`'s friendly form, `2h 30m`, `iso()`, `PT2H30M`, and `Duration.parse(s)!`, which reads ISO 8601 and Jiff's friendly grammar; `time.duration(form)`. `time.Monotonic`, `time.monotonic()`, and `time.since_start()` give and take `Duration`s, and `sleep`, `within`, `time.after`, and `per:` take one in any form, a wait clamping one longer than the scheduler holds.
- **A write view of a channel is an arm of `task.select`.** `!ch.on_recv()` and `!ch.on_send(<v)` take a `!Chan[T]` as they take the handle, with the same meaning: the arm waits on the channel the view reaches and leaves the handle's place read-only until the select returns. So a function that selects takes `ch: !Chan[T]`, and a task of it leaves the caller's channel read-only, not unusable: its own sends and receives, other views, and other handles go on, while reassigning or dropping it is refused until the task is waited for. It was refused with "`ch` is a `!Chan[Int]`, not a channel", which left `!*Chan[T]`, a write view of the handle itself, as the only way. A read view, `?Chan[T]`, is still no arm (SPEC "Channels").
- **`hint.opaque(x)`** of std.hint gives back `x` through an empty `asm volatile` the optimizer cannot see into, as Rust's `std::hint::black_box` does, so the code after it is compiled for any value of its type rather than specialized for the one written. bench/tasks hides `leaf`'s value, `spin`'s count, and `churn`'s rounds with it where its Rust program uses `black_box`: there `spin(10000)` had been inlined, its count folded, and its loop unrolled ten times, 7% more cycles than Rust's on pup's P-cores (docs/history/records, produce panel).
- **`!xs.extend(?ys[a..b])`** appends to a `List[T]` a copy of each element of a slice, an array, or a List, growing once and copying them with one `@memcpy`, where a loop of `push` tested the room for each. `T` copies and holds no view, as for `List(a)`: an owning `T` is rejected with the loop that clones each element, `for y in ys` with `!xs.push(+y)`, and a `T` that holds a view with `!xs.push(y)`; a generic body's `T` is checked in each instance. A source that views the List, `!xs.extend(?xs[..2])`, is rejected by the ownership checker (SPEC "List").
- **`task.all` of tasks that give no value**: `task.all(save(?a)&, save(?b)&)!` waits for several `sub`s at once and gives nothing, a statement; the first to fail cancels the others, and `!` or `catch` takes the wait's failure as for tasks that give values. One call does not mix tasks that give values with tasks that give none, which is rejected with "`task.all` gives each task's value, or nothing when none gives one". In a generic body a task of a type parameter's type gives a value, a `T`, even in an instance that binds `T` to `Void`, as before. The rejections that land beside it, a leak in a generic body and a fallible `sub`'s `return` of nothing, are listed under "Upgrading from v0.3.0".
- **`http.ok(<body)`** of std.http is a 200 response of plain text that takes the String `body`, where `http.text(body)` copies the text it reads. A `Response`'s `type` is an `http.Type`, `.json`, which the server writes as its full content type from a table made when the program is compiled; `.other(text)` writes any other, a `Static` held with no copy. It was a `String` each response allocated. `text`, `json`, `html`, `status`, and `not_found` are as before.
- **`par.push(!t, ?sizes, f, limit: n)`** of std.par pushes `sizes.sum()` slots onto a Table at once and writes them on several tasks, a run at a time: run `k` is the next `sizes[k]` slots, in order, and `f(!run, k)` takes it as a `![]T`. The table ends as a serial loop of pushes leaves it, at any worker count and seed. The sizes and the room are tested before any task starts, a full table panicking with `push`'s message. bench/par-push times it against a serial loop.
- **`par.each` with a function that gives a value** is rejected, with "`par.each` keeps nothing its function gives", where Zig rejected the program it emitted.
- **std.shared**: `shared.Map[K, V]`, a map several tasks fill and read at once. A key keeps the first value put under it, and nothing is replaced or taken, so `get` gives a view of the value where it lies with no lock and no write to memory another task reads; `put_new` and `ensure` lock one of 64 shards. It lives behind `*shared.Map[K, V]`, whose handles go to any task. bench/shared times it against Maps behind actors.
- **A word-Cell object goes to other tasks.** An object that holds a Cell and whose every field, as declared, is plain data, a Cell of one word, or another such object changes through a handle only by its Cells, so its handles are counted atomically and cross cores, as a `*Cell[Int]`'s do (Core sentence 9). The error for one that stays with one task names the field that keeps it. A program whose tasks were local only because they took such a handle now runs them on any core, so a race already in it, such as a `get` then a `set` of one of its Cells, becomes live.
- **`task.workers(n)` raises the workers after the first task.** A program that learns how much work it has only once running, as a checker does after parsing, can ask for more workers then. It only raises; it gives false for fewer than run, and a deterministic run keeps to one thread.
- **`rig build --strip`** builds without debug information (Zig's
  `-fstrip` on every compile and the link), which is most of what Zig
  writes for a large release build: Trig as one unit builds in 224 s
  where it took 687 s, on an x86-64 Linux machine. It goes with
  `--release`, `--units`, and `--pgo`; `--bolt`, which needs the names
  of the program's functions, refuses it. A stripped executable has no
  names or lines for a profiler or a debugger, a stripped debug build's
  panic prints its message and no trace, and a stripped release build
  warns of no frame larger than a page, which a note says. The program
  keeps its dense stacks: the guard below them is read from the unwind
  tables where no symbol names a function. Its code is nearly the plain
  build's, not byte for byte, so compare a stripped build with a
  stripped build.
- **Dense stacks.** `rig build --release` gives a task that cannot need much stack a dense stack, which holds 17.6 KB on the Mac where a large one holds 33.5 KB. A task with recursion, or a call through a pointer, keeps a large stack, as does every task of a debug build or `rig run`.
- **`task.cpus()`** ([STD "The CPUs"](docs/STD.md#the-cpus)) gives a
  `task.Cpus`, the CPUs the program may run on: `threads`, `cores`,
  `fast_cores`, `fast_threads`, and the container's `quota` (`Float?`).
  Every count is within the affinity mask, capped at the quota rounded
  up (cgroup v2's `cpu.max`, v1's `cpu.cfs_quota_us`), and at least 1:
  10, 10, 4, 4 on a Mac M5, 22, 16, 6, 12 on a Core Ultra 9 185H, 96,
  48, 48, 96 on an EPYC 9B45 VM. It is worked out at the first call and
  kept. The number of workers does not follow it: tasks still run on
  one worker per logical CPU. It replaces `task.fast_cores()`, which no
  release had: write `task.cpus().fast_cores`.
- **Text over several lines** (T1c): `"""` (with escapes) and `'''`
  (raw) open fixed text over several lines, a `Static`, when the opener
  ends its line, and a backtick that ends its line opens a template over
  several lines. The closer's column is the margin: spaces past it are
  text, a line less indented than a closer alone on its line is an
  error, a line of only spaces is empty, the spaces ending a line are
  dropped, and a tab in the margin is an error, so moving the text never
  changes it. Mid-line, `'''abc'''` is still the raw string `'abc'`
  (SPEC "Text over several lines").
- **Backtick templates** (T1b): `` `{name} is {age}` `` builds text
  from pieces and slots, and the place decides what it becomes. In
  `print`, `warn`, and `panic` its pieces are written straight, with no
  allocation and no separators; in `String(...)` and `!t.add(...)` they
  are the call's arguments; where a `?String` goes it is a temporary of
  its statement, built in 256 bytes of the caller's stack and then the
  heap; where a `String` goes (a binding, a field, a return) it is a new
  String of its length. A slot takes what a print argument takes;
  `{=e}` shows the expression and its value; `\{`, `\}`, and
  `` \` `` are literal, and a `"` needs no escape. A template whose
  slots are all constant Ints, Bools, and `Static`s is fixed text, a
  `Static`, so a module's constant may be one; a Float, an enum, or a
  show slot is written as the program runs. The strict rules (no slot, an empty slot, a literal slot, a
  `:`, `#`, or template in a slot, a name touching a backtick, ``` `` ```,
  a lone `}`, and `` s = `{s}…` ``) are errors with hints (SPEC
  "Templates").
- **A large embedded table loads without a copy on macOS too**: a
  macOS release build maps 64 KiB or more of an embedded file added to
  an empty List from the program's own file, as a Linux one does,
  finding the run in the image's read-only segments (`LC_SEGMENT_64`)
  at its slide. Trig's peak memory on the Mac is 9.2 to 9.5 MiB lower
  on zod3 and ts-pattern at one, four, and its balanced checkers, with
  no run slower (SPEC "List").

- **A large embedded table loads without a copy** in a Linux release
  build: `!xs.extend_from_bytes($embed(path))` of 64 KiB or more into an
  empty List maps the file's pages from the program itself
  (`MAP_PRIVATE` of `/proc/self/exe`), read when first touched and
  copied when first written; growing the List copies it as growth does.
  On Trig, whose lib trees load this way, mitt runs 17.3% fewer cycles
  and neverthrow 14.5%, with less memory (SPEC "List").

- **`obj Name exact`** holds an object's fields in declaration order
  with no padding, a Zig `extern struct`, so its bytes are its fields'
  one after another, as a file of records lays them out. Each field is
  a number, a `Bool`, a plain enum, an `exact` object, or a fixed array
  of them; padding is written as a field (`_pad: [3]U8`), and a
  declaration that needs hidden padding is rejected, naming the field
  and the bytes. `exact` is a word only after an `obj` header's name
  (SPEC "Objects").

- **Durations in four forms:** a call of std.time that takes a length
  of time writes it bare in seconds, `time.sleep(2)`,
  `time.sleep(0.5)`, or with one unit's keyword, `time.sleep(ms: 40)`,
  `us: 40`, `ns: 40`; the value of each is an `Int` or a `Float`, a
  `Float` rounded to the nearest whole nanosecond, a half away from
  zero. `time.sleep`, the deadline arm `time.after`, `time.within`,
  `time.Instant.at`, and an Instant's `add` take them; `per:` of
  `task.supervise` and `*Actor.supervised` is in seconds, `per: 0.5`.
  Two units, a keyword beside a bare number, `seconds:`, a non-number,
  and a constant that is not finite or that no `Int` of nanoseconds
  holds are rejected, each with its fix; a number known only as the
  program runs that can leave the range joins the call's failure, is
  clamped in a wait, or is refused ("Total or visible", above).
  Typecheck decides each argument's unit and how it converts once
  (`sema.duration`, `sema.DurationHow`), and emit writes it through the
  runtime's `durationInt` and `durationFloat` and their `Try` and
  `Clamp` twins (SPEC "Durations").

- **`!xs.extend_from_bytes(s)`** appends to a `List[T]` the records the
  bytes of `s` hold, a `?String` or a `Static` such as `$embed(path)`,
  with one copy and one growth. `T` is an integer, a float, or an object
  or array of them with no padding and no named none, so every bit
  pattern is a value;
  each record is its fields' bytes in declaration order, in the
  machine's byte order. Any other `T` is rejected with the field that
  disqualifies it (`field `on` of `Flag` is a `Bool`, which is only 0 or
  1`), and so is a literal or an embedded file that is not a whole
  number of records; another length panics (SPEC "List").
- **An embedded file's records may hold `Bool`s and enums:**
  `!nodes.extend_from_bytes($embed("nodes.bin"))` of an object with a
  `kind: Kind` field. The compiler reads the file and checks every
  record, each `Bool` 0 or 1 and each enum a variant's value, and names
  the first that is not: `` `extend_from_bytes` reads whole `Node`s from
  "nodes.bin": field `kind` of record 3 (byte 36) holds 900, and no
  variant of `Kind` has that value ``. A `Bool` is one byte, an enum of
  declared values four, any other plain enum the fewest of 1, 2, or 4
  bytes that number its variants. Bytes known only at run time, a
  `?String` or another `Static`, still make no such record (SPEC
  "List").
- **An embedded file is held at 16 bytes** in a build by LLVM (every
  release, and a debug build on macOS): the assembler includes it
  (`.incbin`) after a `.balign 16`, which costs a build no more time
  and less memory than `@embedFile`, where an aligned Zig constant of an
  8 MB file costs 1.5 s and 430 MB more (INTERNALS, "Embedded files").
- **`$embed(path)`** gives a file's bytes as a `Static`, read when the
  program is compiled: `LIBS = $embed("libtrees.bin")`. The path is a
  string literal, from the directory of the file that names it, and may
  not be absolute or leave the program's directory. The bytes are taken
  as they are, with no escaping and no literal for the compiler to read:
  `rig check` opens the file and reads none of it, and the package
  holds a copy beside the emitted Zig, so a build after the bytes
  change builds again (through the cache, `RIG_BUILD_STORE`, a kept
  `rig build`, a split build, and a batch). A missing file, a
  directory, and a file of 2 GiB or more are rejected where the call is
  written: `$embed: cannot read "libtrees.bin" (no such file),
  relative to src/ast/prebuilt.rig` (SPEC "Builtins").
- **A task's end as an arm of `task.select`:** `done: ?t.on_end()`
  completes once the task `t` has ended, before the select or while it
  waits, beside the receive, send, and deadline arms. The arm lends `t`
  to read, so its variant carries nothing and the select neither waits
  for `t` nor takes its result: the winner's body takes it with `>t`
  (`>t!`, or `catch`), which gives it at once. A task that fails or is
  canceled has ended as any other; the select fails only with its own
  cancel or deadline. Two task arms are a race. The arm waits on the
  task's completion record (`sched.Done`) and takes its wait back as
  the select returns, so a task moved on after its arm lost ends with
  no stale waiter (SPEC "Channels").

### Compiler

- **A function that holds a value it drops is inlined only where one call reaches it** (`inlining.decide`, `FrameOwner.drops`): a parameter or local whose binding drops its value means the body builds or takes an owned value, whose drop runs at each of its exits, so its work outweighs a call, and Zig writes the body, its drops, and its locals again at every call. A type parameter's value does not count: each instance answers for itself. Over Trig, 398 functions the rule inlined are called instead (51 others are inlined in their place, as their callers' expansions shrink): Trig's release build on the Mac runs 13.1% fewer instructions in Zig (9,907 G to 8,611 G), its peak memory is 13.0 GB where it was 14.3 GB, and 31 functions reserve more than a page of stack where 43 did; its check retires 0.05% more instructions on ts-pattern and 0.6% and 0.3% fewer on zod3 and superstruct. `HashMap`'s text rows of bench/hash run 9.9% (hit) and 17.9% (miss) fewer instructions; std.json's and std.text's guards are level.
- **In a build optimized by a profile (`rig build --pgo`), a function whose frame passes 1 KiB is inlined only where one call reaches it** (`inlining.max_shared_frame_bytes`): its reach with the inlined calls in it, which Zig writes again in the caller's frame at every call, in slots of their own. With the rule above, Trig's release build on the Mac runs 24.2% fewer instructions in Zig than without either (9,907 G to 7,509 G), peaks at 11.9 GB where it took 14.3 GB, and 27 functions reserve more than a page of stack where 43 did; its check retires 0.26% and 0.44% fewer instructions on ts-pattern and zod3 and 0.26% more on superstruct, with the same output.
- **In a build optimized by a profile, the functions the rule inlines add at most 4 KiB to one frame owner** (`inlining.max_owner_added_bytes`, where 64 KiB holds without a profile): each counted at every call and copy Zig writes of it. Where an owner passes it, the largest of the functions inlined into it is called instead, everywhere. Zig writes and optimizes an inlined body again at each call, and LLVM's work on a function grows faster than its size: a few owners holding hundreds of inlined copies took most of Trig's build. With the two rules above, Trig's release build on the Mac runs 70.5% fewer instructions in Zig (9,907 G to 2,920 G), peaks at 8.4 GB where it took 14.3 GB, and 26 functions reserve more than a page of stack where 43 did. Its check, built with `--pgo` as Trig races, retires within 0.3% of the instructions on ts-pattern, zod3 and superstruct on the Mac, and 0.22%, 0.02% and 0.73% more on pup; built without a profile, 1.8%, 1.6% and 1.1% more on the Mac, as some twenty small, hot accessors are called where they were inlined, so neither limit holds without a profile: a build without one emits the same Zig as before. `rig emit --pgo` shows the Zig a `--pgo` build compiles. The output is the same.
- **The compiler sorts by one small stable merge sort** (`src/stable.zig`), in place of `std.mem.sort` at its 18 calls. `std.mem.sort` is a block sort, which LLVM optimizes again for each element type and order, about 7,000 instructions each; the merge sort is a few hundred. Building `bin/rig` runs 4.2% fewer instructions (1,093 G to 1,048 G on the Mac) and 3.1% fewer cycles, and `bin/rig` is 2.5% smaller (12,035,768 to 11,740,352 bytes). Both sorts are stable, so they order the same items the same way: the emitted Zig is the same.
- **The compiler rebuild** ([docs/internals/rebuild.md](docs/internals/rebuild.md),
  its [ledger](docs/history/records/rebuild/ledger.md)): rebuilt pass
  by pass, each step's emitted Zig identical or every difference
  explained. `rig check` of Trig is 2.07x faster than at the tag
  `revamp-base` on the Mac (1,128 ms and 407 MB, against 2,333 ms and
  674 MB) and 1.93x on pup (1,649 ms and 390 MB, against 3,180 ms and
  609 MB), each side alternating with the other in one session, and
  bench/check runs 23% fewer instructions
  ([record](docs/history/records/2026-11/v0.4.0-rc1-vs-revamp-base/README.md)). Every module interns in one type
  store for the program, a type names its symbol by its declaration's
  ref, and the built-ins are registered once; the facts about a leaf,
  and the name it binds, are keyed by its leaf id in dense arrays; one
  evaluator folds every constant; each module is lowered to LIR as it
  is checked, with each operation's kind, each call's record, and each
  operand's role decided there once; the ownership checker walks each
  body region by region and finds a view's last use on its LIR, and
  the proofs, frame accounts, and the inlining rule read the LIR too;
  and emit reads every storage decision, coercion, and call form it
  prints from the LIR. After the cleanup round emit with facts is 13,392
  lines and ownership 11,409, at budgets of about 13,400 and 11,400 set
  from what identity steps reached (the rebuild had set about 12,000
  and 9,000). The entries below describe each step.
- **Lowering records each operation's kind and each call's form**
  (`lir.OpKind`, `lir.Call`): a call's record holds the first of
  `lir.CallKind`'s forms it fits, in the order emit's ladder asked, its
  callee's form, its self's mode, its arguments in the order they are
  written, and the wrappers emit opens around it; each operand's role
  (`lir.Operand`: read, move, read view, write view, a held write view
  passed on, or made, and where a consumed value goes) and each place's
  path are recorded too, and the answers emit asked of each node
  (`answerAll`) are fields of the step that owns them. A defer's one
  statement is a statement of its own, and the checkers' LIR declares
  each Zig temporary a self view reaches in the region that ends it.
  Emit writes a call by one `switch` over its kind, and a call with no
  record is an internal error, never Zig written from a guess; the
  ownership checker reads a call's callee, self, held parts, and
  implicit views from the record. The emitted Zig is the same.
- **The ownership checker walks each body region by region.** A body or
  block is walked by its LIR statement regions, a statement's set, drop,
  destructure, return, jump, or defer from its region's steps, and a
  branch, loop body, or `catch` handler from its region as a statement
  is; a hidden var ends where its region ends, and a header's or a
  call's temporaries end by the region their expression is. A node the
  walk reaches with no LIR is an internal error in every build, the
  tree walk it fell back to is gone, and so is the hold of an argument
  as a copy, which lowering never makes. Every program's diagnostics are
  the same.
- **The compiler and the runtime share their arithmetic rules and
  names:** `src/arith.zig`, written beside the runtime, holds the
  longest length, a shift amount's range and its message, a signed `%`
  by -1, a `Duration`'s range, and the conversion of seconds to
  nanoseconds, which cteval, the proofs, sema, and the checker read as
  source; `src/names.zig` holds a renamed name's mark and the
  `__rig_*` declarations the runtime finds by name. The emitted Zig is
  the same.
- **What a call holds first is kept in its record** (`lir.Args.self`): its self, an owned temporary it consumes as its self, or the callee it evaluates in its place, and how it holds it, decided once by lowering (`selfHeld`), which the call region's vars and emit both read. The emitted Zig is the same.
- **A call's arguments are written from the record lowering makes of how it passes them** (`lir.Args`): what emit writes, in the order it writes it (the witnesses a method under bounds takes, the compile-time arguments, the run-time ones in parameter order with defaults and duration parts), the parameter each argument fills, and whether the callee takes the slot a failure's fields go in, decided once by emit's lowering. Emit writes every call's arguments by one loop over it, and no longer asks which parameter slot an argument fills or whether a callee takes the failure slot. The emitted Zig is the same.
- **`prefetch` asks for a byte of text** ([SPEC "Slices"](SPEC.md#slices)): `s.prefetch(i)` of a `String`, a `?String`, or a `Static` asks for byte `i` by the rules of a List's: one prefetch instruction, no range test, nothing on a target without one. It was rejected ("`prefetch` asks for an element of a List, an array, or a slice, and `Static` is text"); a `String`'s other element methods (`sum`, `fill`, ...) stay unknown.
- **A signed integer narrowed to an unsigned type is tested once.** `U32(x)` of an `Int` is `@as(u32, @intCast(@as(u64, @bitCast(@as(i64, x)))))`, in place of an `@intCast` to `u64` first: a negative value's bits are above the target's largest value, so the one unsigned compare of the narrowing rejects it, with the same panic ("integer does not fit in destination type"), where the sign was tested apart. `$fromBackingInt` keeps both tests, as an enum's backing type may be as wide as the value. Only those conversions' emitted Zig changes.
- **A call evaluates its arguments in the order it writes them** (CORE §6, "Evaluation order"; CORE sentence 6 and §7 "Defer" state the drop and the defer orders the checker already kept). A fixed view binding (`r =! ?v[0]`) read as an argument is copied where it stands, as a plain binding is, where emit read it late (`lower.isPureArg` no longer counts it pure), and the checker's rule that read a call's pure arguments after the others is gone, so the checker checks the order emit runs. A held write view read as plain data by a parameter of a plain type is copied there and passes no view on (`sema.copiedOut`). These are accepted now, and run clean: a keyword argument `f(b: r, a: bump(!v))`, a write view one `f(b: w, a: bump(!v))`, a hoisted argument beside a fallible one `g(String("x"), r, bump(!v)!)`, an argument beside a closure literal `apply(r, |x| x + 1, bump(!v))`, an assigned value before its index `xs[bump(!v)] = r`, and a compound one `xs[bump(!v)] += w`, with `r =! ?v[0]` and `w =! !v[0]`; and a held write view given twice as a constructor's plain fields, `Q(p: w, o: w)`. The reference checker drops the old value of a reassigned name whose `drop` body reads views after the new value is made, and keeps a write-view `break` value's loan through the loop body's defers, as the compiler does; nothing is newly rejected.
- **A view ends at its last use on the paths the code runs** (Core sentences 5 and 6; INTERNALS "Liveness"). The ownership checker finds a binding's last use on its body's LIR, in the order it runs, in place of its source positions: deferred code counts where it runs, at its scope's exits, and not where it is written; a `while` step and a later arm's guard count only on the paths that reach them; a name re-pointed by a store holds its old view only up to the store; a value that fails or is `none` holds no view in its `catch` handler or the right of its `??`, which ends the views it carried and never an equal view another part of the statement holds; an exit that leaves a statement unfinished ends the statement's temporary views before its defers run; and a write view that no result of a call with several results carries ends as the call returns. The checker accepts programs it rejected and nothing it accepted before is rejected; two kinds stay rejected for how emit holds their values (a value with a `drop` body uses its views where it is dropped, a loop's `break` value keeps its views while the body's defers run). The positional machinery (`uses`, `walked`, `late`, `after_value`, `useBranchesAfter`, `defer_used`) is gone. The emitted Zig of every program accepted before is the same.
- **The storage deciders live in lowering** (`src/lower.zig`), and `src/storage.zig` is gone: the types they answer with, which the LIR records (`StorageKind`, `SetOrder`, `LeafStep`, and the rest), are in `src/lir.zig`, and the checkers ask the deciders they share of `lower.zig`. The emitted Zig is the same.
- **Lowering grows the module's maps in the module's arena,** never in the arena of the module's constants, which is freed once the ownership checker has walked them: a map that grew while the constants were lowered (`flat`) would have been read from freed memory. A self-checking build gives the constants' arena pages of its own, unmapped when it is freed, and reads every module map then (`Module.readMaps`), so a map grown there faults on every system. The emitted Zig is the same.
- **Lowering makes its own rejections.** A header that would bind a copy of its subject (a `match`, `for`, or `as` whose subject makes a temporary and reaches no place) and a `while` step that reads a binding of the condition the step cannot keep (one that is not plain data, or one a `continue` in the condition leaves unbound) are rejected as the module is lowered, where lowering decides where the header's value and the step go, in place of typecheck's prediction of it; lowering records which headers copy (`copiesHeader`). A module with a type error is not lowered, so a program with both reports only the type error; a program with neither, or with only these, gets the same diagnostics, the lowering ones after any unread-local lint. The emitted Zig is the same.
- **Emit asks facts through two lists.** `Facts` keeps no one-line forwarders: emit asks a node fact as `facts.node(.viewOf, e)` and a type's layout as `facts.layout(.viewHeldAsPointer, ty)`, answered by the `SemContext` method or the `sema` or `storage` function of that name, and may ask only what `Facts.node_facts` and `Facts.layouts` list. Emit's own forwarders of the same facts are gone. The emitted Zig is unchanged.
- **Emit reads a value's coercions from its LIR.** Where a value is written, emit walks the `coerce` expressions at the top of its place, or of the value its var is written with when it is held first (`lower.Module.chainOf`), in place of a second record of the same coercions (`Module.Coerced`); whether a value is written as its pointer is an argument, not a field of the emitter; and a statement's erased copies are its `erased_copy` vars, in place of `sema.stmtErasedCopies`. The emitted Zig is unchanged.
- **The ownership checker takes a statement from its body's LIR.** Every walk reads the statements of a body or block from the regions lowering made for it, in place of the tree's list, and the value an assignment stores, a jump leaves with, a drop or a destructure takes, and a body yields from its statement's step. The checkers' lowering (`lower.Options.checked`) lowers every body the checker walks: the module's constants and what its types declare by value are one compile-time body, the closures of compile-time functions are owners, and default values and residual `matches` that emit's lowering leaves out are lowered; emit lowers each module again without it. A self-checking build stops at an internal error where the checker walks a body or block with no LIR, or where a step's expression is not the tree's. The emitted Zig is the same.
- **The ownership checker takes an expression's operands from its body's LIR.** Every walk of a lowered body, not only the shadow, walks the operands of plain operators, `and` and `or`, members, indexes, and every operation walked by its children as the LIR operation made for the node lists them, a part held first in a var as the value the var holds; a self-checking build stops at an internal error where an operand is not the tree's child. The emitted Zig is the same.
- **Frame accounts are counted on each body's LIR** (`src/accounts.zig`), in place of typecheck's walk of the typed tree: a frame's values are the bindings and fork records its regions declare, a closure's captures in its maker, and the calls and arrays no binding takes; its copies follow the LIR's uses, so a `match`'s patterns, which make no value, no longer count. A module's frames are counted once it is lowered, so a frame too large is reported once the module has no other error, and the frames of the instances it makes are checked after it is counted. Over the examples, benches, std, and Trig, 2% of the frame owners count another reach; two of Trig's checker functions, each run once per checker task, trade `noinline` (`check_pulled` gains it, `check_groups` loses it).
- **The inlining rule measures a body by its LIR's operations** (`FrameOwner.ops`), in place of the tree's nodes: each step but a region, each operation (a keyword argument as its value), each coercion and hold, each branch, choice, and closure. `max_size` stays 60 and `max_expanded` is 300 (was 320), the pair that moves the fewest functions: over Trig, 95 more functions are inlined and 42 fewer, of 6,135; in std, `json.load` is no longer inlined and `bigint.shl`, `net.parse_v4`, and `terminal`'s `high` are, while `terminal`'s `erase_chars` is not.
- **The inlining rule judges a function's expansion after its callees'** (`inlining.trim`), callees first, so a function is measured with only the calls that stay inlined in it; before, one was judged at its own frame owner, in source order, with callees counted that a later step stopped inlining for their own expansion, and a small function such as Trig's `get_name_of_declaration` was called. `max_expanded` is 320 operations again, the bound the tree's node counts chose: a body runs about as many operations as its tree has nodes. Over Trig, 39 of the 49 functions the LIR measure stopped inlining are inlined again; 252 more are inlined and 25 fewer, of about 6,000.
- **A statement that is an expression counts as its operations** in the inlining rule's measure (`FrameOwner.ops`): `f(x)` alone is one operation, the call, as it was one node of the tree, where its `eval` step counted a second. std.json's `Doc.load` (56 nodes, 63 operations, now 55) is inlined again, and std.json's instructions per byte are back at `guard.txt`'s. Over Trig, 74 more functions are inlined and 27 fewer, of about 6,000, among them Trig's `load` and `command_line_option_element_names`; in std, `terminal`'s `erase_chars` and `row_text` and `time`'s `Duration.print` are inlined, and `terminal`'s `history_text` is not.
- **The ownership checker walks each body's LIR in shadow.** A self-checking build checks each module's ownership twice, the second time reading from each body's LIR the statements of each body and block, each binding's symbol from the var that declares it, the binding each name reads from the var its use reads (a var's read and a binding's drop in LIR keep the node they are at), which values are statement temporaries, and the uses liveness reads; it stops at an internal error where the two walks report other diagnostics. The emitted Zig is the same.
- **The proofs walk each body's LIR.** The proof pass cuts a body into units by the regions lowering made for it, the order emit writes it in, in place of a skeleton of its own over the tree: a statement's region, a guard part, a `while` step's region, a `for` source, a `match`'s selection, and a `raw` block. The unit walker (`rig.eachUnit`), the unit each node lies in, emit's assertion that it writes each node inside its unit, and the unit-order test that compared emit's units with the walk's are gone, since both now read one lowering. The emitted Zig is the same.
- **One evaluator folds every constant** (`cteval.fold`): module and local constants, array lengths, compile-time arguments, enum values, constant conditions, and inlining's guards, which fold in its partial mode, one instance of a generic function with its compile-time parameters bound. A comparison of two `Bool`s folds now, as one of integers does, so `f[(1 < 2) == true]` is a compile-time argument; and a guard folds arithmetic, so a recursive call a guard like `if k * 2 == 2` rules out in an instance is no cycle. Float constants fold in their own type (`cteval.foldFloat`). The emitted Zig of the examples, benches, std, and Trig is the same.
- **A generic instance is checked once for the program,** by the first module that makes it: one instance gives one answer wherever it is made, so a later module that makes it leaves it. An error in an instance two modules make is reported once, at the first one's site, where each module reported its own before. Every program accepted before is accepted, and every one rejected is rejected.
- **Each module is lowered once it is checked, and the storage plan is gone.** `rig check` lowers each body to its LIR after the expressions are checked, in place of `storage.plan` and its var table: the ownership checker reads the storage a call holds from the LIR, and which bindings a use may move from one walk of the module (`SemContext.moved`). Compile-time functions' bodies are lowered too, since the ownership checker walks them. Each module's LIR is freed once its checks finish, and emit lowers it again as it writes it, asking its questions of every node then. `rig check --time` names the pass `lower`. The emitted Zig is the same.
- **The built-in a call names is decided once.** Typecheck records whether a call is `print`, `warn`, a conversion by a number type's name, or `swap` (and what it exchanges) where it checks the call, in one column, `builtinOf`; storage, the ownership checker, lower, and emit read it in place of testing the callee's text again, and `none` has one classifier. One walker finds the node a place starts from (`sema.pathRoot`). The resolver and the type checker each decide their own keys of the four columns both write. The emitted Zig is the same.
- **Every fact is recorded through one recorder.** Each column of the facts table declares the one pass that writes it (the module check, storage, the module graph, the ownership checker, or the proofs). A write by another pass fails to compile, and a self-checking build stops at a write after the pass ended. The writes that bypassed the trail (a call's target, a binding's constant, a compile-time call's symbol type, the proofs' and ownership's records) go through it, and no fact is keyed by an address. The emitted Zig is the same.
- **`sema` checks each module once:** the module loop that checked a
  module again after rewriting its byte literals, chains, groups, and
  spreads is gone; each is rewritten where typecheck finds it. `rig
  check` of Trig, whose last such module was std's `datetime`, checks
  each of its 54 modules once; the emitted Zig is the same.
- **A group is made its fields' parameters before any body is
  checked,** and its uses and a call's spreads are rewritten with the
  declaration that holds them, which is rolled back and checked again
  (docs/internals/INTERNALS.md, "Groups and spreads").
- **A chain is checked once, with its statement,** which is rolled back
  and checked again with the chain written as the loop it means
  (docs/internals/INTERNALS.md, "Chains").
- **A string literal where a byte goes is checked once, with its
  statement:** a statement that holds a string literal is checked under
  a mark, and when typecheck finds the literal is a `U8` or a `[N]U8`, it
  rolls the statement back, writes the literal as the byte or the bytes
  it is, and checks the statement again in that form. A module whose
  only such rewrites are byte literals (std's `json` and `time`) is no
  longer checked a second time; the emitted Zig is the same
  (docs/internals/INTERNALS.md, "Strings as bytes").
- **A `for` over a chain may not bind a name that hides a local,** as any
  `for` may not: `x = 1` then `for x in xs.filter(f)` is rejected with
  "`for` binding `x` shadows the local `x`; use a different name". A
  program 0.3.0 accepted with such a loop is rejected; rename the loop's
  binding.
- **Each body is lowered to LIR, in shadow** (docs/internals/INTERNALS.md,
  "LIR"): a self-checking build lowers every function, `sub`, test, and
  `drop` body to a structured lowered IR, with its bindings, its hidden
  storage, and its steps in the order they run, and checks that its
  hidden vars and their order are the var table's, its temporaries
  `sema.stmtTemps`', and its bindings' drops their rows'. `rig check
  --facts=lir` prints it. Nothing reads it yet; release builds do not
  lower, and the emitted Zig is the same.
- **A `for` over an iterator is checked once, as the `while` it means,
  where it stands:** typecheck rewrites it where it learns the source's
  type, rolling back what checking the source recorded (the trail), and a
  module whose only such rewrites are these loops is no longer checked a
  second time. `rig check` of Trig takes 32% less time (2,038 ms to
  1,379 ms on the Mac, best of 9) and 31% fewer instructions, with the
  same peak memory; the emitted Zig is the same
  (docs/internals/INTERNALS.md, "Loops over an iterator").
- **A check can be taken back:** every fact sema records goes through
  one write path (`SemContext.putIn`), and while a mark is open each
  write goes on a trail with the value it replaced, so a rollback gives
  the facts table, the diagnostics, and the decisions what they held at
  the mark (docs/internals/INTERNALS.md, "The trail"). Nothing uses it
  yet but its test; the emitted Zig is the same.
- **The storage plan keeps one var table** (docs/internals/INTERNALS.md,
  "Storage facts"): each hidden var emit makes, in the order the plan
  makes it, with how it holds its value, how long, and how it drops it,
  and a row for each binding with how it drops its value and whether a
  use may move it out. Emit and the ownership checker read the table
  where they read a binding's hold, a lazily decided drop kind, the
  parts of several results, and the consumed set before. No program is
  accepted or rejected differently, and the emitted Zig is the same.
- **A conflict points at both ends of the view that blocks it:** beside
  "a read view of `v` is made here", a second note, "still used here", at
  the use that keeps the view in use, the next one after the conflict:
  a task's wait (`>t`), deferred code, the next iteration of a loop, or
  the call that takes the view, which runs after its arguments. A task,
  or a value whose `drop` body may read the view, that is never used
  again says it is dropped at the end of its scope; a `task.select` that
  its arms' views block says so. A var a scope drops as the code falls
  through while a view of it is still in use reads "`c` is dropped here,
  at the end of its scope, while a read view of it is still in use",
  where it read "`c` does not live long enough" at the view, with the
  same two notes; a jump out of the scope still says the latter. No
  program is accepted or rejected differently, and the emitted Zig is the
  same; tools that match message text see the new wording.

- **A task that never leaves its binding is recorded as a fork:**
  `t = f(x)&`, declaring `t` in a block, where every later naming of `t`
  is `>t`, `<t.cancel()`, or a read lend `?t`, and the task's record
  (header, arguments, and result) takes at most 1 KiB, gets the storage
  fact `task_record` (`storage.taskStaysInFrame`). A task moved,
  returned, added to a `Tasks` set, stored, captured by a closure, or
  bound again does not. Emit starts a fork through `rig.Task(T).frame`,
  which records it on the fiber (`Fiber.fork`); nothing reads it yet. The
  preemption monitor and the record held in the maker's frame build on it
  (records/2026-11/free-fork-join).

**A loop that folds integers runs by vectors.** A `for` over a List or a
slice of integers whose body is only `s += x`, `s +%= x`, `s ^= x`,
`s |= x`, or `s &= x`, `s` a local of the element's type, is lowered to
`rig.fold`, a vector loop, since Zig 0.17 builds with LLVM's loop
vectorizer off. A checked `s += x` still panics on the element where
the loop as written would. On an Apple M5 a checked Int sum runs 1.9
times as fast, an I32 one 3.8 times, and a wrapping Int sum 1.7 times
from L1; `bench/fork`'s psum is 6% faster at one worker and level at
all workers, where it reads memory as fast as the machine gives it.
Each vector is the widest the target adds, up to 32 bytes: with AVX2 on
pup (x86-64), psum at one worker takes 14% less time than with 16-byte
vectors (14.38 ms to 12.29, Rayon 11.98), a checked Int sum from L1
57% less, and a wrapping one 27% less.

**The hint for a task lent to write keeps self's `!`**: `t =
!b.bump()&`, where it wrote `t = b.bump()&`, which is rejected.
**A generic call whose bounds fail reports once.** An instance made by
one whose type arguments break its bounds is no longer checked, so the
generic helpers that instance would reach do not repeat its error:
`sort.sort` of `F32`s gives the one bound error at the call, not one
more for each of std.sort's helpers.

**`!` of a value that changes by a marked call lends to read.** `!x`
puts only a read loan on `x` when it lends a write view of a Cell, a
Signal, a channel, an actor, or a value that holds a Cell, judged by the
concrete type of the value lent from (Core §4); `!h` lending the handle
itself, assigning `h`, and dropping it stay writes. The rule itself
accepts more programs and rejects none (the `swap` change above is the
one that rejects): `!c.add((!c).swap(4))`,
`!ch.send((!ch.recv()! ?? 0) + 5)!`, a view `r = ?c` kept across
`!c.set(5)`, `hit2(!h, !h)` for two `!Hits`, `(!@).bump((!@).bump(1))`,
a put into std.shared's map while a view it gave lives, and a task of
`(!h).bump()&`, which now goes into a set or is returned, keeping its
read loan while it runs. One fact, `loanOf`, recorded by typecheck,
replaces the ownership checker's exceptions for actor calls and select
arms.

- An owned closure literal passed to a generic function,
  `apply(3, *|x| x + 1)` with `f: *fun(T) -> R`, takes its parameter
  types from the other arguments and binds the result's type, as a
  closure lent to the call does, and builds and runs, where `rig check`
  accepted it and emit failed ("cannot emit an untyped parameter").
- A closure written in `par.map` or `par.workers` whose body is in
  error, `par.map(?xs, |x| x.abs())` on `Int`s or `|c| (!c).swap(5)`
  on a read view of a `*Cell`, is rejected with its own error, checked
  given the element it is lent, where `rig check` accepted it and emit
  stopped with an internal error. This rejects programs `rig check`
  accepted, none of which built. A closure that propagates, or gives
  nothing to `par.map`, reports its own errors too, with no stray
  "use of `!` propagation requires a fallible enclosing function". A
  closure passed to a generic function whose result would bind a type
  parameter, `sort.sort_by_key(!xs[..], |a| a.abs())`, reports its
  errors in place of "cannot infer `K`".
- A closure in `par.map` or `par.workers` that takes more parameters
  than the call passes, `par.map(?xs, |x, y| x + y)`, is rejected with
  "this closure takes 2 parameters, but `par.map` passes 1", where
  `rig check` accepted it and emit failed.
- A generic call reports no "cannot infer" for a type parameter left
  unbound by a closure in error: one whose result is in error, one
  waiting on its result, or one with a parameter of an unknown type,
  `apply(3, |x: Nope| x)`; the closure's error says why.
- A closure in error that propagates, written in `par.map`,
  `task.isolate`, `task.supervise`, a select arm, `reduce`, or a generic
  call whose function can fail, is checked as one that can fail, the
  reading with fewer errors: its own errors are reported once, with no
  "use of `!` propagation requires a fallible enclosing function" and
  no "`!` needs a fallible operand" or "fallible call ... must be
  wrapped" about the call, which gives no type of its own.
- A method task through a shared handle or a box, `(!h).bump()&` or
  `?h.peek()&` of a `*T`, a `*Frozen[T]`, or a `^T`, in a local, a
  field, an element, or through a view, builds and runs, where `rig
  check` accepted it and Zig rejected the emitted call: the method is
  given the value's address behind the handle or in the box, reached
  as a plain call reaches it. `std.shared.Map`'s method tasks build
  for the same reason.
- A task's `wait` written out on a task made there,
  `(sq(5)&).wait()`, is rejected with the call itself as the fix,
  "write `sq(5)`", and on a task in a field with taking it out to a
  name first, where the hint was a `>` of no name, which does not parse.
- An arm of `task.select` on a handle made in the arm,
  `got: !make().on_recv()` or `(!make()!).on_recv(f)`, drops the
  channel with its statement, where the channel leaked; one on a branch
  of handles, `got: !(a if k else b).on_recv()`, in either spelling,
  builds and runs, where `rig check` accepted it and `rig run` stopped
  with an internal error in emit. The arm's `!` is a lend checked as a
  marked method's self is, so its temporary and its branch are held
  as a self's are.
- An arm whose handle is no channel says so first, "`n` is a `Int`,
  not a channel", with no advice on lending it before that.
- A function other than `main` that gives no value and cannot fail, and
  whose every path ends in a `panic`, in a call of such a function, or
  in a `loop` no `break` leaves, is emitted with Zig's result
  `noreturn` (`src/returns.zig`, decided once for the whole program), so
  LLVM drops each caller's path past a call of it, which a `void`
  result kept in a split build: Trig's shared `debug.fail` helper, a
  `sub` ending in `panic`, cost its parse phase 1.2% at one checker
  that way. Nothing a program means or whether it is accepted changes.
- An exit inside a call's arguments runs its defers with self lent to
  no one, since the call never starts: `!nums.push(text.parse_int(w)!)`
  under `errdefer !nums.resize(n, 0)` is accepted, where it was rejected
  with "cannot lend `nums` to write while a read loan is live", and so
  are the same shape under a `defer`, a `?`, a `return` or `continue`
  in the argument, two write calls pending at once, and an index the
  failure is in (`!g[text.parse_int(w)!].push(1)`). A lend an earlier
  argument made, `keep(!nums, text.parse_int(w)!)`, stays rejected.
- One principle decides where a `!` cannot stand: a `!` is rejected
  wherever reading it as `not` would also type-check. A write call
  whose `Bool` value is used says so: "`!` lends `seen` to write and
  never negates: write `(!seen).add(3)` for what `add` returns, or
  `not (!seen).add(3)` for its opposite", and under `not`, where the
  negation is plain, offers only `not (!seen).add(3)`. The result is
  judged with self's type arguments applied where the call knows them,
  so `!flags.remove(0)` on a `List[Bool]` is a `Bool`; inside a generic
  body a `T` stays a `T`.
- `rig build --release --pgo` builds faster: Zig writes the program's
  bitcode without running LLVM's passes, whose work it dropped, since
  clang runs them on that bitcode. The bitcode and the executable's
  code are the same byte for byte. Trig's `--pgo` build takes 1253 s
  where it took 1351 s, and 524 s with `--strip`, which also
  leaves debug information out of the bitcode.
- An object or payload enum that holds a generic of another module
  whose fields name the generic's parameter as an optional (`kids:
  List[T?]` in `W[T]`, held as `w.W[Node]` in `Node`) is rejected with
  the message a generic of its own module gets, where `rig check`
  accepted it and Zig then failed with a dependency loop. An alias of
  such an instance is rejected the same way, and so is an object that
  holds a map of itself whose entries name its optional (`kids:
  Map[Node]`, where `Map[V]` holds `List[Slot[V]]` and `Slot[V]` holds
  `value: V?`), which Zig also failed on. A payload enum that does the
  same (Trig's `CompilerOptionsValue`) is laid out, and stays accepted.
  A program that declared such a type and never made one compiled
  before, and is rejected now.
- A generic whose field is a box of its parameter's optional (`up: ^T?`)
  holds no `T` inline, so an object holding the generic of itself
  (`w: W[Node]` in `Node`) is accepted, where it was rejected as
  containing itself by value. A List, a box, or a table keeps its
  elements in heap memory, inside a generic as outside one.
- `rig build --release`'s warning about a frame larger than a page reads
  a program's own code section too, where a program that makes tasks
  keeps its functions when it is preempted by signal, and where the
  warning found none of them.
- A debug build on x86-64 is built by LLVM (`-fllvm`), as on arm64. Zig
  0.17's own x86-64 backend, its default there, overwrote a compare's
  result with an atomic's flags, so a function that returned a compare
  and dropped a counted handle answered wrong in debug builds
  (`docs/learn/04-concurrency.md`'s `*Frozen` example printed all
  `true`). A debug panic's trace names the program's line on x86-64 too.

- Emit decides nothing the checkers did not walk: whether a `match` arm
  takes every value, whether a `match` picks its arm first, whether a
  loop or `as` binds a String's bytes, whether `return a, b` makes its
  parts first, how an `as` binding reads through a write view, how a
  new binding holds its value, and which call a compound assignment
  lowers to are decisions of the storage plan, verified at its end, and
  emit reads them. What a `swap` exchanges is decided once, by
  typecheck, and read by the ownership checker, the oracle, and emit:
  `old = swap(!x, pick(!y))`, with `pick` giving a write view, puts the
  value it views in `x`, where emit wrote an exchange of two places
  that Zig rejected. A unit test fails on a `Facts` method that answers
  about a node with a classifier instead of a record.
- A List element lent to write inside a call whose result is read,
  `check(swap(!wholes[f], List()))` with `check` taking a `?` parameter,
  or `check(!bags[f].take())` with `take` writing its self, is reached
  through its writable slot: its own `!` decides, where emit read the
  element through the read slot of the read around it, and Zig rejected
  the write.
- Each name `as a, b` binds is a new name, checked as `as v`'s is: one
  that shadows a local, or a module-level declaration, is rejected.
- A one-line `defer` that assigns several results to names declared
  before it, `defer a, b = two()`, is emitted as a block, where Zig
  rejected the statements it wrote.
- Builds of one package at once no longer race on a split build's
  objects: a split build holds a lock in the package's Zig cache from
  its check for a kept executable to its link, so on Linux, where Zig
  replaces an object by deleting it first, one build's link no longer
  finds another's object gone (`failed to open object
  __rig_unit_0.o: FileNotFound`).
- A read lend copied out where a value goes adapts as the value it
  copies: `o: Item[K, V]? = ?none` of an optional held as a niche
  becomes its `none`, and `?B.y` where an error with fields goes widens
  as `B.y` does. `?wr(!x)` of a call giving a write view `!Int` reads
  the `Int` through it. Each built, where Zig rejected the emitted code.
- `e = +E.v(x: 9223372036854775807)`, a clone of a constant, and
  `P(a: ?n)`, a constant copied out of a read lend, are run-time values,
  as the value without `+` or `?` is: `x + 1` on one panics with an
  overflow when it runs, where Zig failed the build. `_ = $plain(T)` in
  a generic body builds.
- `for x in !out`, where `out` itself holds a read view (`out = ?a`, a
  call that returns one, a `?List` field or element), is rejected as
  `!out.push(...)` is: "cannot write-iterate through a read view". It
  was accepted and wrote through the read view, so a String another
  view still read was dropped and then read (a use after free). A
  method that writes the elements, `out.fill(0)`, says it cannot lend
  to write through a read view, where it advised writing `!out.fill(0)`,
  which is rejected too; `for x in !xs` over a `?` parameter says the
  same, where it said parameters are immutable.
- A write view of a read view, `x` of `for x in !vv` over a
  `List[?P]`, writes nothing through the read view: `x.t = v`,
  `!x.set()`, `x.n += 1`, `for n in !x.ns`, and `!x.push(1)` are
  rejected, "cannot assign through a read view (`?T`)", "cannot lend to
  write through a read view", or "cannot write-iterate through a read
  view". The loop may still point the element at another view. Zig
  rejected the writes and lends, but a write-iterate built and wrote
  through the view (the element of a List another view reads).
- A code a handle or box made where a view of a wider set goes holds,
  `look(*X.one)` with `look` taking `?error`, or `f(*B.z)` with `f`
  taking `?L` of `error L = A | B`, has its handle or box dropped at
  the end of its statement, where it leaked.
- `rig check` no longer crashes on a sigil before a call through
  `Slot[n]`, `!Slot[4].of(1)`: a `!`, `?`, or `<` there reaches the
  type, and is reported as it is before a call through an object's type.
- A value loop that breaks with a constant, `x = loop` ... `break MAX`,
  and a read view of a module constant's part, `row = ?grid[1]`, are
  run-time values: `x + 1` past the maximum, or a division by zero,
  panics when it runs, where Zig failed the build.
- A read view of a module constant held in an object, an array, or an
  optional, `p = P(a: ?top)`, `[?top, ?top]`, `Q(p: P(a: ?top))`, or
  `P(a: ?top).a[0]`, is a run-time value, as `p = ?top` is: `p.a[0] + 1`
  past the maximum panics when it runs, where Zig failed the build.
- `<none` and `+none` become the optional they go into as `none` does,
  one held as a niche or beside a flag too: a binding, an argument, a
  push, and a return built. `print(?none)` is a bare `none`, reported.
- A `return`, `break`, `continue`, or `panic` followed by a statement
  after a `loop` that nothing breaks out of is reported as unreachable
  code, as it is anywhere else, where Zig rejected it.
- A one-word object, which a field holds at four bytes, builds where
  Zig wanted its natural alignment: the drop of an object partly moved
  out (`take(<p.v)` beside a one-word field), a rebound write view of
  one, a box's or handle's view of one lent into `(?P)?`, and `o ?? b`
  of a `(?T)?`.
- `List(?a)` of an array copies the array the view reaches, and
  `!t.push(v, keep: k)` reads the vector a held write view reaches;
  `List(!a)` and `!t.push(!b, keep: k)` are rejected as write lends only
  read. A `!{Shape}` returned where a `(?{Shape})?` goes is the read
  view it lends. Write-iterating a `List[?List[Int]]` reaches each
  element's members through both views. `(<User(age: 5)).age` reads the
  field of the moved temporary. `$plain(~T)` in a generic whose `T` is
  named nowhere else builds.
- `^` of a task or a set of tasks, `^four()&`, is rejected: a task is a
  handle to work the runtime holds, held as it is. Each program these
  fixes reject failed to build before.

### Tests

- **An unlisted difference fails the oracle run.** A compiler
  rejection the reference checker accepts fails the run unless
  `test/oracle/differences` lists it, as a listed one that is gone
  already did; the file lists the 109 that were unlisted (224 in all),
  each classed `ref-gap`, `prod-strict`, or `core-gap`, and
  `test/cli/oracle_differences.sh` checks both failures.
- **`oracle.trig`** checks Trig with the reference checker when `TRIG`
  names a checkout or `~/Data/Code/trig` exists, held to `differences`
  and `rejections` under the program name `trig`: it decides 10,275 of
  Trig's functions and rejects none. A task's waited result narrows
  the views it holds through a write view, as Core sentence 7 says.
- **Cases for 18 blocks of `src/emit.zig` no test reached,** found by
  a coverage run, each clean under `RIG_SANITIZE=1`; and
  `ownership-last-use.rig.test`, the views that end at their last use
  and the eight that must stay rejected.
- **The runners take their parallelism without `$CPUQ_CORES`:** each
  command a case runs starts as `cpuq run -- CMD` where `cpuq` is on
  `PATH` (`RIG_NO_CPUQ=1` starts them plain), and a script marked
  `# cpus: N` with N above 1 runs outside the pool.

- A change to the release allocator, the scheduler, or another path only
  a release build takes passes a release Trig before it merges (AGENTS.md,
  "How a change is made"): Trig's `tools/release-check SHA BRANCH` builds
  Trig in release on the Rig under test and checks its output against
  tsc on 26 projects. Trig's light gate runs a debug Trig, which never
  uses the release allocator.
- The test runner tells a case ended by a signal from one that ran past its limit: "killed by signal SIGABRT (6) after 0.3s", or "timed out after 120s", where both said "timed out".

- `tools/jiff-oracle/` answers generated date, time, and zone cases
  from Jiff 1.0.0 and its bundled 2026f zone data alone, for the datetime
  library to match line for line; `test/cli/jiff_oracle.sh` checks it
  against Jiff's own test values and skips where there is no Rust
  toolchain. `tools/gen-tzdb.py` generates the zone tables from Jiff's
  bundle and checks them (`--check`), and `bench/duration/` times
  `Duration`'s two candidate layouts call by call.

- The scheduler's unit tests assert what holds however late the system
  runs a thread, not how soon. Two tasks that answer each other over a
  socket each wake the other into their own worker's run-next slot,
  waking no worker (`sched.WakeCount`); which worker runs a woken side
  is a race between pollers, which a debug build or a loaded machine
  tips toward two workers. A test that leaves work to an idle worker
  waits until that worker sleeps; the blocking pool's tests count the
  calls inside at once rather than time them; the moves a heap test
  needs are made, not hoped for (`testMove`); and a wait on a full
  socket buffer tells room that late bytes made from readiness with
  none. The tests of an idle worker woken for a busy one's descriptors
  or timer assert that it slept and then ran the fiber; a 10 s limit
  only ends a broken run. The tests of a maker that leaves its task to
  an idle worker repeat until a round finds that worker asleep, as one
  between its search and its sleep counts as busy.
- Tasks made in turn and waited for in order start on the idle workers
  because the switch to the first wakes one for the others
  (`sched.spread`): a unit test counts that wake and asserts the others
  start while the first, which makes no yield check, still runs. It
  replaces `test/cli/spawn_wake.sh`, which required them to start
  within 300 µs, a bound a loaded machine's late threads miss.
- Builds, Swarm runs, and timing share each machine through cpuq,
  which replaces `tools/heavy`, `tools/mac-claim`, and `tools/low`
  (AGENTS.md, "Machine-specific practice"): a build is a `cpuq run`, a
  suite runs under `cpuq run --driver` with each case a `cpuq run` of
  its own, and timing on the Mac runs under `cpuq drain`. Every command
  `test/rig.rip` and `tools/baseline` start runs with none of git's
  variables that name a repository (`GIT_DIR`, `GIT_WORK_TREE`, and the
  rest), so a script that makes a scratch repository of its own never
  writes into Rig's.
- `pup-slot state` prints `running=R`, the builds not paused, and
  `late=L`, the builds its guard paused after the slot opened, beside
  `paused=K`; a board race with any running is void (decision 14). A
  board slot's guard looks for new builds every 2 seconds (an ab slot's
  every 10).
- `tools/pup-slot` opens and closes pup's timing slots (`open NN
  MINUTES board|ab LABEL`, `close`, `status`, `state`), pausing builds by
  PID and resuming the same PIDs. A board slot pauses every build and
  opens only with no build over 2 GB resident and 64 free 2 MiB blocks
  after compacting; an ab slot lets builds pinned to E-cores 12-19 run.
  Neither pauses a running test suite; a board slot never pauses a
  running correctness build, and a board run past 45 minutes leaves a
  15-minute window when one waits (release-slot's
  `TRIG_RELEASE_CLASS=correctness` files); every wait
  gives up after 45 minutes (exit 75); each open and close is a line in
  `/zfs/trig-pup/slot-tools/slots.log` (`test/cli/pup_slot.sh`, which
  runs on Linux).
- `test/cli/agree.sh` fails on macOS when `lake` is missing, and says
  it skipped on stderr elsewhere; it fails, too, when fewer programs
  than its floor (22) are in λRig's scope, or when lrig writes a line it
  does not know.
- The reference ownership checker (`bin/rig-oracle`) checks the task
  rules of its own: a task keeps what its call lent to write as a write
  loan, and a task carrying one moves only into the binding that names
  it and into its wait or cancel (its new rule T2); no Cell, Signal,
  owned closure, actor's value, or channel holds a task. It decides a
  method of an actor's value called through its handle, which reads
  the handle (its `!` lends nothing, and its task keeps none of the
  handle), and the arms of `task.select`, which stay lent and taken
  until the select returns, and reads an element method such as
  `xs.sum()` as reading its self. Verdict tests state each task rule.
  Its floors rise by what it now decides (159 functions of the
  tests, 40 of the docs).
- The reference ownership checker (`bin/rig-oracle`) agrees with the
  compiler on a closure literal lent to a call, whose result carries the
  loans of what the closure captured, and decides the flow of sets of
  tasks: `!ts.add`, `>ts`, a closure holding a set or another value with
  a `drop` body, and a generic instance at a task or a set. Its floors
  rise by what it now decides (59 functions of the tests, 10 of the
  docs).
- The reference ownership checker reads a value written through a write
  view of plain data out of the view that gives it (`w = ?a` writes an
  `Int`), where it reported a view leaving the function, and rejects a
  consuming method called through a view or through a box of a read
  view (C7).
- `tools/stack-census.py` reads a preempted Mach-O program's code in
  `__rig_text`, which carries no instruction attributes, so bench/tasks'
  release build on the Mac has 6 of its 9 task types bounded, where it
  had 1. It resolves a call through a `FnRef` to the thunks of that
  FnRef's type, a fact it checks in the runtime's source, and leaves out
  `clone`'s child branch, which runs on the new thread's stack. Four
  under-counts are gone: a pointer the linker wrote out whole read as a
  fixup, two `__const` sections joined at the wrong addresses, a
  function's address spilled to the stack trusted after a store or call
  that may have written it, and a spill read at its offset from a moved
  sp. `test/cli/stack_census.sh` tests each rule.
- The core suite, `swarm test/rig.rip`, runs the scripts of `test/cli`
  and the probes of past reviews (`test/rig/probes-*.rig.test`) too, so
  a change that breaks one fails its gate; `cli` and `probes` run them
  alone.

### Docs

- [docs/design/reactivity.md](docs/design/reactivity.md) plans
  reactivity as a library, `std.signal` (`Signal`, `Computed`,
  `Effect`), never syntax, and says what must be true before it is
  built.
- STD's "Table and Slot" teaches a store of several Tables of one `n`:
  one Table gives each id by `push` and the others are written at it,
  a slot of any of them reads with no test, and their lengths need not
  agree. It keeps one store per owner of many records, not one per
  file, since each Table touched takes at least a page.
- Places and views replace lend and loan. A sigil on a place (a
  variable, a field, or an element) makes a read view or a write view;
  any view leaves its place read-only until its last use, and a write
  view of an ordinary value leaves it unusable; a cell, a `Cell` or a
  value that holds one, is left read-only even by a write view. CORE's
  preface is "Places and views", §4 is "One view table", and the
  messages name the act and the view that blocks it: "cannot change `v`
  while a read view of it is still in use". No program is accepted or
  rejected differently, and the emitted Zig is the same; tools and
  editors that match message text see the new wording.

- The concurrency docs' benchmarks are measured with `--release` on the
  Mac (docs/launch/benchmarks.md, docs/CONCURRENCY.md, the launch post
  and FAQ): `fanout` is level with Tokio and Go, a sleeping task holds
  17.1 KiB on a dense stack, an idle HTTP connection less than hyper's
  and Go's with page tables counted for all three, and loopback round
  trips and fork-join trail Tokio and Rayon. The x86-64 Linux figures
  are measured with `--release` too, all three runtimes on the same
  cores: a sleeping task holds 5.2 KiB, and the HTTP server answers
  592,000 to 846,000 requests a second against hyper's 473,000 to
  486,000 at its best worker count, spending more CPU on a request but
  keeping more cores busy.

- The docs, std, the examples, and the benchmarks write a self sigil
  short wherever it applies, `!c.read(!buf, 4096)!`, `?p.dist(q)`,
  `<conn.close()`; the long form stays only for a write call whose
  `Bool` value is used and for an assignment's target, as SYNTAX "Self
  sigils" asks. The emitted Zig is the same.
  `tools/drop-write-parens.py` drops the parentheses of `?` and `<` as
  well as `!`, and of a `for` source, leaves an assignment's target, and
  with `--md` rewrites the ```` ```rig ```` blocks of Markdown files,
  each program checked on its own.

### Runtime

- **A class's first blocks share a page** (`alloc.nextCarve`): a heap's first blocks of each class of at most 4 KiB take 8 KiB of a page its classes share, where each such class took a 64 KiB page of its own, so a heap's first blocks of its 56 such classes take 7 pages where they took 56. A light heap, as each of Trig's workers on a small project, then keeps to one segment and faults in fewer 2 MiB huge pages it does not fill: On pup, Trig's peak memory on Compiler is 11% lower at four checkers and 13% at eight, with date-fns, supabase-studio, and mikro-orm unchanged and no project slower at one, four, or eight checkers. No trim gives back a page several classes share.
- **Workers keep to one thread of each core while they are no more than the cores** (`sched.placeWorkers`, Linux): as the workers start, and each time their number rises, every worker's thread runs on one thread of each fast core when the workers are no more than the fast cores (`task.cpus().fast_cores`), else on one thread of each core when they are no more than the cores. The kernel, placing threads as they wake, at times left two busy workers on one core's two threads for a whole run; now no two can share a core while a core is free, and each may still run on any CPU of the set, so the kernel moves it off one another program keeps busy. Past the cores the workers keep the whole mask. On pup at nuxt with four checkers on six P-cores, Trig's check is 10 ms faster and its wall 17 ms, its worst run 516 to 499 ms; eight checkers, beyond the cores, are unchanged.
- **HashMap's lookups carry no safety test its invariants rule out** (`src/unordered.zig`). The shift is a `u6`, so finding a home group no longer tests that it is below 64. A slot's index from its group and lane, a matched slot's address, the slots' unwrap, and the counts a take lowers go untested in release, as the table's invariants keep each in range; a debug build still tests every invariant. The prelude's entry index reaches the table by a bit cast, which a debug build's index test covers. A take clears its lane by writing its group whole, so the next probe's load of the group is not held up by a byte's store. bench/hash's guard runs 15 to 32% fewer instructions on HashMap's hits, walks and turnover; on an M5 and on pup its hits are 10 to 35% faster and its removes 10 to 50% faster.
- **A heap's waiting Tables ask for huge pages in one call** (`alloc.askWaitingTables`): a Table reserved on a heap that does not do the program's work alone waits for its heap's next take from the system, and the waiting Tables then ask together, in one `process_madvise` a batch, where each asked with a `madvise` of its own as it was made. Each such call holds for writing the lock every thread's faults in the mapping wait on. Trig's four checkers on nuxt asked 208 times as they were made.
- **A trim gives back its pages in one call** (`alloc.Batch`): a sleeping worker's trim of its heap gives back its free spans' pages, its kept blocks' pages and its wholly free class pages together, in one `process_madvise` of the process on Linux (6.15 and later; a `madvise` a range before), where it made a `madvise` a range. Each call that drops pages interrupts every other core running the program to flush its TLB, so the cores still working take one shootdown a trim. On Trig at eight checkers (nuxt) the trims' flushes fall from 190 to 260 a run to the trims' own 8 calls, and the TLB shootdowns the cores take by 8 to 13%; on webpack at four checkers by 21%.
- **Frees of another thread's small blocks go to their heap a batch at a
  time** (`alloc.Heap.freeSmall`): a block of at most 1 KiB freed on a
  thread whose heap did not make it waits on that thread's heap, in a
  slot per class, with others of its heap, and up to 16 go onto the
  owner's remote list with one compare-and-swap, when the slot is full,
  when a block of another heap takes it, or when the thread trims or
  ends. A value made on one worker and dropped on another took a
  compare-and-swap per block. On Trig on pup the remote compare-and-swaps fall by 75% on webpack at
  four checkers and by 59 to 63% on nuxt at four and eight, and the
  allocator's cycles on webpack by 21%, with CPU time and peak memory
  unchanged.
- **An allocation fetches the line of its class's next free block** (`alloc.prefetchNext`): the free list's new head is prefetched for writing as a block is handed out, so the next allocation of the class does not wait on memory for its link. On Trig at four checkers (pup, P-cores) the allocator's own cycles are 6 to 17% fewer.
- **A dropped Table's range keeps its advice for huge pages** (`alloc.unreserveTable`): on Linux it is no longer advised for small pages again as it is given back, which changed the region's mapping under the lock every running thread's faults wait on; a Table that takes the range when no 2 MiB blocks are spare asks for small pages then (`reserveTable`). On Trig at eight checkers the advice calls at a drop fall from 380 a run to 2.
- **A large block that shrinks keeps its place** (`alloc.shrinkLarge`):
  a span gives the units past its new length back to its heap as a free
  span, joined with the free span after it, and a mapping of its own
  gives its pages past the new length back to the system, where the
  release allocator copied every shrink into a new block. `List.fit`
  and `String.fit` (a file read into room it did not fill) so cut a
  large buffer with no copy.
- **std.text's search compares 32 bytes at a time past a text's first 256 places on x86-64 with AVX2, and 64 with AVX-512BW** (`step_lanes`, one step routine whose width std/text.zig chooses by target from bench/text/sweep.zig's measurements; bench/text/README.md, "The sweep"). Shorter texts and aarch64 run the code they ran. `far`'s first step compares 16 bytes, so a match there costs no more than before, and its pair of needle bytes is made in registers once its indexes are chosen. On pup, against 16-byte compares throughout, a search is 10 to 26% faster over 1 KiB, 31 to 35% over a 4 KiB miss, and 12 to 39% over the whole of lib.dom.d.ts; texts of 320 to 384 bytes run from 4% slower (one row, on an E-core) to 11% faster.
- **An actor's method run from its mailbox is stopped by a signal:** the
  runtime's functions that run a method (`callAs`, `actorCall`, the
  mailbox's `Call.run`, and `actorSpawn`'s task) lie in the program's
  section. A method small enough that Rig emits it `inline` was inlined
  into the mailbox's `Call.run`, outside that section, where a
  preemption signal is declined, so a long method a busy actor's runner
  ran held its worker past every timer: a 20 ms sleeper beside one woke
  after 41 to 54 ms. `test/cli/preempt_cover.sh` checks the mailbox
  path, and `test/cli/preempt_section.sh` that no runtime function holds
  the program's code.
- **`main`'s stack is mapped as a task's:** the 64 MiB every task is
  promised and 1 MiB more, address space only, so `main`, while it has
  used no more than that, runs an idle actor's method with no proven
  bound inline, as a task does, and a fork it waits for that needs a
  large stack. With 64 MiB it never had a whole task's stack left, and
  each such call went to the actor's task as a message: 499 calls of
  Trig's file system cache on Material UI at one checker, from 104 to
  146 KiB deep, of 120,885, which made it 2.5% slower on pup.
  `test/cli/actor_inline_room.sh` checks both sides from `main`.
- **A task's record is written once:** a task made on the heap is
  filled where it lies, as before the fork's record moved into its
  maker's frame, where it was built by a call and copied in, through
  the stack: a spawn took 5% more instructions and 15% more L1 data
  misses on pup, bench/tasks' spawn 7-16% slower. 30 runs of its waves
  take 3.41 G instructions on the Mac, against 3.49 before the fix and
  3.38 before the fork's record. Only a fork runs on its waiter's stack
  (`sched.runHere`), as the design has it: a task held in a set,
  returned or stored is waited for as a fiber of its own. A task that is
  not a fork wakes through `wakeMade`, called rather than pasted into
  `spawn`, which it had made five times its size; and the flag a fork's
  cancel sets reaches `runHere` from its waiter, not from a field of
  every task's record, which is 448 bytes again where it had grown to
  464 (bench/tasks' spawn, one cache line fewer).
- **On the Mac a sleeping worker waits with no first deadline:** a
  worker holding descriptors no longer waits first for at most 20 µs
  (`settle_wait`). macOS wakes a thread from such a wait sooner, which
  made bench/net's connections faster, but its ping-pong was 7% slower
  than Tokio's for it: ping-pong is level with Tokio's now (14.6 µs a
  round trip against 14.8), echo stays ahead. Only while a task waits
  for a connection it makes to finish does the first wait end within
  20 µs (`sched.connecting`), so connect is as fast as before (51 µs a
  connection, where it took 58 without it; Tokio 63).
- **On Apple silicon a task's record is taken a line at a time:** with
  more than one worker, `spawn` zeroes the record's whole cache lines
  with `dc zva` before it fills them (`sched.claimRecord`). A record
  comes back from its maker's free list holding the lines its runner
  last wrote, often on the other cluster, and the fill, field by field,
  read each back first: at ten workers on an M5 bench/tasks' spawn took
  140 to 190 ns in most runs, and takes 100 to 122 (95 to 130 before
  the fill moved in place); one worker is unchanged.
- **A burst of tasks goes to the ring:** a task made while every "run
  next" slot is full takes the newest's slot and moves the newest to
  the ring, until its maker has made four tasks that so moved one since
  it last slept in a wait; after that, while the slots stay full, a task
  it makes goes to the ring's tail (`sched.wakeMade`,
  `Fiber.made_spills`): one locked store a task where it took two, and
  the workers woken for the burst steal half the ring at once. A burst
  of up to eight tasks that starts with the slots empty, as Trig's
  eight checkers, keeps its first three and its newest in the slots, so
  a maker that waits for the burst in the order it made it finds the
  first there and hands it its worker. Sending every task of such a
  burst to the ring's tail had raised Trig's peak memory on mui at eight
  checkers by 5.3-6.1% on pup (CPUs 0-11); with four placed in the slots,
  it is level with the placement before (1156 MB, against 1159 MB with
  the ring's tail never used and 1235 MB with it always used, medians of
  15 rounds). Moving the oldest to the ring instead of the newest had put
  the burst's first there, where a thief took it before its maker's
  wait, and the maker slept while its worker ran the burst's newest: at
  eight checkers on CPUs 0-11, two of them to a core on two of pup's six,
  Trig's check lost up to 12% (slot 731, 11 rounds: with the first kept
  in a slot, Compiler takes 0.888 of the time, Compiler-Unions 0.893,
  next-packages-next 0.903, storybook 0.956; summed over sixteen
  projects level at one, two, four and eight checkers, against an A/A
  of 1.000 to 1.016, and peak memory 0.985 to 1.001). A task's record is cast from its block with no check of its
  alignment, which the allocator proves (`alloc.allocRecord`).
- **A task's record finds its class at compile time:** `allocRecord`
  and `freeRecord` take the record's size and alignment as constants, so
  a spawn and a task's free look up no class (`classAligned` had taken
  2.3% of spawn's cycles on pup at twelve workers), and `allocRecord`
  takes a block from the class's free list itself, calling the heap only
  when the list is empty. On pup bench/tasks' spawn takes 103 ns, where
  it took 131 (21% faster), and hog 19% less; a spawn alone takes 78.8 ns
  at one worker, where it took 102.3 (758 instructions, where it took
  969), and 112.5 at twelve, where it took 124.7.

- **On macOS a List that grows past 16 MiB moves its pages:** a large
  block that grows maps a fresh range and takes its old pages into it
  (`mach_vm_remap`), as Linux's `mremap` moves them, where it copied its
  elements into pages that each faulted in; a span that grows past
  16 MiB does the same when it starts on a page. A 16 MiB List doubled
  takes 1.21 ms where it took 2.41 (Rust's `Vec`, 1.19), and fork.rig's
  qsort at 10 workers 5% less time; peak memory is level
  (docs/history/records/2026-11/list-grow/).

- **A fork its waiter reaches unstarted runs on the waiter's stack:** a
  task not yet started that is next on its waiter's worker, at a `>t` or
  the drop that waits for it, runs on the waiter's own stack and fiber
  when the room left there is at least what its own stack would give
  it: a dense stack's for a task that fits one, else a whole task's
  stack, which a task's stack keeps while it has used no more than its
  extra 1 MiB (`sched.runHere`, `roomFor`). No stack, no switch, and no
  fiber of its own: the task's state is swapped into the waiter's fiber,
  all but its stack guard. Where the room is short the wait hands off as
  before, so no stack runs short: `main`'s 64 MiB never has the room, so
  the forks `main` waits for hand off, one a level of a fork-join's
  spine. A cancel of a task run inline reaches the fiber running it
  (`Fiber.host`), and its next wait passes the cancel down to each level
  whose waiter is canceled (`passCancelDown`,
  formal/Models/InlineCancel.lean); a task started under a canceled
  waiter starts canceled. A panic ends the levels one at a time, from
  the innermost out, each as a task that panicked on a fiber of its own,
  up to an isolate begun at that level (`Isolate.at`). A deadlock's
  message names each task run inline on the way as `a task`, as before.
  A wait with a deadline and a deterministic run run nothing inline.
  `RIG_SCHED_STATS=1` counts the tasks run inline (`inlined`).
  On the Mac (fork-order's fork.rig at three code placements, fork3.rig,
  paired medians over 10 to 16 rounds, against #1171): a join with no
  work costs 31 ns at one worker, against 63 (`nil`; Rayon 10); psum at
  one worker 6.9-7.4 ms, against 7.7-8.1 and Rayon's 8.2; qsort at one
  worker 143.9-145.4 ms, level with #1171 and 7-9% faster than Rayon, at
  the same 502 MiB peak; both level at 10 workers. bench/tasks' chain is
  54% faster than main's (46% faster than #1171's); its other rows,
  bench/actors and bench/net level (records/2026-11/free-fork-join/inline.md).
- **A yield check leaves a worker's own forks to the slice:** in a build
  with yield checks (a program with local tasks, a target with no
  preemption by signal), a check yields to its worker's own queues only
  when a fiber that is not a fork waits in some worker's slots or ring,
  pinned or global work waits, or a worker sleeps or searches; forks
  alone, with every worker busy, wait a slice, 10 ms, as the monitor
  leaves them (`sched.ownWorkWaits`). A fork-join so goes on
  depth first, its waits taking its forks back, where it yielded to each
  fork as it was made.
- **A worker started ahead holds a few small pages, not a huge one:**
  the first segment a worker takes as it starts with `main` keeps small
  pages for its first 2 MiB and asks for huge pages for its second
  (`alloc.startSmall`), where it faulted in a whole 2 MiB huge page for
  each worker. On pup at 12 workers, peak memory returns to what it was
  before the workers started early: a program of two tasks 35.1 MiB
  (57.9 with the huge page, 35.1 before), bench/tasks 5.5 MiB (25.1,
  15.6 before), its `idle` 2.4 (25.1, 2.3 before). psum at 12 workers
  stays at 3.9 ms against Rayon's 4.6-4.7; fork.rig, Trig's
  `task.workers` programs and one-worker runs are not affected
  (docs/history/records/2026-11/early-memory/).
- **A fork's record lies in its maker's frame:** a task the compiler
  records as a fork (`task_record`: `t = f(x)&`, waited for in the
  block that binds it) is made in a slot of its maker's frame and
  started there (`sched.frameRecord`, `startAt`), with no allocation and
  nothing to free; the record counts in the frame's size. Whoever runs
  the fork leaves it on its isolate's list, its last access being
  `Done`'s ended, and whoever reads ended takes it off under the
  isolate's lock: the maker at its join or drop, or the isolate's
  stopper once a panic left the maker's stack to it
  (formal/Models/FrameRecord.lean). Taken off at the fork's end, as a
  heap record is, a stopper could give that stack back before the
  fork's last writes into it; a sanitized seeded run of the new isolate
  case faulted on 18 of 20 seeds that way (test/cli/frame_record.sh,
  concurrency-isolate).
  On the Mac (fork-order's fork3.rig, paired medians over 20 rounds),
  a join with no work costs 55 ns at one worker, against 62 with the
  monitor's change alone and 68 before it (`nil`, 11% faster); psum and
  qsort, and bench/tasks, actors and net, are level, but for
  bench/tasks' chain, 12% faster.
- **The preemption monitor leaves forks to the slice:** a fork, a task
  bound by `t = f(x)&` that stays in its maker's frame and is waited for
  there (`task_record`), no longer counts for the monitor's two looks
  50 µs apart, which stop a fiber whose worker queued work at both with
  none started between. Every other task, one added to a `Tasks` set,
  returned, stored, or moved, and std's connections, and every fiber
  woken, yielded, or stopped, keeps that bound. Forks still count for
  the 10 ms slice, and count for the two looks too while a worker sleeps
  or searches, so the stop that moves a maker still spreads a fork-join
  over idle workers. A fork-join's own forks wait in its queues all the
  time it runs, so on one worker it was stopped every 100 µs and the
  monitor woke every 50 µs; now it runs unstopped and the monitor looks
  once a millisecond (test/cli/preempt_forks.sh).
  On the Mac (fork-order's fork.rig, paired medians over 24 rounds),
  qsort at one worker is 15% faster, 139.4 ms against 163.1; psum at
  one worker and both at 10 workers are level, as are bench/actors and
  bench/net.
- **An actor's method runs inline only with the room its own task
  promises it:** a call that finds the actor idle runs the method on
  the caller's stack when that stack has as much room left as the
  method proves it takes (the bound dense stacks use, now recorded for
  each call), or a whole task's stack when it proves none. It ran inline
  with a quarter of a stack left, 16 MiB, so a method recursing past
  that overflowed when it found the actor idle and ran when it did not.
  A task's stack holds 1 MiB past the 64 MiB every task is promised,
  address space only, so a task that has used no more than that still
  runs any method inline. The room is the promise, so a method with no
  proven bound that needs more than 64 MiB may overflow inline where
  its own task, with up to 1 MiB more, would run it.
- **A thief and a ring's owner never both take one fiber:** a thief
  copied half a ring and claimed it by moving the head, a claim that
  checks only the head, while the owner taking back its newest
  (`>t`, since the ring join) took without one when more than one was
  left; an owner that took back two while a thief stalled between its
  copy and its claim ran a fiber the thief also ran, and left the head
  past the tail. A thief now holds the ring's `stealing` flag from
  before it reads the tail until after its claim, and the owner leaves
  the fiber while the flag is held. psum, qsort and bench/tasks are
  level on pup.
- **A handoff's own stores take no fence:** `>t` on a task it runs at
  once (`handoff`) writes the waiter's wait and the task's end record
  with release and relaxed stores where they were sequentially
  consistent, which x86 makes an `xchg` each; only the steps that race
  (the slot or ring take, the waiter's marking, its claim) stay
  sequentially consistent, as does the wait word of a wait a cancel can
  end. A join costs 71 ns at one worker on pup, against 86 (`nil`, a
  fork-join of 4,095 joins with no work, 17% faster); AArch64 stores
  the two orders alike, so the Mac is level.
- **The workers start as `main` starts:** a program that makes a task
  and never names `task.workers` starts its workers as `main` starts
  (its root declares `__rig_start_early`), where they started at the
  first task; one that names `task.workers` starts them at its first
  task, as before. Each worker started ahead takes its heap's first
  segment as its thread starts, so that page's first fault (2 MiB zeroed
  on Linux, where the heap asks for huge pages) falls before the work
  rather than on the worker's first task. They sleep until that task, which then spreads to workers that
  run rather than to threads still starting. A process's first parallel
  pass is faster for it: on the Mac (the fork-join board's psum, one
  pass a process, paired medians over 38 rounds) 5% faster at 10 workers
  (2.35 to 2.25 ms, 35 rounds of 38), level with Rayon where it trailed
  by 4%; one worker and qsort are level. A program that makes no task
  starts none, as before; one whose tasks are never reached pays about
  0.1 ms for the threads' start. A deterministic run starts none, and a
  batch's programs start theirs at their first task.
- **A fork-join takes back its own tasks from its ring:** `>t` on a
  task that has not started and is the newest in its worker's ring (a
  fork-join's halves made past the four run-next slots, waited for in
  turn) takes it back from the ring's tail, as a Chase-Lev owner pops,
  and runs it by handoff, as it runs one still in a slot. A waiter that
  parked there left its stack held while its worker ran the ring's
  oldest task, a bigger subtree; the walk now stays depth first, as
  Rayon's `join`. The take counts as a fiber started for the preemption
  monitor, as the park it replaces did, so a fork-join that takes back
  its own tasks is not stopped every 100 µs for them. On the Mac
  (bench/fork, paired medians over 20 rounds) psum is 1.6-2.0% faster at
  10 workers and 7-8% at one; bench/tasks and bench/net are level.
- **On the Mac every socket waits in one poller:** worker 0's, wherever
  it is registered from, as `http.serve`'s connections share their
  acceptor's. With a kqueue a worker, every worker was woken by its own
  sockets and looked at every other's kqueue as it went to sleep, 9.0
  system calls a round trip on bench/net's echo; with one, 4.5. Echo is
  19% faster, 6% faster than Tokio; ping-pong and connect are level.
  A busy worker's turns and checks look at worker 0's poller where they
  looked at their own, so a recursion on worker 0 holds back no socket
  while the other workers are busy. Linux keeps a poller a worker.
- **On the Mac, worker 0 keeps its sockets' work while its tasks are
  short:** while fewer than a tenth of worker 0's tasks run 20 µs or
  longer, a worker going to sleep does not look at its poller unless
  its present task has run 20 µs, and the tasks one batch of its own
  events makes ready, past the first, wake no worker for 50 µs, which
  worker 0 reaches sooner itself than a woken worker would. bench/http's
  closed loop serves 14% more requests a second, 15% more than hyper, on
  40% less of the server's CPU a request; bench/mixed at 100,000 a
  second, where a quarter of the requests hash, runs as before. A batch
  kept past its time while worker 0 runs on is taken by the watcher
  within a millisecond. Linux is unchanged.
- **A task left in a run-next slot as its worker runs another stays in
  sight:** a task a timer, a poller, or a task's end made ready as its
  worker ran nothing took that worker's slot and told no one, and when
  the worker then ran a task from the global queue while another worker
  searched, that one found nothing and slept, and the task waited for
  the running one to stop, however long it recursed: a timer's task
  beside a recursion of 300 ms ran after it. A worker that switches to a
  task while another waits in its slots now sets `sched.waiting`
  (`sched.spread`), so the running task's next recursive check hands it
  on.
- **A timer stays covered when the sleeper woken for it leaves early:**
  a timer earlier than every sleeper's wake kicks one sleeper, which
  sleeps again until it, and the others may sleep with no deadline. When
  that one left its sleep first, popped for work or finding some, the
  timer waited for the next worker to sleep, however long the busy
  workers computed without a loop check: a 10 ms sleep beside a fiber
  that recursed for half a second took half a second. A worker leaving
  its sleep now kicks a sleeper for the earliest deadline unless one
  wakes by then (`sched.passTimers`), and the sleep takes 10 ms.
- **A busy worker's sockets stay watched when the sleeper kicked to
  watch them leaves early:** a worker that woke holding descriptors
  kicked one sleeper to watch every poller, and the others, having found
  no busy worker holding any, slept with no timeout. When that sleeper
  left its sleep first, popped for work or finding some, or when a busy
  worker took its first descriptor, no worker watched, and an event on
  the socket of a worker that computed without a loop check waited for
  the computation to end. A worker leaving its sleep now kicks another
  sleeper while none watches and a busy worker holds descriptors
  (`sched.leaveSleep`), and so does a busy worker that took its first
  descriptor, at its loop's next turn: the event is seen within the
  watch's millisecond.
- **On the Mac a look at a poller returns at once:** every kqueue call is
  `kevent64`, and a look passes `KEVENT_FLAG_IMMEDIATE`, where an empty
  zero-timeout `kevent` cost about 12 µs and a context switch; it now
  costs 0.16 µs and none. A worker whose poller holds descriptors, and
  whose last wait ended with work within 50 µs, first waits at most
  20 µs with that near deadline, since macOS wakes such a wait about
  2 µs sooner. On the Mac an HTTP request costs 12.5% fewer cycles
  (8.4% under the mixed load), connect runs 5.3% faster and ping-pong
  1%; the trade, accepted by the owner: bench/net's echo runs 3.8%
  slower, the look's old short wait having picked up a busy worker's
  events on the way to sleep. Linux is unchanged.
- **A batch of events wakes one fiber locally and leaves the rest to be
  stolen:** of the fibers one look at a poller (or one firing of timers)
  makes ready, the first takes the worker's run-next slot and the rest
  go to its ring, where an idle worker takes them at once, where before
  they waited in run-next slots that others reach only after 3 µs. A
  steal copies straight into the thief's ring, and a look at a poller
  fills no stack buffer first. The last searcher to find work wakes
  another only while other work waits (`sched.workPending`), and
  formal/Models/Sleep.lean models both (`workPending`, `spread`). On
  pup, an HTTP request costs 4-5% fewer cycles (3-9% fewer than
  hyper's), and ping-pong and echo run 2-7% faster; on the Mac a
  request costs 8-9% fewer cycles. The trade: the one-core HTTP
  ceiling at saturation is 0.05-0.3% lower, about twice the noise a
  change of code layout makes.
- **A sleeping worker that trims its heap has another watch its
  descriptors:** out of its wait while it gives its heap's free pages
  back, it counts as awake, and passes the watch on or has another
  sleeping worker take it (`sched.leaveWait`), so an event on its
  poller meanwhile waits no longer than a watch's 1 ms while another
  worker sleeps. With every other worker busy, it waits until the trim
  ends, as before, since busy workers look only at their own pollers.
- **A worker going to sleep never blocks writing stdout.** Before it
  waits in its poller it writes only what stdout takes at once of what
  `print` buffered, and what is left is written as stdout has room,
  watched for writability on that worker's poller. A server whose
  stdout was a full pipe, whose reader waited for its answer on a
  socket before reading, could block in that write and never see the
  connection; it answers now. A pipe takes `PIPE_BUF` bytes at a time
  while it polls writable, a socket what fits (on macOS, which ignores
  `MSG_DONTWAIT`, its low-water mark at a time), a regular file or
  `/dev/null` everything; a terminal is still written a line at a time
  by `print`, and a `print` that fills the buffer and the final flush
  still write everything. A program that makes no task does the same
  in its waits on a socket and its sleeps, which also poll for stdout's
  room while bytes are left, so it too answers with stdout full.
- **A program started with stdin, stdout, or stderr closed gets
  `/dev/null` there**, opened the way it is not used (stdin for writing,
  stdout and stderr for reading), as the C library does for a
  set-user-ID program: no socket or file the program opens takes their
  numbers, so a `print` can no longer write into a socket the program
  opened, and a write of a closed stdout still fails with "stdout: not
  open for writing".
- **A program's first parallel call starts faster:** at the first task
  `main` starts worker 1 alone, which maps 16 stacks (address space,
  untouched) for itself and each worker after it, and then starts them
  and the monitor. `main` waited on nine thread starts, and the stacks
  were mapped as the work spread, where macOS serializes each mapping
  among the threads starting and running. psum's first call on the Mac
  is 10% faster (2.230 ms at the median, from 2.486), 0.22 ms over a
  warm call where it was 0.45, against Rayon's 0.12
  (docs/history/records/2026-11/concurrency-startup). Workers still
  start at the first task, and a program that makes none starts none.
  A program that ends while worker 1 is still starting the others
  starts no more, so an `os.exit` right after the first task tears down
  as one later does.
- **`sort.sort` of integers sorts by ipnsort** (Rust's
  `sort_unstable`: a branchless cyclic Lomuto partition on a recursive
  pseudomedian, the elements equal to an earlier pivot split off,
  sorting networks of 9 and 13 with insertion and a bidirectional merge
  for 32 elements or fewer, heapsort past 2 log2(n) unbalanced
  partitions), in a kernel written in Zig (std/sort.zig). On the Mac
  every Int row of std-sort's board is faster than pattern-defeating
  quicksort, from 1.7 times as fast (sorted input) to 12 times
  (reversed, 16 elements); random Ints of 256 to 2^20 elements are
  within 3% of Rust's `sort_unstable`, and 16 random Ints sort 2.2
  times as fast as Rust's. The kernel keeps the rules of the program's
  loops: its code lies in the program's section, where a signal
  preempts a task, and where yield checks run it checks every 16,384
  elements it handles, so a long sort keeps no other task waiting. With
  bench/fork's merge-back written with `extend`, as its Rayon twin
  writes it, qsort of 2^22 Ints is 15% faster at one worker and 6 to 7%
  faster at ten
  (docs/history/records/2026-11/concurrency-bench-remeasure/).
- **`sort.sort` sorts by pattern-defeating quicksort where equal
  elements are the same value**: numbers, `Bool`, text, plain enums,
  and the optionals, arrays, objects, and enums made only of these whose
  header derives `Ord`. There no program can tell equal elements apart,
  so the order quicksort leaves them in is unseen, and `sort` stays
  stable in meaning. It compares with `<` inline, allocates nothing, and
  takes O(n log n) comparisons at worst and O(n) on sorted or reversed
  input. On the Mac, against the merge sort `sort` used before, every
  row of 16 to 4,194,304 elements is faster: random Ints 2.1 times as
  fast at 16 elements, 6.0 times at 4,096, and 10.3 times at 4,194,304;
  random text 1.3 to 2.6 times; random objects 1.1 to 8.2 times; and
  sorted, reversed, and 16-valued input from 7% faster (16 reversed
  Strings) to 24 times as fast (a million Ints of 16 values). Against
  Zig's `std.sort.pdq` given whole-value swaps and built the same way,
  it is level or faster on 65 of the 72 rows and at most 10% slower
  (reversed Ints). A type
  with an `order` of its own, whose equal values may differ, one holding
  a handle, and `sort_by` and `sort_by_key` sort by the stable merge
  below (docs/history/records/2026-11/std-sort/).
- **`sort.sort_by`, `sort.sort_by_key`, and `sort.sort` of a type with
  an `order` of its own sort as Rust's `sort` does** (driftsort, by
  Orson Peters and Lukas Bergdoll): natural runs of sqrt(n) elements or
  more kept, a strictly falling one reversed, and merged in powersort's
  order; input without such runs sorted by a stable quicksort that
  partitions through a room, in pieces as large as the room, and splits
  off the elements equal to a pivot (O(n log k) for k distinct values);
  32 elements or fewer by sorting networks and insertion, 20 or fewer
  by insertion. The room holds half of the slice or, while it takes at
  most 8 MB, all of it: one allocation, none for 20 elements or fewer
  or for input in order or strictly in reverse; out of memory panics,
  as at any allocation. The algorithm is in std/sort.rig; the loops
  that move elements between the slice and the room while they compare
  them are std/sort.zig's, which check the range they are given and run
  unchecked inside, each element moved exactly once whatever the
  comparator answers. The sort is inline throughout, so the comparator
  is inlined into it at each call. It replaces insertion runs of 20
  merged in place by rotations. A natural run is scanned four steps a
  turn. On the Mac, against that merge sort, random records are 13
  times as fast at a million (196.77 to 15.31 ns per element), random
  Ints 15 times, random text 6.7 times, reversed input 39 times,
  16-valued input 19 to 29 times; against the buffered merge before it
  every row is faster, by 9% at the least. Against Rust's `sort_by`, 58
  of 64 rows are within 2% or faster: random text 1.6 to 1.9 times as
  fast, sorted input 42% faster to twice as fast, reversed input 9 to
  53% faster, random and 16-valued records level; random Ints are 2 to
  6% slower, and 16-valued Ints of 1,024 to 4,096 elements 5 to 9%
  (docs/history/records/2026-11/std-sort/drift.md).
- **Text `<`, `<=`, `>`, and `>=` compare eight bytes at a time**:
  from 8 bytes in common as big-endian words, the last word overlapping
  the bytes found equal (`rig.textLess`), where `std.mem.order` compared
  and branched on every byte; a `Bool` from one compare, which a sort's
  partition takes with no branch. A stable sort of 65,536 random text
  views is 4.3 times as fast as with `std.mem.order`, sorted ones 6.3
  times; `sort` of random, sorted, or reversed text 1.3 to 4.4 times.
- **An integer's `order` folds into one compare where its result is
  tested**: `rig.order` no longer goes through `std.math.order`, whose
  checked `unreachable` kept `x.order(?y) == .less` from becoming
  `x < y`; a stable sort of records by an own `order` on an Int key is
  46% faster on a million random keys.
- **`!xs.swap(i, j)` of an element up to 64 bytes swaps whole values**,
  where `std.mem.swap` moved one byte at a time, which LLVM turned into
  byte shuffles of the two elements: an insertion sort of 16 Ints ran
  two to three times as slow so. A larger element is still swapped in pieces.
- **`<` on an object ordered by its fields** compares field by field,
  the first that differs deciding, a number, `Bool`, or plain enum field
  by `!=` and `<`, without making an `Order` first, which made Zig's
  pattern-defeating quicksort of objects of two Ints 1.8 to 3.2 times as
  slow when tried there.
- **`http.serve` copies no request's text for its handler:** a
  request's `method`, `path`, `query`, and `head` view the bytes read,
  which the handler only reads (`?http.Request`), and only its `body`
  is allocated. A request with a body has its head copied once, into
  one block, before the body is read.
- **`http.serve` writes its answer's head from text made once:** the
  status line comes from a table made when the program is compiled,
  and the length is written digit by digit. The bytes sent are those
  Zig's `respond` wrote. A response whose type holds a CR, LF, or NUL
  is answered 500, where a safe build panicked on a CR or LF. The
  server parses a request's head as Zig's `Head.parse` does, finding
  the header a name means by its length first.
- **`http.serve` reads a request's head in one pass:** finding where
  the head ends, each line's end and colon, CRs and NULs, and the
  target's `?` together, a vector of bytes at a time, where Zig's
  `receiveHead` found the end and `Head.parse` split the lines again.
  The head ends at its first empty line or bare `\n\n`, wherever its
  bytes fall: by where the bytes fell between reads and its vectors,
  Zig's `HeadParser` missed some ends, a bare `\n\n` or one after a
  bare `\n` (`\n\r\n\r\n`), and found some that are none, after a line
  of one byte (`\r\na\r\n`), leaving the headers after it for the next
  request.
  Each line is read as `Head.parse` reads it, with its errors, and a
  head is refused beyond those as Upgrading says (a stray CR, LF, or
  NUL, a length not digits, a Transfer-Encoding not ending in
  `chunked`). A Zig test compares the two on heads generated from
  pieces, each read whole and a few bytes at a time.
- **`req.arg(name)`** compares each pair's start with the name, with
  no split.
- **Loopback round trips make fewer system calls:** a socket read that
  comes back short took all there was, so the next read waits on the
  poller for an edge before it calls, rather than being told EAGAIN (an
  end that came with the last bytes still lets it return at once); a
  kick a look finds stays standing in a flag, so a kick costs one
  system call however many workers look. Urgent data ends the wait, as
  the end of reading does. On Linux bench/net's echo runs 4-6% faster
  and ping-pong 5%, with 40% fewer system calls; on the Mac echo runs 5%
  faster and ping-pong 2%; connect, HTTP, bench/tasks and bench/actors
  are level on both
  (docs/history/records/2026-11/concurrency-loopback/profile.md).
- **A connection reset before it is accepted no longer stops the
  server:** on macOS every socket option on a reset connection fails
  with EINVAL, which Zig's `posix.setsockopt` took for a bug, so an
  accept, a listen, or `batch` on such a connection reached
  unreachable code. std.net sets its options with the system call and
  lets the connection's next read or write meet the reset.
- **A FIFO's reader on macOS sees its writer leave:** `file.read` of a
  FIFO, and a `File`'s reads of one, read without blocking and wait for
  bytes in a poll of at most 64 ms (`rig.net.FifoWait`). A read parked
  in the macOS kernel can miss a writer that opens the FIFO and closes
  it, writing nothing, as the read begins, and wait for good, and
  macOS's poll and kqueue never report the writers gone: plain `cat`
  hangs so in 1 of 300 such rounds on a loaded Mac, and eight readers
  of 500 rounds each hung in 7 of 8 runs, where none now does. The end
  such a writer leaves comes at the next poll, so a FIFO's reader waits
  up to 64 ms longer for it.
- **A `File`'s read of a nonblocking descriptor waits:** on every
  system, a read that finds no bytes on a descriptor that does not
  block, such as a stdin a parent left O_NONBLOCK, waits for them in a
  poll (bounded on macOS, as above) and reads again, as a blocking read
  would, where it failed with `FileError.failed`.
- **A span takes its 4 KiB units and no more:** a large block under
  16 MiB is a run of 4 KiB units of a span segment, its length rounded
  up to whole units, where it was rounded to four buckets a doubling
  and then to 16 KiB units. Trig's `ast.NodeRec` blocks of 34.5 KB take
  36 KiB, where they took 48. On the Mac, Trig's peak memory is 15 MiB
  lower on supabase-studio at one checker (1280 to 1265 MiB) and 14 MiB
  at four, and 6 MiB lower on webpack at one and at four, at the same
  speed. A unit is a quarter of the Mac's page, so there a block aligned
  past 4 KiB is a mapping of its own, and a span gives back to the
  system only the pages wholly inside it.
- **Eight small classes a doubling to 8 KiB:** small blocks from 64
  bytes to 8 KiB fall in eight size classes a doubling, where there were
  four, so a block wastes at most a ninth of itself where it wasted a
  fifth; from 8 KiB to 32 KiB they stay four a doubling, as a class's
  64 KiB page holds only two or three such blocks and the room it leaves
  past them outweighs a finer class. On the Mac, Trig's peak memory is
  12 MiB lower on supabase-studio at one checker and 10 MiB at four, and
  2 MiB lower on webpack at one checker and level at four, at the same
  speed. The fast path is unchanged.
- **An index tests both ends with one compare:** `xs[i]`, `xs[i] = v`,
  `get`, `insert`, `remove`, `swap_remove`, `keep`, and `swap` on a
  List or a slice of elements of at least a byte read a signed index as
  unsigned and compare it once with the length, where a sign test and a
  bound test made two. A negative index still panics with "index out of
  bounds". A length read as an `Int` is known non-negative to the
  optimizer, so past a test `i < n` of that length the compare folds to
  the sign test alone: std.json's six guard files retire 0.5 to 2.5%
  fewer instructions than before.
- **A match on a plain enum makes no test of its tag:** Zig's safe mode
  tests that a switched enum holds one of its tags; safe Rig never holds
  another, so emit switches on `rig.namedTag(x)`, which states the range
  to the optimizer, and an optimized build drops the test. A match inside
  `raw`, a debug build, and an enum whose values are not one run of
  integers keep it.
- **`std.file` writes no fill over its buffers:** Zig's safe builds
  write 0xAA over every `undefined` local at each call, and `std.file`
  kept large ones on the stack. `read_dir` takes its 32 KiB buffer from
  the runtime's allocator, which writes nothing over it, and sorts a
  directory of up to 24 entries as Zig's sort does, without its 2 KiB
  stack of ranges. A path goes to the system through a 512-byte
  buffer on the stack, or a block of the allocator for a longer one,
  where each call kept one for the longest path (4 KiB on Linux, 1 KiB
  on macOS). `exists`, `stat`, `read_dir`, and the whole read of a file
  make their own stat and open of a directory from that path, the
  system calls of Zig's `statFile` and `openDir` with the same errors,
  since Zig's copy each path into a buffer for the longest one; a name
  in a path longer than the system takes is `name_too_long` on Linux,
  where Zig's took ENAMETOOLONG from statx for its own bug. A whole
  read of a file that reports its size has no 4 KiB probe on its stack,
  and `realpath` writes into the String it gives.
- **Release allocator:** on Linux, a segment that gets huge pages is
  not faulted in ahead: its first write to each 2 MiB faults all of it
  in, so the call made for each 64 KiB page a class took
  (`MADV_POPULATE_WRITE`) found all but the first of 32 mapped. A
  segment of small pages is faulted in a page at a time as before,
  and 1 MiB at a time once its heap has taken 64 MiB from the system.
- A task's record is a block of Rig's allocator in a release build,
  taken from the heap of the thread that makes the task and given back
  to it by the thread that frees it, where it was a block of Zig's
  `smp_allocator`, which maps and unmaps memory for records as tasks
  are made and freed. A debug build keeps Zig's allocator.
  Together, on pup, Trig checking supabase-studio at four checkers
  makes 3,241 to 3,586 `madvise` calls where it made 12,975 to 13,135,
  968 to 971 `mmap` where it made 1,872 to 1,897, and 1,011 to 1,027
  `munmap` where it made 1,812 to 1,819.
- A large block under 16 MiB is a span of a 32 MiB segment of its
  heap, carved from the reservation the small blocks' segments come
  from, where it was a mapping of its own: taking one, growing one,
  and freeing one make no `mmap`, `munmap`, or `mremap`. A span freed
  joins the free spans beside it; one that grows takes the free span
  after it, or the room after it at its segment's end, and else is
  copied, where on Linux `mremap` moved its pages; a span freed on
  another thread goes back to its heap, and a heap with no free span
  that fits takes one of another heap's whose pages are resident
  before it takes new pages. A block of 16 MiB or more is a mapping of
  its own, as before. Forty-eight Lists of 40 to 88 KiB, each grown
  five times to twice its length and freed, three times over, made 117
  `mmap`, 182 `munmap`, and 269 `mremap` calls on Linux and 283 `mmap`
  and 274 `munmap` on the Mac, and make none.
- On Linux, every segment of small blocks, every span segment, and
  every large block of 2 MiB or more mapped on its own asks for huge
  pages (`MADV_HUGEPAGE`) while the system has free 2 MiB blocks for it
  and 8 more, where span segments, mappings of 2 to 16 MiB, and the
  segments of a heap that does not fault in ahead (a server's worker's,
  a blocking-pool thread's) kept small pages, and under
  `enabled=always` asked for them. Trig checking supabase-studio on pup
  runs 3.3% faster at one checker, 4.9% at four, and 3.5% balanced,
  with 41 to 67% fewer cycles walking page tables and 36 to 58% fewer
  page faults. The cost is memory: peak RSS is 2.5 to 3.4% higher on
  large projects and 6 to 8% higher on tiny ones, as a huge page
  commits 2 MiB of a List's room not yet filled, and a heap that keeps
  to one segment commits its segment 2 MiB at a time.
- A worker that has slept 10 ms gives back what its heap holds free,
  once its heap has taken 4 MiB from the system since it last did:
  the pages of its kept large blocks, and on Linux each 64 KiB class
  page whose blocks are all free (`MADV_DONTNEED`); what stays free goes
  on its remote lists, where any heap that would take a new page takes
  it first. So memory a burst of tasks freed serves the thread that
  works on: Trig's parallel loader, checking Material UI's docs at one
  checker with 8 cores, peaked 74 MiB over loading on one thread, and
  peaks 14 MiB over it.
- A `rig build --bolt` executable built to be preempted is preempted:
  BOLT moved the program's functions out of `rig_text` and rewrote the
  section's bounds so that no address lay between them, so no signal
  stopped a task, and a task that spun on a worker kept it. BOLT now
  lays out only the program's own functions, those its profile names,
  leaving the runtime's where the linker put them; `bin/rig` writes
  where the program's code then lies into the executable, which the
  runtime reads as it starts, and fails the build if a section holds
  functions of both. `rig build --bolt` also takes an executable such a
  build wrote, in place of the .rig file, and lays a copy of it out into
  `-o`'s file by a workload or a saved `--bolt-profile`, compiling
  nothing: one machine builds, and another, whose processor records
  branches, lays the build out the same way.
- `String(a, b, ...)` whose pieces are all text (a literal, a `?String`,
  a String) adds their lengths, allocates one block of the sum, and
  copies each piece into it once. It wrote them through a writer into a
  buffer on the stack and copied them again. Trig's load at one checker
  runs 2.9% fewer instructions on supabase-studio and 4.6% fewer on
  Material UI's docs. A `String(...)` with any other piece is unchanged.
- A channel's receive gives Rig's `T?` as the program holds it: for a
  `T` that holds `none` in a spare value of its own (an object with an
  optional field, a `String` or a `List`, an object that names its none,
  a box), `(!ch).recv()`, an `on_recv` arm's function, and a named
  select's `got(v?)` variant took a Zig `?T` the emitted program could
  not use where it bound, returned, or passed the value, and `rig check`
  accepted programs whose Zig did not compile. `Chan.recv` and the
  receiving arm now hold the value as `rig.Opt(T)`, as `List.pop` does.
- `file.read` of a regular file on Linux makes four system calls: an
  open, a stat of the descriptor, one read, and a close (tsc's makes
  five, reading once more to find the end). It no longer stats the path
  before opening it: the open is nonblocking, and a FIFO it opens goes
  to the pool as its descriptor, which is polled and read to the end its
  last writer leaves. Trig checking Material UI's docs makes 17,690
  fewer of these calls (149,710 to 132,020; tsc makes 149,233). macOS
  keeps the stat of the path first, since its poll of a FIFO never
  reports the writers gone. On every system a file whose size is known
  is read only up to that size: a small file, whose buffer the heap
  rounds up, no longer gets a last read of nothing.
- `List.filled(n, x)` with `x` all zero takes memory the heap knows is
  zero, a block never handed out before, without writing it, as `calloc`
  does; a block taken again is zeroed. The array of workers is written
  one worker at a time as each starts, not all 64 when the program does.
- On the Mac a program built to be preempted finds its code section as
  `main` starts, before any worker thread. A worker that read the
  bounds while they were being written could take the scheduler's code
  for the program's, and panic with "the scheduler's code was inlined
  into the program's" (2 runs in 20,000 of a doc example).
- A thread whose alternate signal stack cannot be set stops the program
  with a message, where it ran on with signals taken on a task's stack
  and no report of a stack overflow.
- An idle connection of `http.serve` waits on a dense stack, which shares
  page tables with its neighbours: 17.2 KiB on the Mac and 9.2 KiB on
  Linux, page tables included, where it held 32.8 and 13.0 KiB.
- On the Mac a program built by `--pgo` tears down at `os.exit`, as
  every other release build there does: Trig 1.3 to 15.2% faster at 4
  and 8 checkers on its small projects.
- `rig build --release --pgo -- WORKLOAD` works on the Mac, with Apple's
  command-line tools: Trig 5 to 15% faster on projects it was not
  trained on.
- On Linux a `Table` of a heap that does little waits to ask for huge
  pages until its heap faults in ahead, instead of each asking as it is
  made: Trig's smallest projects 2 to 3% faster at 8 checkers, and large
  heaps keep their huge pages.
- A panic in a method on an actor's own task now cancels and waits for
  the tasks that method started before the stack goes and the caller
  goes on, where a task could read freed stack. A panic in such a task
  ends the actor instead of the program, a supervised actor starts
  again only once they have ended, and an isolate inside a method stops
  a panic there and leaves the actor running.
- The scheduler's shared counters and queues each fill whole cache lines,
  so what the linker places beside them cannot slow them.
- On x86-64 Linux and arm64 macOS, a program that makes tasks and no
  local task is preempted by signal: a monitor thread stops a task that
  has run 10 ms while other work waits, in the program's own code, and
  its loops run with no yield checks. `RIG_PREEMPT` is gone. Trig on pup
  is 1.3-3.3% faster at one checker, with 3.8-4.6% fewer instructions,
  and a fork-join's sum is 5 times faster on the Mac (14.1 ms to 2.7 ms
  on ten workers; Rayon 2.4 ms). Other targets, Linux debug builds,
  programs with local tasks, `rig test`, and the test runner's batch
  packs keep their yield checks
  ([records/2026-11/preempt/](docs/history/records/2026-11/preempt/design.md)).
- stdout's flushes, a panic's report on stderr, and the deadlock walk
  run on the worker's own stack, not the task's, through
  `sched.onWorkerStack`. No signal stops the task meanwhile, and a safe
  build panics if the call would park. With the clock bounded by each
  host's own vDSO, `tools/stack-census.py` bounds 6 of bench/tasks' 9
  task types on pup, where it bounded 1.
- Free task stacks move between workers through a spare list all
  workers share, and the surplus a burst of tasks leaves goes back to
  the system once the workers are idle, in address order, each run of
  neighbouring stacks in one call. Each stack past a worker's 64 was
  returned on its own as its task ended, flushing every running core's
  TLB: bench-scale's `alloc` as tasks on pup at 8 workers took 3,220
  flushes a run and takes 24 to 58, and `tree` is 2-3% faster at every
  worker count. On the Mac, bench/tasks' `spawn` is 47% faster
  (7.3 ms, from 13.7). A program keeps at most 64 free stacks a worker,
  as before, and holds less memory after a burst of 4,096 tasks: 21-23
  MiB, from 25, on the Mac, and 9.5-10 MiB, from 11, on pup.
- Stacks ask for small pages where Linux gives huge ones unasked
  (`enabled=always`), so a sleeping task cannot take a 2 MiB page.
- The deadlock walk runs on the worker's stack, not the task's.
- The runtime's SIGPIPE, SIGINT and SIGTERM, and SIGALRM handlers run on
  the thread's alternate signal stack, and a program that makes tasks
  installs again with `SA_ONSTACK` any handler other code installed
  without it, the SIGPIPE and SIGIO handlers of Zig's task backend
  among them.
- As `main` returns, the preemption monitor is woken and ended before
  the workers it reads are freed; it read them after the free.
- A macOS release build maps an embedded run from its file only when the
  file's header and load commands, its LC_UUID among them, are the
  running image's: a build renamed over the file while the program ran
  had the program read the new build's bytes.
- A worker keeps four tasks to run next, in a circle, where it kept
  one. A task made and then waited for runs at once while it is still
  in a slot, ahead of older tasks in the ring, and a thief takes the
  oldest. `bench/tasks`' `hog` waited 19-134 ms on its first step on the
  Mac with `RIG_PREEMPT=signal`, behind tasks that ran until the monitor
  stopped them, and now waits 0.1-0.7 ms. With yield checks, `hog` takes
  157 ns where it took 73 µs on the Mac, and 192 ns where it took 166 µs
  on pup. `bench/actors`' `contend` is 43% faster on the Mac, and `spawn`
  is 9% faster on the Mac and level on pup
  ([run-next-2026-11-07.md](docs/history/records/2026-11/preempt/run-next-2026-11-07.md)).
- The release allocator follows Linux's mode for transparent huge pages,
  read once from /sys/kernel/mm/transparent_hugepage/: under `madvise`
  it asks as before, and with no test of /proc/buddyinfo where `defrag`
  is `defer` or `never`, as no fault compacts there; under `always`,
  where every range gets huge pages unasked and asking only makes faults
  compact, it asks for none, and what should keep small pages (a
  segment of a heap that does not fault in ahead, a large block under
  16 MiB, a Table's first 2 MiB) asks for small ones; under `never` it
  asks for nothing and reads nothing. The test counts only the free
  2 MiB blocks of the asking thread's NUMA node, so a host of two
  sockets no longer asks on another node's blocks, and a reading cut
  short before that node's lines counts none. A host of one node
  under `madvise`, as pup, behaves as before
  ([records/2026-11/huge-pages/gate-modes.md](docs/history/records/2026-11/huge-pages/gate-modes.md)).
- On the Mac a release build's `os.exit` stops the other workers, when
  none runs a task and the blocking pool is idle, and unmaps the
  program's Tables, segments and free fiber stacks on four of them
  before the process ends, where the kernel would free their page
  tables on one core: Trig at four and eight checkers is 9-18% faster
  on mitt, neverthrow and superstruct and 4-7% on tiny-invariant, and
  level on zod3 and ts-pattern and at one checker, peak memory level. The work stays in the
  process, so its time and CPU time count it. Tables take their ranges
  from 32 GiB regions on the Mac, as from Linux's 256 GiB ones, which
  the teardown unmaps; Linux, debug builds, and a return from `main`
  end as before
  ([records/2026-11/exit/](docs/history/records/2026-11/exit/parallel-teardown.md)).
- std.text's search leaves out of optimized builds the bounds and
  overflow checks its own tests prove (`rig.proven_checks`): built with
  `--release`, `find`, `count`, and the functions on them are 12-44%
  faster on needles of 3 to 40 bytes on the Mac, and 26% for one byte
  over a long text, as fast as `--release=fast`, whose code is the same
  as before. `bench/text` times std.text against the memchr crate and
  Go's `bytes.Index` (`bench-text --rivals`): 17-30% faster than memchr
  over a whole text, and about twice as slow for one byte in 16 B to
  4 KiB
  ([records/2026-11/text/](docs/history/records/2026-11/text/memchr-2026-11-06.md)).
- `task.worker_count()` gives the number of workers tasks run on (one
  per core, `RIG_WORKERS`, or what `task.workers(n)` set), before the
  first task starts them or after; 1 in a deterministic run.
- On the Mac a program built with `RIG_PREEMPT=signal` has `dsymutil`
  write its `.dSYM` after the link, so a panic's trace shows the source
  lines of the program's own frames; without Apple's command-line tools
  a note says the lines are missing
  ([mac-port-2026-11-05.md](docs/history/records/2026-11/preempt/mac-port-2026-11-05.md)).
- std.json decodes a run of `\u` escapes of three-byte characters two
  at a time, and takes indentation after a value too, after a line
  break as up to 16 pair tests in a row, as yyjson does: on the Mac
  twitterescaped 11.4% faster, citm_catalog 5.2%, twitter and
  github_events 4.8%, gsoc-2018 2.6%, canada level
  ([records/2026-11/json/](docs/history/records/2026-11/json/runs-2026-11-07.md)).
- std.json tests a string's first 8 bytes inline before scanning the
  rest: 1.8-3.5% faster on the Mac on five files, canada level
  ([records/2026-11/json/](docs/history/records/2026-11/json/head-2026-11-06.md)).
- std.json takes a key's `: ` at once when the value's first byte follows
  it: 0.5-4.7% faster on the Mac on five files (citm_catalog 4.7%,
  twitter 2.3%), canada level
  ([records/2026-11/json/](docs/history/records/2026-11/json/colon-2026-11-06.md)).
- std.json parses a key after a comma inline, returns at once when a
  key's colon is followed by its value, and puts an integer of up to 18
  digits with no fraction or exponent on the tape as soon as its digits
  end: 0.5-3.4% faster on the Mac on five files, twitterescaped level
  ([records/2026-11/json/](docs/history/records/2026-11/json/key-int-2026-11-06.md)).
- std.json makes its tape entries with wrapping arithmetic, which the
  2^32-byte input cap keeps from wrapping, so no overflow check runs:
  0.5-4.4% faster on the Mac (citm_catalog 4.4%, canada 2.7%), every
  file faster
  ([records/2026-11/json/](docs/history/records/2026-11/json/tape-wrap-2026-11-06.md)).
- A task that makes tasks keeps its worker while idle workers take what
  it makes, as Go's `go` leaves its maker running: a yield check leaves
  work another worker could take to an idle one, which it wakes, and
  yields only when every worker is busy, its ring holds work, or the
  work is a local task's. A producer that makes 200 tasks between its own
  work runs 8.7% faster in bench/tasks' new `produce` row, and 25% faster
  at 9 µs a task; the other rows are level
  ([records/2026-11/spawn/](docs/history/records/2026-11/spawn/README.md)).
- Text compares by one byte equality of the runtime's, `bytesEql`:
  String `==` and `!=`, a string pattern, the text keys of `Map`,
  `Set`, `HashMap`, and `HashSet`, `E.from_text`, and `==` on slices of
  integers. It tests lengths, then overlapping words and 16-byte
  vectors, each one unaligned load: 3-50% faster than `std.mem.eql`
  at every length to 128 bytes on the Mac, and 8-73% on x86-64 with
  AVX2. In code a `--pgo` profile finds cold its loads stay wide,
  where `std.mem.eql`'s array casts moved each byte through the stack
  (`bench/eql`).
- std.json takes a pretty-printer's line break and indentation after a
  `,` or an opening bracket as fixed steps the processor predicts:
  4.6-12.7% faster on indented input on the Mac (citm_catalog 12.7%,
  github_events 7.4%, twitter 6.5%), with minified input level
  ([records/2026-11/json/](docs/history/records/2026-11/json/indent-2026-11-05.md)).
- In a build with `RIG_PREEMPT=signal`, the allocator's slow path and a
  List's growth run a yield check a signal left owed when they return to
  the program's own code: a loop that allocates, which spends its time in
  the runtime where a signal stops nothing, let a 20 ms timer due on its
  worker fire after up to 70 ms on the Mac, and now it fires at 20-21 ms.
  A build without the option is the same code as before
  ([default-on-2026-11-06.md](docs/history/records/2026-11/preempt/default-on-2026-11-06.md)).
- In a build with `RIG_PREEMPT=signal`, std.text's searches (`find`,
  `find_last`, `count`, and the code they call) are in the program's code
  section, where a signal stops a task as in the program's own code: a
  loop of searches over a long text held its worker and a 20 ms timer due
  on it for up to 15.8 s on x86-64 and 2.1 s on the Mac, and now the timer
  fires at 20 ms. No search costs an instruction more, and a build
  without the option is the same code as before
  ([default-on-2026-11-06.md](docs/history/records/2026-11/preempt/default-on-2026-11-06.md)).
- In a build with `RIG_PREEMPT=signal`, a signal that finds a task in
  a system call or the runtime, outside the program's code, leaves the
  yield check it asked for owed, and the task's next waiting point (any
  call that reaches the file system or a socket) runs it: eight tasks
  looping on `file.read` held four workers, and a 20 ms timer due on
  them, for up to 4.8 s on the Mac and 17.6 s on x86-64 Linux, and now
  it fires at 21 ms
  ([owed-2026-11-06.md](docs/history/records/2026-11/preempt/owed-2026-11-06.md)).
- A prototype, off by default: a program that makes tasks, built with
  `RIG_PREEMPT=signal` for Linux x86-64 or arm64 macOS in an optimized
  build, has no
  yield checks; a monitor thread stops a task that runs a slice while
  other work waits by a signal, only in the program's own code and
  while its worker holds no lock
  ([records/2026-11/preempt/](docs/history/records/2026-11/preempt/design.md)).
  A build without it is the same code as before. On the Mac, x15 is
  reserved in such a build, and its frames in a panic's trace show no
  source line
  ([mac-port-2026-11-05.md](docs/history/records/2026-11/preempt/mac-port-2026-11-05.md)).

### Fixed

- **A preempted program too large for the Mac's linker is rejected, not built to crash.** On arm64 macOS the program's own code goes in a section Zig's linker does not mark as code (`__TEXT,__rig_text`, so the runtime can find it), and the linker makes the stubs that carry a call more than 128 MiB only for sections marked as code: a call from that section past 128 MiB jumped to the wrong stub, and Trig's debug build, its code spanning more than 128 MiB, aborted with no message. After it links such a program, Rig reads the span of its code (in `rig build`, `rig run`, and `rig test` alike), and past 128 MiB removes the executable and says so (`checkCodeReach`), with `--release`, which makes less code, as the fix. Linux, and a program the Mac does not preempt, are unaffected.
- **`task.cpus()` counts the process's CPUs after the workers are placed.** The placement narrows every worker's thread, `main`'s among them, and `task.cpus()` read the calling thread's mask the first time it was called, so a first call after the first task counted the narrower set: 48 of burst's 96 threads with two workers. The placement reads it before it narrows a thread (test/cli/cpus_after_place.sh), and the cpus case allows for the 64-worker cap on a machine with more threads.
- **A supervised actor's methods always run on its own task.** A caller that found it idle ran the method inline, where the tasks the method started were listed with the caller's: after a panic the actor was open again at once, so a call from another task could make the new value in the place those tasks still viewed, and a read view saw its value change (`[1, 1]` read as `[2, 2]`, in 3 of 20 seeds). On its own task the runner stops them before the value is made again, as SPEC has it. Two cases that assumed a schedule by wall time now hold on one loaded CPU: "actor deadline and cancel" holds the actor until the calls behind it have been withdrawn, where a `main` woken over 20 ms late found it idle (`11` for `-1` in 113 of 600 runs beside 8 to 32 busy loops), and the supervised restart cases end with a call, so the value is made again whichever call comes first after the panic.

- **A signal stops a task at any stack pointer on x86-64.** A function that calls none may leave the stack pointer off a word's boundary (a debug build's `%` on a `U32` subtracts 20 bytes for its five 4-byte locals), and the preemption handler wrote the stopped program counter there as an aligned word, so a debug build preempted on one CPU panicked with "incorrect alignment" in `onPreempt`. The trampoline now starts on the 16-byte boundary below, pops the stopped stack pointer's slot into the stack pointer as it returns, and describes its frame to unwinders by expressions that read only aligned words; arm64 declines a stop at a stack pointer off 16 bytes, which no code there makes (test/cli/preempt_align.sh).
- **An error in a check taken back by a rewrite is reported again.** A statement holding a byte literal or a chain, and a declaration that reads a group's field, uses a group whole, or makes a spread, is checked, rolled back, rewritten, and checked again; the checker's record of a closure's uncaptured local, a call's kept view, and a closure literal's reported errors outlived the rollback that dropped the report, so the second check did not report it, and the program was accepted (`f = || print(m + "a")` printed, and `|| take(m, "a")` failed in Zig). The records are on the trail with the facts. No program v0.3.0 accepted is rejected: it checked a rewritten module again from the start, and rejected these.
- **A generic body whose `T` is `Owned` keeps no view through a `T`.** The check of a body against its signature counts a view parameter that reaches a value of a type parameter's type as returned or stored wherever the body returns or stores one, since an instance's `T` may hold a view; it now leaves out a type parameter whose bounds give `Owned`, by name, through an API of the program's own (`api Job: Owned`), or implied by its signature, as SPEC's Bounds table says no part of one is a view. `sub move[T: Owned](dst: !List[T], src: !List[T])` that pushes onto `dst` what it pops from `src` needs no `keeps src`, as the same body over `String` does not, and `fun pick[T: Owned](f: ?fun(?String) -> T, a: ?String, b: ?String) -> T from b` may return `f(a)`. Without the bound both are still rejected. No program is rejected that was accepted.
- **An `os.exit` just after the workers start tears down on a busy machine too.** A worker whose thread the system had not yet run counted as running, so on a loaded Mac an `os.exit` at the first task could wait out its 2 ms for threads yet to be scheduled and end plainly (1 in 180 such exits under load). Until its thread runs a worker is claimable as one waiting in its poller is, and stops as it starts, so the teardown waits only for workers that run.
- **A type with no index says so first, with a fix that compiles.** `m["a"] = 1` on a `Map` said first that an index must be an integer, then that the Map cannot be indexed; it now says once that the key may be absent and gives the form that does what was written (`!m.put(k, v)`, `m.get(k) ?? 0`, `(!m).ensure(k, 0) += 5`, `if !m.edit(k) as v`, `s.has(k)`), for a `Map`, `HashMap`, `Set`, and `HashSet`. An assignment whose target is a self sigil before a method call, `!m.ensure(k, 0) += 1`, parses as `(!m).ensure(k, 0) += 1` does.

## v0.3.0 (2026-11-04)

### Key points

- The rename release: `obj`, `@` for self, `^T` boxes, `List`, `String`, and built-in `Map` and `Set`.
- Errors that carry data, APIs, patterns tested with `matches`, fused iterator chains, and `select` as a value.
- Two audits of the runtime, std, and compiler: every soundness hole they found is closed.
- `rig lsp`, and editor grammars for VS Code, Vim, and highlight.js.
- std.io, std.json, std.terminal, and ChaCha20-Poly1305.
- Breaking: [MIGRATING-0.3](docs/MIGRATING-0.3.md) and its scripts take a 0.2.9 program to 0.3.0.

`v0.3.0` follows `v0.2.9` (Zig 0.17.0, Nexus 2.0.0) and changes the
language since it. Its release notes, the summary of this entry, are
[docs/releases/v0.3.0.md](docs/releases/v0.3.0.md).

### Upgrading from v0.2.9

[docs/MIGRATING-0.3.md](docs/MIGRATING-0.3.md) takes a 0.2.9 program to
0.3.0 in order: `tools/migrate-0.3.py`, the spellings rewritten by hand,
`tools/state-bounds.py`, `tools/migrate-std-0.3.py`, and what the
compiler asks for. Each form
below was accepted by `v0.2.9` and is rejected by 0.3.0, most with the
form to write in the message. A form marked *unsound* let a program
read freed memory or write through a view it should not have; the rest
are renames and spellings.

Renamed, by `tools/migrate-0.3.py`:

1. `struct Name` is `obj Name`.
2. `Box[T]` and `Box(v)` are `^T` and `^v`.
3. `Vec[T]` is `List[T]`; a type of a program's own named `List` is
   renamed `Chain`.
4. `Text` is `String`, and 0.2's `String`, a read view, is `?String`.
5. Self is `@`: a method declares `?@`, `!@`, or `<@` and its body says
   `@x`, `@m()`; `?self`, `self.x`, and a typed `self: ?P` are rejected.
6. A label is `$outer:` and `break $outer`, not `:outer`.
7. A built-in call is `$size(T)`, `$truncate(x)`, not `@size(T)`.
8. A fixed binding is `x =! e`; `const` is rejected.

Renamed, by hand (no script):

9. `replace(!p, v)` is `swap(!p, v)`, and a Cell's `c.replace(v)` is
   `(!c).swap(v)`.
10. A statement `-x` no longer drops `x`; `<x` does.
11. `w.upgrade()` of a weak handle is `*w`.
12. A compile-time value parameter starts with a lowercase letter,
    `[n: Int]`, and a type parameter with a capital, `[T]`.
13. `text.valid_utf8` is gone; `utf8.is_valid` checks a `?String`.
14. A built-in named through a module, `lib.Vec[Int]()` or
    `lib.Cell(1)`, is "no member" (#646); write `List[Int]()`, `Cell(1)`.
15. `panic` is a keyword, so no function or binding takes the name.
16. `Task`, `Tasks`, `Chan`, `Actor`, `Frozen`, `Simd`, `Symbol`,
    `Static`, `Int`, `Float`, `Bool`, and the sized numbers name built-in
    types, and a program's own type may not take one.
17. An enum's variant may not be named `none`.

Public generics:

18. A `pub` generic states, by bounds, everything its body does with a
    type parameter (`[T: Num]`, `[T: Ord]`, `[T: Copy]`, `[T: Eq]`,
    `[T: Print]`, `[T: Clone]`); `tools/state-bounds.py` writes them.
    It states `Print` too where it passes a `T` to a generic that prints
    it, `pub sub show[T](x: ?T)` calling a private `helper(x)` that
    does `print(x)`, which the compiler reports with the fix.

Syntax:

19. An operator has the same spacing on both sides: `x -1`, `a <b`,
    `a *b`, `a +b`, `steps= 1`, and `n.. 3` are rejected with the two
    spellings each could mean.
20. A bracket, a call's parenthesis, a member's `.`, and a postfix `?`
    touch what they follow: `a [1]`, `obj Wrap [T]`, `xs .len`, `. red`,
    `Int? ?`, and `f(x) ?`.
21. `not a == b` is `a != b` or `not (a == b)`.
22. `catch` binds as `??` does, so a handler that compares or chooses is
    parenthesized: `f() catch |e| (1 if e == E.bad else 2)`.
23. A closure body below its bar list ends with its line; the `)` that
    closes the call goes on the next line.
24. A write call whose `Bool` value is used is parenthesized:
    `if (!s).add(k)`, not `if !s.add(k)`.
25. A lend is written on a whole path, not its base: `v.len` and
    `<s.o`, not `(?v).len` and `<(!s).o`.

Cells, handles, and views:

26. An object, enum, or element that holds a `Cell` or a `Signal` lives
    behind a shared handle, `*C(...)`.
27. A call that changes a Cell or a Signal is marked with `!`:
    `!c.set(v)`, `!s.subscribe(f)`, `(!b.c)[i] = e`; through a read view
    a Cell is not changed.
28. A write view, `!T`, is no field's or element's type.
29. One heap holding: `Box[Box[T]]`, `Box[*T]`, `*~T`, and a box of a
    function are rejected; and a type alias of a box is not called as a
    constructor (`^5`, not `BI(5)`).
30. `read[U8, .big]`, a byte order on a one-byte type, is rejected.
31. `!x` lent where the callee only reads, or a copy goes, is `?x` or
    `x`.
32. A method's result that views self, bound to a name, is written as
    the lend it is: `r = ?b.first()`, not `r = b.first()`.
33. *Unsound:* a function that stores a view of a parameter in what its
    caller reaches says so, `keeps t`.
34. *Unsound:* a lend of a branching value that may be a named value,
    `(a if c else b)[0].m()`, lends each branch; `o ?? w` does not copy
    out an object that holds a Cell.
35. *Unsound:* a temporary that owns a resource, with nothing to drop
    it, is bound to a name first.
36. *Unsound:* a scope's defers run after the value it gives, so a
    `defer` may not change, drop, or lend to write what a block's value,
    a `return` value, or a `break` value views (`defer !@xs.clear()`
    before a last value `!@xs[0]`); and `return s` or a last value `s`
    of a write view moves `s`, so no defer, closure a defer calls, or
    task waited for at the scope's end may use it after.

Effects and errors:

37. `time.sleep` can fail (a canceled task stops there): `time.sleep(n)!`
    or a `catch`.
38. Two caught errors are not compared with `==`; compare one with a
    member, `e == E.bad`, or match it.

Other:

39. A closure never called (`_ = |x| x + 1`) is rejected.
40. `*g` of a function, where a `*fun` goes, is `*|| g()`.
41. A method's parameter may not take the name of a module-level
    declaration.
42. A directory's `.rig` files are one module, sharing one namespace, so
    two files beside each other that 0.2.9 took as separate modules may
    not declare the same name; move one into a directory of its own.
43. A read view of text, `?String`, is not lent to write (`w = !s`);
    hold a `String` to change text in place.

43. A write view re-pointed inside a `match` arm at the payload the arm
    binds (`w = !p[0..1]` in `.has(p)` of `match !o`) is rejected: the
    binding ends with the arm. Write through `p` inside the arm instead.
44. *Unsound:* a closure parameter given `!?String` by the type the
    closure is checked against, as `|k, v|` passed to `update` or
    `retain` of a `Map[K, ?String]`, is rejected, as a written
    `!?String` is: the body could store the key's view in a value that
    outlives it. Leave the parameter out (`|k| ...`) or name it `_`,
    hold the values as `String`, or walk the Map with `items`.
45. *Unsound:* a generic body's value that it holds by value tracks no
    view, so an instance whose type argument can hold the view the body
    could put in one is refused (SPEC "Generic bodies"):
    - `update`, `retain`, and `ensure_with` of a `Map` or `HashMap`
      whose value type can hold the key's view: `(?String)?`,
      `List[?String]`, `?String` (`retain(|k| ...)` too), an object, an
      enum, or an API object that holds a `?String`, even with a closure
      that stores nothing. Hold a value that owns what it holds, or walk
      `items`;
    - a program's own generic body that gives a function value (a
      closure, a named function, an owned closure, one held in a field)
      a write view of a `T` it holds beside another view, or holds as a
      `T` a function value's result given a view of its own memory (a
      local, a parameter given by value, self's storage), at an
      instance whose `T` can hold the view; and one that holds as a `T`
      the result of a type argument's method that views self or an
      argument. Give the instance a type that owns what it holds.
46. A write view of a read view, `!?T` (`!?List[Int]`, `!?Int`), is
    rejected as `!?String` is, written or given by the type a closure
    is checked against (`update` of a `Map[K, ?List[Int]]`).
47. *Unsound:* a float provides no `Ord`, since a NaN is neither below
    nor above a number (SPEC "Floats in order"). `v0.2.9` ordered floats
    by Zig's `std.math.order`, which reaches `unreachable` on a NaN: a
    panic in safe builds, undefined behavior under `--release=fast`. And
    `sort.sort` left floats holding a NaN unsorted. Rejected now, each
    with the fix in the message:
    - `sort.sort`, `sort.lower_bound`, `sort.search`, and
      `sort.sort_by_key` with a float key: sort with
      `sort.sort_by(!xs, |a, b| a.total_order(?b) == .less)`;
    - `math.min`, `math.max`, and `math.clamp` of floats: write
      `a.min(b)`, `a.max(b)`, `x.clamp(lo, hi)`, where a NaN loses to a
      number;
    - a program's own `[T: Ord]` generic at `Float` or `F32`, and a
      body's `a.order(?b)` at a float;
    - `obj` or `enum` that names `Ord` with a float field: write its own
      `fun order(?@, other: ?Self) -> Order` with `total_order`;
    - `x.order(?y)` of floats: write `x.total_order(?y)`;
    - `<`, `<=`, `>`, `>=` on an optional, an array, or a slice of floats.
    `<` on two floats stays, IEEE 754's, and so does `math.abs`, which
    takes `T: Signed`.
48. A method with the very signature a built-in API fixes,
    `fun eq(?@, other: ?Self) -> Bool`, `fun order(?@, other: ?Self) ->
    Order`, `sub hash_into(?@, h: !Hasher)`, or `sub print(?@, out:
    !Printer)`, on a type whose header does not name the API, is
    rejected: `==` and the others passed it by. Name the API on the
    header, `obj P: Eq`, or rename the method; under another signature
    the method stays an ordinary one.
49. A parameter `?^T`, a read view of a box, is `?T`, which takes a
    `^T` too: `fun eval(e: ?Expr)`. A `!^T` parameter, which may
    replace the box, and a view of an optional box, `?^T?`, stay.
50. A clone that copies a String's bytes or a value's parts into a read
    view, `peek(+w)` where `peek` takes a `?T`, a `[]T`, or a
    `?String`, or `(+w).len()` of a `?@` method, is a lend:
    `peek(?w)`, `w.len()`. A clone the same call keeps apart from a
    write lend or a move of the original, `g(+w, !w)`, stays.
51. *Unsound:* a Cell or Signal reached through a read view of a
    handle is not changed: `!n.c.set(5)` with `n: ?*Node`, through `if
    n as x` of an `n: ?(*Node)?`, a `?@` method's `if @head as x`, a
    read match's or `for` loop's binding of a handle (`for h in hs`), or
    a closure's `|?h|`, is rejected, as `?Cell[T]` was ("cannot lend to
    write through a read view `?*Node`"). Change it through a handle of
    your own (`mine = +n`, then `!mine.c.set(5)`), or take a write view
    (`n: !*Node`, `if !o as x`, `for h in !hs`, `!@`).

52. `file.FileError` gains a member for each reason the system gives:
    `not_permitted`, `read_only`, `loop`, `name_too_long`, `busy`,
    `cross_device`, `no_space`, `invalid`, `bad_descriptor`,
    `broken_pipe`, and `io`. A `match` over a `FileError` with no `_`
    arm names them or adds one. `denied` is now only EACCES: EPERM is
    `not_permitted` and EROFS `read_only`, and EBADF (a write to a file
    opened to read), once `denied`, is `bad_descriptor`; a program that
    caught `denied` for those catches the new member too. What was
    `failed` for these reasons is its own member now.
53. *Unsound:* a member with fields written short without them, `.bad`,
    where an `error` or a union goes, was accepted and printed fields
    never written. Give it its fields, `.bad(at: 3)`, or name its set
    with them, `Oops.bad(at: 3)`.
54. A short-form member lent where a view of a union or of
    `error` goes, `.plain` passed to a `?Both`, is rejected, as
    `Oops.plain` there is. Bind it first, `k: Both = .plain`, then lend
    `?k`. Trig needs no migration: its emitted Zig is unchanged.
55. `Os` names a built-in type, the operating system `target.os` gives,
    so a program's own type may not take the name, as it may not take
    `Arch`. No program in Rig, Trig, or loco declares one, so Trig needs
    no migration.
56. `Feature` names a built-in type, the CPU feature `target.has(f)`
    tests, so a program's own type may not take the name, as it may not
    take `Os`. Rig makes `Feature` a reserved built-in type (std.target's
    `target.has(.avx2)`); Trig declares no type named `Feature`, so no
    migration is needed.
57. *Unsound:* a branch before its condition in the source runs after
    it, so the condition may not change, move, or lend to write what
    the branch views: `print(r.n) if bump(!v) > 0`, `x = r.n if
    bump(!v) > 0 else 0`, and `return r.n if take(<v) > 0`, with `r =
    ?v[0]`, read freed memory. Read the view into a value first (`n =
    r.n`), or run the condition as a statement of its own. Trig needs
    no migration: it has no such form.
58. A pattern is tested with `matches`, not `as`: `if s as .circle(r)`
    is `if s matches .circle(r)`, and `x as .p` is rejected with "write
    `x matches .p`". `tools/migrate-matches.py` rewrites each, in `.rig`
    files and in Markdown's code. Trig has none; loco has one
    (`rig/loc/scan.rig`). `matches` is a word only after a value, so a
    local, parameter, or function named `matches` keeps its name.
59. *Unsound:* a generic type's fields go to a task as they hold each
    argument: a `W[Task[Int]]` whose field is `r: ?T` holds a
    `?Task[Int]`, which no task but its holder may read, and was given
    to a task on another core. So was an object held both by value and
    through a view (`a: G`, `b: ?G`), whose view was not looked into, and
    a type that a local task takes and a channel it holds carries
    (`g: G`, `c: *Chan[G]`, `G` holding a `*List`), whose elements go to
    any task.
    Each is rejected where the value goes to the task, as the same type
    written without generics is.
60. A payload enum naming its own optional in its layout, `call(args:
    List[Expr?])` in `enum Expr`, is rejected with the fix to write, as
    an object's is; Zig failed on it with a dependency loop. Hold an
    optional box (`^Expr?`) or an optional view (`(?Expr)?`).
61. A type whose fields reach more than 64 generic instances, the last
    of which names the type's own optional (`List[Node?]` inside the
    65th), is rejected as a nearer one is; Zig failed on it with a
    dependency loop.
62. A read view that holds a copy of its value counts at its value's
    size against the 8 MiB limit on a value and the 13 MiB limit on a
    frame: `[20000 of ?v]` with `v: Simd[I64, 64]` takes 10240000 bytes,
    as `[20000 of v]` does, and is rejected; it was counted as pointers,
    and a larger one overflowed the stack. Keep such data in a `List`.
63. In a closure that captures a path, `|?p.a|`, a `new p` is rejected:
    the body's `p.a` read the capture, not the new `p`, so `new p =
    P(a: 7)` then `print(p.a)` printed the captured field. Name the new
    value otherwise.
64. A type parameter may not take the name of a built-in type written
    in Rig (`Map`, `Set`, `Item`, `Keys`, ...), as it may not take
    `Int`'s or `List`'s: `fun f[Item](x: Int)` is rejected with "has the
    name of a built-in type". One that used the name was rejected
    already; Trig and loco have none.
65. *Unsound:* a compile-time call folded in a type, an alias, or an
    enum's value holds each argument to its parameter's type, as a call
    in a body does: `[size[Other.east]]Int`, for `fun size[d: Dir]`,
    was computed as `Dir.east`, as was a constant `H: Other = .east` or
    a call giving an `Other`, `[size[Nope.east]]Int` with `Nope`
    unbound was accepted, and `[flag[1]]Int` for a `Bool` parameter was
    "must be known at compile time". Pass a value of the parameter's
    type.
66. *Unsound:* a value lent bare to an actor's method where a `?T` goes
    is shared with the actor's task, so `T` syncs (SPEC §18), as when
    `?` is written: `c.peek(Holder(...))` of a `Holder` holding a
    `^{Job + Sends}` is rejected, as `c.peek(?Holder(...))` was.
67. An object's none given to its constructor as a qualified variant or
    a constant, `Tagged(kind: Kind.empty)` or `Tagged(kind: EMPTY)` for
    `none kind == .empty`, or as a binding that never changes or a
    compile-time call's value, is rejected when checked, as `.empty` was
    (SPEC "An object that names its none"); it panicked when run.
68. *Unsound:* a slice going to a task shares its elements, so they
    sync, as a `?T`'s value does (SPEC §18): `n(?ts)&` for `fun
    n(ts: []Task[Int])`, and a `[]Holder` lent to an actor whose
    `Holder` holds a `^{Job + Sends}`, are rejected. A `![]T` still
    needs only that `T` sends.
69. A sigil before a `for` source's method call lends the call's self,
    as before any call (SPEC "for"), so `for x in <b.mk()`, where `mk`
    does not consume `self`, is rejected as `<b.mk()` is anywhere:
    "`mk` does not consume `self`; remove the `<`". Write
    `for x in b.mk()`, which consumes the List the call makes, as the
    `<` did.
70. *Unsound:* the right side of `and` and `or`, and each part of a
    binding condition after the first (`if a and b as x`, the same in a
    `while` and a ternary), runs only on some paths, and a move or a
    take there counts only on those: `ok = no() and take(<g)` then
    `<a`, where `g` views `a` and has a `drop` body, is "cannot drop
    `a` while it is lent" (its drop body read freed memory), and a
    field taken there and assigned after is dropped first (it leaked).
71. A store the ownership checker would follow through more than 16
    write views in a chain, and generic methods whose calls do not
    settle what they require of each other in 1,000 rounds, are "this
    store (call) is too complex for the ownership checker; split it
    into smaller functions", as a loop past its bound is; such a
    program was accepted unchecked.
72. A task is placed in no Cell, even one with no loan, nor a value
    holding one in a Cell (`*Cell(<t)`, `*Cell(Job(t: f()&))`): "a Cell
    holds no task, and `Task[Int]` is one: a cycle through a Cell could
    keep the task from ever being waited for". A task lent to write
    leaves its binding by no use of its name: `break t` of one is
    "`t` is a task lent to write, ... only waited for or canceled where
    it is bound", as `<t` was. Wait for the task first.
73. *Unsound:* a value holding a task keeps the task's loans while it
    lives. A local object (`j = Job(t: total(?xs)&)`), an optional
    (`o: Task[Int]? = total(?xs)&`), a count of a `*Job` holding one,
    and a task given back by a `time.within` closure (`|?xs|
    total(?xs)&`) let `!xs.push(2)` or `<xs` through before the wait,
    and the task read the List after it changed or was dropped (one
    program printed `0` for `3`, and the sanitizer did not see it).
    Each is "cannot lend `xs` to write while a read loan is live" or
    "cannot drop `xs` while it is lent": wait for the task first.
    The same rule rejects two sound forms: a function `-> Task[Int]`
    keeps the caller's lent parameter lent until the wait, even when
    its task does not read it (take the parameter away, or wait before
    writing), and a `?@` method that gives a task is called with its
    lend written, `?b.spawn()`, and keeps `b` lent until the wait.
74. A pattern binds a variant's fields by name: `:w` binds the field
    `w`, `w: width` binds it as `width`, and only a variant with one
    field binds by position too (`.circle(r)`). A positional pattern
    over several fields, which a reorder of the fields rebinds without a
    word, is rejected with its by-name form: "`rect` has 2 fields; bind
    them by name: `.rect(:w, :h)`" (`.rect(h, w)` is `.rect(w: h, h:
    w)`). `w: w` is rejected for `:w`, and a pattern that binds and
    tests nothing, `.rect(_, _)`, `.circle(_)`, `.rect(w: _)`, or
    `.dot()`, for the bare `.rect`; `w: _` beside other fields is left
    out. Inside a pattern's parentheses `:x` names a field, never a
    symbol. `tools/migrate-patterns.py PATH...` rewrites each, from each
    variant's declaration, and prints `MANUAL` where it cannot be sure.
    It rewrites 21 patterns in 6 of Trig's files and 15 in 4 of
    loco's (`rig/loc/`), with no `MANUAL`.

Standard library, by `tools/migrate-std-0.3.py` (MIGRATING-0.3, Step
4), each old name rejected with the new one in the message:

72. std.json: `json.parse(?src)!` makes a Doc in one step, and
    `json.new_doc()` is `json.Doc()`, which `(!doc).load(?src)!` fills
    again and again. `(!doc).parse(?src)`, which answered a `Bool`, is
    gone. `doc.size()` is the field `doc.len`, and `get_int`,
    `get_str`, `get_bool`, `get_float` are `doc.int(i)`,
    `doc.string(i)`, `doc.bool(i)`, `doc.float(i)`. Each reason a
    document cannot be read is a member of `JsonError` carrying its
    offset, `JsonError.eof(at: 5)`: `JsonError.bad(kind:, at:)`,
    `json.Error`, `json.error_name`, `doc.error`, and `doc.error_pos`
    are gone.
73. `text.compare(a, b)` and a BigInt's `a.compare(b)`, which gave -1,
    0, or 1, are gone: `a.order(?b)` gives `.less`, `.equal`, or
    `.greater`, and `<` compares. The script rewrites a comparison of
    the result with 0, and prints `MANUAL` for a result used as an
    `Int`.
74. A BigInt compares with `==`, and `a.equals(b)` is gone; `to_f64` is
    `to_float`.
75. `math.powf(x, y)` is `math.pow(x, y)`, one `pow` for every number
    type.
76. `std.iter` is gone: `iter.count(!it)` is `(!it).count()`, and
    `iter.sum(!it) ?? 0` is `(!it).sum()`, which gives 0 for no items
    where `iter.sum` gave `none`.
77. `slices.contains`, `slices.index_of`, `sort.lower_bound`, and
    `sort.search` take a view of what they look for, `x: ?T`, so a
    clone passed there, `+s`, is "lend `?s` instead", and a branching
    value, `a if c else b`, is lent as `?(a if c else b)`; a literal or
    a bare name is lent as before.

Trig: 38 sites rewritten by the script, 22 left `MANUAL` (20 a
`compare` result used as an `Int`, a `powf` of two `Number`s, one
test's `parse`). loco needs no change.

One change in what a program prints: `random.int` draws by Lemire's
method, one multiply in place of two divisions, so a seeded `Random`'s
`int` and `shuffle` give other numbers than 0.2.9's for the same seed.
`next` and `float` are unchanged.

One form changes meaning rather than failing: a binding with no type of
a loop's value that is a write view at every `break` (`l = while true`
then `break slot(!n)`) holds the write view, as an `if` does, so `l = 1`
writes 1 into `n`. `v0.2.9` copied the value, so such a program compiles
under both and now writes where it read. Give the binding its value's
type, `l: Int = while ...`, to copy as before, or keep the view.
`tools/migrate-0.3.py` prints a `MANUAL` line for each such binding and
rewrites none; 2 of the 4,836 v0.2.9 programs have the shape, at one
site each.

Programs written against `main` since `v0.2.9` also meet forms that
changed again before 0.3.0: `Moves` and `Shares` are `Sends` and
`Syncs` (`tools/rename-task-bounds.py`), `std.hash` is gone
(`tools/migrate-builtin-map.py`), `Symbols` is `text.Interner`
(`tools/rename-interner.py`), `rarely fun` is `rarely` in the body
(`tools/rarely-body.py`), `b'A'` is `'A'`, an iterator in a place is
`for x in !it`, `within:`, `wait_all`, and `task.both` are gone, and a
public generic that nests itself through a call through an API is
reported where it is declared (#647), and, the select making every arm
before it runs one, an arm of `task.select` may not take or write what
another arm's closure views, nor two arms lend one value to write,
nor read what an earlier arm's closure lends to write, nor take a
channel, or the List holding it, that another arm waits on
(*unsound*: the first read freed memory). An arm for an enum's
variant after arms that test its optional field both ways
(`.got(v?)`, `.got(none)`, then `.got(_)`, or a `_` that covers
nothing else) never runs and is rejected. A sigil before a `for`
source's method call or chain lends its self or source as anywhere:
`for x in !(!b).items()` is "remove the outer `!`", `for x in
!b.each().filter(f)` of a `?@` `each` is "remove the `!`", `for x in
<xs.filter(f)` is "`(<xs).filter(...)` takes `xs`, and
`xs.filter(...)` walks it where it stands", a `?` or `<` before a
chain that reaches no place (`?mk().filter(f)`) is "remove it", and
`?it.filter(f)` of an iterator is "lend it to write". A chain whose
result keeps its source lent is written with the lend where it is
bound or returned, as any such call is: `vs =
?names.filter(f).collect()`, `y = ?ps.min_by(f) ?? return`.
*Unsound:* a view escaping a block that also held a chain or a closure
padded to its type (`each(|a| print(a))` for a `sub(Int, Int)`) is
"does not live long enough", as it is in any other block; it read
freed memory. A `for` over a chain binds its items immutably, as any
`for` does: `for x in !b.items().filter(f)` then `x += 10` changed a
copy. A loop over a read view held in a binding or a field
(`for x in src`, `src = ?a`) binds slot views, as `for x in ?a` does:
`z = <x` there is "cannot move loop view `x`".
MIGRATING-0.3 lists each.
`(!doc).load(?src)`, failing with `JsonError.bad(kind:, at:)` on `main`,
fails with the reason's own member, `JsonError.eof(at: 5)` (item 72).

### Language and compiler

- **A pattern binds a variant's fields by name** (Upgrading, item 74):
  `.rect(:w, h: tall)`, and a variant with one field by position too,
  `.circle(r)`. The message for a positional pattern over several
  fields gives the by-name pattern that means what the positions did,
  and coverage messages name fields the same way
  (`.d(p: none, r: none)`). The emitted Zig is unchanged. Editors
  colour a pattern's `:w` as the field's name, not as a symbol: the
  language server everywhere, and the generated grammars in a `match`
  arm.
- **`$type(x)` takes an operand that runs nothing.** Zig's `@TypeOf`
  never evaluates `x`, while the checkers walked it as run: `$size($type(<s))`
  was a move of `s` that never happened, and `$size($type(f()))` a call
  of `f` that never ran. A call, a move, a write lend, a clone, a box or
  handle, a propagation, a `catch`, or a `panic` in the operand is
  rejected, naming what was found. `$variants($type(x))`, which stopped
  the build with an internal error, is rejected as any `$type` outside
  `$size`, `$align`, `$name`, and `$plain` is. No program in the corpus
  wrote either.
- **`E.from_int(n)` is a range test when `E`'s values fill a range.**
  An enum declaring no values, whose values run from 0, or one whose
  values fill any range `lo..hi`, tests `n` against the range and casts
  it; any other enum decides by a `switch` over its values, which Zig
  lowers to a jump table or a tree of compares. Each scanned the values
  before: a hit on a 352-variant enum takes 0.2 ns (50 ns before), and
  on 2,228 values spread apart 1.2 ns (265 ns).
- **A source file or a module holds less than 2 GiB.** The limit was
  16 MiB; positions in a source are 32 bits, and the upper half of
  their range numbers the names the compiler adds past a source's end.
  A program of 24 MB of string literals, in one file or in a directory
  module of eight, checks in 0.3 s and builds in debug in under 2 s.
- **A closure that captures a field path longer than 65533 bytes is
  rejected** with a message; it crashed the compiler.
- **A call evaluates what it calls before its arguments, every form
  of it.** When a call's arguments run first, into temporaries
  (keyword arguments out of order, or an owned argument before one
  that can fail), the handle of an actor's method, a self that can
  leave (`(o?).f(...)`, `(o ?? return -1).f(...)`), and a callee that
  is a value (`pick(k)(...)`, `fs[i](...)`, `mk().f(...)`, `b.f(...)`,
  a local `f`) run first, as written, as a method's self already
  did. A function value is copied in its turn, as plain data is. An
  actor's handle, or a function read through a box, evaluated after an
  argument that took what it read was a use of freed memory; a callee
  read after an argument reassigned it called the new function.
- **A handle made for an actor's read method is dropped.**
  `mka(3).get()` and `mka(3).get()&` drop the handle `mka(3)` gives
  at the statement's end, as any method's made self is; the actor
  leaked.
- **The ownership checker is linear in a function's branches.** A
  branch's end reports a dropped loan only when some value declared in
  the branch is lent: a function of 40,000 `if` statements, each over
  its own List, checks its ownership in 101 ms (831 ms before), and
  16,000 in 38 ms (145 ms).
- **A ternary's condition binds names.** `id = v.id if r.decl as v
  else 0`, `area = r * r if s matches .circle(r) else 0`, and
  `v.id if x as v and v.id > 0 else 0` bind as an `if` condition does,
  with its ownership (an owned temporary, `?a` and `!a` views, `<a.f`),
  and the names are visible in the value before `if` only. The test
  runs first, and emit writes Zig's `if (x) |v| v.id else 0`. A postfix
  guard that binds is rejected with its own message ("a postfix guard's
  condition binds no names"), and a name an `else` cannot see because its
  condition binds it says so.
- **Emit is linear in a type's methods.** Each name written inside a
  type was compared with every method of the type; a set per type
  makes it a lookup. `rig build` of Trig's checker, whose `Checker`
  has 3,244 methods, takes 30.3G instructions to reach Zig rather than
  42.4G (2.03 s rather than 2.52 s), against 27.4G for `rig check`
  alone.
- **A shift amount past the width panics with Rig's message.** A
  run-time amount that is negative or not below the shifted type's bit
  count, for a scalar or a vector's lanes, panics with ``shift amount
  `9` is out of range for `U8` (0..7)``, the text of the constant check,
  not Zig's "integer does not fit in destination type"
  (`rig.shiftAmount`).
- **`task.select` names its arms and gives a value that `match` takes
  apart.** `match task.select(add: !a.on_recv(), sub: !b.on_recv(),
  late: time.after(50 * time.MS))!` gives a value of its own type,
  `select(add, sub, late)` in messages, whose variants are the arms'
  names: a receive's carries the value as `T?`, a send's and a
  deadline's nothing. No arm holds a closure, so the winner's body runs
  in the enclosing scope, two bodies may write one value, and arms may
  give different types; the value may be bound and matched later, or
  tested with `matches`. `time.after(ns)` is the deadline arm. Arms of
  closures are the old spelling, still accepted;
  `tools/migrate-select.py` rewrites them. An unnamed arm of the new
  form is rejected with its name to write.
- **Arms that test one optional field both ways cover the variant.**
  `.got(v?)` and `.got(none)`, with no guard, cover an enum's `.got`, so
  a `match` needs no `_` for it. An arm after them that only that
  variant reaches never runs and is rejected: `.got(_)` ("this arm never
  runs: `.got(v?)` and `.got(none)` cover `.got`"), and a `_` that
  covers nothing else. A match on errors is unchanged: such arms cover
  no member there.
- **A sigil before a `for` source's method call lends its self,** as
  before any call: `for x in !b.drain()` is `for x in (!b).drain()`,
  which was rejected ("write `(!b).drain()`"), as `?b.each()` already
  was. A call's result is walked as its type says: a `!List[T]` for
  writing, so `for x in (!b).items()` writes the elements, and a List
  made there is consumed. In a chain the sigil lends the source, so
  `for x in <xs.filter(f)`, which walked `xs` and dropped the `<`, is
  rejected with both spellings, and a `?` or `<` before a chain that
  reaches no place, which did nothing, is rejected.
- **`collect` keeps views.** A chain's items are what its source's
  `for` gives, and `ps.filter(f).collect()` of a `List[P]` gives a
  `List[?P]` that keeps `ps` lent, as one of a `List[String]` gave a
  `List[?String]`; it was rejected ("`collect` keeps each item"),
  against SPEC. A chain whose result keeps its source lent (`collect`,
  `find`, `min`, `max`, `min_by`, `max_by` of views) is written with
  the lend where it is bound, `vs = ?names.filter(f).collect()`, as
  `r = head(?v)` is; the unmarked form was accepted.
- **A loop over a read view held in a binding views what the view
  views.** `src = ?ps` then `for p in src` and `!vs.push(p)` was
  rejected, "`src` does not live long enough", where `!vs.push(?src[0])`
  and a loop over a view held in a field were accepted, as CORE §9 and
  the reference checker allow.
- **A block that holds a chain or a padded closure checks its views'
  lifetimes** (*unsound*). Their hidden names sit past the source's
  end, and the ownership checker took a node's extent from its leaves'
  raw positions, so such a block ended past every use and no view
  escaping it was reported: `best = ?qs[0]` in a block beside
  `xs.filter(f).count()` read `qs` after it was freed. A hidden leaf
  now stands where its span puts it, at its home in the source.
- **A `for` over a chain binds its items immutably,** as any `for`
  does; assigning one changed a copy and was accepted.
- **Two arms of `task.select` that lend one value to write** are
  rejected with the rewrite: "let one arm write it, or have each arm
  give a value and write `n` after the select".

- **An arm of `task.select` keeps its closure until the select runs
  it.** Emit made each arm's closure environment in a block of the arm
  that ended before the select called the arm, so an arm that captured
  (`|+k, v|`, `|?s, v|`) read a dead stack frame: it printed garbage or
  panicked. The select's block now holds every arm's parts, their
  storage fact's life `select`, each arm's channel evaluated first in
  its turn, and a later arm that fails drops the value an earlier send
  arm made, which leaked.
- **A keyword argument given twice is the call's one error.**
  `*Actor(x, mailbox: 4, mailbox: 8)` crashed the compiler, and
  `task.supervise(f, restarts: 2, restarts: 3)`,
  `*Actor.supervised(..., restarts: 2, restarts: 3)`, and `f(1, a: 2)`
  also reported a parameter missing.
- **An actor's method and `reduce` take a place lent bare where a view
  goes.** `d.peek(p)`, for `fun peek(?@, h: ?Plain)`, and
  `xs.reduce(0, g)` of a closure binding `g` were rejected as if the
  call kept the argument ("keeps `p` lent in what `peek` stores").
- **`task.select`'s arms join their types.** An arm that can fail and
  one that cannot give the type that can, in either order, and an arm
  that panics decides nothing; the first
  arm alone decided it, so `select(a.on_recv(|v| v ?? 0),
  b.on_recv(|v| chk(v)!))` was rejected and the same arms swapped ran.
- **A `par` closure in error is reported once.** `par.map(?xs, |x| x +
  nope)!` also reported "`!` needs a fallible operand; this expression
  has type `List[invalid]`"; the call now builds nothing on a body in
  error, as a generic call does.
- **Three messages say what is wrong.** `a > 2` of an `a: Int?` says an
  optional orders only beside another, and gives `a ?? x` and `if a as
  v`, where it said `Int?` cannot be ordered; `List(["p", "q"])` for a
  `List[?String]` says to push each element, `!xs.push(x)`, not a copy,
  which such a List does not take; and an error of a set whose name
  starts with a vowel is "an `AB` error".
- **A compile-time `panic` reads its message's escapes as the run time
  does.** `panic("bad \x41 \u{42}")` in a compile-time function was
  reported as `bad x41 u{42}`; it is `bad A B`.
- **A `?T` parameter takes a literal beside a `String`.** `keep(String("own"),
  "lit")`, for `fun keep[T](a: T, b: ?T)`, was "conflicting types for
  `T`: `String` and `Static`"; a `Static` binds as the `?String` it is
  read as, so `T` is `String`.
- **`sum` adds a generic's elements.** `xs.sum()` of a `[]T` with
  `T: Num` adds them, as `+` on a `T` does, and on an unbounded `T` is
  checked at each instance; it was "`sum` adds numbers".
- **A built-in type written in Rig is found by scope.** `Map`, `Set`,
  and the other types of std/prelude.rig are declared in a scope around
  each module's that names one, where any nearer name hides them. The
  Parser wrapper rewrote every leaf so spelled into the prelude's type,
  whatever it named: an enum's or error set's variant `Set` or `Map`
  vanished from its type, so a `match` without it was accepted as
  exhaustive; a local or closure parameter named `Values` or `Map` was
  "a type, not a value"; one file's `use x as Map` hid the built-in
  `Map` from every file of a directory module; and messages named
  `__rig_prelude.Map`. Each keeps its own name now, and messages say
  `Map`. `rig check` of a directory module of 400 files that name
  `Map` runs 68% fewer instructions (lexing and parsing it took 409 ms,
  now 21 ms), and bench/check's workload 2.7% fewer.
- **A match on another module's enum reads its payload fields in that
  module's types.** Emit told a binding `r?` of an imported variant's
  optional field by looking the field's type up in the matching
  module's own type store, where it named another type, or none: a
  module with fewer types than the enum's stopped the compiler.
- **`x matches none` says to write `x == none`.** It was rejected as
  "`none` matches every value", which `none`, the absent optional, does
  not.
- **A chain takes up to 64 stages.** One of 9 to 12 stages was
  rejected with a message about a hidden name (closure `0`, or `none`),
  and one of 13 or more stopped the compiler; each stage up to 64 works,
  and a longer chain is rejected with the limit. A `map` before
  `count`, whose items `count` does not read, is accepted: it was
  rejected as an unread hidden binding.
- **A type that prints itself prints whatever it holds,** a `[]U8`
  included, and a generic one whatever its type arguments are (a
  `G[[]U8]`), since its `print` method chooses what to write; a weak
  handle prints whether its value lives whatever it reaches, a `~T` of
  an object holding a `^{Shape}` with no `Print` included.
- **A `*Frozen[List[T]]` lends its `[]T` to a generic parameter,** as
  it does to a concrete one: `first(f)` with `first[T](xs: []T)` infers
  `T` from the List the handle froze.
- **The compiler says self, never receiver.** `rig check --facts`
  names the self of a method call `self` (`self call 18:9-18:13 ...`
  under `--facts=storage`, ` self` among a call's fills under
  `--facts=sema`), and the compiler's sources, tests, and docs say
  self, object, and lend where they said receiver, struct, and borrow.
  The emitted Zig is unchanged.
- **`text.find_last` searches 16 bytes at a time,** as `find` does. It
  was Zig's `std.mem.findLast`, a byte at a time for needles of up to 4
  bytes: a needle of 1 to 4 bytes at the start of a 64 KiB text is now
  found 45 to 100 times faster, and a longer one 3 to 8 times.
- **`text.Interner`'s table is at most half full.** It was rebuilt only
  past four fifths, where a miss probes about 13 slots; it now doubles
  at half, so it is a quarter to half full (it was a fifth to four
  fifths), and a lookup at 100,000 strings is about a third faster.
- **std.terminal bounds what a program's output makes it hold.** A
  char keeps at most 64 runes after its first, as Ghostty does, and a
  terminal drops the styles no cell uses once they pass 4,096 and a
  quarter of its cells. Two million truecolor SGRs and as many combining
  marks grew an 80x24 terminal without history to 164 MB; it stays under
  5 MB.
- **`terminal.Terminal.new` panics on a size that is not positive.**
  A terminal of no columns looped forever at its first `feed`, and one
  of no rows panicked deep in `print`; `new` panics at once, naming its
  arguments.
- **std's argument panics are Rig's `panic`.** std.text, std.bigint,
  std.math, and std.random raised the panics of a misused argument (an
  empty separator, a negative shift, an empty range) from Zig shims;
  each is a `panic` in the Rig function, with the same message and
  the position of the std line that raises it, and std/bigint.zig is
  gone.
- **std.utf8 checks UTF-8 for std.json and std.utf16.** One block
  check, `utf8.block_errors` (Keiser and Lemire's), serves `is_valid`,
  `rune_count`, `utf16.unit_count`, which is `utf8.weighted_count[2]`,
  and std.json's strings, which also read a sequence with
  `utf8.rune_after` and write one with `utf8.push_rune`; std.json and
  std.utf16 each held a copy. `is_valid` checks 64 bytes at a time
  where it read a rune at a time: over 1 MiB of mixed ASCII, Latin, and
  CJK text it takes 80 µs where it took 127 µs, and pure ASCII as fast
  as before. std.json's guard: gsoc-2018 takes 4.5% fewer instructions
  per byte, the other five files within 0.5%.
- **std's names, one per idea** (owner, 2026-11-04). std.json reads a
  document in one step, `json.parse(?src)!`, and fails with the reason
  as a member of `JsonError` carrying its offset; a Doc's length is
  `doc.len` and its getters `doc.int(i)`, `doc.string(i)`, `doc.bool(i)`,
  `doc.float(i)`. `BigInt` provides `Eq`, `Ord`, and `Hash`, so `==`,
  `<`, `sort`, and a Map's keys take it, and `order` replaces
  `compare` there and in std.text. One `math.pow` serves every number
  type, an integer's by squaring and a float's by Zig's `std.math.pow`.
  `slices.contains`, `index_of`, `sort.lower_bound`, and `search` take
  a view of what they look for. std.iter goes: a chain counts and sums
  any iterator, and a chain's `sum` adds items that view numbers, as a
  Map's values are (`?m.values().sum()`), which it rejected.
  `random.int` draws by Lemire's method, one multiply and a division
  only on the rare draw it rejects. `tools/migrate-std-0.3.py` rewrites
  the old names.
- **Iterator chains.** `xs.filter(f).map(g).sum()`, on any `for` source
  (a List, array, slice, range, or iterator), is the loop it means,
  checked and emitted as that loop: stages `filter`, `map`, `take`,
  `skip`, `enumerate`, `zip`, and consumers `count`, `sum`, `any`,
  `all`, `find`, `min`, `max`, `min_by`, `max_by`, `reduce`, `collect`,
  or a `for` over it (docs/design/iterators.md). `min` keeps the first
  of equal items and `max` the last, as Rust's do. Over 200,000 Map
  entries, `?m.items().filter(f).min_by(k)` ran 6-8% faster than the
  hand loop it replaces (it copies the key once, at the end); a
  filter-map-sum over 20 million `U64`s ran as fast as its loop. A
  chain's function that can fail is rejected for now. A chain is
  checked stage by stage before it is rewritten, and its errors speak
  its terms: `` `sum` adds numbers, and these items are `String`s ``,
  `` `min_by`'s key is compared with `<`; `P` has no order ``, and a
  `collect` of views gives the fix, `.map(|x| +x).collect()`. After
  `zip` or `enumerate`, `count()` counts the pairs, and `sum`, `min`,
  `max`, `min_by`, `max_by`, and `collect` ask for a `map` to one value
  first; `take` or `zip` before a `min` or `max` stops it, and a `min`
  over a List's made values continues after its first item.
- **`x matches P` tests a pattern.** It is a `Bool` anywhere, and in
  an `if` or `while` condition binds the pattern's names in the body;
  anywhere else the names flow right through `and`
  (`e.state matches .ready(s) and s > 0` in a closure). Alternatives go
  in parentheses after a space, `x matches (.a, .b, .c)`. It is the
  `match` it means, so it costs what that `match` costs. It replaces
  `x as .p`, which read as a cast and stood only in a condition.
- **Alternatives bind when they agree.** `.failed(c, _), .timed_out(c)
  => report(c)`, and the same list after `matches`, binds `c` when every
  alternative binds the same names with the same types; otherwise the
  message names the name or type that differs. Emit writes an `inline`
  prong, which Zig instantiates per variant.
- **A payload's optional in a pattern.** `.ready(r?)` matches when the
  optional field holds a value and binds it, `.ready(none)` when it
  holds none, and `.ready(_?)` tests for a value. One `<` on the
  subject sets how every binding is held: `if <e.state matches
  .ready(img?)` owns `img`. The diagnostic for a field of a read
  binding passed by value offers `<` on the subject before `+`.
- **Every form checks and lowers a pattern one way.** A match arm, the
  `Bool` of `matches`, and the one arm of an `if`, `while`, or ternary
  condition share their checks, so each accepts and rejects the same
  patterns. Alternatives that bind `name?` beside a plain field
  (`.b(m), .d(m?)`) bind the value inside the optional in every form;
  the Zig failed with "expected `i64`, found `?i64`" for a String, a
  List, an object, an `Int` in arithmetic, and a write view. A match
  arm whose alternatives name every variant runs; its Zig failed with
  "unreachable else prong". In a condition, error alternatives that
  bind, and a name alternatives bind that nothing reads, are rejected
  as the `Bool` form and a match arm reject them; the Zig failed.
  `if <s matches .a`, binding nothing, drops what the pattern leaves
  out at the end of the block, as `match <s` does; it dropped the value
  before the body. `n matches K`, `K` a module constant, compares with
  it, as a match arm does; it was rejected as matching every value.
  A literal subject compares with an `Int` constant (`match 4` / `K
  =>`), which was "expected `Int`, got `Int`".
- **Optional fields are covered value by value.** An arm that tests a
  payload's optionals covers the values it tests, each field holding a
  value or none, so arms over two fields, or over different fields,
  cover a variant once no value is left out, and a match that misses
  one names it (`.d(none, _, none)`). Rejected: an arm whose values
  the arms before it cover (`.ready(_?) => 1` then `.ready(_?) => 2`),
  which was accepted and never ran; two alternatives of one variant
  that match a value in common, or bind a name to two fields; and a
  `matches` whose alternatives name every variant, which always holds
  (`if s matches (.a(n), .b(n))`, whose Zig failed): bind its fields
  with `match`. `(.ready(_?), .ready(none))` is accepted, as
  alternatives that match different values. A test of an error's
  optional field (`.bad(n?)`, `.bad(none)`) is rejected with the
  binding to write instead; its Zig failed.
- *Unsound:* names that alternatives bind (`.b(t), .c(t)`) take the
  loans and moves one pattern's names take, in the ownership checker
  and its oracle: reassigning, moving, or reading the subject while one
  lives, and moving one twice, were accepted and used freed memory.
- **`name?` in a generic instance.** `.b(n?)` of an `E[Int?]` binds the
  value inside, by the pattern's test; its Zig failed when the type
  argument was optional. Alternatives whose name nothing reads compile
  in a generic body, and `return v` of a read binding copies the view,
  as the tail value does.
- **A clone ends a view before the call writes.** A clone that holds
  no view is made where it stands and keeps nothing lent there (CORE
  §6), so `!m.take(+e.key)` works where `e` views `m`, as in a cache's
  `trim`; `!m.take(e.key)` is still rejected. A clone made through a
  view, passed to a call that writes or moves anything, is no longer
  reported as a wasted clone.
- **A guard takes no block.** `return if c`, `break if c`, and every
  other postfix guard end their statement, and a deeper line after one
  is rejected at the guard's `if`, with the fix: `return` in each
  branch, or no `return` where the `if` is the function's last
  expression. It was "unexpected indentation". A guard's condition
  still continues on a deeper `.` line.
- **`text.find` tests 16 places at once.** std.text's `find`, and
  `count`, `contains`, `cut`, `split`, and `lines` through it, find a
  needle of two bytes or more by testing 16 places a match may start at
  with two compares of 16 bytes, at its first and last bytes, or at its
  two rarest over a text of 64 KiB or more, and confirming each
  candidate; Zig's `std.mem.find`, which it replaces, tested one place
  at a time. A needle of one byte keeps Zig's `findScalar` for a text's
  first 4 KiB and, on aarch64, steps 64 bytes past it. On the Mac, over
  lib.dom.d.ts (2.4 MB), a miss of a 3-byte needle takes 72 µs where it took 2.98 ms,
  of a 12-byte one 71 µs where it took 711 µs, of a 40-byte one 73 µs
  where it took 303 µs, and of one byte 30 µs where it took 50 µs (66%
  faster); no search of 8 bytes to 4 KiB is slower. `bench/text/guard.py`
  holds each search's instructions to a baseline, and AGENTS.md makes it
  a gate for compiler, runtime, and std changes, as the json and hash
  guards are.
- **Small objects of integers are one word.** An object whose fields
  are integers, slots, or other such objects, filling 8, 16, 32, or 64
  bits exactly, is word-sized. A read view of it copies it, as one of a
  number does. Emit holds it as a Zig `packed struct`, which is made,
  copied, and compared as one word: there are no two half-word stores
  then read as one load, which the processor cannot forward. It stays a
  plain struct where a write lend anywhere in the program takes one of
  its fields' addresses (docs/internals/INTERNALS.md, "Word-held
  objects"). Programs mean what they meant.
- **A match on an error value binds what it checked.** A read match's
  catch-all of an `error`, or of a set whose members carry fields, is a
  view of the error where it is, and a write match's a write view, so
  `match a` then `y` lent on as `?y`, `!y`, or `y` builds; it was bound
  as a copy that the view it was used as did not fit, a Zig error. A
  guard's `g: X` binding of such an error, `X` a set without fields, is
  the error's code as an `X`, as the arm's is; it was the whole error.
- **A field's default may be a vector constant.** `v: Quad = NONE`,
  with `NONE = Quad.splat(0)`, builds: the default reads the value the
  constant was made from, which Zig knows when it compiles, while the
  program's other uses of `NONE` stay run-time values.
- **A statement's loans end at their last use.** A loan a statement
  took lasted to the statement's end; it now ends at the last use of
  the value that carries it (CORE sentence 6), in the order CORE §6
  gives: a binding's last use in its statement, and an argument or
  operand once its call returns or its operator yields. Plain data read
  as a value (an operand, a field or element read, an argument of a
  plain type) is copied where it stands, through a view too, and keeps
  nothing lent. So `x = ?v[0]` then `!v.push(Item(n: x.n))`,
  `print(firstw(!v).n, v.len)`, `print(w == a)` with `w = !a` and `a`
  plain data, `print(r == bump(!a))` with `r = ?a`, a `match find(!v)`
  or `if o as it` whose body writes `v` after its payload's last use,
  `mk(?v).len + grow(!v)`, and `v, s = mk(?s)` with `v` not read again
  are accepted. Still rejected: a view an earlier argument or operand
  hands over while a later one writes what it views
  (`print(first(?v), bump(!v))`, `f(r, bump(!v))`), a binding read in
  a loop it was declared outside of, a match guard that writes what a
  later arm reads, and a name that a call, an array, or an assignment
  reads where it runs, after a later operand (`f(b: r, a: bump(!v))`,
  `xs[bump(!v)] = r`). This only accepts more programs; the emitted Zig
  of every program accepted before is the same.

- **An argument evaluated first reads a held view into a value.** A
  call whose arguments go into temporaries first (keyword arguments
  given out of order, or an owned argument before one that may fail)
  gave a name, field, or element holding a view, passed where a value
  goes (to a function, a method, or a constructor), the view's type
  while writing its value: `g(b: r, a: bump(!v))` with `r =
  ?u[0]` and `b: Item` was accepted and failed in Zig. The temporary
  now has the value's type wherever the checkers recorded that the
  parameter or field reads the view through.

- **A loop reads a view a call returns where it points.** What the
  loans of a value name (a place, a value made in its statement, both,
  or neither) is one fact, decided by `sema.viewsOf` from what each part
  hands over (CORE §9, now built), and recorded where a loop's source
  asks it. A `for` over a call's returned view of places walks it in
  place, as it walks a place: `for x in first(?ls)`, a path through one
  (`pick(?lss)[0]`), a view field of a made value (`wrap(?xs).items`), a
  lend of one (`?first(?ls)`), and a write view one returns
  (`!first_mut(!ls)`), where a List of owners was rejected with "bind it
  to a name first". The owner stays lent while the loop runs. A view
  whose loans name a value made in the header is still rejected, and
  the hint now names that value (`bind mk() to a name first`). This only
  accepts more programs; the emitted Zig of every program accepted
  before is the same.

- **A `for` over a call keeps lent only what its view carries.** The
  loans its header takes end with the header (CORE §3), and the loop
  holds what the source's value carries: of `b.all()`, whose method
  says `from @items`, only `b.items`, as `r = ?b.all()` does; of
  `find(?lss, ?k)`, only `lss`. So the body may write `b.other` or `k`,
  where all of `b`, and `k`, stayed lent for the loop.

- **A member's facts live in the tree.** A type declaration holds the
  names of its `pub` members and its read-only fields in its `pubs` and
  `read_only` groups; a function the names of its `once` parameters in
  its `once` group; a method declared outside its type's body the tag
  `outside`; and a `for` whose `?` reaches the self of its source's
  first method call the tag `lent`. They replace five tables of the
  parser wrapper's, keyed by node id or source position, and the
  ownership checker reads a `once` parameter from the function's
  recorded origins. A stray `rarely` is found from the tree. No
  program's meaning changes: the emitted Zig is the same.

- **`rig check` of Trig is twice as fast in a third of the memory.**
  On the Mac it takes 1.9 s where it took 3.9, with 58% fewer
  instructions, and peaks at 0.65 GB where it peaked at 2.15. Sema's
  integer-keyed tables hash by one multiply, not Wyhash; what a view of a
  type could hold is worked out once per pair of types; decisions and
  expression types are kept by node id; and the compiler allocates from
  `smp_allocator`, not one arena that kept every buffer a table grew out
  of. What `rig check` accepts and the Zig it emits are unchanged
  (docs/history/records/2026-10/check-speed/).

- **Parentheses and bounds live in the tree.** The grammar keeps a
  parenthesized expression or type as `(paren e)`, which the parser
  wrapper reads for the self-sigil rule (`!(v.pop())` against
  `!v.pop()`), a handle's suffix (`*(T?)`), and a `??` chain's grouping,
  then drops, so the wrapper no longer lexes the source again after a
  sigil or compares where nodes start. A declaration's type-parameter
  bounds are its `bounds` group in the IR (`owner_bounds` for a method
  declared outside its type's body), which the resolver reads from the
  declaration, in place of three tables keyed by source position.
  `rig parse` shows `(paren e)`, and `rig normalize` each declaration's
  bounds. No program's meaning changes: the emitted Zig is the same.

- **Plain data views nothing.** SPEC's "Plain data" is CORE's plain
  kind: a value that copies, owns nothing, and views nothing. A
  `?String`, and an object, enum, optional, or array holding one, is a
  view, as CORE §1 says and as the compiler already treats it
  (`$plain(?String)` is `false`). A `Cell` or `Signal` holds a value
  that copies and whose only views are `?String`s, as before. Docs
  only: no program's meaning changes.

- **`target.debug`, the build mode.** `std.target` gives `debug: Bool`,
  whether the build is a debug build, which checks for leaks (`rig run`,
  `rig test`, and `rig build` without `--release`), false in a release
  build. It is a constant the build sets, as `target.os` is. So a
  program can end at once after its output in a release build, with
  `os.exit(code) if not target.debug`, and still be dropped and
  leak-checked in a debug one.

- **`target.has(f)`, the CPU's features.** `std.target` gives
  `has(f: Feature) -> Bool`, whether the CPU the program is compiled for
  has feature `f`: a value of the built-in enum `Feature`, whose
  variants are Zig's names for the features of x86-64 and arm64, merged
  (`.avx2`, `.bmi2`, `.sse4_2`, `.neon`, `.sha3`, `.sve`, ...), false
  where the architecture has no feature by that name. Called on a
  variant it is a constant, checked as `target.arch` is, so
  `LANES = 8 if target.has(.avx2) else 4` keeps both branches and Zig
  takes the one the CPU picks. A Zig-backed function may be an
  `inline fn`.

- **`none` of a large optional is one store.** A `T?` over 16 bytes
  whose `T` is an object, a payload enum, or an array writes `none` by
  its flag alone, where Zig wrote every byte of it zero: an empty pop of
  sanstun's 176-byte `Event?` takes 0.26 ns, from 1.9. A payload enum's
  optional now goes through the optional helpers, as an object's does,
  and under `RIG_STRICT_OPTIONALS` is a tagged struct too. A payload
  variant literal compared with an optional (`o == .square(side: 2)`)
  is its payload's value.

- **`target.os`, the operating system a program is compiled for.**
  `std.target` gives `os: Os` beside `arch: Arch`: a value of the
  built-in enum `Os`, whose variants are Zig's (`std.Target.Os.Tag`:
  `.macos`, `.linux`, `.freebsd`, `.windows`, ...), lowered to Zig's own
  type and checked as `Arch` is. A constant that differs by system, a
  signal's number or a `sysconf` name, branches on it,
  `SIGBUS = 7 if target.os == .linux else 10`, and Zig keeps the branch
  the target picks.

- **`rig test std.NAME` runs a standard library module's own tests.**
  `rig test std.crypto` loads `std.crypto` from the library in use, the
  one built into `rig` or `RIG_STD`'s, as the library loads it, and runs
  its test blocks, a directory module's `*_test.rig` files included, so
  a test reaches the module's private names. `rig test std` is rejected,
  and a path still names a program's file.

- **A view of an array held where a slice goes is lent as one.** A
  `?[4]U8` parameter or binding passed bare where a `[]U8` goes, as an
  argument, a binding's value, or an assignment's, reaches Zig as the
  address it holds, where it was written as the array and rejected by
  Zig; a field or an element always was.
- **A short form a fallback gives is written with its type.** The
  checker records each `.name` and `.name(fields)` a `??` or `catch`
  fallback gives, through a branch, an arm, or a block, a bound
  `catch |e|`'s handler included, since its enum's type comes from the
  value the fallback stands for, which Zig does not see: `f() catch |e|
  .err(e)` for an `Out?!E`, and `o ?? (.red if n == 1 else .blue)`,
  were accepted and then rejected by Zig.

- **A lent String or List is appended to in registers.** A function
  lent a `String`, or a `List` with no inline room, to write, which uses
  it in a loop, holds the String's or List's header (its pointer,
  length, and capacity) in a local for its body and writes it back as it
  returns: the storage fact `held_header`. The call's write loan is the
  header's only one while the function runs, so no other code can see
  the difference, and a loop of appends no longer stores and reloads the
  length each time. coreutils' `basenc --base16` encode, whose loop
  appends to a lent String, takes 81 ms of user time on the Mac, where
  it took 218 (and 119 before #780, whose paired load of the length and
  capacity stalled on Apple cores). Not held: a parameter a task, a
  closure, or a `raw` block names, or one of a function whose result
  holds a view (docs/history/records/2026-10/store-forward/).

- **`std.hint.keep`, `net.Ip` and `net.Addr`, and an `Instant` that
  adds and orders.** `hint.keep(?x)` is Rust's `black_box`: an empty
  `asm volatile` that takes `x`'s address and clobbers memory, so a
  benchmark's result is computed and no load moves out of its round.
  `net.Ip` is an IPv4 or IPv6 address and `net.Addr` one with a `U16`
  port, plain data that compares, hashes, prints in the usual text
  (RFC 5952 for IPv6), and parses (`Ip.parse("::1")`,
  `Addr.parse("[::1]:51820")`); `ip.prefix(n)` keeps the first `n`
  bits, the key of a limit by /32 or /64. `time.Instant` is `: Ord`,
  with `t.add(ns)` and `Instant.at(ns)` for code handed the time. A
  Zig-backed function of the standard library may take bare type
  parameters, which its Zig function takes first, when it cannot fail.
- **`file.unlink` and `file.rmdir` remove one kind.** `unlink(path)`
  removes anything but a directory, a symbolic link itself and never
  what it names, and `rmdir(path)` only an empty directory; each gives
  `false` when nothing was there, as `remove` does. Each is one system
  call, so a program that must refuse the other kind needs no `stat`
  first, and each failure is the system's own: `rmdir` of a file is
  `FileError.not_directory`, `unlink` of a directory `is_directory` on
  Linux and `not_permitted` on macOS. `remove` stays either, as C's
  `remove` and Go's `os.Remove` are.
- **A `file.File` syncs, says whether it is a terminal, and opens a
  FIFO without waiting.** `f.sync()` writes the file and what the file
  system records of it out to the device and waits until it has them
  (fsync, or `F_FULLFSYNC` on macOS, which also empties the drive's
  cache), `f.sync_data()` the bytes alone (fdatasync), and
  `f.sync_fs()` the file system that holds it (Linux's syncfs; every
  file system elsewhere); `os.sync()` writes out every file system, as
  sync(2) does, on the blocking pool. `f.is_terminal()` asks isatty, so
  `io.stdout().is_terminal()` decides whether to print columns.
  `file.open(p, wait: false)` does not wait for a FIFO's writer, and
  the File's reads wait as any File's do. The descriptor stays private.
- **std.io gives the standard streams.** `io.stdin()`, `io.stdout()`,
  and `io.stderr()` are `file.File`s on descriptors 0, 1, and 2, left
  open when dropped, so `cat` is `io.copy(!f, !out)` and stdin reads as
  any file does, a block at a time, without opening `/dev/stdin` (which
  on Linux opens the file again, losing a shared offset and truncating
  a `>>` target). A write to stdout goes through `print`'s buffer, and
  one to stderr writes that buffer out first, so all four stay in order;
  a write adds no newline, and `File.flush` writes the buffer out. A
  write that fails is a `FileError`, not the end of the program.
- **`File.read` reads into the caller's buffer.** The read fills the
  room `into` has, on the blocking pool, and allocates nothing when it
  has room for `max` more: one buffer, cleared and read into again,
  carries a whole file. Reading 247 MB 64 KiB at a time into one buffer
  takes 19.3 ms on an M-series Mac, against 32.6 ms before (24.9 ms with
  a fresh String for each read, now 19.7 ms) and 19.6 ms for `cat`.
- **`FileError` keeps the system's reason.** Each errno a file call
  meets is its own member (`no_space`, `broken_pipe`, `loop`,
  `cross_device`, and seven more), and `file.reason(e)` gives the
  system's words for it, as `strerror` does: `true: No space left on
  device` prints as the system's tools print it, not as `Input/output
  error`.
- **A member written short, `.name` or `.name(fields)`, is the error
  value its set makes, wherever the set goes.** The checker records the
  set it names, and emit writes from that: `.bad(at: 3)` passed for an
  `Oops`, returned, held in a field, a List, an array, a Map, a branch,
  an arm, a closure, or a fallback was accepted and then rejected by Zig
  as a field of `rig.ErrorValue`, and so was `.plain()`. Where `error` or
  a union goes, `.name(fields)` is the member of the one set that has
  it, as `.name` was; `.bad` without its fields there is rejected, where
  it was accepted and read fields never written (*unsound*). A member of
  a set without fields is widened to an error value there, and a
  default `.plain` of a set with fields is one. A short-form member lent
  where a view of `error` or a union goes is rejected as `E.name` is.
  `.bad(at: 3)` where a `T!` goes says to name the error set. A payload
  variant as a `??` or `catch` fallback in print's arguments names its
  enum, which Zig needs there.
- **`os.on_broken_pipe(how)`:** a program that calls
  `os.on_broken_pipe(.die)` dies by SIGPIPE when the reader of its
  stdout closes the pipe, as a C program does, so `yes | head -1` gives
  a shell status 141, whether it writes by `print` or through
  `io.stdout()`; `.exit`, the default, still ends a `print` quietly with
  status 0 and fails an `io.stdout()` write with
  `FileError.broken_pipe`. A failed `warn` is still dropped, and a socket's closed peer
  is still `net.NetError.closed`. `.inherit` follows the program's
  parent, as uutils' coreutils do: it is `.die`, unless the program
  started with SIGPIPE ignored (`trap '' PIPE`), when it is `.exit`, so
  a write of `io.stdout()` fails with `FileError.broken_pipe` and the
  program can report it.
- **A SIGSEGV or SIGBUS that was sent ends the program by that
  signal.** `kill -SEGV`, `kill -BUS`, or a program's own `kill` of
  itself ends it as the signal's default action does, status 139, or
  138 for SIGBUS on macOS and 135 on Linux, with no message. The stack
  guard's handler and the sanitizer's took every such signal for a
  fault outside their pages and returned, so a sent one was lost: the
  program went on, a second one aborted it (134), and a later stack
  overflow lost its message. A real fault is reported as before. A sent
  SIGILL or SIGFPE does the same, status 132 or 136, where a debug or
  `--release` build reported it as an illegal instruction or an
  arithmetic exception, with a trace, and aborted (134).
- **A blocking call ends when its task stops, with or without tasks.**
  A file's open, read, or write waiting on another process (the open of
  a FIFO no one writes, a read of an empty pipe, a write to a full one)
  fails with `task.Stop.timeout` at a `time.within` deadline, and SIGTERM
  or SIGINT ends a program waiting in one with status 143 or 130. In a
  program that made no task the open retried the signal's EINTR forever,
  and no deadline could end any of them; in a task the wait ended but
  the call's pool thread stayed blocked, holding a read's buffer, which
  the leak check then reported, and the program's exit waited a second
  for it. Every retry of a blocking system call now asks the task
  whether to stop; with no tasks a deadline sets an alarm that wakes the
  call, and on the blocking pool the waiter that leaves wakes the call's
  thread.
- **`std.crypto`: WireGuard's primitives, in Rig and in constant
  time.** `crypto.ChaCha.of(key)` and `crypto.XChaCha.of(key)` seal and open
  ChaCha20-Poly1305 and XChaCha20-Poly1305 in place
  (`tag = c.seal(!packet, nonce, header)`, `c.open(!packet, tag, nonce,
  header)!`) or from one buffer into another (`seal_into`,
  `open_into`); an open with a wrong tag fails with `crypto.Forged` and
  leaves zeros. `std.crypto.x25519` has `Secret` with `public()` and
  `share(peer)!`, which refuses a low-order key with
  `KeyError.low_order`; `std.crypto.blake2s` has `hash`, `mac[n]`,
  `Hasher`, `hmac`, and `Hmac.of(key)`; `crypto.wipe`,
  `crypto.equal`, and `crypto.random` round it out. Key objects keep
  their keys private, print as `ChaCha(…)` and the like, and wipe
  themselves when they drop. A small Zig file sets Arm's DIT bit around X25519, wipes so the
  optimizer keeps it, and keeps masks from becoming branches. On the
  Mac X25519 is 1.3x as fast as dalek and BLAKE2s 5% to 14% faster than
  blake2; the AEAD beats ring at 8192 bytes and on most opens, and
  trails it on shorter seals (record:
  docs/history/records/2026-10/std-crypto/).
- **ChaCha20-Poly1305 on x86-64 MACs a block at a time.** Past 192
  bytes, the loop on x86-64 runs Poly1305 on 64-bit limbs, four blocks
  one at a time after each of the first 8 double rounds, as a measured
  Zig ceiling does: its one multiplier port makes arm64's 44-bit,
  four-block step twice the work. arm64 keeps that step, as fast as it
  was. The loop is one function, generic over its MAC, and
  `rig test std.crypto` checks both MACs on any machine.
- **A range's counter has its bounds' type.** The counter of `for _ in
  a..b`, and of a bare `for a..=b`, has the type the checker records on
  the range, as a named binding's always did: a range of `U64`, `U128`,
  or `I128` bounds was accepted and then rejected by Zig, which got an
  `i64` counter, and a narrower one counted in `i64`. Every integer type
  runs through its largest value with `..=` and from its smallest.
- **A HashMap's `ensure` lends the value where its table found the
  key.** The table's `ensure` peels the home group, as a lookup does, so
  a key found there returns before the probe keeps a free lane, and it
  lends the value from the slot it found rather than giving an index
  that `value_mut` turns back into the slot; it writes the HashMap's
  `len` only for a new key. A put keeps its own pass, which lays out
  faster for new keys. `ensure_with` and `ensure_by` lend a key's
  value from `edit` when it is there. knucleotide's counts on tables of
  4, 16, and 256 keys (`kn12.rig`) take 9%, 15%, and 13% less time on
  the Mac, within 5% of Rust's hashbrown either way, and 33%, 28%, and
  34% less on pup, less than hashbrown's; bench/hash's `ensure` and
  `ensure_with` rows take up to 13% less on the Mac and 24% on pup, no
  row slower
  ([small-table.md](docs/history/records/2026-10/hash-race/small-table.md)).
- **A large optional result through an API object goes out through
  the caller's place.** A table entry whose result is an optional wider
  than three words, a `Hit?`, writes the value through a place the
  caller lends and returns whether there is one, so a `none` writes
  nothing; the call gives the same `T?` as before. A `none`'s payload,
  and that place, are no longer filled with 0xaa in a safe build.
  ray-dyn: 10% fewer cycles in a fast build and 28% fewer in a safe one
  on the Mac, 18% and 21% fewer on pup, where it is now level with the
  Rust's `Box<dyn>`.
- **A loop of appends keeps a String's or a List's fields in
  registers.** A String's `push`, `reserve`, `push[T, e]`,
  `push(v, keep: k)`, and `add`'s bytes, and a List's `push` and
  `reserve`, grow through one out-of-line function each that takes the
  buffer and returns the grown one by value, so no append passes the
  String's or List's address to a call, and a local's length is no
  longer loaded and stored back on every append. On the Mac a loop of
  pushes to a local String takes 32% less time, to a local `List[Int]`
  39% less, and to a List in a field 21% less; the Benchmarks Game's
  revcomp plain takes 25% less, knucleotide plain 11% less, and Trig on
  pup runs ts-pattern 1.6% and zod3 1.0% faster.
- **A shared value made in a variant's call is the payload's value.**
  `Frame.bulk(data: *Frozen(String("x")))`, and a `*Chan[T](n)` or
  `*Actor(x)` made there, recorded its own signature on the variant's
  callee, so the variant was written as a Zig call that did not
  compile; each call now records only its own. `*Actor(x)` takes its
  type from `x` wherever an `*Actor[T]` is expected (a typed binding,
  an argument, a field, a payload), as `*Frozen(x)` does; it was
  rejected as an opaque type before.
- **`slices.reverse` swaps the first half with the last, its indexes
  proven.** It counts `i` over `0..n / 2` and swaps `xs[i]` with
  `xs[n - 1 - i]`, and the proof pass now proves both: a `for` over
  `0..b / c` bounds its binding by `b`, an index `b - c - i` counted
  down from the end is in range when `i + c <= b` and `0 <= i`, and a
  `!s.swap(i, j)` whose two indexes are proven omits their tests
  (`rig.swapProven`). Its loop was 13 instructions a swap on arm64
  against Rust's 6, and fannkuchredux, which flips with it, took 10%
  more cycles than Rust's; it now takes the same (n = 11: 6.32 billion
  cycles on the M5 against Rust's 6.33, 8.67 on x86 against 8.69).
- **A generic function is inlined by the size rule.** The compiler
  inlined no function with compile-time type parameters unless it was
  marked `inline`; it now judges one as any other function, under the
  largest frame of its instances, so a small generic helper costs what
  the same helper written for one type does. The ray tracer's generic
  `ray_color` needed `inline` for that: without it ray-dyn took 3% more
  cycles, and now takes the same as with it.
- **An instance calling another instance is no cycle.** The yield
  checks of recursion (docs/internals/scheduler.md) treat each instance
  of a function whose compile-time parameters are values as a function
  of its own, and skip a call in an `if` branch its values rule out, so
  `at[true]` calling `at[false]` no longer puts a check at `at`'s
  entry. The check on every call kept LLVM from vectorizing the calls
  of `at` in spectralnorm's inner loop: without it spectralnorm-fast
  takes 1.65 times fewer cycles. An instance that reaches itself, as
  `down[true]` calling `down[false]` calling `down[true]`, still checks.
- **A method call's self is lent where it is, an element too.**
  `?@balls[i].hit(lo)` on a `List[Ball]` whose `Ball` copies gave `hit`
  a view of a copy of the element, so a result that keeps self (`from
  @`) viewed a temporary the next turn of a loop wrote over: every hit
  took the last ball's material. Each element on the path of a lent
  self (`?xs[i].m()`, `?xs[i].f.m()`, `?g[r][c].m()`, a slice's element,
  a generic method's self) is now reached in place, as a `!` self
  already was. *Unsound before.*
- **A write call whose value is used is written short,** `x =
  !v.pop()`, `t = !@new_node(k)`, `while !it.next() as x`, in a
  binding, an argument, an `as` header, under `??`, and in a result.
  Only a call whose method declares a `Bool` result (or `Bool!`) keeps
  its `!` in parentheses where its value is used, `if (!seen).add(k)`,
  so it never reads as `not`; a call returning a `T` is short even
  where `T` is a `Bool`. The long form `(!v).pop()` stays valid
  everywhere. The change only accepts programs rejected before, and
  `tools/drop-write-parens.py` drops the parentheses no longer needed.
- **`^T?` and `~T?` are a pointer's size:** `none` is the null
  address, as it is for a `*T?`, so an optional box or weak handle is 8
  bytes, not 16, and a list node of an `Int` and a `^Node?` is 16 bytes.
- **A field taken with `<p.f` and assigned again drops nothing:** the
  ownership checker knows it holds `none` until it is written or lent
  to write, so `@head = ^Node(elem: <e, next: <@head)` stores without a
  drop of the old value; a drop of an optional tests for `none` where
  it is, before it calls out.
- **The last drop of a short chain of boxes or handles calls nothing
  more:** the queue that deep chains are released through is drained
  only when a release left something in it.
- **A `*T` handle's drop is inline while the count stays above zero:**
  the decrement and its test are where the handle drops, and only the
  last handle's release is a call.
- **An optional view compares as the optional of what it views:**
  `(?Int)? == 3`, `!=`, beside `none`, an `Int?`, or another `(?Int)?`,
  `(?String)?` beside any text or optional of text, and `(?P)?` of an
  object that provides `Eq`, as `?Int == 3` and `Int? == 3` did.
- **A taken binding that owns a resource is lent to write:** `if <o as
  node` then `bump(!node)` of a `bump(h: !*Node)` compiles, as it did
  for a `String`, a List, or a box, for a handle too, in `if … as`,
  `while … as`, `match <x`, and `for x in <v`, in a generic body as in
  a plain one; the binding is a Zig `var` wherever it is written
  through, where a handle's was a `const` that Zig rejected. A taken
  binding of plain data stays a copy that is not written, and one of a
  type parameter's value is moved into a new binding: `new x = <x`.
- **A read view of a handle changes nothing.** A write lend reached
  through any read view is rejected, a Cell or Signal behind a handle
  the view holds or reaches included, with the read view's message,
  "cannot lend to write through a read view `?*Node`"; a handle field
  under a read view (`!w.h.c.set(5)` with `w: ?W`) named the shared
  handle instead. The emitted Zig had written through a `*const`
  (Upgrading, item 51).
- **A generic object holds an optional view of itself:** `prev:
  (?Frame[T])?` in `obj Frame[T]`, a pair of generic objects that view
  each other, and an enum that views itself compile, as their plain
  forms do; a view of an object is a pointer whatever its type
  arguments. A field that names the object's own optional, `T?`,
  anywhere the object's layout needs it (`?Node?`, `List[Node?]`,
  `^(Node?)`, `*(Node?)`, or a generic instance whose fields name it)
  is rejected with the two forms to hold instead, `(?Node)?` or
  `^Node?`; Zig rejected each before.
- **A literal is self of a call through an API:** `Twice.twice(4)` and
  `5.twice()`, given `add Int: Twice`, call `Int`'s method, as
  `Twice.twice(x)` of an `x: Int` does, and a literal that does not fit
  `Int` is reported there.
- **`async` and `await` say what Rig writes instead:** a task is
  started with `f(x)&` and waited for with `>t`.
- **`rarely` in a branch is unlikely:** a `rarely` that starts a branch,
  a `catch` handler, or a loop's body emits Zig's unlikely hint, which
  keeps the block near and lays out the code around it for the path
  that skips it; a `rarely` that starts a function's body still emits
  the cold hint, which moves the function out of line.
- **A frozen value's allocation has no weak count.** A `*Frozen[T]`
  holds a strong count and the value, 8 bytes less than before, and its
  last drop is one atomic decrement that frees the allocation, as a
  frozen value has no weak handle. A `*T` is unchanged
  ([frozen-no-weak](docs/history/records/2026-10/frozen-no-weak/README.md)).
- **`!s.swap(i, i)` leaves the element in place** without handing Zig's
  `std.mem.swap` one place twice, which Zig leaves undefined.
- **A `*Cell` of one word has a cache line of its own** in a program
  that makes tasks: its allocation is aligned and sized to 128 bytes,
  where it took 24. Four tasks each adding to its own Cell, the Cells
  made one after another, took 4-10× as long as one task did. They now
  take the same time
  ([atomics](docs/history/records/2026-10/atomics/README.md)). Every
  other `*T` keeps its size.
- **`for x in ?h` walks a List or an array that a shared handle
  holds**, `*List[T]`, `*Frozen[List[T]]`, or `*[N]T`: it reads each
  element in place, with the loan on `h`, as `?h` lends the value the
  handle holds (SPEC §6 "for"). Tasks walk one frozen List each through
  its own handle. `for x in !h` and `for x in <h` stay rejected, each
  with its own message, since nothing is written or taken through a
  handle.
- **A type that contains itself is told to box the field that leads
  back:** "`Node` contains itself by value through `next`, so it would
  have no finite size; own it through a box (`next: ^Node?`), or share
  it through a handle (`*Node`)". The message suggested only `*Node`, a
  shared handle, which a tree or a list of its own nodes does not want.
- **The runtime's hot helpers make none of Zig's checks that the
  runtime's own invariants prove** (`len <= buf.len`, `len < n`, a
  block aligned by its class) in an optimized build: List's `pop`,
  `items`, and `IntoIter.next`, `at`, `elemPtr`, and `swap` after their
  index test, a table's `push`, String's copies, `FnRef`'s context,
  `freeSlice`, and the allocator's `free`. A debug build keeps the
  checks and asserts each invariant. Trig retires 1.7% fewer
  instructions on ts-pattern and 1.3% fewer on zod3, with `.text` 2.2%
  smaller
  ([runtime-unchecked.md](docs/history/records/2026-10/perf-stage/runtime-unchecked.md)).
- **A Map or Set is 64 bytes, a cache line** (it was 112): the table's
  small tags share their place with an indexed table's index pointers,
  and its counts are narrower; an indexed table of 33 to 48 entries holds
  room for 48 rather than 64. Lookups, puts, takes, and walks run as
  before. On pup, Trig's peak memory is 3.5% lower on ts-pattern (9.8 MB)
  and 4.3% on zod3, with 5-7% fewer L3 load misses and 3-6% fewer kernel
  cycles, user cycles level
  ([small-maps.md](docs/history/records/2026-10/hash-race/small-maps.md)).
- **bench/hash's guard builds its key lists out of line** (`called`), so
  each row's loop runs to the List's length rather than to a constant
  LLVM knows and may build again on every lookup. With it, Rig before
  and after growth by value counts the same on every row (HashMap
  text-hit 100.78 and 100.84 instructions, text-miss 61.96 and 62.15),
  where with the constant the HashMap's text rows read 3.3 and 3.6% more
  after it. The baseline is written again.
- **bench/hash's guard gives the same counts every run.** Each row's two
  runs differ by about 1,000 million instructions, and each count is the
  least of 5, so the 1 to 2 million instructions the kernel adds to a
  run move a row by 0.2% at most, where they moved a cheap row by up to
  7% and failed the guard on `main` in 2 runs of 5. The baseline
  is written again for the Map of 64 bytes, whose rows it predated.
- **bench/hash times each row in a function of its own**, for every
  contestant (`called`, `noinline`, `#[inline(never)]`,
  `__attribute__((noinline))`, `//go:noinline`), so a row's loop is
  compiled for itself and not with the other rows of its group. Every
  line's checksum is unchanged; the guard's program already timed each
  row alone, and its baseline is unchanged.
- **A HashMap grows without waiting on its own stores, on x86-64.** A
  growth to twice the groups places each entry at the next free lane
  of its new group, kept as a count, where it loaded the group's control
  bytes just after the entry before it wrote a tag there, a load that
  waits for the store to commit. bench/hash's growing inserts are 5-36%
  faster on pup and no row is slower; arm64, whose random-key inserts
  were 4-6% slower with the counts, keeps its placement
  ([rehash-counts.md](docs/history/records/2026-10/hash-race/rehash-counts.md)).
- **The built-in tables have a guard.** `bench/hash/guard.py` counts the
  instructions per operation of `Map` and `HashMap` on Int, text, and
  two-word keys, and fails any row more than 2% over its baseline, as
  `bench/json/guard.py` holds std.json; AGENTS.md makes it a gate for
  compiler, runtime, and std changes.
- **`String(...)` is one block of its length.** Text of up to 256 bytes
  is written on the stack and allocated once, as Rust's `format!` makes
  one block, where it grew the String's buffer piece by piece and left
  each key scattered with spare room. bench/hash's text hits at 100,000
  keys take 7.0 ns, not 16.3, against the Zig prototype's 5.7, and text
  removes are faster than the prototype's. A HashMap walk steps by the
  table's `next_slot`, with no checked arithmetic in the loop, so its
  iterate rows are level with the prototype; a HashMap prefetches its
  40-byte text slots; and a Map's rebuilt index clears only its tags
  ([table-gaps.md](docs/history/records/2026-10/hash-race/table-gaps.md)).
- **A float provides no `Ord`.** A NaN is neither below nor above a
  number, so `T: Ord` takes no `Float` or `F32`, a header that names
  `Ord` takes no float field, and a float has no `order`; each
  rejection names `total_order`, or a float's `min`, `max`, or `clamp`
  in place of `math`'s. Comparing two `obj V: Ord` values with a NaN
  field reached Zig's `unreachable`, and `sort.sort` left floats with a
  NaN unsorted. `<` on floats stays IEEE 754's.
- **Floats have methods that compare them.** `x.min(y)` and `x.max(y)`
  give the smaller and the larger float, and a NaN loses to a number
  on either side. `x.clamp(lo, hi)` limits `x` to `lo..hi`.
  `x.total_order(?y)` is the `Order` of IEEE 754's totalOrder, which
  places every float, NaN too, so floats that may hold a NaN sort with
  `sort.sort_by(!xs, |a, b| a.total_order(?b) == .less)`. A `T: Num`
  (and so a `T: Integer` or `T: Signed`) is compared with `<`, `<=`,
  `>`, and `>=` as a number is, and `math.abs` takes `T: Signed`.
  They take the place of `Ord` for floats (SPEC "Floats in order").

- **A generic body's own values hold no untracked view.** A `T` the
  body holds by value carries no loan it tracks, so an instance whose
  type argument can hold the view the body could put in one is refused
  at the call or type that makes it, with a note at the body line:
  where a function value is given a write view of one beside another
  view, where the body holds as one a function value's result given a
  view of memory it owns, and where a type argument's method gives a
  view of self or an argument held as one. The function value's type at
  the instance decides (`sema.defaultOrigins`), so `update` of a
  `Map[?String, Int]` passes. A method's requirement is checked at each
  call of it, so a `Map[String, (?String)?]` is refused only where
  `update`, `retain`, or `ensure_with` is called on one, and
  `ensure_with` keeps nothing of `make`. The oracle refuses those three
  calls alike. A write view of any read view, `!?T`, is rejected as
  `!?String` is, which also ends the Zig a closure's `!?List[Int]`
  parameter could not compile.
- **`HashMap[K, V]` and `HashSet[K]`**, built in beside `Map` and `Set`:
  hash tables whose iteration order is unspecified, with every member
  of `Map` and `Set`, declared as theirs are, but `Map.at`. Their
  entries are held by the compiler built-ins `UnorderedMap[K, V]` and
  `UnorderedSet[K]`, bench/hash's `zig-hash` in the runtime
  (src/unordered.zig). Against the Map, on the Mac and pup: removes at
  4M keys 25-35% faster, turnovers of 1,000 keys and up 23-52% faster,
  misses at 3M-4M 52-81% faster, random hits there 35-45% faster; walks
  and text removes stay the Map's. Of bench/hash's 104 rows, 60 on the
  Mac and 77 on pup are within 5% of zig-hash or faster; 4,000,000 Int
  keys take 51.1 and 54.5 bytes an entry
  ([hashmap-builtin.md](docs/history/records/2026-10/hash-race/hashmap-builtin.md)).
  A program's own type named `HashMap`, `HashSet`, `HashItems`,
  `HashKeys`, `HashValues`, or `HashMembers` hides the built-in one.
- **Map and Set hold their entries in a table built into the compiler**,
  `OrderedMap[K, V]` and `OrderedSet[K]`, which only std/prelude.rig
  names: bench/hash's `zig-ordered` in the runtime (src/ordered.zig),
  as a List's buffer is. `Map` and `Set` keep every declaration in the
  prelude, so every member, its ownership, the order, printing, and
  every diagnostic a test names are unchanged; a message about a Map's
  `==` or `.hash()` names its field `t` where it named `ps`. On pup,
  Trig takes 2.9% fewer cycles on ts-pattern and 3.6% fewer on zod3,
  with 2.2% and 3.1% fewer instructions, and peak memory 0.55% higher
  and 0.8% lower. A Map is 112 bytes (176 before), and holds 4,000,000 Int keys in
  30.7 bytes an entry on the Mac. In bench/hash, 108 of 130 rows on the
  Mac and 109 of 114 on pup are faster than before
  ([map-builtin.md](docs/history/records/2026-10/hash-race/map-builtin.md)).
- **A Map or Set of plain wide keys keeps no hash in its entries:** a
  key of at most four words of integers, plain enums, and `Bool`s
  (through nested objects, none with its own `==` or hash) is hashed
  again when the index grows rather than kept beside it, so a two-word
  key's entry is 24 bytes, not 32, and a probe compares the key where it
  compared the hash. On pup, Trig's peak memory is 3.1% lower on
  ts-pattern and 1.4% on zod3, its time unchanged; bench/hash's
  hits on two-word and three-word keys are 22% and 7% faster on pup,
  as fast as the hand-written Zig table they came from
  ([map-wide-keys.md](docs/history/records/2026-10/hash-race/map-wide-keys.md)).
- **`Map.ensure_by` checks its key**: the key `key(k)` makes must
  equal `k`, and one that differs panics, rather than leaving two equal
  keys in the Map.
- **The built-in Map and Set take zig-ordered's design**
  (std/prelude.rig, still safe Rig): the entries in one List in first-put
  order, with no optional for plain keys and values (16 bytes for a
  `Map[Int, Int]`); up to 16 entries a tag byte each inside the Map, and
  past that an index of 16-byte tag groups (15 tags and an overflow
  byte) beside 32-bit entry indexes, matched a group at once by
  `m.lanes()`, its group and lane indexes masked so they make no test.
  A take drops its key at once and marks the entry gone, so the order
  holds; the gone entries are compacted only when the List is full and
  a quarter gone, as the index grows, or when the last is taken, and a
  walk passes them by runs. Every member, the order, and printing are
  unchanged. On pup, Trig takes 6.0% fewer cycles on ts-pattern and
  4.4% fewer on zod3, with 0.2% and 1.4% more instructions, and peak
  memory 8.0% and 2.8% lower. A Map is 176 bytes, and holds 4,000,000
  Int keys in 32.8 bytes an entry on the Mac (51.0 before; zig-ordered
  37.1). A Map holds at most 4,294,967,295 entries.

- **Masked indexes are proven:** `s[e & m]`, where `m` is `s.len -% 1`
  (or `s.len - 1`) taken inside a guard `s.len > 0`, or any `Int` known
  not negative whose room below `s.len` is known, makes no bounds test,
  for any `e`, a negative one too; and a loop whose every write of `i`
  is `i = e & m` keeps `0 <= i < s.len` at every step, so a probe of
  slot `(home +% d) & mask` is tested nowhere
  (docs/internals/INTERNALS.md, "Proven checks").
- **Prefetch:** `xs.prefetch(i)` asks for element `i` of a List, an
  array, or a slice ahead of its read. It reads `xs` for the call and
  does nothing a program can see: an `i` out of range does nothing and
  never panics. It is one prefetch instruction, `prfm pldl1keep` on ARM
  and `prefetcht0` on x86, with no range test (`test/cli/prefetch.sh`),
  and nothing where a target has none. In bench/prefetch, lookups into
  a 256 MiB List that branch on what they read take 7.8 ns with it, 64
  lookups ahead, and 47 ns without it on Apple M5; 11.3 and 73 ns on
  pup.
- **A mask's true lanes:** `for k in m.lanes()` visits each true lane of
  a mask `Simd[Bool, n]`, lowest first, as an `Int`. `lanes()` gives the
  prelude's `Lanes`, an iterator, so `break`, `continue`, a resumed
  loop, and std.iter work on it. The compiler holds the lanes in the
  form the target reaches fastest: one bit a lane from `pmovmskb` on
  x86 and WASM, and on ARM the nibble mask of 16 lanes (`cmeq`, `shrn`,
  `fmov`) and the bytes of 8 (`cmeq`, `fmov`), with no reduction or
  constant load. Each lane is a count of trailing zeros, a clear of the
  lowest bit, and the branch back: four instructions on Apple M5 and
  x86-64-v3, five on Apple M1 and baseline x86-64
  (`test/cli/mask_lanes.sh`).
- **A view of a generic `as` binding views the optional:** in a generic
  body, `if o as x` and `while o as x` over a view of a `T?` (`o: ?T?`,
  `?h.item`, `?xs[0]`, `?@item`) bind `x` to the value inside where it
  stands, so `return ?x` from a function `from o` views the caller's
  value. It was a copy the body made, which the view outlived: an
  object's fields read back as garbage once the stack was reused.
- **The prelude:** the built-in Map and Set are written in
  `std/prelude.rig`, module `std.prelude`, which every program has with
  no `use`; error messages and profiles name it so. `use std.prelude` is
  rejected with the reason, and a program's own module named `prelude`
  stays its own.
- **Runs of lines for tasks, and counting by a viewed key:**
  `text.chunks(s, n)` cuts text into at most `n` runs of whole lines, to
  hand to `par.workers` a run at a time rather than a line at a time,
  and `(!m).ensure_by(k, key, v)` is `ensure` with the key viewed, its
  key made by `key` only when it is new: `(!m).ensure_by(word, |w| +w,
  0) += 1`. STD's `std.par` says why a task should take runs.
- **Removing from a List in one step:** `(!v).swap_remove(i)` hands
  over the element at `i` and moves the last element into its place,
  where `remove(i)` moves every element after `i`: on a List of 100,000
  elements, 4-5 ns against 63 microseconds to take the first. The order
  of what is left changes.
- **Hashing objects of integers:** an object whose parts are integers,
  plain enums and Bools hashes its words two at a time, one folded
  multiply a pair, as foldhash and abseil do, where it took two
  multiplies a word: Trig's two-word cache keys hash in one, its
  three-word instantiation keys in two
  (docs/history/records/2026-10/pair-hash/).
- **`$plain(T)` narrows a generic body (SPEC "Generic bodies"):**
  `$plain(T)` is whether `T` is plain data, known when the program
  compiles. Where it is an operand of a condition's `and` chain (an
  `if`, an `else if`, a `while`, or a statement's or arm's guard), the
  code that runs once it has held is checked with `T` known to copy and
  to hold no loan, and only the instances where `T` is plain compile
  it: `if $plain(K)` lets a generic body copy a `K` that every other
  instance never reaches. A generic that tests it takes each instance's
  answer as a compile-time Bool, and every generic that builds it from
  its own parameters passes the answer on, so `f[Int]` and `f[?Int]`
  are two Zig instances there; a program that tests no `$plain` emits
  the Zig it did. SPEC's copy rule says what the compiler already did:
  where a body copies a `T`, every instance must be plain data or a read
  view.
- **Generic calls' messages name what they mean:** a conflict between
  the type expected of a call's result and an argument names "the type
  expected of the result", not "argument 0" (`s: String = apply(3, |x|
  x + 1)`), and a numeric one converts the argument, not "argument 0";
  a bracketed generic call is named as written (`` `id[Int]` ``, not
  `` `expression` ``); and an argument whose type differs from a generic
  parameter's inside it names both whole types, as for any call
  ("expected `?fun(Int) -> Int!E`, got `fun(Int) -> Int`", not
  "expected `Int!E`, got `Int`"). A conflict inside one argument says
  where in it each type came from: `ap(h, 3)` of an `h: fun(Int) ->
  String` reads "`Int` (the parameter of argument 1) and `String` (the
  result of argument 1)", not "`String` (argument 1) and `Int`
  (argument 1)", and a numeric one no longer offers to convert the
  argument.
- **`os.exit(code)`:** ends the program now, from `main` or any task,
  with `code` as its status: what `print` and `warn` wrote is flushed,
  and no drop, `defer`, or leak check runs.
- **A Map's lookup and an insert into room are inlined** (Trig's PGO
  build 1.4-1.7% fewer instructions, about 1% faster; release 3.0-3.5%
  fewer; [records](docs/history/records/2026-10/map-inline/README.md)):
  `find` and `insert` are `inline` in Map and Set, so a probe keeps its
  state in its caller's registers and an insert copies no key into a
  call, and only making room (`grow`) is a call. The Map's spills and
  reloads in Trig fell from 412M to 47M instructions a run.
- **Reads cost Trig fewer instructions** (1.5% fewer on ts-pattern
  and zod3, 1.2-2.2% fewer cycles;
  [records](docs/history/records/2026-10/perf-stage/table-reads.md)):
  an inlined call's optional or fallible result is made a run-time
  value in place rather than passed through `rig.rt`, whose memory
  round trip stalled every `m.get(k) ?? x` (`rig.copiedOut` is inline
  too), and a signed index is tested against a List's or slice's length
  with one unsigned compare. A `rarely` function is `noinline`, out of
  line as SPEC says, no longer left to LLVM.
- **A signed index against a compile-time bound is one compare**
  (Trig PGO 0.5-0.7% fewer instructions, 1.5-1.7% with #706's yield check;
  [records](docs/history/records/2026-10/perf-stage/bounds-enum.md)):
  a `Table` read by an `Int`, `Slot[n].of(i)`, an array's element, and a
  vector's lane test `i` as unsigned against `n`, which a negative `i`
  always fails, where a sign test and a bound test made two.
- **A function's name given to `par.map` or `par.each` is checked
  against what they pass:** each element's view, or the value of a
  scalar's read view; a write view as itself. `par.map(?xs, f)` with
  `xs: List[Int]` and `fun f(s: ?String)`, and `par.each(!xs, show)`
  with `sub show(x: Int)`, were accepted and failed in Zig; the first is
  "`par.map` calls `f` with each element as `?Int`, and `f` takes
  `?String`".
- **A view lent through a write-view binding may outlive it:**
  `if !@slots[j] as s` / `return !s.value` in a method `-> (!Int)? from
  @` is accepted, as are the same through `s = !@a`, a `for s in !@xs`
  element, a call's result (`if (!@).find(j) as e`), and a `match !`
  payload (CORE sentence 7). Such a view carries the binding's own
  loans and a loan on the binding that ends with the binding's scope;
  each was "cannot return a view of `s`, which this function was not
  lent". What it views stays lent while it lives, and nothing in the
  binding's scope, its defers included, uses the binding while it
  does; a block's value through a binding of its own block keeps that
  binding from its defers (CORE §7, Defer). A view of a local
  (`s = !x`, then `!s.value`) is still the local's.


- **A field of an owned object moves like a name (CORE §5):** `<p.f`
  of a field that is neither optional nor copies, from an object a
  local or parameter owns, moves the field and leaves `p` partly moved.
  Its other fields stay usable, `p.f = x` makes a local's field usable
  again, and only the fields still held drop, at the scope's end and at
  every exit, each behind a drop flag of its own. Until every moved
  field is assigned again on every path, no use touches all of `p`
  except `p = x`. No field moves through a view, a handle, a box, an
  element, or an optional's value, nor out of a type on its path with a
  `drop` body. Owned bindings (`if <o as s`, `match <x`, `for x in <v`,
  `<@`) are names too. Nothing accepted before is rejected; the
  programs that moved a field out of an owned object, rejected before,
  now run.
- **An optional field of a binding whose fields cannot be assigned
  moves like a name (CORE §5):** `<p.tags` of a parameter, a capture, or a `=!`
  local moves the field and leaves `p` partly moved, where it was
  rejected as a take no one could write (``cannot take parameter `p` ``).
  A local that can be assigned, and a write view, keep the take, which
  leaves `none`. Only programs rejected before are accepted.
- **A public generic states the `Print` of what its callees print:**
  `pub sub show[T](x: ?T)` passing `x` to a private generic that prints
  it is rejected, `` `pub sub show[T]` prints a `T`: write `[T:
  Print]` ``, as printing `x` in `show` is; through any number of
  calls, from a method of a `pub` generic type, through an instance of
  a generic type whose method prints it (`Box(v: x).show()`), and for
  a bounded `T` of any generic. Every instance without `Print` was already rejected
  at the callee's instance, under the callee's name, or printed as
  `print` writes it. Newly rejected: such a `pub` generic without
  `Print`, and a bounded `T` without it passed to a generic that
  prints it.
- **A generic body printing `T`s in a slice or a List checks each
  instance:** `print(xs)` of a `[]T` or a `List[T]` took `T = []U8` and
  wrote its bytes as text, `["Hi"]`; the instance is now rejected, as
  `print` of a `[][]U8` is. Newly rejected: such an instance, and a
  `pub` generic printing a `[]T` without `[T: Print]`.

- **A value of an associated type views its base per instance:** a
  value of `S.Item` that a call on `s` gives (an item of `next`, or of
  `fun one(!@) -> Item from @`) keeps `s` lent only at an instance whose
  `Item` may view memory `s` owns, as Stage 3 checks a call through a
  bound at each instance. A body that holds one past a change of its
  base (a write, a move, a drop), itself or through the generic bodies
  it calls, is rejected at each such instance, with a note at the
  change; a body that holds none, as `iter.count` does, takes every
  iterator. Such an
  instance was rejected whatever the body did, so `iter.count` of an
  iterator whose items view its own memory was refused.

- **A scope's defers run after its value, which they may not touch:**
  the checker re-checks each `defer` at every exit with the loans of
  the value the exit leaves with in force (a block's or an arm's value,
  a `return` or `break` value, a function's last value), so `if c` /
  `defer !@xs.clear()` / `!@xs[0]` is "use of `@xs` while a write loan
  is live", where the caller wrote into a freed element; an `errdefer`
  runs only where that value is an error, and is checked without it.
  `return s`, `return s, n`, and a last value `s` of a write view move
  `s`, as `<s` does (CORE sentence 1), so a later `defer s = ...`, a
  deferred `|!s|` closure, or a task lent `!s` and waited for at the
  scope's end is rejected. The reference checker now holds a task's
  loans until the task's drop waits for it, and keeps a write view
  handed where a `(!T)?` goes a view.

- **A Map and a Set print their entries:** `print(m)` writes
  `{"a": 1, "b": 2}` and `print(s)` writes `{1, 2}`, `{}` when empty,
  the entries in the order their keys were first put in, each key and
  value as an element of a List prints. They wrote their hidden fields,
  `Map(len: 1, es: [...], hs: [...], table: ...)`. `String(m)` and
  `!t.add(m)` write the same text.
- **A release build of objects nested by value is linear:** the
  runtime's `==`, `.hash()`, and `+` reach a field that nests objects
  more than eight deep through a call of its own, so a chain of 400
  objects nested by value builds in 4.9 s, not 211 s, and 1000 in 11 s,
  where it ran past 20 minutes. Shallower objects compile as before.
- **A function value held in an object holds nothing:** the checker
  counted a `fun` field as a view that may point anywhere, so a call
  through a `?sub` lent `!@` and `!n` kept `n` lent past it when `@`
  held a `fun` field. A function value is a named function's address
  (CORE §7); a function type walked itself (a closure binding's), a
  lent `?fun`, and an owned closure still count as anything.
- **API objects' messages give the fix:** `?{Shape}?` and `?{Shape}!E`
  read as a view of a suffixed `{Shape}` and say to write `(?{Shape})?`
  or `(?{Shape})!E`; `[T: {Shape}]` says a bound names the API,
  `[T: Shape]`, and nothing more (it spoke of a value parameter); `+s`
  of a `?{Shape}` says a view copies, and of a `!{Shape}` to lend it on
  with `?s`. An API object's braces join lines as brackets do.
- **Instances reached through an API are named as written:** an
  addition's method shows its type's arguments and its own,
  `Map[Int, Int].look[Float]` (it was `Map.look[Int, Int, Float]`), and
  a public generic that nests itself through a call through an API on
  a type of its module is reported where it is declared, as one that
  calls itself is, though no module calls it (it was reported only at
  an instance another module made).
- **A module's members are its own declarations:** `lib.List[Int]`,
  `lib.print`, or `lib.Cell[Int]`, a built-in named through a module,
  is "no member `List` in module `lib`" as an expression and as a type.
  As an expression it reached the built-in, and as a type it was "not
  public". One lookup, `SemContext.moduleMember`, serves every pass.
- **A method makes the instances it names where it is reached:** a
  generic type's method that names a deeper instance of its type
  (`$name(Wrap[T?])` in `Wrap[T]`'s method) makes it only where the
  program reaches the method, and that instance's methods only where
  they are reached, so it is no longer "ever deeper instances". A
  method that reaches itself on ever deeper instances still is, at the
  call, or where it is declared for a `pub` type. An instance a method
  the program never reaches would make is no longer checked against the
  body's requirements (`Holder[*B]`'s uncalled method making an
  `Opt[*B]`), as Zig compiles no such method.
- **A code lent where a view of a union with fields goes:** an error of
  a set without fields, `B.y` or a binding of one, is lent where a `?L`
  of `error L = A | B` with fields goes, or a `?error`, as the error
  value of the code, a constant (`code(B.y)` was "bind it first"). An
  error with fields where a `?error` goes is told to bind it first, as
  where a `?L` goes, moving a place that moves (`k: error = <a`); it was
  told to write `?a`, which is rejected too.
- **API objects crossing tasks (Stage 5, the proof):** formal/ proves,
  in Lean, that erasing a type keeps what a crossing check reads: an
  object holds what its hidden value holds, so a value that may not
  cross before erasure may not cross after (`crosses_erase`); an object
  whose bound was checked at erasure holds nothing that stays on one
  thread and no task, so a free task may take it (`erase_sends`); one
  naming no bound goes to no task (`bare_no_spawn`); and after a spawn
  of an erased value, two tasks holding one value that stays on one
  thread are still pinned to one core (`erase_confined`).

- **API objects (Stage 4, the proof):** formal/ proves, in Lean, that
  erasing a type keeps its loans: the checker's rule for an access to an
  owner reads only each name's loans, so an object's type, rebuilt from
  its kind and loans alone, gets the verdicts the erased type got
  (`allows_erase`); an object's value carries a live loan on each owner
  its type names (`erase_live`); and a λRig program with API objects,
  reached only by calls checked against their APIs' clauses, runs
  without a fault (`erased_runs`), while a program without erasure
  checks as before (`checkE_lift`).

- **Shared and weak API objects (APIs Stage 5, phase 2):** `*{Shape}`
  is a counted handle to a value of some type that provides `Shape`, and
  `~{Shape}` its weak handle. A `*Square` moves into a `*{Shape}` and
  keeps its allocation (`<h`, `+h`, and `*Square(...)` or `*<sq`
  written where one goes), and a frozen value's handle only into a
  `*{Shape + Syncs}`, which counts atomically, goes to any task, names
  no `Owned`, and has no weak handle; neither becomes the other, and a
  handle is erased only as it moves or counts, never through a view.
  It only reads: a call through it reaches `?@` methods, `?s` lends the
  `?{Shape}` it holds, `+s` adds a count, and the last count's drop
  drops the value through the table, a long chain without deep
  recursion. `~s` makes a `~{Shape}`, `*w` gives a `*{Shape}?`, and both
  carry the loans of what they hold until the last count is dropped. A
  frozen value may hold `*{A + Syncs}` handles, so a
  `*Frozen[List[*{Plugin + Syncs}]]` is a registry many tasks read. An
  API's table gains three entries, the weak count's, and its function
  a holding, `__rig_table_Shape_of(T, W, .counted)`. A Cell of an API
  object is rejected for good, no longer as not built. The reference
  checker gains the kinds of both forms.
- **One reason for an API object that may hold a loan:** an owned
  closure's capture, a channel's values, a generic body's Cell, Signal,
  or owned closure, and an `Owned` bound name the object and its fix ("a
  `*{Shape}` may hold one: write `*{Shape + Owned}`"), where a channel
  called a `*{Shape}` one that "may hold a view" and an instance said
  "a view keeps what it views lent" of a `^{Shape}`.
- **`I.Item` of any iterator:** a generic body bounded by `Iter` that
  names `I.Item` compiles for an iterator whose item's optional holds
  its none in the item (an object with a `Bool` or enum field, or one
  that names its none); it failed in Zig.
- **A fallible result erases its value:** a function returning
  `(^{Shape})!`, `(*{Shape})!`, or `(?{Shape})!` erases its last
  expression, `return`'s operand, and `f()!` into the object, as a
  binding of the object's type does (`^Square(...)` was "type mismatch:
  expected `^{Shape}!`"), by the erasure's own rules.
- **One rule for a value hidden from a task's waiting:** an erasure to
  an API object, a value given out of `task.isolate`, and an owned
  closure's capture check that it holds no task by one function, for
  its known type and for each instance's `T`. A generic owned closure
  over a `T` made with a `Task[Int]` is refused by the task rule
  ("captures a value that holds a `T` in an owned closure, which would
  hide a task"), no longer by the loan rule.
- **Frozen values:** `Frozen[T]` is no type argument, inferred as well
  as written, so a `*Frozen[T]` given where a generic `*T` goes is
  rejected toward a `T` (it failed in Zig); and the last handle of a
  long chain of frozen values, or of `*{A + Syncs}` objects, drops it
  through the queue a `*T`'s chain takes, not by deep recursion.
- **API objects cross tasks by a bound in their braces (APIs Stage 5,
  phase 1):** `Sends` and `Syncs` may stand in an object's braces where
  its form uses them (`^{Job + Sends}`, `^{Shape + Syncs}`,
  `?{Shape + Syncs}`, `!{Shape + Sends}`) and in its API's
  (`api Job: Sends + Owned`). Each is checked on the hidden value where
  its type is erased, a type parameter's by its bounds, and the error
  names the part that keeps it from crossing; then each form crosses by
  its row of SPEC §18's table, to tasks, channels, actors, and `par`,
  and a call through an object is a task when its self may go. A bound
  a form cannot use is rejected toward the one it can
  (`?{Shape + Sends}` toward `Syncs`), and a box's views name only the
  bound their form uses. An object without the bound a task needs goes
  to none, a local one included, naming the bound to write. An API's
  `Owned` now counts as the braces' does, and every built-in API an
  object's API builds on is checked at the erasure, so a generic type
  that provides the API only where its arguments do is erased only
  there (`^Wrap[Tok](...)` into `^{Shape}` of an `api Shape: Clone` was
  accepted and cloned a unique value). An owned closure captures no task
  or set of tasks: `*|<t| 7` was accepted, and let a task leave
  `task.isolate` or hide in an API object. The reference checker gains
  rule T1, an object given to a task without its bound. Of what this
  rejects, v0.2.9 accepted an owned closure that captures a task,
  `f: *fun() -> Int = *|<t| 7`; wait for the task first and capture its
  value. A generic body's erasure of a value holding a type parameter
  its bounds do not decide, `^Wrap[U](...)`, is checked at each instance
  for every bound the object names: it had passed them all, so a box of
  `Owned` could outlive what it viewed and a box of `Sends` could carry
  a `*Int` to another core. `par.map` over read views of objects no
  longer fails in Zig. A value erased where a task or an actor takes an
  object crosses by that object's braces, not its known type:
  `work(^Sum(...))&` to a `^{Job}` is rejected toward `^{Job + Sends}`.
- **`rig check` and `rig lsp` on a file of a directory module:** the
  file is checked as its module, whose imports are beside the
  directory, so opening `src/ast/ast.rig` in an editor no longer reports
  its `use core` as a module it cannot read. A directory is a program's,
  and each file its own root, when one of its files declares `sub main`
  or `use`s a module found in it and not beside it (SPEC §1).
- **Docs: shared and crossing API objects in the Core (APIs Stage 5,
  phase 0):** CORE §1, §4, and sentences 8 and 9 state, as planned, that
  `*{Shape}` counts a value of hidden type and `~{Shape}` is its weak
  handle, that a frozen value's handle erases only to
  `*{Shape + Syncs}`, and that an API object crosses tasks only by a
  bound it names, with five `rig pending` examples; SPEC §18's crossing
  table gains the objects' rows, marked planned. docs/design/apis.md's
  Stage 5 and its build plan follow the approved text. Nothing is built
  yet.
- **A generic instance gives no task what goes to none:** a generic
  body that gives or lends a task a `T`, or a value holding one (a
  task's arguments, self, and result, an actor's value, arguments, and
  result, `par`'s elements, values, and captures), is checked at each
  instance with the crossing walk that checks a known type, at the call
  that makes the instance, with a note at the task. An instance whose
  `T` holds an owned closure, an API object, or a set of tasks is
  rejected, and so is one whose `T` stays on one thread (`*Node`) where
  the body's task crosses, which ran on another core. A method of a
  generic type, or an API's default, is checked at each type that
  reaches it (a call, a call through a bound, or erasure to an object
  of its API); one never reached is not compiled and is not checked. A
  generic body that erases a `T` to an API object, or gives one out of
  `task.isolate`, is checked at each instance for a task the `T` holds.
  A bounded or `pub` generic whose calls give its `T` to a task that
  crosses states `Sends` or `Syncs`. Whether an API object crosses
  (`Sends`, `Syncs`) is decided by the same walk. v0.2.9 accepted the
  forms this rejects, each of which let a value reach a task its known
  type could not: `spawn(<cb)` of `fun spawn[T](x: T)` whose body runs
  `use(<x)&`, with `cb: *fun() -> Int` or `n: *Node`; `par.map(xs, f)`
  over a `?List[T]` of owned closures; `*Actor(Box[T](x: <x))` with `T`
  an owned closure; a `fun go[T](f: fun() -> T)` whose task `call(f)&`
  gives back an owned closure; `h.go()`, an API default whose task
  takes `?@`, on a type holding an owned closure;
  `task.isolate(|<x| keep(<x))` with `T = Task[Int]`; and a `pub fun
  outer[U]` that passes a `U` to a generic whose task crosses, which
  now writes `[U: Sends]` or `[U: Syncs]`.
- **Boxes of API objects (APIs Stage 4, phase 3):** a `^T` moves into a
  `^{Shape}` and keeps its allocation, `<c` or a `^Square(...)` written
  where one goes, and a `^T?` into a `^{Shape}?`. A box lends its
  `?{Shape}` and `!{Shape}`, is replaced by assignment, and drops its
  value through its table and the drop queue, so `next: ^{Node}?` chains
  of any length drop without deep recursion; a List of boxes grows,
  sorts by a key, and clears. `<b.close()` ends the box, which drops its
  value once even when the method fails. A box clones through its table
  where its braces or API name `Clone`, and prints where they name
  `Print`. Its loans last to its drop; with `Owned` in its braces,
  checked on the erased type, it holds none, and an owned closure takes
  it. An object has no default value (`Table[^{Shape + Owned}?, n]`), an
  error's field holds none, and a Cell of one is Stage 5's. An object
  goes to no task, a local one included, since its hidden value may hold
  an owned closure or a set of tasks: this narrows Stage 4's default 14,
  which made a task over a call through one local (the owner's decision,
  2026-10-23). A call through a generic type at
  arguments that hold an object, `Ph[^{Shape}].mk()`, is built too. No
  value that holds a task or a set of tasks is erased, and a generic
  body prints an object only where its braces or API name `Print`. A
  channel and an actor print as `<chan>` and `<actor>`, where printing
  one failed in Zig.
- **API objects lend and call through a table (APIs Stage 4, phase
  2):** a value lends `?{Shape}` and `!{Shape}` by the lend table's last
  row, through boxes, handles, frozen handles, and optionals, unwritten
  where it lasts only for a call (`area_of(sq)`), and `s.area()` or
  `Shape.area(s)` calls the hidden type's method, an addition's, or a
  default through the API's table, `__rig_table_Shape_of(T, W)`, which
  Zig makes once per API and type. A call is checked by the API's
  declaration, passes on only its `from` and `keeps`, and fails with
  its set, a set's fields through the slot. An object carries every loan
  of its value to its last use; through a `!{Shape}` nothing assigns,
  swaps, or copies the value; an object is never cloned, compared, or
  hashed, and prints only by the braces' or API's `Print`. An object of
  a read view of plain data, or of a type parameter's value, views a
  copy local to its block, and is rejected where it would leave it. A
  call through an object costs what a call through a `?fun` does
  (bench/apis).
- **API object types (APIs Stage 4, phase 1):** a type may name an API
  in braces behind a view or a box, `?{Shape}`, `!{Shape}`,
  `^{Shape}`, with `Owned`, `Print`, and `Clone` beside it, `^{Shape +
  Owned + Print}`. The compiler checks what the braces name (one API
  of a program's own; a type, a type parameter, a second API, `Copy`,
  `Eq`, `Hash`, `Ord`, and the number APIs each rejected with why;
  crossing tasks and `*{Shape}` Stage 5's), rejects a bare `{Shape}`
  anywhere a value's type or a type argument goes, inferred too, and
  decides the bounds an object meets and the methods a call through
  one reaches. A type alias names such a type and `$name` spells it; a
  value holding an object, an erasure, a call through one, and a call
  through a type that holds one (`Ph[S].mk()`) are rejected as not
  built yet, and no frozen value holds one. A brace in an expression
  says to name the type with an alias, and one anywhere else keeps its
  message, "Rig has no braces".
- **Docs: API objects in the Core (APIs Stage 4, phase 0):** CORE §1
  and §4 state, as planned, that an API object (`?{Shape}`, `!{Shape}`,
  `^{Shape}`) hides its value's type, never its loans, with two
  `rig pending` examples; docs/design/apis.md's Stage 4 and its build
  plan follow the approved text. Nothing is built yet.
- **Public generics state their bounds (APIs Stage 3, the last step):**
  a `pub` function, a `pub` type, and a `pub` method of a `pub` type
  name, by bounds, everything their bodies do with each type parameter
  that an API names: a copy, `==`, ordering, `.hash()`, printing,
  arithmetic, keeping a `T` where no loan is tracked, crossing to other
  tasks, a call of another generic or a type bounded so, and a method
  call, which goes through an API. The error is at the parameter, with
  the bounds to write: `` `pub fun sum[T]` adds `T`s: write `[T: Num]`
  ``. A bound a signature's types already require counts as stated:
  `K` named in `Map[K, V]`, or in a type whose field names one, is
  `K: Hash` without saying it, whether or not it has bounds of its own,
  so `[K: Print]` no longer restates `Hash`. A private generic keeps
  per-instance checking, and what no API names (a literal's fit, a
  table's default, freezing) is checked at each instance everywhere. A
  bound asked of an argument made of other types in a signature
  (`Chain[Pair[T, U]]` under `Chain[T: Copy]`) is checked once every
  type's contents are known, where it crashed the compiler. Printing a
  view of a `T` (`print(x)`, `x: ?T`) needs `Print`, as printing a `T`
  does. *Rejected now:* a `pub` generic whose body does with a type
  parameter what its bounds do not name, which earlier releases checked
  at each instance. `tools/state-bounds.py PROGRAM.rig` writes every
  such bound from the compiler's own fixes (`--dry-run` prints the
  diff); std and examples/ need none, and Trig's src/ needs 51 bounds
  on 49 declarations.

- **A method's view names the path of self it views:** `-> ?String from
  @text` (also `from @a.b`, and beside parameters, `from @map, k`) lets
  the result carry the loans self holds and a loan on that path alone,
  so the caller may write self's other fields while it lives (Core
  sentence 7). A path that is a field declared as a read view (`?T`,
  `[]T`, `?String`) puts no loan on self, so self may be lent again,
  even to write: a Map's and a Set's iterators say `from @map` and
  `from @set`, so their items outlive the step of the loop, a function
  lent an iterator holds two items at once, and `iter.count` and any
  body bounded by `Iter` take them. The body is checked against the
  path. A path in `keeps`, in an API, through a read view, beside `@`,
  or of more than 8 fields is rejected with the fix. A task through
  such a method (`(!it).next()&`) keeps all of self lent until it is
  waited for.

- **A slot compares with a literal below its count:** `s == 0`,
  `0 == s`, `s != 3`, and `s < 3` for a `Slot[n]` were "cannot compare",
  though the literal is a `Slot[n]` at an assignment, an argument, and a
  return; beside a slot in a comparison it is one too, checked to fit
  below `n`.

- **A narrowed error is a view of the caught one:** a `g: E =>` arm
  under `match e` bound nothing the ownership checker saw, so `<g`,
  `y = g`, and a `?g` kept past the handler were accepted and read
  freed memory. The arm binds `g` as a payload is bound: a view of `e`
  under `match e`, the error itself under `match <e`. The reference
  checker (`bin/rig-oracle`) found it, now that it models CORE's "A
  failure moves its error": the hidden `E?` a fallible call's statement
  holds, which `!` returns, `catch |e|` moves into the handler's own
  binding, and a nameless catch drops, and the `g: E =>` arm, on which
  it abstained.

- **A generic body hands its caller no view it never declared:** a body
  that called a `keeps` method on a `T` it held by value, then moved the
  value into its caller's List, let the caller drop what the view read
  and read freed memory. Such an instance is refused at the call that
  makes it, as the call through a bound already was.

- **Errors compared with a member:** an `L?` of a union with fields
  tested with a member of a set without fields (`o == .y`) failed in
  Zig; it tests the member. A member with fields written as a shorthand
  beside an error (`l == .x(n: 3)`) failed in Zig or with an internal
  error; it is told to name the set, `A.x(n: 3)`, and beside an
  optional, to unwrap it first. SPEC says that a comparison of made
  `T`s in a generic body needs `Copy`, or a binding of each. The HTTP
  server test's descriptor check waits up to 2 s for the server to
  accept again.

- **A wait fails with the set its work declares:** `task.all`,
  `par.map`, `par.each`, `task.isolate`, and `task.supervise` failed with
  any error even where what they wait for declares a set, so a function
  declaring that set could not pass their failure on with `!`. Each now
  fails with that set when it holds `task.Stop` (for `task.all`, the one
  of its tasks' sets that holds the others), as a set of tasks does.

- **A generic body takes a `T`'s failure as the value's fallible:** a
  call on a `T` caught in a `-> Int!` body was taken as an `Int!!`, which
  the message showed; it is an `Int!`. A body declaring a set of its own
  that passes such a failure on with `!` is told that a call on a `T` is
  taken to fail with any error.

- **A frozen value's handles order by what they reach,** as they compare
  and hash: `*Frozen[T]` provides `Ord` when `T` does, so `<`, a `T: Ord`
  bound, and `sort` take it.

- **A variant written with an empty payload, `a()`, is bare:** an enum
  of `a()` and `b` compared with `==` but was refused `<` and `Int(x)` as
  having payloads. One classifier now says an enum is plain
  (`sema.isPlainEnum`), and the values `Int(x)`, ordering, and
  `$variants` read go through it.

- **An API object prints as the value it hides:** `print(b)` of a
  `^{Shape + Print}`, `?{Shape + Print}`, or `*{Shape + Print}` hiding
  a String writes its text as is, as `print` of the String does, and
  quotes it only inside a List or a field; the table's print entry
  takes `print`'s `top` flag, as a box passes it on.
- **A generic `?T` of an error with fields:** `show(a)` for a
  `sub show[T](x: ?T)` and `a` of an error set with a member with
  fields, or `A?` of one, checked and then failed in Zig: sema lent it
  as a copy, and the runtime's `ReadView`, which a generic body's
  parameter is, held its `rig.ErrorValue` by address. Sema now lends
  every error that is a `rig.ErrorValue` by address
  (`sema.isErrorValueForm`, the one test emit asks too), the rule the
  runtime applies.

- **`.len` of a List behind a shared handle is an `Int`:** `0..f.len`,
  `n = f.len`, and `f.is_empty()` of a `*Frozen[List[T]]` or a
  `*List[T]` passed the check and then failed in Zig. One classifier
  (`hasLenReached`) now says a length is read through handles and
  boxes alike.

- **`[T: Clone]` clones:** `+x` of a `T`, a `?T`, or a `T?` in a
  generic body asked for `Copy` ("`T` is bounded by `Clone`, which does
  not give a value that copies"), though `Clone` is the bound that
  gives `+x`; a `|+x|` capture too. It now clones as each instance
  does (`rig.cloneAs`), a body without bounds is checked at each
  instance (`Requirement.clones`), and an instance that does not
  clone, a type with a `drop` body or a unique one, is rejected there.
- **`if ?o as v` of a `?T?` in a generic body views the `T`:** under
  any bound, `if ?o as v` and `while ?o as v` asked for `Copy`; the `T`
  is now read where it stands, as a `for` reads an element of a
  `?List[T]`, the optional stays lent while `v` lives, and only taking
  `v` out needs a `T` that copies at each instance.
- **A loop over a slice of a `T` reads its elements in place:** in a
  generic body, `for s in xs` and `for s in ?xs` of a `[]T` (or an
  array of `T`) asked for `Copy` under any bound, where a loop over a
  `?List[T]` did not; both now read each element where it stands, and
  only taking one out needs a `T` that copies at each instance.
- **Inference sees through a box or a handle lent as a view:**
  `first(?bx)` of a `^List[P]` for `first[T](xs: ?List[T])` was a type
  mismatch, and `f(?fz)` of a `*Frozen[Square]` for `f[T: Shape](s: ?T)`
  bound `T` to the handle, which provides no `Shape`; each now binds the
  value the lend reaches, as `first[P](?bx)` and `f[Square](?fz)` did.
- **A box or a handle of an object that holds no loan views nothing:**
  an API's method giving `^{Job + Owned}` or `*{Job + Syncs}` had to say
  `from @`, as if the object could view what it was passed; the view
  targets of a type now stop at a box or a handle whose braces say it
  holds no loan (`sema.heldObjectOwned`, which `objectUnowned` asks
  too), and such a result takes no `from`.

- **Small fixes the Learn Rig journeys found:** a local a closure uses
  without capturing it is reported once for each closure, at its first
  use; `List(...)` of objects, and an array lent where a `?List[T]`
  goes, name the form that works (an empty List pushed into, or a `[]T`
  parameter); `RIG_LEAK_TRACE=1 rig test` shows each leaked
  allocation's trace after the summary, and the leak note names the
  command that was run; what `print` buffers is written out before the
  program goes idle waiting on I/O or time, so a server piped to another
  program shows its first line while it waits; and `rig check
  --facts=proofs` names the file of each line in a directory module.

- **`rig check --tasks` lists each local task,** each task that stays
  on its maker's thread, in source order, module by module: its file,
  line, and column, the call that makes it, the part that pins it, and
  the type in that part that cannot go to another core. A directory
  module's lines name their file; a program with no local task prints
  nothing.

- **An ordering in a generic body reads its operands as `==` does:** a
  made `T` beside `<`, `<=`, `>`, or `>=` is a temporary of `T`, which an
  instance that owns a resource cannot leave, and which a body bounded by
  `Ord` alone cannot leave either (`[K: Copy + Ord]`, or bind it to a
  name). Before, `f() < f()` with `K = String` leaked both Strings, and
  so did `sort.sort_by_key` with an owned key; it now binds each key to a
  name and drops it. A generic body that ordered made values of a type
  parameter without `Copy` is now rejected.

- **An error code widens to a union that holds it where a view of the
  union goes:** for sets without fields, `m.get(B.y)` for a
  `Map[L, Int]` of `error L = A | B`, and `take(B.y)` for a `?L`
  parameter, were rejected with a hint, `?B.y`, that led to another
  error, and `o == A.x` for an `L?` was "cannot compare". Each now takes
  the member as a value of `L`. Where the union has fields, the error
  says to bind it as the union first. Fixed with it: an `L?` of a union
  with fields compared with one of its members (`o == .w`) failed in
  Zig.

- **Three programs `rig check` accepted that Zig rejected, and a message
  that blamed recursion on a chain.** A vector's and a number's built-in
  methods (`with`, `select`, `bits`, `lookup`, `lag`, `not`,
  `count_ones`, `to_bits`, ...) read their `self` through a call's
  write view (`vs(!v, 0).with(0, 7)`), as an operator's operand is
  read. The runtime's walk over a type's parts (`rig.needsDrop`) takes
  the budget an emitted function does, so an object of many fields, or
  a chain of objects, kept in a `List` compiles. A type nests at most
  1000 levels by value (an object, enum, optional, array, or vector each
  a level), past which Zig's compiler runs out of stack; a deeper one is
  rejected once, at the first type past it. A clone, an error's fields,
  and the drop-body check follow a type to any depth, not only 32
  types down. A chain of distinct generic functions whose type arguments
  nest more than 24 deep is reported as that, not as a function calling
  itself. *Rejected now:* a type nesting more than 1000 levels by value,
  which Zig could not compile past about 1250.

- **What a function value is where a call runs it** is decided once
  (`Checker.fnArg`): a closure written in the call, a function's name, a
  closure binding, a closure's view or an owned closure, or none. Fixed
  with it: `http.serve` took a closure's view or binding whose captures it
  could not check, so a closure lending a local to write ran on every
  connection's task at once; it now refuses one, as `par.map` does.
  `task.isolate` and `task.supervise` refuse a closure written in the call
  that captures a closure or a write view, which could write outside
  them and leave the change half made after a panic. Every arm of
  `task.select` takes a closure's view, the first as well as the rest.

- **A lend of a branch is decided where it is reported:** inference checks
  a generic call's arguments quietly first, and a lend of a branch that
  was refused there (`look(?(a if c else b))`, `T` inferred, or the same
  inside a closure given to a generic) kept the verdict without its error,
  so the program was accepted and Zig failed. The verdict is now kept
  only from a check that reports. Two siblings are fixed with it: a kept
  view in a closure given to a generic lost its error the same way, and
  the trial of whether `<t[i]` could take a table's optional element
  recorded the slot as written, so a read through `?Table` failed in Zig.
  Debug and self-check builds also refuse to accept a module that types
  an expression `invalid` with no error.

- **APIs of a program's own (Stage 3, declarations and conformance):**
  `api Shape` declares the methods a type provides, required or with a
  default body, and may build on other APIs and on the built-in ones
  (`api Job: Moves`). A type provides one on its header, `obj Square:
  Shape + Print`, and `add Int: Shape` or `add Wrap[T: Shape]: Shape`
  gives one to a built-in type, another module's type, or a type under a
  bound. Each method meets its API exactly, but for a narrower `from`
  and `keeps`, and compile-time parameters match in kind, type, and
  bounds; a type provides an API once in the program, in its module or
  the API's, the APIs an addition's API builds on included; an addition
  names no member its type has, a String's `push` included; and a bound
  by an API, `[T: Shape]`, holds at each instance. `api` and `add` are keywords only at the start of a
  module-level declaration, before the name it declares or the type it
  names, so `user.api`, `!set.add(x)`, and a binding named `add` stay
  names; `trait` and `impl` say to write `api` and `add`. A type, an
  API, or an alias named `Int`, `Float`, `Bool`, or a sized number is
  rejected, as one named `String` is: an `obj Int` was accepted and
  never reached, since the name named the built-in type.

- **APIs of a program's own (Stage 3, calls through a bound):** a call
  on a bounded `T`, `x.area()`, is typed from the API's declaration: its
  self, parameters, compile-time parameters, and result with its failure,
  so `x.size()!` passes the API's set into a frame whose set holds it,
  `catch |e|` gives `e` that set, and a set with fields passes them
  through the slot; ownership reads the API's `from` and `keeps`, which
  every implementation is within. A call through a bound may be a task
  and may stand in a closure. `Shape.area(c)` calls a method through the
  API by name, and `c.area()` on a type with no `area` of its own
  reaches the default or addition of the one API the module sees that
  gives it one; two such APIs make the call name one. A call on a `T`
  with no bound that would reach a default or an addition says to write
  the bound. Each conformance has a witness, `__rig_impl_Shape_Square`,
  beside it, naming the type's methods, an addition's, and the defaults
  it takes; each bound adds one compile-time parameter, its witness,
  after the type it bounds, a generic type's included, so `Bag[Square]`
  stays one Zig type. Defaults' bodies and additions' methods are
  checked and lowered: a default as a method generic over `Self`. Every
  method call records how it dispatches, `direct` or `static`, and `rig
  check --facts=sema` prints it. A call through a bound that would store
  a view of a local in a value of a type parameter's type is rejected. A
  type parameter with no bound meets no bound by an API (`Bag[U]` or
  `total(x)` in a body whose `U` has none), which phase 1 left to each
  instance: the error gives the bound to write.

- **APIs of a program's own (Stage 3, method bounds and additions):** a
  method declared outside its type's body may bound the type's
  parameters, `fun Wrap[T: Print].show(?@)`: its signature and body have
  the type's bounds and these, a call's type argument provides them, and
  it takes a witness, after self, for each API of a program's own they
  name. A bound the type already gives, and `Copy`, `Clone`, `Owned`,
  `Moves`, or `Shares` (or an API built on them), are rejected toward the
  type's brackets; such a method meets no API on the type's header, gives
  no own meaning, and is no loop's `next`, and a call on a `T` with no
  bound, or on a `Wrap[U]` whose `U` has none, reaches it with an error.
  `add` names a type's value parameters as its type parameters, `add
  Slot[n]: Shape` and `add Table[T, n]: Shape`, whose witnesses are
  functions of `n`; every `Slot[n]` is one type constructor for
  coherence.

- **APIs of a program's own (Stage 3, associated types and `Iter`):**
  `type Item` in an API names a type each provider chooses, by what its
  methods give where the API's required methods name it; a bounded body
  reads it `S.Item` and bounds it by built-in APIs as an entry of its
  own, `[S: Source, S.Item: Ord]`, checked at each instance with what it
  does that no API names. A witness carries each associated type (`pub
  const Item = i64;`). `Iter` is the built-in API a `for` loop walks: a
  type with `next(!@) -> T?` provides it, by the loop's own rule, with
  `Item` its `T`; `[I: Iter]` loops over and calls `next` on an `I`, an
  API may build on it, and no header names it. std.iter gives `count`
  and `sum` over any iterator; every std iterator is an `Iter` whose item
  is what the loop gives. A body that holds an item past a change of
  its iterator is rejected at each instance whose items may view memory
  the iterator owns.

- **APIs of a program's own (Stage 3, the proof):** formal/ proves, in
  Lean, that a call checked against an API's `from` and `keeps` is
  sound for any implementation whose clauses are within them, by
  position: over the machine's loans, every view such an implementation
  leaves behind stays live through whatever the caller's record allows
  (`within_live`); and a λRig program whose calls, taking read views,
  are checked against their APIs' clauses alone runs without a fault
  for any such implementations (`api_calls_run`).

- **Generic sets:** a function may take the set it fails with as a type
  parameter, `fun total[E](f: ?fun(?String) -> Int!E) -> Int!E`. A call
  binds it from its callbacks' sets (`error` for a `T!` callback), and
  fails with that set; in the body `!` passes only `E`, and `catch |e|`
  gives an `e: E` that `return e` fails with again. A callable view of a
  fallible function always takes the hidden slot, which has no bits in a
  program whose sets have none. A fallible arm of `task.select` hands its
  failure's fields to whoever catches it.

- **`std.json`'s `JsonError`:** `(!doc).load(?src)` parses as `parse`
  does and fails with `JsonError.bad(kind:, at:)`, the first error and
  its byte offset, where `parse` answers `false`. `parse`, a `Bool`,
  stays as it was.

- **One representation for `error`:** an `error` is always an error value
  that may carry fields, and every `T!` function takes the hidden slot,
  which has no bits in a program whose sets have none. A program's code
  no longer changes because another module declares a member with
  fields. Fixed with it: a value of a set without fields put where
  `error`, or a set with fields, goes; a temporary `error` that leaked;
  the slot passed to a built-in type's method or a runtime call (a
  `Chan`, `http.serve`, `io.copy`); function-value types without the
  slot; a `catch` read in place; `reduce` with a fallible function.

- **A task set of a declared set:** `Tasks[Int!L]()` and `Task[T!E]`
  parse in an expression, as in a type.

- **An array element that fails no longer leaks:** an array literal
  whose element leaves (`!`, `?`, or a `catch` that returns, breaks, or
  continues) drops the elements made before it, as a call's arguments,
  an object's fields, and the results of `return a, b` already did.

- **Clones across modules:** `+x` deep-copies an object or enum declared
  in another module, part by part, as it does one of its own, and so a
  `Map` or `Set` (built in, written in Rig) whose keys and values clone.
  A type with a `drop` body, a unique type, and a `Signal` still have no
  clone.

- **Errors that carry fields:** an error set's member may declare fields,
  `bad(pos: Int, msg: String)`, which hold no loan or handle and clone.
  A failure moves its error up through `!` to the `catch` that owns it;
  `match` names a member with its set, `E.bad(pos, msg) =>`, and a bare
  `e == E.bad` tests the member. An error prints with its fields, and
  `main` or a test that fails with one shows them. Tasks, `task.all`,
  `par`, `isolate`, `supervise`, `time.within`, and actor methods hand
  the fields to the waiter. A program whose errors carry fields is built
  outside a `rig batch`. Two errors compare whole only when their set's
  fields all compare, and two of `error`, of any set, no longer do: a
  program that wrote `a == b` of two `error` values now matches one, or
  compares it with a member (`e == E.name`).
- **Declared error sets:** a function may name the set it fails with,
  `-> T!E` or `sub f()!E`, and `T!` stays any error. `error L = A | B`
  names a union of sets. `catch |e|` gives `e` the callee's set, so a
  `match` on it names every member and needs no `_`, and `g: E =>`
  narrows an `error` or a union to a set. `!` and a failing `return`
  keep to the declared set. A task's set holds `task.Stop`, which
  `task.check` and `time.sleep` now declare. A program that ignored a
  typed binding (`catch |e| 0` on a `T!E` call) now names it `_`.
- **Member tests:** `x == K.name` tests which variant `x` holds, as
  `x == .name` does, one with a payload too, and needs no `==` on the
  payloads.

- **Renames:** `Box[T]` is `^T`, `Vec` is `List`, the owned `Text` is
  `String` and its read view is `?String`, and `Static` is the type of
  literal text.
- **`obj`:** `struct` is spelled `obj`, a contextual keyword.
  `struct` is an ordinary name, and a declaration written with it is
  rejected with a hint. `unique`, `from`, and `static` are contextual
  keywords too.
- **Syntax:** a deeper-indented line starting with `.` continues the
  statement above (not after a line that opens a block); a closure may
  omit trailing parameters; a bare `for X` loops over `X`; an iterator
  in a place is written `for x in !it`.
- **Optionals cost nothing where an object has a niche:** an object
  holding a `String`, `List`, box, handle, `Bool`, plain enum, or an
  object that does holds `none` in bytes no value of it holds, so its
  `T?` is the size of the object (`Cheese?` with a `String` is 32
  bytes, not 40) and `== none` is one compare. An optional of it,
  `(T?)?`, takes the next spare value where one is left. An object of
  numbers alone keeps its flag. It holds for an enum of thousands of
  variants and an object of thousands of fields, in an object's field
  types and defaults too.
- **An object that names its none:** `obj Node` with one integer or
  plain-enum field may declare `none id == 0`; its `Node?` then holds
  that value for `none`, the size of a `Node`, tested with one compare,
  and an object holding a `Node` has an optional its own size too. No
  `Node` holds the value: a constant is rejected, a run-time value is
  checked as the object is made, and the field is read-only everywhere
  (SPEC §12, "An object that names its none").
- **Inclusive ranges:** `a..=b` runs through `b`, beside `a..b`, which
  stops before it: a `for` source (`for b in 0..=U8.max` reaches the
  type's largest value without stepping past it), a slice
  (`xs[a..=b]`, `xs[..=b]`), and a range pattern (`1..=5 =>`,
  `200..=255 =>`).
- **Bytes are strings:** where a `U8` is expected, a string literal of
  one byte is that byte (`c: U8 = 'A'`, `c == "\n"`, `'0'..='9' =>` on a
  `U8`, `U8('>')`), and where a `[N]U8` is, its bytes
  (`HOME: [3]U8 = "\x1b[H"`). `b'…'` and `b"…"` are gone: `b'A'` is the
  name `b` and a string. Quotes decide only escapes, so a byte that
  needs one is written in double quotes (`"\n"`, `"\x1b"`).
- **`catch` binds as `??`:** the two share a level and read left to
  right, as Zig's `catch` and `orelse` do: `f() catch none ?? -1` is
  `(f() catch none) ?? -1`. A jump handler still takes the rest of the
  expression, and a block below `catch |e|` is unchanged; a handler that
  compares, joins with `and` or `or`, or chooses with `if` is
  parenthesized, `f() catch |e| (1 if e == E.bad else 2)`.
- **Weak handles:** `*w` upgrades a weak handle to a `*T?` (`*<w`
  upgrades and takes it); the method `w.upgrade()` is rejected with a
  hint, and so is `*~T`, as every holding sigil over a held value is.
- **Numbers:** `x.not()`, the integer bit methods `leading_zeros`,
  `trailing_zeros`, `count_ones`, and `swap_bytes`, and the wrapping
  left shift `<<%` and `<<%=`.
- **Text and lists:** String `reserve`, `push[T, e]`, and List
  `reserve`; a byte order on a one-byte type is rejected; clearing a
  List of plain values sets its length.
- **Closures capture field paths:** a capture's sigil takes a field
  path as it does in an expression, `|?@template, k| fill(@template, k)`,
  lending, copying, taking, or holding weakly that field alone; in the
  body the path names the capture, and the closure reaches nothing
  else of the object (SPEC §11).
- **A closure never called is rejected:** alone on a line, discarded
  with `_ =`, or bound and never used, with one message; `_ = |x| ...`
  passed the checker and failed in the Zig it emitted.
- **Frozen values:** `*Frozen(x)` puts a value that never changes again
  behind a handle counted atomically, so many tasks read it with no
  copy (Rust's `Arc`). It holds only data that never changes, reads as
  the value through its handle, and compares and hashes as the value,
  so it keys a Map (SPEC §18, "Frozen values").
- **One message for one mistake:** a closure that stores a view of one
  field of a value into another (`|!p.a, ?p.b| !p.a.push(p.b)`) is
  reported where the closure is made, not again in its body, and a
  generic that names `*Frozen[T]` and freezes a `T` reports a bad
  instance once.
- **Owned closures:** `*fun` and `*sub` take and return anything a
  function's signature may hold: write and read views for the call,
  owners, and handles (docs/CORE.md §7). A temporary callee,
  `(+h.f)(x)`, is planned.
- **Vectors:** `Simd[T, n]`, `n` lanes of a number or `Bool` (`n` a
  power of two from 2 to 64): lane-wise operators that panic on
  overflow (`+%` and friends wrap), comparisons that give a mask
  `Simd[Bool, n]` with `any()`, `all()`, and `bits()`, `v.with(i, x)`,
  and byte reads with one bounds check. A vector is plain data
  (docs/CORE.md).
- **Modules at scale:** a directory is a module whose `.rig` files
  share one namespace, as a Go package's do: `use a.b` names the
  directory `a/b/`, a `use` binds its name in its own file, private
  names are module-wide, and each module emits one Zig file. Modules
  still may not import each other in a cycle. A method may be
  declared outside its type's body in the type's module
  (`fun Point.norm(?@)`, `fun Wrap[T].map[U](...)`), which
  desugars to the member. Module constants fold in dependency order,
  and one that depends on itself is rejected. A directory's
  `_test.rig` files belong to its module only as the root of `rig test`
  (docs/internals/INTERNALS.md, "Directory modules").
- **Methods on a type parameter:** a generic body calls a method on a
  `T`, `x.m(args)`, `!x.m(args)`, or `<x.m(args)`, checked at each
  instance as the built-in operations are: the instance's type declares
  the method, taking self as the sigil says, the arguments the body
  passes, and giving the result the body takes from where the call
  stands (SPEC "Generic bodies", Stage 1 of
  [docs/design/apis.md](docs/design/apis.md)).
- **Bounds:** a type parameter may name built-in APIs in its brackets,
  `[T: Ord]`, `[K: Hash + Print]`, and its body is checked against them
  alone; each instance must provide them, checked at the call. A type's
  header names the APIs it gives a meaning of its own, `obj Version:
  Ord`, which orders an object by its fields and an enum by its
  variants, then payloads. `Bool` and `String` are ordered (`false <
  true`, a String by its bytes), and so are optionals, arrays, and
  slices of ordered values, element by element (docs/design/apis.md,
  Stage 2). A `T` bounded by `Copy` is copied out of a view of it as out
  of a name: `fun get[T: Copy](x: ?T) -> T` gives `x`.
- **Own meanings:** a type that names `Eq`, `Hash`, `Ord`, or `Print`
  on its header and writes `eq`, `hash_into`, `order`, or `print`, with
  the signature the API fixes, gives `==`, hashing, ordering, or
  printing its own meaning, at every level of nesting; a type with its
  own `==` and no `hash_into` has no hash. The built-in types `Order`,
  `Printer`, and `Hasher` serve them, and `x.order(?y)` orders any two
  values that provide `Ord`. A method merely named `hash` is an ordinary method: a
  Map keys such a type by its parts, where it rejected it.
- **Map and Set are built in:** they and the types their members give
  (`Item`, `Items`, `Keys`, `Values`, `Members`) are named with no
  import, as `List` is, and print with no module; there is no
  `std.hash`. A module's own type of one of these names hides the
  built-in one. `tools/migrate-builtin-map.py` rewrites a tree's
  programs, tests, and Markdown: it removes `use std.hash` and the
  `hash.` before these names.
- **`os.memory()`:** what the program's allocations come to: `live`
  bytes, the `peak`, and how many `allocs` it has made, for reports
  such as "Memory used". The release allocator counts on each thread's
  heap and adds to atomic totals every 64 KiB or 1,024 blocks, so its
  fast paths gain no atomic operation (Trig 0.5-0.8% slower on pup,
  within noise on the Mac). Only a program that names `os.memory`
  counts: any other compiles to the allocator without the counts.
- **`time.since_start()`:** the nanoseconds on the monotonic clock
  since the program started, an `Int`, so a plain function value reads
  a duration with no `Instant` to hold (virtual in a deterministic run).
  Only a program that names it reads the clock as it starts, so any
  other's code is what it would be without it (std.json's safe builds
  on the Mac had moved 4-7% slower with the reading, their hot
  functions 60 bytes later).
- **`text.Interner`:** the run-time string interner, which gives each
  string a dense `U32` id, is std.text's `Interner` (`use std.text`,
  then `text.Interner()`), apart from the built-in `Symbol`, a name the
  program writes. `tools/rename-interner.py` rewrites a tree's uses of
  its earlier name.
- **std takes bounds:** `Map[K: Hash, V]` and `Set[K: Hash]`;
  `sort`, `search`, `lower_bound`, and `math.min`, `max`, and `clamp`
  take `T: Ord`; `slices.contains` and `index_of` take `T: Eq`;
  `math.abs` takes `T: Signed + Ord`; and `sort.sort_by_key` sorts by a
  key that provides `Ord`.
- **Parameter names:** a type parameter starts with a capital letter and
  a compile-time value parameter with a lowercase one; `[t]` and
  `[N: Int]`, which earlier releases accepted, are rejected with the
  rename.
- **Evaluation order:** every assignment evaluates its value first,
  then its target's steps, then stores; the order is one recorded fact
  (`storage.SetOrder`, `storage.eachSetStep`) that emit and the
  ownership checker both read.
- **Errors:** `error` is a type, an error of any set (a parameter, a
  field, `List[error]`), and it is owning in every program: `<e`
  moves it and `+e` clones it (docs/CORE.md, "A failure moves its
  error").
- **Speed:** runtime fast paths for push, add, and clear; small,
  only-called functions are emitted `inline` by a size rule the
  compiler decides (`src/inlining.zig`); a function marked `inline fun`
  is inlined at every call, one marked `called fun` is always a call
  (`noinline fn`), and a block whose first line is `rarely` (a
  function's body, a branch, a `catch` handler, a loop's body) is laid
  out as the unlikely path with Zig's cold hint, and such a function is
  kept out of line (the three words are contextual; `rarely fun` is
  gone); a
  `for` index counter needs no per-iteration cast; a List index makes
  one bounds test, not two; and the proven checks cover Lists, Lists in
  fields, `for` ranges, `s[i + c]`, a bound through a bound, and flags:
  facts tested once before a statement, which omit the tests they prove
  while they hold, so a record read from consecutive slots or a loop
  whose bound may pass a List's length makes its tests once
  (docs/internals/INTERNALS.md, "Flags").
- **Lengths:** reading the length of a List, a String, or a slice
  makes no test: no List grows past `2^62 - 1` elements (growth past
  it panics, "length out of range"), and no buffer of elements of a
  byte or more can be that long (docs/internals/INTERNALS.md,
  `heldLen`).
- **The stack:** a program runs on a 64 MiB stack the runtime maps
  over a 64 GiB guard (`rig.onOwnStack`), so running out of stack, by
  deep recursion or a frame no larger than the guard, stops with
  `error: rig: stack overflow` in every build mode; each frame's reach
  (what it keeps and every value its code makes or copies) is held to
  a bound that keeps it within the guard by a measured factor, not yet
  a proven one (destination-passing, in [docs/internals/backlog.md](docs/internals/backlog.md), will make it one), and a
  large frame is never inlined; a fill a box or a local takes is built
  in place (docs/internals/INTERNALS.md, "The program's stack").
- **Release builds:** a conversion to an unsigned integer type from a
  signed one keeps its high bit (`U8(200) >= 128` is true), as do shift
  amounts and `$fromBackingInt`: they cast through the unsigned type of
  the source's width, since Zig 0.17 lowers a direct cast as LLVM
  `trunc nsw`, which made such values poison.
- **Heap profile:** a program built with `RIG_HEAP_PROFILE=1` (debug or
  release) reports at exit what owned its memory at its peak: live bytes
  by the type each block holds, largest first; `RIG_HEAP_PROFILE=sites`
  adds the calls that held the most, each as a short stack.
- **Map trace:** a program built with `RIG_MAP_TRACE=1` records every
  operation on a built-in Map or Set, 48 bytes each, in
  `$RIG_MAP_TRACE_FILE` (default `rig-map-trace.bin`), with each Map's
  key and value types beside it; `tools/map-trace.py` summarizes a
  trace. A build without the flag is unchanged.
- **Map and Set:** a key of 8 bytes or fewer keeps no stored hash, so
  such a Map takes 8 bytes an entry fewer; Trig's ts-pattern peaks at
  403 MB rather than 425.
- **The scheduler's spin lock waits by reading:** a thread waiting for
  it reads until it looks free before trying to take it, so waiters do
  not fight over its line, and the blocking pool reads the clock before
  taking its lock rather than under it. A walk of a large tree with
  loco spent 62% of a worker's time spinning there; in a copy so
  patched its user time fell from 14.9 s to 1.4 s at the same wall time.
- **Release allocator:** on Linux, the heap that does the program's
  work faults in ahead the memory it is about to fill: one that has
  taken from the system at least four times what every other heap has
  together. A thread beside it that takes little, as the blocking pool's
  reading a file, no longer turns faulting ahead off, and a program of
  several busy threads still faults lazily. Trig's ts-pattern at one
  checker on pup takes 37.8K page faults rather than 81.0K and runs 2 to
  3% faster (zod3 4 to 7%), for 4 to 6% more peak memory: ts-pattern
  peaks at 342 MB rather than 328, since memory faulted in ahead is
  resident before it is filled. At four checkers both are unchanged.
- **Release allocator:** on Linux, a heap that has taken from the
  system two segments' worth (8 MB) faults in ahead too, beside others
  as large: each of several parallel checkers does, while a server's or
  a task program's workers, each within one segment, fault lazily.
  Trig on pup at four checkers takes 51.4K page faults on ts-pattern
  rather than 91.4K (zod3 20.0K rather than 30.8K), for 5 to 6% more
  peak memory: ts-pattern peaks at 402 MB rather than 383, zod3 at 150
  rather than 142. zod3 runs 4 to 6% faster; ts-pattern's time is
  unchanged. The task, actor, net and http benches are unchanged.
- **Release allocator:** a small block of up to 1 KiB, aligned to 8 or
  less, is taken and given back with no call: 23 instructions to
  allocate and 26 to free on x86-64, where each took about 50. Trig checks ts-pattern
  at one checker with 1.8% fewer instructions (zod3 2.0%); its time
  moves within the run-to-run spread.
- **Release allocator:** a large block that grows moves into a kept
  block that fits, copying it into pages already resident, and keeps
  the block it left; one no kept block fits grows on Linux by moving
  its pages (`mremap`) from 64 KiB, where it did from 1 MiB, so it
  leaves no old block resident. Growing by `mremap` had taken fresh
  pages for every table while the heap gave back the resident ones it
  kept. On pup, bench/hash's 100,000-key inserts run 7 to 30% faster
  under the Zig table and 7 to 22% for the built-in Map, and every row
  1.7% faster (geometric mean), the 3M and 4M rows unchanged; Trig's
  peak memory is 2.8% lower on ts-pattern and 2.9% on zod3, its time
  and instructions unchanged. The Mac is unchanged.
- **Release allocator:** a freed block over 32 KiB serves any later
  request it fits, the smallest kept block that does, with the rest kept
  apart, where it served only a request of its own size; and a heap
  keeps freed blocks while what it holds in large blocks, handed out and
  kept, is no more than the most it has handed out at once and 16 MiB,
  where it kept 16 MiB. bench/hash's big-value inserts on pup run 17 to
  65% faster (1.36 times malloc's time, from 1.76), on the Mac 9 to
  46%. Trig's peak memory is 1.0 to 3.0% lower on ts-pattern and zod3,
  its instructions and time unchanged. Huge pages for blocks of 2 MiB
  or more were measured and left out: they raised ts-pattern's peak
  memory by 1.3 to 2.0%.
- **Release allocator:** on Linux, a large block of 16 MiB or more
  that a heap maps afresh, or that `mremap` grows to that size, is
  aligned to 2 MiB and asks for transparent huge pages
  (`MADV_HUGEPAGE`); smaller blocks and blocks reused from those a heap
  keeps are left as they are. On pup, bench/hash's 3M and 4M-key rows
  run 11% faster and its big-value inserts 10% faster (`big1000000`
  36%). Trig's peak memory on ts-pattern is 0.4% higher at one checker
  (296.2 MB against 295.0) and the same at four, zod3's the same; its
  time and instructions are unchanged. Other systems are unchanged.
- **Release allocator:** on Linux, a heap that faults in ahead (one
  that leads the heaps or has taken two segments) asks for transparent
  huge pages for each new segment (`MADV_HUGEPAGE`); other heaps keep
  small pages. Trig on pup runs 1.7 to 3.2% faster at one checker and
  2.9 to 4.6% at four, with 22 to 36% fewer dTLB misses and its
  instructions unchanged; its peak memory is 0.1 to 0.7% higher on
  ts-pattern and 1.5 to 2.0% on zod3. Other systems are unchanged.
- **Release runtime:** on Linux, a reserved Table past its first 2 MiB,
  a heap's new segment, and a new large block of 16 MiB or more ask for
  transparent huge pages only while `/proc/buddyinfo` shows more than
  128 free blocks of 2 MiB or more. Under the default `defrag` setting,
  a fault in a range that asked compacts memory when no free 2 MiB
  block is left: on pup with its memory fragmented, Trig ran 34 to 41%
  slower than with no huge pages, the Tables' requests the most and the
  segments' as surely. With the test, Trig on pup is 4.6% faster than
  with no huge pages on ts-pattern (main 5.4%) and 3.0% on zod3 (main
  4.0%) when memory is free, and within 0.4% of no huge pages when it
  is fragmented, where main is 54 to 57% slower. Other systems are
  unchanged.
- **Release runtime:** on Linux, the test for huge pages asks while
  more than 64 free 2 MiB blocks are left, where it asked for more than
  128. pup idles at about 90 to 140, where 128 shut the test for most
  of Trig's runs, as a run's own huge pages drain the count: there Trig
  on pup is 5.8% faster on ts-pattern and 1.9% on zod3. When memory is
  free it is within 1.4% of 128, and with memory partly fragmented (35
  to 65 free) it asks for none and runs as with no huge pages, where
  spares of 32 and 16 stalled in compaction. Peak memory is unchanged.
- **Release runtime:** on Linux, a heap's new segment and a new large
  block of 16 MiB or more ask for huge pages while free 2 MiB blocks
  number what they need and 8 more, where they waited for more than 64;
  a reserved Table keeps the spare of 64. A segment or block asks just
  before its pages fault, so the count is current, where a Table asks
  once for a reservation it grows into all run. With 12 to 17 free
  blocks on pup, Trig runs zod3 2.6% faster and its small projects 3.2
  to 5.4%, ts-pattern 0.8%; with 35 free, ts-pattern 2.1% and zod3 3.0%.
  No compaction stall, peak memory up to 2 MB higher; with memory free
  it runs as before.
- **Release runtime:** on Linux, reserved Tables take ranges of whole
  huge pages from regions of 256 GiB, each mapped and advised for small
  pages once, where each Table mapped, advised, and trimmed its own; a
  Table dropped gives its pages back (`MADV_DONTNEED`) and its range to
  the next. A reading of `/proc/buddyinfo` answers the huge-page tests
  for 4 ms, so a burst of Tables reads it once; a segment or large block
  asks only on a reading taken then. Trig at four checkers reads the
  file 4 times where it read it 174, and maps 69 times where it mapped
  240: 1.8 to 3.7% fewer instructions on its small projects, and with
  its checkers made in tasks 1.6 to 4.5% less time. Peak memory is
  unchanged; debug builds map each Table on their own, as before.
- **Release allocator:** a heap keeps freed large blocks within its
  settled peak, the most it has had handed out just after a free, and
  16 MiB, where the peak was the most handed out at any moment. That
  counted a growth's new block, mostly untouched, beside the old one,
  so a table that grew left the block it grew from resident:
  bench/hash's 4M-key map takes 39.5 bytes an entry on the Mac, from
  51.0 (39.7 before the bound). Tables built and dropped again and
  again still take their pages from what the heap kept, and bench/hash
  runs at its speed (all rows within 0.3%). Trig's time, instructions
  and peak memory are unchanged.
- **Release allocator:** a heap that does not fault in ahead, as a
  server's worker's, keeps 1 MiB of the large blocks it frees resident.
  Past that, it gives the pages of each block after its first back to
  the system (`MADV_DONTNEED` on Linux, `MADV_FREE_REUSABLE` on macOS)
  and keeps the block by address for its next request. A server's
  workers free blocks that other workers made, so what each kept grew
  toward 16 MiB. On pup's 22 workers, kv with 64 KiB values peaks at
  34% less memory (34-40 MB rather than 56-61) for 1.1-1.5% fewer
  requests a second by the median of 50 interleaved pairs (3.3-4.2% by
  the geometric mean), a trade the owner accepted; mimalloc-bench's
  xmalloc-test peaks at 71% less (80 MB rather than 275) at its speed,
  and sh8bench is level. A heap that does the program's work, as each
  of Trig's checkers', is unchanged: Trig's time and peak memory, and
  the task, actor, net and http benches, are as before.

- **Map and Set growth:** a table that grows is made anew with its
  free slots written at once, where it pushed them one at a time: Trig
  checks ts-pattern and zod3 with 1.5% fewer instructions and 1.6% fewer
  cycles.
- **Inline room:** `List[T, inline: n]` keeps its first `n` elements (1
  to 1024) inside the List value itself and allocates only once it
  holds more, when they all move to the heap, so a short-lived List of
  a few elements makes no allocation. It has every member a `List[T]`
  has and is a type of its own (SPEC, "Inline room").
- **`reduce`:** `xs.reduce(start, f)` on a slice, an array, or a List
  passes the running value, `start` first, and each element in order,
  lent as `?T`, to `f`, and keeps what `f` gives; an empty one gives
  `start`. The running value moves through, so it may own what it holds
  (`people.reduce(String(), |s, p| String(s, p.name, " "))`); a closure
  that can fail makes the call fallible, ending at the first failure. It
  works in a generic body on a `[]T` through the APIs a type gives, and
  a closure written at the call is inlined in a release build, as fast
  as the loop written out (docs/STD.md, "reduce").
- **A match on an element:** `match v[0]` with an arm that reads no
  binding, such as `_ => 1`, compiles for Lists and Tables, as a value
  and as a statement; it failed in the Zig it emitted.
- **Deadlock reports under load:** a deadlock found in an actor's method
  run inline is reported as the deadlock. A caller of the actor it ends,
  panicking at that end on another worker, could be reported in its
  place. A call that waits into a cycle it is not on names that cycle;
  its report failed with an index out of bounds in the runtime.
- **A closure literal given to an actor:** a method call through an
  actor's handle, waited on or run as a task, rejects a closure literal
  argument, as a task's call does: the actor runs it on a task of its
  own while its captures live in the caller's statement. `*g` of a
  function, where a `*fun` is expected, is rejected as `*g` alone is.
- **Tables:** `Table[T, n]` holds `n` slots from the moment it is made,
  each `T()` until written, and a `Slot[n]` is a number below `n` that
  only `push`, `Slot[n].of(i)`, and a literal below `n` make, so `t[s]`
  reads or writes its slot with no bounds test, whichever table gave
  `s`. A table of plain data whose default is all zero bytes reserves its
  slots with its own `mmap`, so untouched slots take no memory and the
  table never copies as it grows; other elements are made in every slot,
  up to 64 MiB. `Table()` is no field's default: a table is made where its
  owner is. A measuring build of Trig whose store indexes were treated
  as proven, a stand-in for tables, ran ts-pattern about 3% faster
  (fastest of 10, 2.8% fewer cycles); Trig's stores move to tables in a
  change of its own (docs/STD.md, "Table and Slot"). A generic call
  infers `n` from a `Slot[n]` argument, as from a `Table[T, n]`.
- **Compile-time functions:** a `fun` with only a bracket parameter
  list, `fun cap[n: Int] -> Int`, runs in the checker, and its call
  `cap[8]` is a constant wherever one may stand: an expression, a module
  constant, an array length (`[cap[4] * 2]Int`), a type argument
  (`Ring[Int, cap[1]]`), an enum value, and from another module. Its
  parameters are integers, `Bool`, and plain enums, its result one of
  those or a fixed array of them, and its body a fixed list of forms
  (locals, arithmetic, `if`, `match`, loops, arrays, and calls of other
  compile-time functions, recursion included). Overflow, a bad index,
  a `panic`, and more than 10,000,000 steps or 256 nested calls are Rig
  diagnostics at the call. Emit writes the value as a literal and never
  the function (SPEC, "Compile-time functions").
- **A closure stored into an existing slot:** a closure literal assigned
  to a `fun` local or through a write view is rejected as escaping its
  scope; it was accepted and failed in emit.
- **Optionals:** an object's `T?` of at most 8 bytes, such as one of
  a single `U32` field, is written in one store of its full width, the
  payload and its flag byte together, so a later read of the whole value
  is forwarded from that store; on x86, writing them apart stalled such
  reads (Trig's binder binds 7% faster on an x86 core). Its type and
  layout are Zig's `?T`, as before.
- **Frame pointers:** release builds (`--release`, `--release=fast`)
  omit them, which frees a register in every function: Trig checks
  ts-pattern and zod3 on an x86 core with 2.5-2.9% fewer instructions
  and 1-2% faster. Debug builds keep them. A profiler that walks them
  (`perf record -g`, macOS's `sample`) sees no callers in a release
  build unless `RIG_FRAME_POINTERS=1` was set when it was built.
- **Split builds:** a large program's debug build (`rig build`, `run`,
  `test`) compiles as several units at once, each a `zig build-obj` on
  its own core, linked into one executable, when Zig builds it with
  LLVM (every target but x86-64) and its own modules hold at least 18k
  lines: one unit for each 9k lines, up to the cores. Trig's debug build
  on the Mac goes from 291 s of Zig to 30 s, its output the same.
  `--units=N` sets the count, for a release build too (which then runs
  slower, its calls between units not inlined), and `--units=1` never
  splits.
- **Stack canaries:** release builds leave out the canaries Zig adds
  wherever libc is linked (every macOS program; on Linux, a program
  that declares an `extern`). Safe Rig checks or proves every index, so
  a canary guards only `raw` code and the runtime's Zig. Trig on the
  Mac checks with 6.2-7.0% fewer instructions and 2.5-4.5% fewer
  cycles. Debug builds keep them; `RIG_STACK_PROTECTOR=1` keeps them in
  a release build.
- **BOLT:** `rig build --release --bolt -- WORKLOAD` lays the
  executable out again with LLVM's BOLT, by a `perf` profile of the
  workload (Linux), and `--bolt-profile=FILE` keeps that profile or
  lays a later build out by it.
- **PGO:** `rig build --release --pgo -- WORKLOAD` optimizes the
  executable by LLVM's profile-guided optimization, trained on the
  workload: Zig's bitcode of the program is compiled by `zig cc` with
  LLVM's counters, the workload runs it, and the same bitcode is
  compiled again by the merged profile and linked by Zig (Linux, a
  program that links no C library, with `llvm-profdata` and the profile
  runtime of Zig's LLVM). `--pgo-profile=FILE` keeps the profile or
  builds by it; a profile of an older program is used for the functions
  that did not change, and the build says how many did. Trig checks
  ts-pattern 10% faster with 14% fewer instructions, trained on zod3,
  and 5-9% faster than with BOLT alone. A build without `--pgo` is
  unchanged.
- **Compiler and tools:** a synthetic span outside its source reads as
  empty; the package cache and the build store have size caps;
  `src/parser.zig` is generated at build time from `rig.grammar`
  with Nexus, which is co-developed with Rig; and `tools/migrate-0.3.py`
  migrates 0.2 programs, each rename an independent pass (box, list,
  string, `obj`, builtin, label, self, `const`), in `.rig` files, test
  files' cases, and Markdown's `rig` blocks, with `--dry-run` to print
  the diff. Of the 4,836 programs `v0.2.9` accepts, `main` accepts
  1,094 as written and 3,495 after the guide's scripts.
- **Rig's own repository:** `tools/heavy`, `test/rig.rip`,
  `test/matrix.py`, `tools/equiv.py`, and `tools/zig-next.py` find their
  git directory through `tools/gitdir`, which takes only a repository
  whose top level is Rig's. From a plain copy of Rig they stop with a
  message naming `GIT_DIR`, rather than keep a lock or a build store in
  a repository that encloses the copy.
- **`tools/emit-diff BASE`** says whether `bin/rig` emits the same Zig
  as a `rig` built at `BASE` for the examples, the benches, every std
  module, and Trig; a change whose emit is identical skips its timing
  round. **`tools/baseline SHA`** prints the path of a `rig` built at a
  commit, built once and cached in the git directory.

### `std.json` (experimental)

A one-pass, validating JSON parser in
safe Rig (`std/json.rig`) that builds a tape, with a tiered string
scan (SWAR, then `Simd[U8, 16]`). `bench/json/check/compare.py`
checks it against Python's `json` module on 10,511 inputs;
`tools/fetch-json-data.sh` fetches the third-party files those read. `bench/json/` times it
against Zig's `std.json`, serde_json, simd-json, sonic-rs and
zimdjson (docs/history/records/2026-10/json/json-results.md). Its API is not settled
(docs/design/json.md, "Open items").

std.json: an escaped string checks its length once, so safe builds keep
#538's gain on x86 (pup's safe builds are back within 2% of the earlier
reference on every file). Canada runs 2.4-2.8% (pup) and up to 4% (Mac
safe) slower than before, which is layout and is noted, not fixed.

### Concurrency

The model and its plan are
[docs/design/concurrency.md](docs/design/concurrency.md), with its reviews in
[docs/history/records/2026-10/concurrency-panel/](docs/history/records/2026-10/concurrency-panel/README.md). The plan's
first step is on `main` (SPEC §18):

- **A function returns a task with read loans only, as any result.**
  `fun start(v: ?List[Int]) -> Task[Int] from v` then `total(v)&` is
  accepted, and the caller keeps `v` lent to read until it waits; so
  is a task returned in a `Tasks` set, an object, an optional, a
  fallible result, through a generic, and a task made of a returned
  task. A task's type may hold a view of anything, as the ownership
  checker always kept every loan of a task's call, so the signature's
  origins and the `from` check agree with it. A task lent to write is
  still only bound and waited for: no `return`, last value, or
  `break` takes it, and the reference ownership checker gives a
  task the loans of its call too.
- **A panic stops where a runtime panic does.** `panic(...)` in an
  actor's method ends the actor and stops at its runner, or at the
  caller's isolate, as an index out of range does. A method run inline
  on a task under an isolate ends that task, which its isolate then
  stops. A call made with `&` gives its mailbox slot back when it is
  answered, so a supervised actor whose methods panic keeps its slots.
  A send on a closed channel, and a close with senders waiting, panic
  in the sender's own task with the channel unlocked, so an isolate
  that stops the panic leaves the channel working. A supervised actor
  whose value panics as it is made again answers the call it took,
  which panics in its caller rather than wait for ever.
- **A task's frames outlive its panic while its tasks read them.** A
  task under an isolate that panics leaves its stack to the isolate,
  which gives it back only once every task under it has ended, so a
  task it lent its frames to (`sum(?d)&`) never reads a stack another
  task reuses. A build that sanitizes (`RIG_SANITIZE=1`) returns each
  stack to the system as its task ends, so a late write into one
  faults.
- **Every wait sleeps.** Tasks that share a listener each wait for a
  connection of their own: a second waiter no longer took the first's
  place, which then missed its wakeup and spun at its deadline. A call
  made with `&` waiting for a mailbox slot, and an isolate waiting for
  its tasks after a panic, sleep until woken rather than spin on a
  yield, so neither burns a core, and a deterministic run (`rig test`)
  reaches the timers that end them.
- **`http.serve` registers each connection as it accepts it**, with
  the acceptor's poller, as a server's own accept loop does, rather
  than in the connection's task: on the Mac, under bench/http's load of
  64 connections, 2.6% more requests a second and a 99th percentile
  latency 8% lower (543 µs, from 591).
- **Tasks waiting on one socket each see every edge that comes after
  their own call**, even when another task, woken by the same edge, runs
  first and takes what came: an acceptor no longer sleeps with a
  connection queued.
- **A yield wakes a sleeping worker only when other work waits behind
  it**, so a lone task calling `task.check()` a million times no longer
  wakes one on each call (0.05 s to 0.02 s with ten workers, and no
  system time), and closing a socket kicks the poller only when a
  worker sleeps in it. In a deterministic run (`rig test --seeds`),
  every loop's yield check wakes the timers the virtual clock has
  reached, so a seeded run's interleavings, and output that depends on
  them, may differ from before.
- **`http.serve` and a `Tasks[Void]` set find their ended tasks at once**,
  from the list those tasks join as they end, rather than looking at
  every task alive on each accept or `add`. Such a set allocates that
  list's record at its first `add`.
- **Smaller fixes:** `time.within` inside a deadline of `Int.max` no
  longer overflows in a safe build; a socket the poller refused fails
  its wait with `NetError.failed` rather than block its worker, as a
  failed `poll` does; and a poller that cannot be made panics naming
  the call and its error, not as out of memory.
- **A `print` method no longer hangs a program with tasks.** `print`
  and `warn` held the output lock while a value's own `print` method
  ran, so a method that printed, warned, wrote `io.stdout()`, or called
  `os.exit` hung its task, and one that looped past a yield could hang
  every task that printed (always under `rig test --seeds`). A line
  whose value may run a `print` method is rendered first, with no lock
  held, and copied out under it; what the method prints comes before
  the line, whole, with or without tasks. `warn`, and an error's report
  as it leaves `main`, are rendered the same way, so a `warn` of any
  length is one write. `String(...)` writes each piece once, so a
  `print` method of a value in text over 256 bytes runs once, not
  twice.
- **A shared Cell's `add` that overflows stores nothing.** In a program
  that makes tasks, `!c.add(n)` and `!c.sub(n)` on a `*Cell[Int]`
  stored the wrapped value before they panicked, so an isolate that
  stopped the panic left it there; they panic first, as `+` does.
- **A regular file's read runs in its task.** `file.read` of a regular
  file, and `exists`, `stat`, `realpath`, and `read_dir`, run on the
  task's own worker, not the blocking pool, as Go's and tsrs's do; a
  read of a FIFO or a device, every open of a `File`, and every write,
  rename, `mkdir`, and removal stay on the pool, with their cancel and
  SIGTERM behavior. The read opens only what the path's stat says is a
  regular file, with O_NONBLOCK, and reads it only if the descriptor's
  stat agrees, so no FIFO is opened twice. On pup, Trig 1.0 to 3.9%
  faster at one checker and 4.9 to 6.4% at four; loco 10.8 to 28.5%
  faster; instructions, user time, and peak memory level.
- **A call on the blocking pool no longer spins its core away.** The
  waiter of a file call (`realpath`, `stat`, `read`) spins 64 times while
  the call's thread finishes, then yields its thread. Pinned to one
  core, it spun until the kernel preempted it, about 2.4 ms of every
  Trig run: 37% of its gap to tsrs on a small project.
- **A file's call on the blocking pool takes no lock.** `File.read`,
  `write`, and `sync` move a duplicate of the file's descriptor, and a
  read the caller's String, into the pool's call by value, which gives
  them back with its answer; a call its task stopped waiting for drops
  them as it ends, and one that never started gives them back at once. The
  process-wide table of lent descriptors, and its lock, are gone, and
  without the scheduler a call takes the file's own descriptor, with no
  duplicate. `io.copy` lends each file once and moves one buffer through
  every block, with no allocation or copy for each: copying 256 MiB from
  file to file four times takes 0.21 s on an M-series Mac, against
  0.26 s before (19% faster), and 0.41 s against 0.63 s in a task (35%
  faster). Reading 32 MiB 4 KiB at a time and writing 200,000 lines of
  64 bytes takes 0.27 s against 0.32 s (16% faster), and 1.61 s
  against 1.79 s in a task (10% faster). A stoppable blocking call's
  arguments are checked at every depth: any pointer but a `[]const u8`,
  which is copied, does not compile.
- **Tasks:** `f(x)&` runs a call as a task and gives a `Task[T]`,
  which keeps its arguments' loans until `>t` takes its
  result; a task is never left running past its scope.
- **Cancellation:** `<t.cancel()`, a cancel that sticks, `std.task`
  (`Stop`, `check`), and a fallible `time.sleep`.
- **A cancel passes only down:** a task that cancels the tasks it owns
  is not canceled itself. A failed `par.map` or `par.each`, and
  `http.serve` closing its connections, no longer left the calling task
  canceled, failing its next wait with `task.Stop.canceled`.
- **Interrupts:** Ctrl-C (SIGINT) or SIGTERM cancels a `main` that can
  fail: its defers and drops run, the tasks it owns are canceled, and
  the program ends with status 130 or 143, showing no error. A second
  interrupt ends it at once; a `main` that cannot fail keeps the
  signals' default; `rig run` waits for its program to end.
- **Sets and joins:** `Tasks[T]` with `>ts` and `wait_first`, and
  `task.all`; a deadline for any wait is `time.within`'s, which calls
  its closure exactly once, so it may move a task or a set in.
- **Isolating a panic:** `task.isolate(f)` stops a panic in `f`, or
  in a task under it, cancels and waits for those tasks, leaves `f`'s
  frames where they stand, and fails with `task.Stop.panicked`
  (`tasks.Isolate`, `sched.runApart`).
- **Actors:** `*Actor(x)` holds a value that many tasks change, one
  method at a time: a call through a handle is a message in the
  caller's frame, waited for, or a task with `&` that takes a mailbox
  slot; a call not yet started is withdrawn on a cancel or deadline
  (`tasks.Actor`, `typecheck.actorCall`). A call that finds the actor
  idle runs inline, as the actor, at about a lock's cost
  (`Actor.claim`; bench/actors times it against a Go mutex and a Tokio
  actor). A wait that closes a cycle of actor calls and task waits
  panics, naming the calls (`sched.block`). A panic in an actor's
  method ends the actor and panics in its caller, and later calls
  panic (`Actor.kill`, `tasks.actorsDie`). `*Actor.supervised(*|| ...)`
  makes its value again after such a panic, within `restarts:` and
  `per:` (`typecheck.actorSupervised`, `Actor.remake`).
- **Deterministic tests:** `rig test` runs tasks on one thread with
  a virtual clock and a seed (`--seed`, `--seeds`, `RIG_SEED`), so a
  concurrent test fails the same way twice and sleeps take no time;
  the suite's concurrency cases run again under 20 seeds.
- **Deadlines and parallel loops:** `time.within(ns, || ...)`, a
  deadline every fallible waiting point honors, kept by the tasks it
  starts; it calls its closure once, so `time.within(d, |<t| >t!)`
  gives a deadline to a task, or a set, started before it. `par.map`
  and `par.each` (`std.par`), typed by the checker as `task.all` is,
  with chunks taken in turn by a task per worker.
- **Workers with state:** `par.workers(!states, ?items, |s, x| ...)`
  runs one task for each state, which it holds to write, and each task
  takes the next item, in the caller's order, until none is left; the
  values come back in the order of the items, whichever task made each
  (`typecheck.parWorkers`, `tasks.parWorkers`). A caller that puts the
  heavy items first balances an uneven load, as a checker per task does.
- **Closures called once:** a parameter written `f: once ?fun() -> T`
  is called at most once, and a closure literal passed to one owns
  what it moves in, so its call may move it out
  (`resolve.recordOnce`, `Origins.once`).
- **Renamed:** the task bounds `Moves` and `Shares` are `Sends` and
  `Syncs`, Rust's words: the sigils `<` and `*` name moves and sharing
  within a task, the bounds name crossing to other tasks. The old names
  are rejected with the new ones.
- **Removed:** `within:` on a set's wait, `wait_all`, and `task.both`.
  A deadline is `time.within`'s, a set is waited for with `>ts`, and
  `task.all` takes two tasks; each removed form is rejected with the
  form to write.
- **Where tasks run:** on Rig's own scheduler (`src/sched.zig`,
  `src/tasks.zig`): fibers on a worker per core, `RIG_WORKERS` of
  them when set, with yield checks in long loops and recursion
  ([docs/internals/scheduler.md](docs/internals/scheduler.md)).
  Each worker sleeps in a poller of its own (kqueue, epoll), with its
  own heap of timers; a fiber can wait for a file descriptor to be
  ready (`sched.waitReady`). `std.net` builds TCP listeners and
  streams on it, as fast as Tokio's and Go's on loopback (bench/net);
  `std.http`'s `http.serve(<listener, |req| ...)` runs each
  connection as a task and each request isolated, a panic answering
  500 (`rig/net.zig`, `serve`). bench/http times it against hyper
  and Go: as fast as hyper on the Mac and about three and a half
  times its requests on pup, at 8.6 to 16.6 KiB per idle connection, below
  Tokio's and Go's: an idle connection holds no buffer (`net.Conn`).
  The server answers `Expect: 100-continue`, refuses a body over
  16 MiB with 413, closes a connection idle 60 s or a request head
  slower than 10 s, and pauses accepting when out of descriptors
  (docs/STD.md, std.http).
- **Waking a task wakes no other worker** when the worker that woke it
  runs it next, or the waker's next yield check hands it on
  (`sched.wake`): two tasks that answer each other over a socket stay
  on one worker, with no system call to wake another, and fork-join
  (`t = f()&; g(); >t`) spreads at `g`'s first yield check. The worker
  watching busy workers' pollers keeps the watch while they wake, so
  they kick no one as they do (`sched.sleepIn`). A worker going to
  sleep, or a check that takes the notice of waiting work, leaves that
  notice set while another worker's run-next slot holds a task
  (`sched.takeWaiting`), so a maker computing in recursion, whose checks
  read only the notice, hands the task on; one that cleared it left the
  task waiting until the maker finished.
- **A server's memory no longer grows with workers times
  connections:** a `net.Stream` read into a String without room for
  `max` more reads through the worker's block and keeps only the bytes
  that came, so a task waiting for bytes holds no buffer, and a String
  freed on another worker is a small block, not a 24 KiB one. Each
  thread's alternate signal stack is a mapping of the runtime's,
  untouched until a signal runs on it, not Zig's 256 KiB thread-local
  array, which every worker and blocking-pool thread kept resident; a
  task that blocks on another task or an actor touches one stack page,
  its deadlock walk in a frame of its own (`sched.walkFrom`); and a new
  reservation's stacks hold no page until used. A task-per-connection
  key-value server (Redis's protocol, an actor for the store) under
  load holds 6.4 to 6.8 MB at 50 connections on the Mac, was 16.5 to
  19.4, and 24 to 26 MB at 1,000, was 89 to 148; on pup, with 22
  workers, 5.0 MB at 50, was 14.5, and 10.6 MB at 1,000, was 128 to
  137. The same server in Tokio holds 5.6 to 5.7 MB and 25 MB on the
  Mac, 5.9 and 21 MB on pup.
- **Reads grow a String unfilled:** std.file's reads, std.http's
  strings, and net's reads grow a String through the runtime's raw
  growth, as every String append does, so a safe build writes no 0xAA
  over the room a read makes, and a socket read without tasks reserves
  exactly `max`, 16 KiB for a read of 16 KiB where it took 28. A read
  of 64 MiB that five bytes fill holds no pages for the rest.
- **A stream sends each write at once:** every accepted and connected
  `net.Stream` sets `TCP_NODELAY`, so a request written in pieces, or
  pipelined behind one not yet answered, no longer waits for the other
  end's delayed acknowledgment, about 40 ms on Linux. `!s.batch(true)`
  lets the system hold small writes and send them together again.
- **A stream splits in two:** `r, w = <s.split()` gives a `net.Reader`
  and a `net.Writer`, which two tasks own: one reads while the other
  writes, on one connection. `<w.close()`, or the writer's drop, ends
  this side's writing (a half-close), and the other end reads the end
  while the reader still reads; the connection closes once both halves
  are gone.
- **An end wakes only the waits it ends:** the poller marks the end of
  reading as readiness to read and the end of writing as readiness to
  write, where any end once woke every wait on the descriptor for good.
  A reader no longer spins after its own side half-closes (kqueue's
  write filter reports it), nor a writer on a full buffer after the
  other end does.
- **Each worker on cache lines of its own:** no line holds two
  workers' fields (`sched.Worker`), so a yield takes about 5 ns on the
  Mac and 22 on pup's two hyperthreads, 45% and 12% less (bench/tasks).
- **Fewer yield checks, the same bound:** a recursive check sits only
  in the functions that cut every cycle of calls, a feedback vertex set
  the compiler picks once (`inlining.Pass.cutCycles`), and a loop counts
  a turn as the next one begins, so a turn that leaves the loop counts
  nothing. A task that recurses still checks on every turn of any cycle.
  Trig's checker keeps 387 of its 2,812 recursive checks; on ts-pattern
  with one checker it runs 5% fewer instructions and 2% faster (pup).
- **A yield check costs no registers:** in an optimized build for
  x86_64 or aarch64, a loop's turn check and a recursive function's
  entry check call the scheduler through a function that saves and
  restores every register a call may change (`rig.callKeeping`), so the
  code around a check no longer keeps its values in registers a call
  preserves for the sake of a call it rarely makes. The call may still
  read and write any memory. Trig built with `--pgo` runs 0.8-0.9%
  fewer instructions on ts-pattern and zod3 (1.9% in a plain release
  build), in about the same time
  ([records](docs/history/records/2026-10/perf-stage/loop-hoist.md)).
- **Channels:** `*Chan[T](n)` sends and receives between tasks, and
  `task.select` commits exactly one of its arms (`tasks.Chan`,
  `selectArms`). `task.supervise(f, restarts:, per:)` runs a
  function isolated again after it fails or panics.
- **Function values cross:** a `fun` or `sub` value is a named
  function's address and holds nothing, so a task given or lent one,
  alone or inside an object, a List, or a channel, runs on any core. A
  callable view `?fun` and an owned closure `*fun` or `~fun` go to no
  task.
- **Local tasks:** a task given or lent what stays on one thread (a
  `*T` whose count is not atomic, a `Cell` of more than one word, a
  `Signal`) is local: it and the task making it are
  pinned to one worker, whose pinned queue no other worker steals
  from (`sema.localBlocker`, `Task.spawnLocal`, `sched.pinHere`).
- **The scheduler's cost:** `bench/tasks` times it against Tokio and Go, and
  `bench/tasks/PROGRESS.md` records each step: it starts, waits for,
  and switches tasks faster than Tokio, but a sleeping task holds
  one stack page (17 KiB on the Mac), where Tokio's holds about 300
  bytes.

## v0.2.9 (2026-10-08)

### Key points

- An assignment is checked and emitted as its value, then its store; this closes the assignment holes of earlier versions.
- A jump out of an assignment's value is tested.
- `--delta` runs of the test suite carry passing runs over, by a results cache keyed by package.
- A run is recorded only if its inputs held, keyed by every `RIG_` setting, libc, and its time limit.
- At the tag: 2,626 tests passed with 7 pending, the corpus 6,021 of 6,021, the matrix 3,070 programs.

## v0.2.8 (2026-10-08)

### Key points

- A small release.
- A match arm's temporaries stay in the arm, as their own statement.
- An assignment target's uses are counted after its value.

## v0.2.7 (2026-10-08)

### Key points

- A temporary that holds a Cell stays in its statement's slot, reached by one leaf walk; the `celltemp` matrix family tests it.
- A catch handler's temporaries are held for its statement, and a jump ends a statement's loans.
- Another module's generic type can be named by its import's name, and `@name` names types as Rig writes them.
- CI splits the test run into four parallel shards per system.
- The roadmap gains a kernel and freestanding track.

## v0.2.6 (2026-10-07)

### Key points

- Interior mutability is decided once, by value, and written into each type.
- A view of a Cell holder is emitted as a mutable pointer, and `@constCast` is gone from emitted code.
- A function's parameter list is required, and Rig's own builtin names are checked by a style check.
- A `# release` marker also runs a behavior test with `--release`.
- The `cellmut` matrix family runs in debug and with `--release`.

## v0.2.5 (2026-10-07)

### Key points

- `<` of a capture, and of a take through a temporary, is rejected; `<` always leaves its source done.
- `-x` is named among the prefix sigils, with the look-alike it differs from.
- WELCOME states the no-implicit-shadowing rule, the closure bar-list rule, and the prefix and suffix sigil rule.

## v0.2.4 (2026-10-06)

### Key points

- Every loop is lowered through one desugaring that the checker walks.
- A `continue` in an inner loop's `else` runs the outer loop's step.
- Programs build in a content-addressed store shared by worktrees.
- `--shard I/N` splits `test/run` and `test/matrix.py`; the matrix has loop shapes and caps each program's time and memory.
- A test whose program never ran fails, proven by a started file `rig` creates.

## v0.2.3 (2026-10-06)

### Key points

- `!` makes a write view of any value, temporaries included.
- A while step runs after the body, where it belongs, and every `continue` that targets a loop goes through its step.
- A signed remainder by -1 gives 0 on every target.
- A value holding a write view has no clone, as the Core says.
- The copies rules are marked built in CORE.
- The oracle learns the views of paths and of view receivers.

## v0.2.2 (2026-10-06)

### Key points

- A constant is classified by its meaning, in any module, and is never lent to write.
- A move out of a path through a view is rejected, decided by the types on the path.
- A store through any write loan is recorded, assignments included, and so is a store into a write receiver that is no named place.
- The wording of a move through a handle is narrowed.

## v0.2.1 (2026-10-06)

### Key points

- A nested match of a payload view reads as a view.
- A write loan an argument takes lasts until the call returns, and a container's view loans end at its last use.
- Header blocks point at a subject's place instead of copying it.
- A few new rejections: `*none` where no handle of an optional goes, and a handle of a type parameter instantiated with a function type.
- The oracle's coverage floors rise, and HANDOFF records them.

## v0.2.0 (2026-10-05)

### Key points

- The consolidation release: SPEC is rewritten around the Core (kinds, the table of views, and the rules as built), and HANDOFF.md says where Rig stands.
- A new storage pass (`src/storage.zig`) records the hidden storage emit makes as facts, and the reference checker (oracle) reads them.
- The vocabulary is renamed everywhere (docs, tests, diagnostics, compiler identifiers): view and loan, with `read_view` and `write_view` IR nodes, and a suite check fails on the old words in user-facing text.
- Diagnostics say "a value that copies" and "plain data".
- A header's subject that makes a temporary is rejected, and a call's view is held wherever the call's value is used.
- New doc: BEYOND-RUST.

## v0.1.6 (2026-10-05)

### Key points

- Fixes: a copied read view is held as its value when its name is bound again; a guarded match's element subject is read through a constant pointer; no receiver is passed to a callable a field holds; every header whose subject makes a statement temporary is rejected.
- The probes from the hotfix 6 review stay in the corpus.

## v0.1.5 (2026-10-05)

### Key points

- A call that may change a receiver that branches through a name is rejected.
- A `!self` or `?self` receiver whose method's result may keep a view of it is held for that view's life.
- A call can store what its receiver holds in its write arguments.
- A kept receiver is evaluated first, by its address, and no branch copy is dropped.

## v0.1.4 (2026-10-04)

### Key points

- A small release: a view of a read match binding is kept in its arm.

## v0.1.3 (2026-10-04)

### Key points

- A small release: a value read in place is held against later operands of the same call or operator.

## v0.1.2 (2026-10-04)

### Key points

- A fix for a use-after-free through a view stored in a parameter: the view is held for the rest of the body.

## v0.1.1 (2026-10-03)

### Key points

- Fixes three classes of use-after-free found in 0.1.0.
- A block's tail name moves before the block's defers run.
- A consuming method's receiver is taken as a consumed argument.
- Testing a branching value a name may hold against `none` or a variant is rejected.
- HANDOFF.md is added as the resume point.

## v0.1.0 (2026-10-03)

### Key points

- The first release of Rig, built with Zig 0.17.0 and Nexus 2.0.0. The compiler checks ownership, then lowers the program to Zig.
- Ownership by sigil: `<x` moves, `?x` is a read view, `!x` a write view, `+x` clones, `-x` drops. Views end at their last use and are checked, never counted.
- Structs, enums with payloads, error sets, generics with inferred type arguments, optionals, fallible functions (`f()!`, `catch`), exhaustive `match`, loops as values, closures, modules, `extern`, and `raw` blocks.
- Handles `*T` and `~T`, and `Cell`, `Vec`, `Box`, `Signal`, `Text`.
- `rig run`, `rig build`, `rig test`, `rig check`, and `rig emit`.
- A small std: `std.math`, `std.os`, `std.time`, `std.random`, `std.sort`, `std.slices`, `std.text`.
- Not yet: files, maps, concurrency, and async.
