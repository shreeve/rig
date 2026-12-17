# Gates

Every check a change or a release passes. [AGENTS.md](../../../AGENTS.md),
"How a change is made", says which change needs which gate; this page
gives each one's command, place, time, and pass bar. Where a gate runs
is in [machines.md](machines.md).

## Which gates, when

| Change | Gates |
|---|---|
| Docs, tests, or tools only | core suite (the doc examples are in it); its PR says no light gate is needed |
| Compiler, emit, runtime, or std | core; Trig's light gate; loco's light gate; the bench guards |
| Compiler | also Trig's unit gate and `bench/check/guard.py` |
| `src/alloc.zig`, `src/sched.zig`, or another path only a release build takes | also Trig's release-check; runtime and scheduler changes are also timed on pup |
| An ownership rule, or the view checker | also views-full, and the projection gates below; its tests are written from the approved spec before the code |
| A speed change | the 0.15% bar (below and [rules.md](rules.md)) |
| A major or minor release | all of the above on the release commit, plus `all` on burst and the Mac and Trig's full gate ([release.md](release.md)) |

## Building and testing

```sh
zig build                     # bin/rig (ReleaseSafe); -Doptimize=debug for compiler work
zig build test                # the compiler's and runtime's Zig unit tests
swarm test/rig.rip -q              # the core suite; flags go after the script
swarm test/rig.rip AREA -q         # one area: std-text, doc-SPEC, cli.lsp, views
```

Leave `RIG_UNIT_LAUNCHER` unset: the runner then sends each build and
case through Ripsaw itself (`ripsaw` on `PATH`; a cold pool starts on
demand) and stops with an error when Ripsaw is missing. Start Swarm
outside the pool, never as one Ripsaw task. Swarm's default, 4 workers
per CPU, bounds only how many cases are submitted at once; Ripsaw's live
limit caps how many run ([tests.md](../tests.md)).

Failures land in `.swarm/died`, reasons in `.swarm/errors.log`, times
in `.swarm/times`.

## The gates

| Gate | Command | Where, how long | Pass bar |
|---|---|---|---|
| **Core suite** | `swarm test/rig.rip -q` (Mac); on burst `ssh burst bash -s FULL_SHA < tools/burst-core` | Mac 2-3 min warm; burst about 2 min | every job passes, `.swarm/died` empty |
| **Doc examples** | `swarm test/rig.rip doc` (all docs) or `doc-NAME` (`doc-SPEC`, `doc-learn-02-ownership`) | in the core; seconds per doc | every block as its fence says ([tests.md](../tests.md), "Doc examples"); `docs/releases/` and `docs/history/` are not tested |
| **views** (sample) | `swarm test/rig.rip views` | in the core, about 30 CPU s | no finding outside `test/views/known.txt`, no listed finding gone |
| **views-full** | `ssh burst bash -s FULL_SHA views-full < tools/burst-core`, then `python3 test/views/views.py --set full --apply REPORT` locally if lines changed | burst, about 3.5 CPU hours (minutes on burst's 96 CPUs) | `0 new, 0 gone` against known.txt; a safety finding (`0`, `1`, `1b`, `run`, `out`) is never listed |
| **all** | `swarm test/rig.rip all -q` on the Mac; `ssh burst bash -s FULL_SHA all < tools/burst-core` (core, the matrix, views-full) | burst, and the Mac | as the core |
| **Trig light gate** | from a Trig checkout: `tools/pup-rig COMMIT`, then `TRIG_RIG_OVERRIDE=1 PUP_RIG=/zfs/trig-pup/rig-<sha>/bin/rig tools/light` | pup, about 1 min | `GREEN`: six cli projects four ways, byte-identical to tsc |
| **Trig unit gate** | from Trig main: `tools/gate-rig --unit FULL_SHA BRANCH` | burst, about 10 min; no `~/cpuq/worktrees/rig-<sha10>` there yet | `gate-rig GREEN`, died none |
| **Trig release-check** | from Trig: `tools/release-check FULL_SHA BRANCH` | burst, about 21 min | `release-check SHA9 GREEN`: 26 projects at 1, 2, 4, 8 checkers, same as tsc |
| **Trig full gate** | Trig's, on the release commit: what Trig's docs/TESTS.md, "A Rig version change", lists (`tools/gate-merge` on the pin PR, and Trig's suites on pup); Trig runs it and signs off | burst and pup, about an hour | GREEN, and Trig's sign-off before a tag |
| **loco light gate** | from `~/Data/Code/loc`, pulled: `LIGHT_NO_CPUQ=1 LIGHT_TREES="F/trig F/rig" rig/tools/light RIG=/path/to/bin/rig`, through `ripsaw run`, over frozen exports (below) | Mac, about 2 min (more under load) | `GREEN`: 122 runs equal to the Rust loc's |
| **Bench guards** | `bench/json/guard.py`, `bench/hash/guard.py`, `bench/text/guard.py`, `bench/check/guard.py`, with the branch's `bin/rig` on `PATH` (`tools/fetch-json-data.sh` once for json) | Mac or pup, minutes | within 2% of each `guard.txt` on every row; check's in instructions against the committed baseline |

loco's light gate counts lines in Rig's and Trig's trees as well as its
own, and a live checkout changes under it while other sessions write
there, so a run can differ from the Rust loc's for that reason alone.
It reads frozen exports instead: `git -C ~/Data/Code/rig archive SHA |
tar -x -C F/rig`, and the same for Trig into `F/trig`, with `F` a scratch
folder. `LIGHT_TREES` then names them in place of the live checkouts.
Each arm compared reads the same export.

On burst, `tools/burst-core` keeps the generated ownership tests'
scratch off ZFS: `RIG_VIEWS_DIR` is `/tmp/rig-views-SHA10-PID` on the
tmpfs, and each shard's `TMPDIR` is under it. `test/rig.rip` runs the
views shards under the label `rig:views`, at most `RIG_VIEWS_MAX` at a time (default 32; `RIG_VIEWS_MAX=16` drops it
back if burst's disk IO pressure or RAM climbs), since a
shard blocked on disk counts as no CPU and the pool would keep starting
more (burst once reached load 520 that way). A finished run deletes
the folder; a stopped one copies the findings into the clone it keeps
and leaves the folder, marked `.stopped`, to its running shards, which
a later run deletes an hour after.

Before starting work, before each gate run, and before merging,
`tools/basecheck BASE` (BASE the main commit the branch was cut from)
lists main's commits since BASE that touch the branch's files and exits
1 when there are any: read them, merge main, and rerun the gates they
touch.

Rules for reading a gate:

- **Classify a death by its exit cause** before calling it noise: 124
  is a timeout, 134 or 139 a signal. Rerun one alone with crash reports
  on. A control run on main that fails the same way means main has the
  bug, not that the machine is flaky. Never pass a PR on a red gate.
- **burst-core reruns** the areas whose jobs died with 8 workers and
  exits 0 only when none died.
- **The tree merged is the tree tested:** after a merge, check that
  main's tree equals the gated commit's (`git rev-parse M^{tree}`).

## The projection gates

For a change to the view checker or the read-view projection, the
0.7.4 gates run again. Their tools are kept with the record,
[records/2026-12/projection/tools/](../../history/records/2026-12/projection/README.md);
each script's first lines say its arguments. They shard by
`RIPSAW_INDEX` of `RIPSAW_COUNT`, which Ripsaw sets:
`ripsaw run -l rig:proj -n N -t LIMIT -- python3 SCRIPT ...`.

The Corpus gate has a driver, `tools/proj-corpus`. Run it from a Rig
checkout on burst (or pup, when burst is busy), with the base's and the
head's `bin/rig`:

```sh
tools/proj-corpus OUT BASE/bin/rig HEAD/bin/rig       # -n 1000 -t 10m by default
tools/proj-corpus -k 3 OUT BASE/bin/rig HEAD/bin/rig  # a dry run: slices 1-3 of 1000
```

It fetches the corpus from the v0.7.4 release and checks its SHA-256,
runs `chk.py` with both binaries as one Ripsaw job of short tasks
(no `--on`, no `--solo`), joins the slices, and prints the counts,
every changed verdict, and `judge.py --proj --corrections` for both
sides. Running it again redoes only the slices that are missing.

| Gate | What runs | Pass bar (as at 0.7.4's 70b3ff74a) |
|---|---|---|
| **Corpus** | `chk.py` over the 100,247-row corpus with the base (last release) and the head; `judge.py --proj --corrections corrections.json` | no program the base accepts is rejected; class 0 (crash) and 1 (accepted where it must be rejected) are 0; class counts no worse than the base |
| **Traps** | the same over `traps.jsonl` (172) and `traps-m1.jsonl` (260) | 0 new rejections; judge unchanged (two known MARK-vs-twin-OWN rows) |
| **run.py** | every accepted row built debug with `RIG_SANITIZE=1` and `--release`, and run | 0 failed, and every bare form prints what its `?` twin prints (62,210 rows, 0 differ) |
| **zig.py** | each equivalent pair's Zig, debug and the real release package | identical but the 135 twins that hold a call's result in a temporary first (34,235 of 34,370 identical) |
| **Examples and bench** | `rig check` and `rig emit` of every program under `examples/` and `bench/`, base and head | 0 verdict changes; the same Zig, rule on and off (0.7.5 item 10 removed the `bench/shared` `+s[i]` difference) |
| **Rule off** | core and views-full with `RIG_PROJECTION=0` | equal to the base |
| **Verify** | `vchk.py` (`RIG_PROJECTION_VERIFY=1`) over every 10th corpus row | 0 reports |

`zig.py`'s release arm builds with `rig build --release` and a stand-in
Zig that stops before compiling. An older copy compared `rig emit
--release`, a usage error, so it compared two copies of the error and
proved nothing; use only the kept copy.

## The check-cost bar

A change to the checker may cost `rig check` at most 0.15% in
instructions on Trig's checker and on bench/check's workload, measured
on pup with the noise method of [machines.md](machines.md) (P-core 6,
interleaved rounds, an A/A arm, mean with a 95% confidence interval).
`bench/check/guard.py` is the coarse guard (2%); the 0.15% bar is the
fine one. A cost over it needs the owner's acceptance and an entry in
[the slow-rows ledger](../slow-rows.md).
