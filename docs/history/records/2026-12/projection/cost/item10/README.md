# 0.7.5 item 10: the projection's check cost, measured (2026-12-16)

The final figure is the run of 15 rounds below. The quick probes before it are kept here for the record.

All measurements are `rig check` user instructions on pup P-core 6, through `ripsaw run -l rig:timing --on 6`, measured against main 42dce1f74 (`rig-base`). `main` means c74b92752, the base this PR was cut from. [REDESIGN-projection-cost.md](../../../v075-plan/REDESIGN-projection-cost.md) has the per-site breakdown and the redesign.

## The final run

- `stat.sh 15` runs 15 rounds, shuffled in each round, over the arms in `stat-runs.txt`. mainA2 is the A/A arm.
- `python3 ../an.py stat.out` prints the table in `an.txt`.
- A first run (not kept) overlapped a Trig release build on pup's other cores. Its instruction counts agree with the kept run, and so do their task-clock figures. In both runs task-clock spread ±6-8%, because pup was shared with other jobs. The instruction counts are the measure.

## The runtime check

`rt.sh build` builds Trig's release binary twice with this PR's compiler, once with the rule on and once with it off. `rt.sh run` then checks Compiler 5 times with each binary, alternating, on P-core 6.

- Rule on: 1,706.2 M instructions. Rule off: 1,704.1 M, so the rule on runs 0.12% more.
- Task-clock: 252 ms against 249 ms.
- The output is the same.

The 0.12% comes from what this PR leaves of the emitted-code difference. The release Zig, rule on vs off, differs only in two places: the 11 functions whose `inline` status still changes, and 4 temporaries whose drop does nothing.

## Quick probes (3 rounds, fewest instructions)

| Build | Trig, rule on | Trig, rule off | Workload, rule on |
|---|---|---|---|
| main c74b92752 | 0.515% | 0.033% | 0.120% |
| checker cuts and emit fix (`na`, this PR) | 0.479-0.483% | 0.033-0.043% | 0.121% |
| as `na`, plus the exact inline count: the accounts walker generic over `projected` (cut5) | 0.733% | 0.161-0.169% | 0.328% |
| cut5 with the second walker compiled out (`cf`, rule off only) | | 0.035% | |
| cut5, `copiedIn` inline (`cg`) | 0.640% | 0.071% | |
| cg, `isDefer` inline, kind tests first (`ch`) | 0.609% | 0.074% | 0.207% |

**Conclusion:** the exact inline count, done in the walker, costs about 0.13% with the rule on and 0.04% with it off. The cf arm shows where the rule-off part comes from: compiling a second walker instance changes how the first is optimized. That fix stays out of this PR. REDESIGN-projection-cost.md, "What landed", gives the no-cost way to do it.
