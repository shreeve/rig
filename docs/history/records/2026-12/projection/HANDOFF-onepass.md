# Handoff: projection one-pass build (2026-12-15)

Worktree ~/Data/Code/worktrees/rig/projection, branch `projection` (pushed through 34ccc34f8; later commits local
until pushed, see git log). Rules: as in r073/BRIEF-projection.md (own worktree, mete run -t for every compile, burst
only via mete in ~/cpuq/worktrees/rig-proj/ deleted after, no AI attribution, push origin/projection, no PR, never
touch CORE/SPEC/docs; pup only for the instruction count). Baseline main build: ~/Data/Code/worktrees/rig/proj-main
(detached 7a571aa52, plain `zig build`). NOTE: `swarm test/rig.rip` rebuilds bin/rig with -Dself-check=true; rebuild
with plain `zig build` before any cost count (a self-check build reads +121% on Trig).

## Done
- 162fdb5dc one-pass: decision at synthMember/synthIndex/synthSlice after the object is typed (Projection.place,
  slicePlace, decide, contextOf, locate, project, typedObject, selfMode, chainRoot, madeBase). No mark/recheck.
  RIG_PROJECTION_VERIFY=1 = old finder as oracle (vchk.py here). Verify: 0 reports on a 10,025-row corpus subset
  (v1/sub10.jsonl in scratchpad), traps (161), traps-m1 (260), Trig's checker. Area green (39 jobs) at that commit.
- Audit (condition 1): AUDIT-twin.md + NOTES "One-pass build" table (C1-C7 all fixed, none left).
- NOTES: design, audit, conservative contexts, generics (bodies checked once per declaration).
- Cell trap (scratchpad cell/): v0.7.3 bare `k = s.c` rejected ("write ?s.c"), twin prints the new value (5 / "new"),
  flag on = main (exclusion kept). Not yet written in NOTES.

## Session 2 (12-15 afternoon), pushed through b4f939356
- d5d2ba78d Rule J (a `?` over an if/match is a `?` on each branch; a join of read views is one); c33c54c64 a bare join
  argument where a `?T` goes is viewed per branch (kept: MARK, `bare_parts`); 16a5b4e09 main message bug (branch
  parentheses, unflagged); 7def1dd19 Cell traps; c57821a7e generic `?(T?)` inference unflagged + test; 4e1cdcf3c owner:
  Cell-value exclusion dropped (interior still never reached); b4f939356 generic/error traps. NOTES has Cell + Joins.
- `.age` regression: `first(?rs).age` copies, `?first(rs).age` views (tests); `first(?rs).name` = `?first(rs).name`
  Zig identical. No style hint (owner). `rig normalize` prints IR, so no round trip. `?match` has no spelling (grammar,
  0.8 item for owner); bind-then-project with `?` per arm works.
- 8c179f497 find-header fix; ad464bf7a arg fast path; d3e217f43 probe/oracle expectations. Corpus/traps/zig/run
  gates GREEN at 8c179f497 (NOTES "Gates"); cost on pup in NOTES (on: Trig +0.794%, misses 0.15%).
- DONE 12-15 late: 7a69149d1 Copy-bounded generics plain; full gates GREEN there (NOTES). Cost round: d826e9e3d,
  b0ba2615f kept, 0b34201a5 reverted (d392220d9); Trig on +0.548%, workload +0.147% (NOTES table). Burst/pup
  folders deleted. Next if wanted: full gate pass at d392220d9; cost design question (views vs twin).
- (old) Final core-off/core-on/Trig at d3e217f43: burst ~/cpuq/worktrees/rig-proj/g2.sh (g2.log). Older: g.sh at 4e1cdcf3c vs main 7a571aa52 (log g.log, results res/,
  core-off.log, core-on.log, trig.log). Copy res back to work/corpus/full5/ and delete the folder after.
- Cost: arms building on burst (~/cpuq/worktrees/rig-proj-cost, cb.sh, -Dcpu=meteorlake, default safe), then copy
  rig-main / rig-proj + scratchpad cost/{workload,trig,cost.sh} to pup ~/rig-proj-cost and run cost.sh through pup's
  mete after `pup-slot status` says no slot open. Mac rough: Trig driver +0.58% flag on.

## In the working tree (uncommitted at handoff unless committed after)
- Cell exclusion looks through `*`, `^`, views (unwrapAccess) in plainless/projectable/through.
- headerViews: a header over a List/array/slice/optional whose part is a read view binds a start (engineer 2).
- Join rule restored (owner: a join is a start when every value reaching it is a start).
- Tests added at the end of test/rig/projection.rig.test: join only read (expected to FAIL until joins below), list of
  views, Cell bare/twin, `*Cell` handle.

## Next, in order
1. Joins (OWNER-INPUT-1215b.md, coordinator 12-15): `?(a if c else b).name` with view leaves must be accepted and
   loan every source (a and b); today makeViewOf/viewsBranch rejects ("put the sigil on each branch"). Design it,
   checkpoint with the coordinator (≤150 words, say what it adds in cost), then build; tests: read-only, kept, `?`
   written, mixed owner/view (keeping needs `?`; using stays accepted), nested, in calls, loops, generics, `match`, `??`.
2. Cell fully closed: `*`, `^`, nested, Cells in Lists and Maps; tests.
3. Split the generic inference change (calls.zig bindArg `viewOfOptional`) out of the flag into its own commit with a
   test in test/rig/types-generic.rig.test (main rejects `n(?o)` with o: List[String]?: probe eng/gi.rig).
4. Every remaining exception in NOTES with why it survives / a general rule that could remove it (excluded types:
   views, functions/callables, Copy, Cell; conservative contexts in NOTES).
5. Gates: corpus with corrections (burst-r3.sh), traps 161+260, run.py, zig.py byte-identical twins over the whole
   corpus, Trig light gate flag on; flag off core + views-full == main; NEW: no program v0.7.3 accepts may be rejected
   with the flag on (corpus, core suite programs, examples, bench, Trig) with identical output; report counts; any new
   rejection goes to the coordinator, never narrowed silently.
6. Traps: generic at T=Int and T=String in one program, both orders, nested generics; errors naming a projected place
   (no `?` the user didn't type); `rig fmt` round trip byte-identical.
7. Cost on pup (mete; P-core 6 cpu_core instructions:u, fewest of 5) vs 7a571aa52, workload + Trig checker; flag off
   ≤0.05% else find it first; flag on <0.15%.
8. Queued after green: (A) tools/drop-redundant-views from RIG_PROJECTION_STATS (only where Zig stays byte-identical,
   debug and --release; std, examples, bench, docs code; not tests; counts per dir); (B) the two error messages
   (header over an owner then kept; call given an owner then a part kept): program, today's error, proposed message.
9. Final report ≤250 words; "reached through", not "path", in messages and NOTES.

## State at 70b3ff74a (12-16, end of the cost and review round)
- Pushed origin/projection: O1+O2 d826e9e3d, O4 b0ba2615f, O3 0b34201a5 reverted d392220d9, O5 42fa9d97a; review
  fixes H1 4ec6d3098, H2 6e9c2216d, H3 1712f293a, M1 70b3ff74a (each with its area case; 11 traps rows `trap.rv_*`,
  traps.jsonl now 172).
- Final gates at 70b3ff74a all GREEN (NOTES "Final gates at 70b3ff74a"; logs in work/corpus/full6).
- Cost with noise: NOTES "Cost, with noise"; samples and scripts in cost-1215/. Flag on: Trig +0.530 ± 0.008% vs main
  (+0.48 pt over its `?` twin as main checks it), workload +0.159 ± 0.003%; flag off +0.042% / -0.004%.
- Cleaned: burst rig-proj, rig-proj-cost, rig-70b3ff74ac, ~/cbn.sh; pup ~/rig-proj-cost; worktree .zig-cache.
- Open: the 0.15% targets (estimate in NOTES), items 8 (A) and (B) above.

## State at rule074 61000565b (12-15 night)
- projection: cut2 be2a50f9d, cut3 41209f82f, parser guard d871dae90, oracle 1f0fe9331
  (`?` over a part of a call's view or a branch of read views is a view), cascade 4c7ce6990
  (a generic body whose T needs Copy reports the bound error alone; `boundErrorAlone` in typecheck.zig).
- rule074 (rule on by default, no PR): flips c03e12810; 8 oracle variants c7d062510; views.py reasons 562d9b1cb;
  known.txt 65f9f7d35 (tags: projection 7149, projection-conflict 2024, projection-as-marked 102,
  projection-twin 624, gen-break-after-return 24; the 388 untagged class 2 lines are main's, diffed identical);
  oracle rejections/differences 61000565b.
- views-full classification: views-full-ab07fad73.txt here (every non-class-2 finding with its cause).
- Mac: the Ripsaw hook blocks `swarm test/rig.rip`; suites run on burst through tools/burst-core
  (scratchpad r074/bc-full.sh prints the whole views report).
- Final burst core + views-full at 61000565b: green but for docs074's 4 examples (CORE.049, SPEC.140, SPEC.299, 07-generics.004); views 18309 known, 0 new, 0 gone. Burst and pup scratch cleaned.
- Open: merge main (Ripsaw runner #1512) into rule074 once it lands, then the Mac gates.

## State at rule074 3ef47bb5a (12-15 late)
- Merged docs074 (f3c4e320a), dropviews (c2f4a110b), main #1512 (bb0b1549d) and #1513 (44711ba2e).
- Docs: CORE `?` rule built + learn/02 paragraph c507a984a; dropviews skips docs/history|releases c83c3074e.
- Final-review fixes: L2 views.py a23eb87b0; M1 3 generic-match ref-gap cases 7676dd975; L1 ownership runs
  beside copy-bound-only errors 38ceb1ec4 (sema.onlyCopyBoundErrors, lower.zig + modules.zig gates);
  M2+L3 dropviews off check + test files/blocks 7584618a8.
- Removals ed76b60bd: 36 of 83 marks (std 14, bench/bigint 10, examples 8, SPEC 3, learn/01 1); 47 kept,
  they fail with RIG_PROJECTION=0.
- Oracle after L1: 13e836fc5 a module with sema errors is prod=sema; 3ef47bb5a lists docs/CORE
  fa4bae09625a (`k = first(rs).name` reject).
- Found, pre-existing on main 42dce1f74 (main's oracle, burst): `fun f[T: Copy](xs: ?[3]T) -> ?T` with
  `for x in xs: return ?x` — prod accepts, oracle rejects (C5 `x` does not live long enough); the Zig
  is `|*x|`, sanitizer-clean; concrete `[3]Int` prod rejects. A prod-accepts difference; not from the rule.
- Mac suites: test/rig.rip now defaults to `ripsaw run -l rig:unit --` per case; `swarm test/rig.rip core matrix -w 4 -q`
  passes the guard (RIG_UNIT_LAUNCHER unset).
- Cost: scratchpad cost074/ (round.sh, an.py, runs.txt); pup ~/rig-cost074; burst ~/rig-cost074 builds.
- Final head cb65ec4a8 (main eb1fd57ef merged; release notes, CHANGELOG, slow-rows row 9 filled):
  burst core GREEN (14,844 jobs); Mac core+matrix 14,835 jobs, 1 load timeout
  (concurrency-isolate.024), its area rerun GREEN. At 3ef47bb5a: judge 2,000 pairs (1,515/1,522 Zig same, the 7
  in the known 135; 2,948 runs, 0 differ), Trig gate-rig --unit GREEN (150 jobs). Recount: cost-074final/.
  burst and pup scratch cleaned.
