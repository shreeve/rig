step 1 pushed: 3fadf7e92384d1d48666ac36047d4256729fc115 (branch actor-handshake)

# The actor panic tests: a deterministic case, then a real handshake (2026-12-17)

PR #1557, https://github.com/shreeve/rig/pull/1557, branch actor-handshake.
Commits: 3fadf7e92 (step 1, the case), 9842f167c (step 2, the fix), d9886ebc4 (merge of origin/main e33368b76, #1556; clean, no conflict:
my edits are inside dense_actors' heredocs, and none of the `|| fail` lines changed).

## SPEC/CORE (step 1's stop check: both present, neither says otherwise)
(a) An unisolated call to a dead actor ends the program:
- SPEC.md:17028-17030 "The calls queued then, and every later call, panic, naming the method that ended the actor:
  `Rooms.count: the actor died from a panic in Rooms.pick`."
- SPEC.md:16663-16664 "Inside another isolate, the nearest one stops a panic. With none, a panic ends the program as before."
- SPEC.md:15847 "ends the program with status 134 in every build mode".
- docs/CORE.md:359-360 only: "where `task.isolate` or an actor stops a panic". CORE has nothing more on actors or isolates.
(b) A task started with `&` before the isolate is not under it:
- SPEC.md:16637-16638 "A panic in `f`, or in a task started under it, stops at this boundary".
- SPEC.md:16642-16643 "The tasks started under the isolate, by `f` or by those tasks, are canceled".
(SPEC.md is at the repo root, not docs/.)

## Step 1: the deterministic case
concurrency-actor.061 (appended after 060, so 056-060 keep their numbers): a `bomb`, seeds: 20, panic
"S.slow: the actor died from a panic in S.work", prints "42 42\ncaught task.Error.panicked", exit 134 (bomb's default).
056's program, except `first` waits on a channel that main sends on only after the isolate has ended.
Deviation from the brief: a channel instead of "first naps longer than main". A nap would make the new case itself
flaky in the other direction at gate load (first early -> exit 0 -> fail); the channel makes the order certain.
Runs (Mac, debug + RIG_SANITIZE=1 as the suite runs it): 50/50 unseeded and 50/50 seeded (random seeds 1-1000),
exit 134 every time, one stderr md5 and one stdout md5 across all 100. The trace has the gate's shape:
```
dead.rig:21:5: panic: mid
  dead.rig:21:5 in S.work
  dead.rig:31:4 in second
  dead.rig:43:25 in a closure in main
panic: S.slow: the actor died from a panic in S.work
  dead.rig:28:4 in first
```
The suite passed it too (swarm concurrency-actor: 0 died).

## Step 2: the fix (tests only)
The method `first` calls (`slow`; `hold` in 029) sends on a `*Chan[Int](1)` as its first statement, so it holds the
actor; main receives (`(!held).recv()!`) where it slept 5 ms. Changed: concurrency-actor 029 ("actor dies on its own
task": the same idiom and the same abort, found by grep), 056, 057, 058, 059; dense_actors' stops, answers, ends,
restarts. 060 runs inline on purpose and has no sleep. Expected outputs unchanged.
Path covered: `work` now runs on the actor's task (as the comments say) whenever main calls it within the 20 ms
`slow` still naps after the handshake; seeded runs (virtual clock) always do. If main is later still, `work` runs
inline and the case still passes; no abort is possible in either order.
Not changed (no abort possible, noted only): 049 "actor supervised gives back the mailbox slot..." uses hold + sleep
10 on a supervised actor (it never dies for good); 029's `behind` still relies on a 2 ms sleep to queue `get` after
`boom` (a wrong-output flake in principle, not an abort; 0/2400 new runs showed it); restarts' `later` likewise, by
its own comment tolerated.

## Step 3: counts (burst x86, 8 programs sharing `--on 0-3`, RIG_WORKERS=96, rig at 3fadf7e92 = main's runtime)
Debug cases run as the suite does (`rig run`, ds = RIG_SANITIZE=1, dp = plain); dense as release builds, rp plain,
rs built and run with RIG_SANITIZE=1. "bad" = wrong output or nonzero exit.

| program | mode | new: aborts/runs (bad) | old control: aborts/runs (bad) |
|---|---|---|---|
| 056 | ds | 0/400 + 0/2000 (0) | 4/2000 (4) |
| 056 | dp | 0/400 (0) | |
| 057 | ds, dp | 0/400, 0/400 (0) | |
| 058 | ds, dp | 0/400, 0/400 (0) | |
| 059 | ds, dp | 0/400, 0/400 (0) | |
| 029 | ds | 0/400 + 0/2000 (0) | 4/2000 (12: 4 aborts, 8 printed `1` for `-2`) |
| 029 | dp | 0/400 (0) | |
| stops, answers, ends, restarts | rp, rs | 0/400 each (0) | |

Old aborts: 056's four share one stderr md5 (`panic: S.slow: the actor died from a panic in S.work ... in first`);
029's: `panic: Slow.hold: the actor died from a panic in Slow.boom ... in holder`.
One loop round was stopped midway (burst's available memory fell to 21 GB, under the 40 GB rule); its partial files
(197 runs, all ok) were set aside and the round rerun once memory was back at 42 GB.
burst scratch ~/scratch-actor2 removed (chmod -R u+w, rm -rf).

## Gates
- Mac, before the merge: `swarm test/rig.rip concurrency-actor cli.dense_actors`: 65 jobs, 0 died.
- Mac, after the merge (d9886ebc4): the same two areas, 64 jobs, 0 died (the merge changed no src/std/build file).
- burst `bash -s d9886ebc4e45192023df0e77e1b6cd688c760322 all < tools/burst-core`: **exit 3, NEEDS TRIAGE**.
  15,715 jobs, 2417 s. 95 died on the first run, all `cli.*` scripts: 89 FLAKY-HANG (the 120 s script limit) and 6 FLAKY
  (`zig run` exited 143, "the program left no sign that it started"), 0 FLAKY-CRASH. All 95 passed on the 8-worker
  rerun. views-full: 0 new, 0 gone of 10891. burst's load average was about 110 on 96 CPUs then (emdb's model jobs
  plus this gate). concurrency-actor and cli.dense_actors passed on the first run. Nothing here touches a cli
  script's path except dense_actors, so I read this as host load, not this PR. Full log: burst-core-d9886ebc4.log
  (this folder); first failures on burst in ~/gate-logs/flaky/d9886ebc4e-2367993.
