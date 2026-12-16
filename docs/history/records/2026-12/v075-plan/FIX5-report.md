# fix5 measurement (slow row 3, small-rss memory trade): stopped early, 2026-12-16

The coordinator stopped this run at a safe point (the owner is moving the project). No timed part was cut off
partway. The full matched comparison was NOT run, because pup could not give huge pages (see "Precondition").
This file holds what was measured and how to rerun the full comparison.

## Code

The fix4 and fix5 code was never committed. git log --all, the archive/* tags (closest: archive/seg-first-small,
the older start_small work) and after64/small-rss.md hold only a description; the variant worktrees were on
burst (~/cpuq/worktrees/rig-small-rss{2,3,4}), which this task does not touch. So all three variants were
REBUILT FROM SLOW ROW 3'S DESCRIPTION onto main c74b92752. Each patch is in this folder:

- fix4.patch: Heap.newPage uses `first_small = h.segment == null and (h.start_small or !leads(h))`, and the
  whole 4 MiB first segment keeps small pages (allSmall).
- fix5.patch: fix4, plus in carveSpan, when a heap that does not lead maps its first span segment, that
  segment's first 2 MiB keep small pages and the rest asks for huge pages.
- half.patch: the same first_small test as fix4, but with firstHalfSmall: only the first 2 MiB is small, as
  startSmall already does for workers started ahead.

Commits (local branches, now deleted): fix4 424e22735, fix5 c916a14ff, half c312174f5. Trig was taken as
git archive of Trig HEAD 158ae8276, which is pinned to Rig 9624b1b38. That pin differs from c74b92752 only in
test tooling.

## Correctness

- Mac, `swarm test/rig.rip unit runtime-* concurrency-* -q -w 4`: fix4, fix5 and half each passed 1060 jobs
  with 0 died.
- pup, `zig build test` (Linux; the alloc tests that need Linux run here): base passed. fix4 had 7 failures,
  fix5 9 and half 6, all in "alloc.test.on Linux ...". Every one is a page-advice assertion that a
  non-leading test heap's segment or span segment asks for huge pages ("expected true, found false"). That is
  the behavior each variant changes on purpose. There were no crashes and no other failures. Landing any
  variant would need these tests updated. Log: data/rig-fix4.unit.log.
- Every timed run printed the same output in all arms.

## Precondition: free 2 MiB blocks on pup (NOT met)

pup's THP mode is enabled=madvise, defrag=madvise. Under that mode the allocator asks for huge pages only
while /proc/buddyinfo shows the needed blocks plus 8 (hugeFreeFor). Trig's rule (tools/bench/pup-state) says a
timing interval with fewer than 256 free order-9 blocks is "fragmented"; the 2026-11-28 window had 602-619.

How it was checked: Normal-zone order-9 free blocks were read from /proc/buddyinfo after
`echo 1 > /proc/sys/vm/compact_memory`, and after `echo 3 > drop_caches` plus compaction. A watcher
(scripts/watch-o9.sh) compacted and read every 5 minutes from 08:41 to 09:26.

| when | free order-9 blocks |
|---|---|
| 08:15-09:26, 11 readings, with up to 25 GB free | 0-10 |
| 09:27, part start, after drop_caches and compaction | 50 (fragmented) |

pup has been up 23 days. About 1,650 Unmovable and 2,900 Reclaimable pageblocks are spread through memory, and
compaction fails (vmstat: compact_fail 8.0 M against compact_success 75 K).

A probe of each arm (scripts/probe.sh) sampled AnonHugePages. It found 0 KB OF HUGE PAGES IN EVERY ARM, BASE
INCLUDED. On pup today base already runs on small pages, so the trade the row describes does not occur here.
Base Compiler c4 peaked at 74 MB, against 115 MB with huge pages in November.

## What was measured: fragmented-host check (one solo part, 09:27:00-09:27:53)

- Setup: Compiler and date-fns, c4 and c8, on P-cores 0,1,3,6 (`--on timing --solo`, Ripsaw job 515; the
  mask was checked at the start and end). 5 arms: B base, A a copy of base (A/A), fix4, fix5, half.
- Rounds: round 0 was a warm-up, then 15 shuffled scored rounds. Each round had one extra unscored check run
  that sampled every thread's Cpus_allowed_list. It found 5 threads at most, all allowed 0-1,3,6, at both c4
  and c8: 4 workers on 4 CPUs, with c8's 8 checkers as tasks on those 4 workers, not 8 threads.
- Host: checked before and after from outside the pool (data/host.log). Before: two other zig builds were
  running outside the solo window, and load was 2.1. After: idle, load 2.9.
- Results: data/score-mc-frag.md; raw runs: data/runs-mc-frag.

Medians are wall ms / peak RSS MiB. Each change is against base, with its 95% CI in % (negative = faster or
less).

| cell | base | fix4 | fix5 | half |
|---|---|---|---|---|
| Compiler c4 | 91 / 94.0 | wall 1.1% slower [-10.7, 6.6]; RSS 3.5% less [-7.4, -1.3] | wall 2.1% slower [-8.5, 7.7]; RSS 2.5% less [-7.1, -1.3] | wall 2.2% faster [-9.7, 8.7]; RSS 1.5% less [-5.4, 0.2] |
| Compiler c8 | 118 / 109.1 | wall 2.9% faster [-7.4, 3.2]; RSS 4.1% less [-5.0, -3.2] | wall 5.3% faster [-6.6, 3.8]; RSS 4.4% less [-6.2, -3.7] | wall 2.9% faster [-7.9, 6.6]; RSS 1.7% less [-2.5, -0.5] |
| date-fns c4 | 149 / 204.5 | wall 0.6% slower [-3.8, 5.9]; RSS level | wall 2.0% slower [-3.9, 7.0]; RSS level | wall 4.0% slower [-3.5, 10.0]; RSS level |
| date-fns c8 | 162 / 219.6 | wall 2.1% slower [-5.1, 8.4]; RSS 1.3% more [-0.0, 3.5] | wall 5.4% slower [-5.1, 11.9]; RSS level | wall 1.5% slower [-4.8, 7.5]; RSS 1.1% more |

The A/A arm moved as much as the variants did: wall 1.0% slower to 3.7% faster, CIs up to 10%. THE WALL FIGURES
ARE NOISE, AND NO TIME CONCLUSION CAN BE DRAWN. Even without huge pages, the RSS on Compiler is 3.5-4.4% less
with fix4 and fix5, and 1.5-1.7% less with half. Their CIs exclude zero, and A/A stays within 0.8%. On
date-fns the RSS changes are within noise. The c1 fragmented part was never started (stopped here).

## Rerun plan: the full matched comparison

Precondition: pup must have 256 OR MORE FREE ORDER-9 BLOCKS AFTER COMPACTION. Today that likely needs a pup
reboot, or ZFS ARC limits, which is the owner's call. Until then, base gets no huge pages and the comparison
is a 5-way A/A.

1. Apply the patches to current main in a worktree, one variant per tree. Ship each tree to pup with
   git archive, and Trig HEAD with `git archive HEAD src tools` (scripts/ship.sh; pup folder
   /zfs/worktrees/fix5-measure).
2. Build on pup, each step a `ripsaw run -l rig:build -t 30m` task (scripts/build-one.sh rig|unit|trig V;
   scripts/build-stage2.sh gates each step on 8 GB available). Running 4 zig tasks at once nearly ran pup out
   of memory once. The Trig build is a one-unit release with CHECK_IDS off, prebuilt libs, -fstrip and
   meteorlake, as tools/bench/burst-build; it takes about 4 minutes. Then `cp trig-base trig-base-aa` for the
   A/A arm.
3. Sanity: scripts/probe.sh (`ripsaw run -l rig:check`). With huge pages available, base must show
   AnonHugePages > 0 on Compiler c4.
4. Time with `scripts/driver.sh 4`, outside the pool. It alternates 8 solo parts with 4-minute gaps and checks
   the host before and after each part:
   - c1 parts: `ripsaw run -l rig:timing --on 6 --solo --why ... -t 15m -- kit.sh c1 P R0 R1` (CPU 6,
     --singleThreaded).
   - multi-core parts: `--on timing --solo`, mask 0,1,3,6, --checkers 4 and --checkers 8. Each thread's
     allowed CPUs are checked once per round. At c8 the 8 checkers run as tasks on 4 workers.
   - Projects: Compiler, date-fns, supabase-studio, mikro-orm (tsconfig.trig.json where present, --noEmit).
   - Rounds: 0-3, 4-7, 8-11, 12-15. Round 0 is a warm-up; each later part starts with an unscored warm-up.
     That gives 15 scored rounds with the 5 arms shuffled in each cell.
   - The kit compacts memory, and also drops caches if needed, and logs order-9 blocks at each part start.
     Drop any part logged frag=fragmented.
   - Estimated time: about 5 minutes for each c1 part and 4 for each multi-core part, about 75 minutes in
     total with the gaps.
5. Score: `python3 scripts/score.py runs-c1 runs-mc`. It gives medians, the ratio of medians with a paired
   bootstrap 95% CI, each variant against base and fix5 and half against fix4, and the bar: no median more
   than 1.5% slower, and the CI's upper bound under 2%.

Note: the November window used CPUs 0-11. The rerun's 4 P-cores (C108) give different absolute walls. The arms
are matched within the run.

## Files

- fix4.patch, fix5.patch, half.patch
- scripts/: ship.sh, build-one.sh, build-all.sh, build-stage2.sh, start-build.sh, probe.sh, kit.sh, driver.sh,
  frag-run.sh, watch-o9.sh, go-when-ready.sh, score.py, mac-tests.sh, peek.sh, wait-builds.sh
- data/: runs-mc-frag, score-mc-frag.md, host.log, o9-watch.log, rig-refs.txt, rig-fix4.unit.log
- mac-tests/, mac-tests.out: the Mac test logs
