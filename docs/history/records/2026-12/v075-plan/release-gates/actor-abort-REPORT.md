# Actor panic-path abort: classified (2026-12-17)

**Verdict: pre-existing, and a test timing assumption, not a runtime race.** The panic `mid` is caught
correctly every time. The program aborts on a second, legitimate panic: `first`'s task calls `S.slow`
on the actor that `S.work`'s panic has already killed, and that task has no isolate. It reproduces
at v0.7.4 (9624b1b38) at the same rate. No memory-safety issue. The fix touches only the tests.

## Setup
burst, scratch clone `~/scratch-actor` (now deleted). Rig built with `zig build -Dself-check=true` at
0aac44d (r075) and 9624b1b38 (r074). Programs:
- t056/t057: the bodies of concurrency-actor.056/.057, with statements wrapped in `sub main()` (the panic
  still on line 21/20, matching the gate's `...rig:21:5`). They ran as the suite's unpacked case does:
  `RIG_SANITIZE=1 RIG_OUT_DIR=... rig run`, a debug sanitized build. The failing gate mode had no
  "(seed N)" suffix, so it was the unseeded, multi-worker run. Seeded runs are single-threaded with a
  virtual clock, so they cannot hit this.
- stops/answers from test/cli/dense_actors.sh, built `--release` both plain and with `RIG_SANITIZE=1`,
  and run the same way.

Each run is one Ripsaw task (`ripsaw run -l rig:actor -n N --max 8 --memory-max 2G`).

## Counts (aborts / runs)

| loop | r075 (0aac44d) | r074 (9624b1b38) |
|---|---|---|
| (a) 056 alone, 8 at a time | 0/200 | 0/200 |
| (b) 056 beside `swarm test/rig.rip core -w 32` (load avg ~70 of 96) | 0/200 | 0/200 |
| (c) stops, stops-s, answers, answers-s: alone | 0/200 each | 0/200 each |
| (c) the same, under the core load | 0/200 each | 0/200 each |
| (d) 056 with `--on 0-3` (8 programs share 4 CPUs) | 1/400 | 0/400 |
| (e) 056, `--on 0-3`, RIG_WORKERS=96 | 1/400 | n/a |
| (f) 056, `--on 0-3`, RIG_WORKERS=96 | 5/2000 | 5/2000 |
| (d) dense x4, `--on 0-3` | 0/400 each | 0/400 each |
| (f) stops / stops-s / answers / answers-s, `--on 0-3`, RIG_WORKERS=96 | 2 / 0 / 1 / 0 of 2000 | 0 / 1 / 1 / 2 of 2000 |

056 at the brief's N=400 (a+b): 0/400 at both commits. My load (-w 32) never oversubscribed the host.
The gate runs `-w 384` with load above 96. Oversubscribing a few CPUs (d-f) reproduces the abort at
about 0.25% of runs, equally at both commits.

## Traces
All 12 aborts of 056 (d, e, f, both commits) have byte-identical stderr (one md5):
```
t056.rig:21:5: panic: mid
  t056.rig:21:5 in S.work
  t056.rig:29:4 in second
  t056.rig:35:25 in a closure in main
panic: S.slow: the actor died from a panic in S.work
  t056.rig:26:4 in first
error: rig: the program was killed by signal 6
```
stdout `42 42 / caught task.Error.panicked`, exit 134.

The dense release aborts (r075 stops r307/r984, answers r1846; r074 answers-s r1269/r907, answers r316,
stops-s r396) all show:
```
stops.rig:21:5: panic: mid
panic: S.slow: the actor died from a panic in S.work
```
Some lose buffered stdout. That is documented: an abort skips the flush when another task holds the
output lock (runtime.zig:11501). No sanitized run printed any sanitizer finding.

Why the gate logs show only `panic: mid`: a panic that is caught still prints its report first
(`reportPanic`, runtime.zig:11606-11633). The suite reports `firstLine(r.err)`, and dense_actors'
message is flattened to its first line, so the second panic's line never shows. A passing run's
stderr also begins with `t056.rig:21:5: panic: mid`.

## The mechanism (file:line, at 0aac44d)
The test's assumption (concurrency-actor.rig.test:1258/1266; dense_actors.sh:58/72 and 105/118) is
that `t = first(+a)&` followed by `time.sleep(ms: 5)!` means `first` is inside `!a.slow()` when main
calls `second`. Nothing enforces that order. Under oversubscription, the worker that took `first` can
be off CPU for more than 5 ms. Then:
1. main's isolate calls `!a.work()` on an idle actor and claims it inline (tasks.zig:2949
   `self.claim(t, depth)`). The trace confirms `S.work` runs in `second`, not on a runner.
2. `panic("mid")`: `stopPanic` (runtime.zig:11563) → `actorsDie` → `dieInline` (tasks.zig:2857)
   → `kill` sets `dead` (tasks.zig:2720). The panic stops at the isolate (runtime.zig:11570
   → `tasks.panicked`), which stops and waits for `reader` (it prints `42 42` first). main prints
   `caught task.Error.panicked`. Up to here everything is correct.
3. `first` then runs `!a.slow()`. Either `sendIn` finds `dead` (tasks.zig:3005), or, if it queued
   while `work` ran, `kill` answers it `died` (tasks.zig:2981). Both go to `calledDead`
   (tasks.zig:2888), a panic in `first`'s task. That task has no isolate and is not a runner, so
   `panicEnds()` is true, `stopPanic` returns, and `panicWith` calls `abort()` (runtime.zig:11632).
   Exit 134.

The window: from spawning `first` until main's call to `work`, about 5 ms of wall time. It loses
whenever `first` has not claimed the actor (or queued its call) by then.

The same inversion also lets the test pass while covering the wrong path: if `slow` ends before
`work` is sent, `work` runs inline, not on the runner the test's comments describe. There is no abort
in that case.

## Safety (Q4)
It is only a wrong outcome for the test, not a safety issue:
- The first panic is handled completely before the second one happens. The trace order and stdout
  show `reader` finishing (`42 42`) before `caught`, as `Isolate.stop(true)` guarantees.
- The second panic fires in `calledDead`, before any method runs and before a `Held` is pushed.
  `first` holds no view of `work`'s frames, only a strong handle. No frame of the dead method is
  read afterwards.
- An abort runs no drops, defers, or frees (runtime.zig `fail` doc, `panicWith` → `abort`), so there
  is no double free or use after free. The sanitized runs (all debug t056 runs; stops-s, answers-s)
  reported nothing.
- The abort is the documented behaviour for an unisolated call to a dead actor.

## Fix (text only)
Change only the tests. Replace each `time.sleep(ms: 5)!` handshake with a real one. For example, pass
a `*Chan[Int]` to `slow`, which sends once it is running (it holds the actor by then). main receives
before it calls `second`. Then `first` holds the actor before `work` is called, so it can never call a
dead actor.

Scope: concurrency-actor 056-059 (and check 060), plus the 4 programs in dense_actors.sh (stops,
answers, ends, restarts). Size: about 9 programs, a few lines each. Risk: low. No runtime change.

To also guarantee the runner path, `slow` would need to stay busy until `work` is queued. No public
API observes that, so a longer nap is the practical option.
