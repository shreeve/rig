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
| A new Zig version | all of the above but the speed bar; and check again that a local's storage lasts until its function ends, on which plain data viewed by an older holder rests (Core §2): the three "a big plain value" cases of `test/rig/ownership-older-holder.rig.test` pass in a release build, and in the LLVM code Zig writes for them (`zig build-exe --verbose-llvm-ir=FILE` on the emitted package) no lifetime marker ends a local before its function does |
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

`swarm test/rig.rip --grep REGEX` runs every area with a case whose
source matches the regex (test files, `examples/`, `torture`, the docs,
the scripts of `test/cli`), and those alone; it does not search `unit`,
`oracle`, `matrix`, `views-full`, or `proofs`. With `--list` it only
prints the areas and their matching cases. An empty regex, one that
starts with `--` or does not compile, or one that matches nothing is an
error. **Before
a completion stop, run every area that tests a changed construct
(`test/rig.rip --grep`, which does not reach unit, oracle, matrix, views-full, or proofs), plus `errors-*`.**

Failures land in `.swarm/died`, reasons in `.swarm/errors.log`, times
in `.swarm/times`.

## The gates

| Gate | Command | Where, how long | Pass bar |
|---|---|---|---|
| **Core suite** | `swarm test/rig.rip -q` (Mac); on burst `ssh burst bash -s FULL_SHA < tools/burst-core` | Mac 2-3 min warm; burst about 2 min | every job passes, `.swarm/died` empty; on burst exit 0, never 3 (a FLAKY-CRASH or FLAKY-HANG: "A crash that passes on rerun") |
| **Doc examples** | `swarm test/rig.rip doc` (all docs) or `doc-NAME` (`doc-SPEC`, `doc-learn-02-ownership`) | in the core; seconds per doc | every block as its fence says ([tests.md](../tests.md), "Doc examples"); `docs/releases/` and `docs/history/` are not tested |
| **views** (sample) | `swarm test/rig.rip views` | in the core, about 30 CPU s | no finding outside `test/views/known.txt`, no listed finding gone |
| **views-full** | `ssh burst bash -s FULL_SHA views-full < tools/burst-core`, then `python3 test/views/views.py --set full --apply REPORT` locally if lines changed | burst, about 3.5 CPU hours (minutes on burst's 96 CPUs) | `0 new, 0 gone` against known.txt; a safety finding (`0`, `1`, `1b`, `run`, `out`) is never listed |
| **all** | `swarm test/rig.rip all -q` on the Mac; `ssh burst bash -s FULL_SHA all < tools/burst-core` (core, the matrix, views-full) | burst, and the Mac | as the core |
| **Trig light gate** | from a Trig checkout: `tools/pup-rig COMMIT`, then `TRIG_RIG_OVERRIDE=1 PUP_RIG=/zfs/trig-pup/rig-<sha>/bin/rig tools/light` | pup, about 1 min | `GREEN`: six cli projects four ways, byte-identical to tsc |
| **Trig unit gate** | from Trig main: `tools/gate-rig --unit FULL_SHA BRANCH` | burst, about 10 min; no `~/cpuq/worktrees/rig-<sha10>` there yet | `gate-rig GREEN`, died none |
| **Trig release-check** | from Trig: `tools/release-check FULL_SHA BRANCH` | burst, about 21 min | `release-check SHA9 GREEN`: 26 projects at 1, 2, 4, 8 checkers, same as tsc |
| **Trig full gate** | Trig's, on the release commit: what Trig's docs/TESTS.md, "A Rig version change", lists (`tools/gate-merge` on the pin PR, and Trig's suites on pup); Trig runs it and signs off | burst and pup, about an hour | GREEN, and Trig's sign-off before a tag, by an independent reviewer who did not write the change ([release.md](release.md#who-reviews)) |
| **loco light gate** | from `~/Data/Code/loc`, pulled: `LIGHT_NO_CPUQ=1 LIGHT_TREES="F/trig F/rig" rig/tools/light RIG=/path/to/bin/rig`, through `ripsaw run`, over frozen exports (below) | Mac, about 2 min (more under load) | `GREEN`: 122 runs equal to the Rust loc's |
| **Order** | `tools/order-diff.py --grid --seeds 3 --split 1/4 --cuts 3 --run 1/60 -j 8` after `swarm test/rig.rip tree` (or a run of the core) | dude, about 7 min, beside `all`, whose cases and compiler it uses; a sample is `cli.order_diff_1` to `_3`, in the core | exit 0: no program's verdict, messages, or output changes with where unrelated declarations stand or how many there are, but those `test/order-known` lists; a program accepted in one order and refused in another is a bug, which a line there never excuses |
| **Wrong programs** | `tools/wrong-programs.py`: every test body, `.rig` file, and `rig` block of the docs broken three ways, and each with an associated type in every place in turn too (a type name misspelled, a function taken away, a line of a body made an unknown name), about 71,000 programs, `rig check` by this commit's self-check build, beside the last release's (`tools/release/run/wrong`, with the two builds rule-off makes); a sample is `cli.wrong_programs`, in the core | burst, about a minute and a half once rule-off has built both | `wrong-programs GREEN`: no crash, internal error, refusal without an error, or check that does not end that the last release does not have on the same program. It lists the programs newly accepted and newly refused, by the error, and the faults both have: an independent reviewer who did not write the change reads the lists before the tag |
| **Proven checks** | `ssh burst bash -s FULL_SHA proofs < tools/burst-core`: every test program and example with a check `src/proofs.zig` proves is built three ways and run, in debug, where each proven check is still made, with `--release`, and with `--release` and every check made; neither the core nor `all` runs it | burst, 3 to 4 min, 9 to 13 when a job is rerun | `GREEN`: the three print, exit, and panic the same, and no proven check fails; a release also asks that at least 270 programs were compared |
| **Bench guards** | `bench/json/guard.py`, `bench/hash/guard.py`, `bench/text/guard.py`, `bench/check/guard.py`, with the branch's `bin/rig` on `PATH` (`tools/fetch-json-data.sh` once for json) | the Mac (the guards count instructions with macOS's `/usr/bin/time -l`), minutes | within 2% of each `guard.txt` on every row; check's in instructions against the committed baseline, and each pass's time within 20% (and 0.25 ms) of it, taken on a quiet machine: load under 5, no other Ripsaw job, other processes over half a CPU together at most one and a half, and each of them named in the log. By hand a loaded machine skips the times and says so; a release waits 15 minutes for a quiet one (`--wait 15`), and is red without, with what was in the way; json's program does not compile under 0.7's text rules yet (0.7.6 fixes it) |

A release runs every gate of this table, and the projection gates, with
one command, `tools/release-gates` ([release.md](release.md)). A gate
added here goes into `tools/release/gates` too
(`test/cli/release_gates.sh` compares them).

On the Mac the core and `all` queue `oracle.trig` (the oracle over
Trig, 8G) only with `TRIG` set; without it the run prints `oracle.trig:
not run here`. A release or merge gate taken from a Mac core alone is
then not complete: burst's `oracle` area must pass too.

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

### Selection

Choosing tests is for a builder's own loop. **A merge and a release need
the full core**, which is what `tools/burst-core` runs unless told
otherwise.

`tools/gate-select` maps the files a commit changed since it left
`origin/main` to the jobs they can affect (`MAP`, with how each row was
derived).

- **Docs alone, with `RIG_GATE_SELECT=1`** (every changed file `*.md`,
  outside `src/` and `std/`): burst-core runs only `doc` (every doc's examples), `oracle.docs`,
  `oracle.lint`, and the scripts of `test/cli` that read the docs, and
  ends with `SELECTED JOBS PASSED, not a merge gate`, never `GREEN`. It
  leaves out every behavior test, the packs, the unit tests, the other
  oracle sets, the views, and every script that reads no doc.
  A script reads the docs when a code line of it, or of a script or tool
  it runs (transitively), names a `.md` file, `docs/`, `README`, `git
  ls-files`, the runner's `doc-reject` mirror, or walks the whole
  checkout (`tools/gate-select readers` lists them; comments and Python
  docstrings do not count). No compiler, std, or runner code reads a
  doc: `src/` embeds no `.md`, and std's `.md` is not a doc here.
- **Every full run watches, in shadow mode.** After the first
  pass, the gate prints what the map would have run (`would run N of M
  jobs`) and each death outside it (`MISSED JOB`), and keeps both in
  `~/gate-logs/select/SHA10-PID.txt` (its job list beside it,
  `.jobs.tsv`). A row moves out of shadow mode only with the owner's
  approval, after many gates with no `MISSED`.

The map: the runner, the build, the grammar, `std/`, and every `src/`
file but those below select everything, as does a path no row knows.
`src/lsp.zig` and `editor.zig`, `pgo.zig`, `bolt.zig`, `macho_seal.zig`,
and `map_trace.zig` are imported only through `main.zig` (traced by
`@import`), so their rows select their own scripts and the unit tests.
The runtime row (`runtime.zig`, `sched.zig`, `alloc.zig`, `tasks.zig`,
`net.zig`) selects the jobs that build or run a program, but the
checker imports `runtime.zig` and `lower.zig` imports `tasks.zig`, so it
is unverified. A test file selects its own area, its family's packs,
`oracle.tests`, and the scripts that read the cases (`$RIG_TESTS`); a
script, its own job; a tool, bench, formal, or editors path, the scripts
that name it.

### A crash that passes on rerun

The owner's rule (2026-12-18): an unexpected crash, sanitizer finding,
or runtime assertion stays visible and unresolved even when a retry
passes, and its first failure, logs, environment, and reproduction
conditions are kept. `concurrency-actor.056` aborted (exit 134, an
actor's `panic: mid` escaping) in four burst gates that printed GREEN,
because the rerun passed.

- **What is kept.** A job that dies writes `.swarm/kept/JOB/`
  (`test/rig.rip`): its line of errors.log, the job, and its last three
  commands whole (`run-K.stdout`, `run-K.stderr`, and `run-K.json`: the
  command, its variables with `RIG_SEED` among them, its exit status or
  the signal that ended it), with `job.json` (host, time, load average,
  HEAD, `bin/rig`'s path and sha256). Before its rerun clears `.swarm`,
  `tools/burst-core` moves each first-pass death with
  `tools/gate-flaky keep` into `$HOME/gate-logs/flaky/SHA10-PID/JOB/`
  of the host it runs on (`JOB~2`, `~3`, ... if that is taken: nothing
  is written over or skipped), adding `gate.txt` (host, `uptime`,
  workers, HEAD, `bin/rig`'s sha256, the gate's `RIG_` variables) and
  `class.txt`, and prints the folder's path and size. The case's
  `seeds:` value is in its `case.json`. The rerun never writes there,
  and nothing deletes or trims it: a person does, after triage. Text
  only, never a copy of a binary. A core file is kept only when it is
  provably the job's: left during the job in a directory of its own
  (its `RIG_OUT_DIR`, or a working directory other than the shared
  checkout) and under 512 MB; it is moved, so no other job gets it, and
  `job.json` says "no core" otherwise.
- **What is a crash.** The exit status decides first: a status of 128
  or more the case does not ask for (134 or 139 where it wants 0), or a
  run a signal ended (`killed by signal`), is a crash; so is a `bomb`
  that aborts with a panic other than the one it names. Then, at any
  status and for every verb, a fault (`Segmentation fault`, `General
  protection exception`, `Illegal instruction`, `Bus error`, `error:
  rig: stack overflow`, a failed C `Assertion`, `the compiler crashed`)
  or a sanitizer finding (`rig: use of freed memory`, `access past the
  end`, `double free`, `memory leak detected`, AddressSanitizer,
  ThreadSanitizer, UBSan's `runtime error:`) in a kept run's output or
  the reason is a crash, unless the case's expected text names it. A
  panic's text alone (`panic: `, Rig's and Zig's: `integer overflow`,
  `index out of bounds`, `reached unreachable code`) is not: a task
  that catches a panic prints its report and goes on, so a caught
  report with exit 0 or 1 is a FLAKY, not a FLAKY-CRASH. A script's
  `FAIL:` line that quotes a panic is not one either; its abort shows
  in the script's status: every `cmd || fail $? "..."` passes cmd's
  status (`test/cli/_lib.sh`), and `fail` exits with it when a signal
  ended cmd (128 + N, SIGPIPE aside), so a script whose program, `rig
  run`, or compiler aborted exits 134. An exit 137 from a
  memory cap is a crash; triage records a cap kill as "capacity".
- **What is a hang.** A first-pass death by its own time limit (`timed
  out after`, a script's exit 124) that is not a crash. One that passes
  on rerun is what a lost wakeup or a scheduler deadlock looks like, so
  it is kept as a crash is and needs triage too. Since #1548 a compile
  does not count against a run's limit: the timeout is the run's own.
  Ripsaw's `queue and run deadline exceeded` is the host's load, not the
  job's: its class is `capacity`, listed as `FLAKY JOB: capacity: ...`.
- **The verdict.** After the rerun, `tools/gate-flaky verdict` lists
  each first-pass death that passed: `FLAKY-CRASH JOB: WHY` for a crash,
  `FLAKY-HANG JOB: WHY` for a hang, `FLAKY JOB: WHY` for any other
  failure (`capacity` among them), with their counts. A FLAKY-CRASH or a FLAKY-HANG makes
  burst-core exit **3, NEEDS TRIAGE**, never GREEN; a
  FLAKY alone lets it pass, listed. burst-core exits 0 for green, 1 for
  a failure (a job died twice, or was not rerun), 2 for a refusal, and 3
  for triage. A revision older than `tools/gate-flaky`, or a
  `gate-flaky` that fails, cannot class the deaths: one that passes on
  rerun gives 3 too.
- **On the Mac** `swarm test/rig.rip` reruns nothing: a died job fails
  the run (exit 1), its record in `.swarm/kept/JOB/` until the next run.
  A case's `seeds: K` is no retry: every seed's run must pass.

`test/cli/gate_flaky.sh` checks the rule with fixture jobs, no gate
needed: a job that aborts (134) once and then passes leaves the verdict
at 3 with FLAKY-CRASH; one that times out once and then passes, at 3
with FLAKY-HANG; a wrong output once gives 0 with a FLAKY line; a
clean run keeps nothing and prints nothing. It also holds the cases of
the review of #1556: a caught panic's report with exit 1, a `bomb` with
another panic, a script with a sanitizer finding past its first line,
a queue deadline, and a job kept twice.

Rules for reading a gate:

- **Classify a death by its exit cause** before calling it noise: 124
  is a timeout, 134 or 139 a signal. Rerun one alone with crash reports
  on. A control run on main that fails the same way means main has the
  bug, not that the machine is flaky. Never pass a PR on a red gate.
- **burst-core reruns** the areas whose jobs died with 8 workers. It
  exits 0 when none died again and none of its first-pass deaths was a
  crash or a hang; a FLAKY line names a plain failure that passed on rerun, kept
  in `~/gate-logs/flaky/` for a look. **Exit 3 (NEEDS TRIAGE) is not
  green:** each FLAKY-CRASH or FLAKY-HANG is an open bug until a person reads its kept
  folder and files or fixes it ("A crash that passes on rerun").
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

Each gate script fails, with one line saying why, rather than compare nothing. `proj-corpus` fails on a corpus under 100,000 rows, on fewer than 50 rows a slice, on a failing `judge.py`, and on a binary that is missing or not executable. `chk.py`, `vchk.py`, `zig.py`, `run.py` and `zsum.py` fail on an empty corpus, results, or id list, and on a missing binary, but a trailing slice of a small corpus (Traps with a big `-n`) is empty and fine. `judge.py` fails when it compares under 99% of the corpus rows (`--share` sets it for a dry run). `test/cli/gate_scripts.sh` checks each.

| Gate | What runs | Pass bar (as at 0.7.4's 70b3ff74a) |
|---|---|---|
| **Corpus** | `chk.py` over the 100,247-row corpus with the base (last release) and the head; `judge.py --proj --corrections corrections.json` | no program the base accepts is rejected; class 0 (crash) and 1 (accepted where it must be rejected) are 0; class counts no worse than the base |
| **Join shapes** | `ripsaw run -l rig:census -n 32 -t 30m --memory-max 1G -- tools/join-shapes --run OUT BASE/bin/rig HEAD/bin/rig`, then `tools/join-shapes --join OUT` (an empty OUT; run alone, one process does both): 1,512 generated joins nested as a `??`/`catch` fallback or a ternary's leaf, in 9 places; for any change to joins, the projection, or `??`/`catch` typing (from 0.7.6 PR B) | no shape the base accepts is rejected (exit 0); every newly accepted shape runs clean under `RIG_SANITIZE=1` |
| **Traps** | the same over `traps.jsonl` (172) and `traps-m1.jsonl` (260) | 0 new rejections; judge unchanged (two known MARK-vs-twin-OWN rows) |
| **run.py** | every accepted row, 105 programs a build (`PACK=105`; each then runs by itself), built debug with `RIG_SANITIZE=1` and `--release`, and run | 0 failed, and every bare form prints what its `?` twin prints (62,210 rows, 0 differ) |
| **zig.py** | each equivalent pair's Zig, debug and the real release package | identical but the 135 twins that hold a call's result in a temporary first (34,235 of 34,370 identical) |
| **Examples and bench** | `rig check` and `rig emit` of every program under `examples/` and `bench/`, base and head | 0 verdict changes; the same Zig, but for the emit guard's own lines (`rig.asked`, its `__rig_asked_*` tables, `__rig_module`), which `ex.py` leaves out where the base's Zig has no guard, and lists by program (approved by the owner, 2026-12-23). A program named in `tools/release/proj/emitted` may differ by exactly the lines there, once the owner has approved the list in their own words; the row is red all the same ([release.md](release.md#other-zig)). The rule on against off: Rule off, below, and `cli.projection_emit` in the core |
| **Rule off** | the corpus verdicts and all of views-full with `RIG_SELF_CHECK_PROJECTION=0`, base and head, both self-check builds (`-Dself-check=true`), a program the base's tree does not generate on head alone, on against off; and head with the projection on against off, `rig check` and `rig emit` of every program under `examples/` and `bench/`; `tools/release/proj/ruleoff.sh` ([release.md](release.md), `rule-off`) | equal to the base; on equal to off; no program of the base gone unless listed; no program, of the corpus or of views-full, rejected with another class of error unless `tools/release/proj/changed` lists it with its new message and a reason; no corpus row that the base refuses with `MARK` and head accepts, unless a line there says so with a reason, after the program was run (approved by the owner, 2026-12-23); one that the base accepts and head refuses, or a safety finding, can't be listed |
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
