# Independent review: concurrency-actor.056 abort (exit 134)

VERDICT: test ordering, isolation holds.

Tree: release-075 at 0aac44d11 (read-only). Lean was not used: the SPEC text and the code settle every point.

## Experiments (Mac, through `ripsaw run -l rig:review`, release-075 bin/rig)

| program | change from 056 | runs | result |
|---|---|---|---|
| t056 | none | 50 | exit 0 x50 |
| early | main sleeps 60 ms, not 5 | 20 | exit 0 x20 |
| late | `first` naps 30 ms before `!a.slow()` | 20 | 134 x20, the burst trace exactly |
| dead | 3fadf7e92's case (channel handshake) | 20 | 134 x20, the burst trace exactly |
| queued | main claims at once; `work` naps 20 ms then panics; `first` calls at 5 ms (queued while `work` runs inline) | 20 | 134 x20, same two panics, no `caught` line |

Same trace in every 134: `panic: mid` in `S.work` / `in second` / `in a closure in main`, then `panic: S.slow: the actor died from a panic in S.work` / `in first`. The frames `in second` and `in a closure in main` show `work` ran INLINE on main's stack. The burst stdout includes `caught task.Error.panicked`, so `first` called after main's isolate had returned. That is the `late`/`dead` path.

## 1. Where `first` is spawned
`t = first(+a)&` runs in main before `task.isolate(...)` is called. It is not in `f` and was not started by a task started in `f`.
- SPEC.md:16637-16638: "A panic in `f`, or in a task started under it, stops at this boundary"
- SPEC.md:16642-16643: "The tasks started under the isolate, by `f` or by those tasks, are canceled"

No reasonable reading puts `first` under the isolate. The one way `first` could run on main's fiber is `runHere`, when main waits at `>t`. That happens after the isolate has ended, and `runHere` gives the task fresh state (`f.state = .{ .stack_guard = ... }`, sched.zig:6809), with no isolate. **No isolation violation.**

## 2. What SPEC promises
- A call to a dead actor panics. SPEC.md:17028-17030: "The calls queued then, and every later call, panic, naming the method that ended the actor".
- A panic that no isolate stops ends the program. SPEC.md:16628-16630 ("A panic in a task ends the program, as one in `main` does, unless an isolate ... or an actor's own task stops it") and SPEC.md:16663-16664 ("With none, a panic ends the program as before").
- The exit status is 134. SPEC.md:15847 ("ends the program with status 134 in every build mode").
- CORE.md:359-360 mentions only that isolates and actors stop panics.

The second panic is exactly this: the text that `calledDead` builds (tasks.zig:2888-2893), raised from `first`'s frame. **Conforming.**

## 3. Is the first panic handled completely?
`work` claimed the actor inline (tasks.zig:3054-3058) and ran with main's `TaskState`; `runInline` swaps only control and deadline (tasks.zig:3070-3075). So `reader` is a task under main's isolate.

At the panic, `stopPanic` (runtime.zig:11563-11570) does three things:
- runs `actorsDie`, which calls `dieInline` and then `kill` (tasks.zig:2696-2734);
- `kill` sets `dead` under the lock (:2720), answers the queued calls `died`, and abandons the value;
- the isolate stops its tasks.

The stdout order (`42 42` before `caught`) shows `reader` ended before the isolate returned (SPEC.md:16642-16644).

No use after free:
- `first` holds only a counted handle (`+a`), so the box lives.
- `died_in` points to a static label.
- Queued messages live in their callers' frames, and those callers are still waiting. `kill` reads `m.next` before `answer` (:2725-2729), and `answer` reads `slotted` before `finish` (:2775-2780).
- Nobody but `reader` holds a view of `work`'s frames, and the isolate waits for `reader`.
- The `queued` variant aborts with the abandoned value still unfreed. There was no sanitizer report on burst either.

## 4. Root cause
The root cause is the test's ordering assumption. The test relies on the 5 ms sleep to put `first` inside `slow` first. On an oversubscribed machine, `first`'s worker can be descheduled past 5 ms plus the isolate's run. Then `work` finds the actor idle, claims it inline, and dies, and `first` calls a dead actor.

If `first` had queued or claimed first, SPEC.md:16987-16988 lets only "A call that finds the actor idle, with nothing in its mailbox" run inline. The code enforces this, and I found no claim race:
- `state == 0` exactly when no method is running and the mailbox is empty. Under the lock, `sendIn` sets `busy|mail` (:3011), and `takeIn` stores 0 only on an empty mailbox (:3030).
- `release` uses CAS `busy` to 0, which fails if mail arrived, and then spawns a runner (:3063).
- `claimSpinning` gives up on any state other than `busy` (:3150).
- The mailbox is first in, first out (tasks.zig:2591).

So `slow` runs to its end first. `work` then runs on the runner and panics there. `dieRunner` stops `reader`, and the caller gets `panicked`, so the result is exit 0. A call queued while `work` runs inline is answered `died`. SPEC requires that ("calls queued then ... panic"), and the `queued` experiment shows it. I found no lost wakeup, claim race, or wrong order of kill and answer.

## 5. Is the deterministic case fair?
Yes. It produces the same trace shape and the same stdout (`42 42`, `caught`) as the burst aborts. The channel makes "`first` calls after the isolate" certain. It tests exactly SPEC.md:17028-17030 together with 16637-16638.

## Fix direction (not in scope; only a note)
Make the test's order certain the other way. One way: `first` signals from inside `slow`, through a channel the method is given, before main starts the isolate. Then `work` is always queued behind `slow`.
