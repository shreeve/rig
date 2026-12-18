# 0.7.5's release gates: what they found and how each was settled (2026-12-18)

The release commit (daaef69d9, on main de18638ee) ran every gate in
[process/release.md](../../../../../internals/process/release.md). Three
findings came up on the way; each is settled below, with its report.

## The actor tests' abort (#1557)

A burst gate before the release saw concurrency-actor.056 abort (134) on
its first run and pass on its rerun; the gate then called it green. The
owner held the tag: a confirmed break of actor panic isolation blocks a
release, even an old one.

- **Cause** ([actor-abort-REPORT.md](actor-abort-REPORT.md)): the tests
  ordered two tasks with a 5 ms sleep. When `first` ran late, main's
  isolate had already run `work`, whose caught panic killed the actor;
  `first` then called the dead actor, a panic in a task with no isolate,
  which ends the program as SPEC says. Present since 0.7.4, about 0.25%
  of runs on an oversubscribed machine.
- **Review** ([actor-abort-REVIEW.md](actor-abort-REVIEW.md)), independent,
  from SPEC and the scheduler: test ordering; isolation holds.
- **Fix** ([actor-fix-REPORT.md](actor-fix-REPORT.md)): the tests wait on
  a channel instead of a sleep, and concurrency-actor.061 makes the late
  call deterministic. 0 aborts in over 9,000 runs on an oversubscribed
  x86 machine, where the old tests aborted 8 times in 4,000.
- **The gate** (#1556): a crash or a hang on a first run now leaves the
  gate unresolved (exit 3, `FLAKY-CRASH`/`FLAKY-HANG`) even when the
  rerun passes, and keeps the first run's logs.

## concurrency-isolate.024's timeout

On the Mac's `all`, 024 (seed 5) ran past its 30 s limit once
([isolate-024-REPORT.md](isolate-024-REPORT.md)).

- **Slow under load, not a hang.** Since 0.7.4 (ba8643b40) each caught
  panic's trace scans the binary's debug information; 024 catches 40
  panics, so in the 284-case `concurrency` debug pack one run is 11.4 s
  of one core on x86 and 18–20 s on an idle Mac, 0.6 s alone. Under load
  the Mac gave it about 16% of a core. Every seed takes the same time,
  and all 1,059 runs gave the right output; stack snapshots show it
  progressing through the panics. `--release` compiles the trace out.
- **Not new:** the same time at daaef69d9 and before #1556/#1557.
- **Settled:** ships as is, listed in the notes' Known limits; 0.7.6
  caches the parsed debug information and restores the limit.

## The Mac bench guards

| Guard | At daaef69d9 | Settled by |
|---|---|---|
| hash | every row within 0.2% | green |
| text | `short` +10.9%, `line` +15.2% instructions over guard.txt (2026-11-06); the rest within 0.5% | same Zig emitted by 0.7.4 and 0.7.5 ([emit](text-guard-emit-REPORT.md)), the same instruction counts on x86 ([x86](text-guard-x86-REPORT.md)); the rise is 0.7.0's rune-boundary check on a text slice (ae3fc01ab, 64e0756b2), about 7 instructions a slice. Re-baselined after the tag, in the slow-rows ledger |
| check | 3.4% fewer instructions; pass times flagged at load 4.8 | as fast as 0.7.4 on x86 (pup, P-core 8, ReleaseSafe compilers, 10 interleaved runs each): `rig check` of the workload 174.7 ms against 174.9 (medians), `--time` total 0.4% less |
| json | the bench program does not compile under 0.7's text rules | broken before 0.7.5: bench/json has no source change since 0.7.4, whose rules reject it too; fixed in 0.7.6 |

A same-session Mac run of all four against 0.7.4 follows the tag as a
check on this record.
