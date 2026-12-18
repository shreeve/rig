# bench/text guard rows on x86 (pup): Rig v0.7.4 vs 0.7.5 — 2026-12-18

## Result
No difference. `short` and `line` (and every control row) retire the same instructions per search with
v0.7.4 (9624b1b38) and 0.7.5 (daaef69d9) on x86. Bisect skipped (coordinator: skip if within 1%).
The arm64 +10.9% / +15.2% against the 2026-11-06 baseline therefore predates v0.7.4 (consistent with the
other expert's identical-emit finding and the 0.7.0 `rig.textSlice` rune-boundary check suspicion).

## Method
- Worktrees /zfs/rig/rig-wt/ts-074 (v0.7.4) and ts-075 (daaef69d9), compilers built via
  `ripsaw run -l rig:build -t 30m --memory-max 12G -- env NEXUS=/zfs/rig/nexus/bin/nexus zig build`, one at a time.
- guard.rig: the 0.7.5 tree's file for both (bench/text/ is identical between the two commits);
  `rig build --release` with each compiler (ripsaw, 12G). Binaries 4,043,344 vs 4,043,552 bytes.
- Counter: `perf stat -x, -e instructions:u` (perf_event_paranoid = 1, user counters work; the hybrid CPU
  reports cpu_core/instructions/u, cpu_atom not counted since pinned to a P-core).
- guard.py's method unchanged: per row, (least of 5 at HI reps − least of 5 at LO=1) / ((HI−LO) × searches),
  HI sized from an 11-rep probe for ~1e9 instruction span. 5 repetitions, interleaved 074/075 per row.
- One job: `ripsaw run -l rig:textslow -t 60m --memory-max 2G -- taskset -c 8 python3 measure.py ...`.
  Script: x86-measure.py; raw lines: x86-results.txt (this folder).

## Table (instructions per search; median, min–max over 5)
| row | v0.7.4 | 0.7.5 | delta |
|---|---|---|---|
| short | 87.462 (87.462–87.462) | 87.462 (87.462–87.462) | 0.000% |
| line | 57.046 (57.046–57.046) | 57.046 (57.046–57.046) | 0.000% |
| medium-miss | 1323.140 (exact) | 1323.140 (exact) | 0.000% |
| long-1-miss | 393397.044 (.044–.044) | 393397.044 (.043–.045) | 0.000% |
| long-3-miss | 278910.038 (.036–.038) | 278910.037 (.036–.038) | 0.000% |
| long-12-miss | 359323.073 (.069–.076) | 359323.072 (.060–.075) | 0.000% |
| long-40-miss | 279526.047 (.037–.052) | 279526.047 (.037–.047) | 0.000% |
| long-hit | 279305.036 (.026–.036) | 279305.036 (.034–.036) | 0.000% |
| count | 991229.165 (.163–.166) | 991229.164 (.162–.167) | 0.000% |

x86 absolute numbers are not comparable to the Mac baseline (different ISA and counter: user-only here).

## Cleanup
Worktrees ts-074, ts-075 removed with `git worktree remove --force` + `git worktree prune`; scratch dir removed.
