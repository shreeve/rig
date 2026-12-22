# Machines and scheduling

Three machines run Rig's work. Each has a scheduler that every
CPU-heavy job goes through, so jobs from many sessions share the CPUs
fairly and nothing runs unseen.

| Machine | What it is | Scheduler | Use it for |
|---|---|---|---|
| **pop** (the Mac) | the owner's laptop, Apple M-series, arm64 | Ripsaw (`~/.local/bin/ripsaw`) | builds, suites (Ripsaw's live limit protects the Mac; don't override it), arm64 timing, loco's gate |
| **pup** | Linux, Intel Core Ultra 9 185H, x86-64 | Ripsaw | x86-64 timing on a P-core, Trig's light gate, Trig's release builds |
| **burst** | GCP Spot VM, 96 CPUs, 192 GB, billed per minute | Ripsaw | correctness at scale: core and `all` suites, views-full, Trig's unit gate and release-check, the projection gates. Never timing |

All three moved from mete to Ripsaw on 2026-12-15; mete is retired.
Sharing CPUs and disk between projects is Ripsaw's job: bring it a
constraint (Rig keeps wins as small as 0.15%, so a timing's noise must
stay under that) rather than settling rules project to project.

`ripsaw status` shows the pool; `ripsaw cancel ID` only for your own
jobs. Many pieces of one job are `-n N` (the command reads
`RIPSAW_INDEX`, 1-based, and `RIPSAW_COUNT`), never one task that
loops. A timeout prints `ripsaw: timeout` and exits 124; other exit
codes pass through.

## Scheduling by load

The owner (2026-11-10): "Instead of planning time windows, just run
things sequentially, so you are never sitting there idle while there is
work to do." No planned gaps: when a job ends, start the next ready
one, and build the next arms while the current measurement runs. A
machine at load 1 with work waiting is as wrong as one at load 40.

## Before a long job

Before anything that runs more than a few minutes (owner, 2026-11-15:
"When we mess up a 50 minute task, that hurts"):

1. **Timeouts go inside** the scheduler (`ripsaw run -t`), sized from a
   measured time with margin, never wrapped around it, where they
   count the queue's wait.
2. **The remote shell is zsh** on pup and burst: write scripts as bash
   files and pipe them (`ssh HOST bash -s ARGS < script`).
3. **Dry-run the exact command:** echo it, `bash -n`, one tiny case.
4. **Output survives a kill:** append as it goes; nothing lives only in
   a temporary folder.
5. **No collision** with a release, a timing, or another gate.
6. **The wait is bounded.**

Any new harness gets a one-round dry run, and a second reading of its
script against this list.

## pop: Ripsaw

Since 2026-12-15 the Mac runs Ripsaw; mete is not on its `PATH`.

```sh
ripsaw run -l rig:build --max-label 2 -t 30m -- zig build
swarm test/rig.rip -q
```

Under Ripsaw, omit `-w`: Swarm submits 4 cases per CPU and Ripsaw caps the live tasks.
Pass `-w` only with another launcher.

- Label each job `rig:JOB` and set its attempt timeout with `-t`.
- Leave `RIG_UNIT_LAUNCHER` unset. The driver submits each build and
  case separately. A cold pool starts on demand. A missing Ripsaw
  executable stops the suite. Start Swarm outside the pool.
- The suite's cases run in the shared job `rig:unit`, each named for
  its case (`--name std-text.042r`, `--name cli.lsp`), so `ripsaw status`
  and `ripsaw history` name the case and Ripsaw learns one memory need
  for the job. Never put a case in the job's name: each case then
  reserves its full declared memory, which jammed pup on 2026-12-21.
  A pack's build is a `rig:pack`, named the same way.
  Builds, views shards, and the Trig oracle keep their shared jobs
  (`rig:build`, `rig:views`, `rig:oracle-trig`) with no name.
- `zig build` uses every CPU while Ripsaw counts it as one task: give
  `-j6` on dude and pup and `-j8` on burst, and keep at most two builds
  at once on dude (a job limit). A dozen builds at once took dude's
  network down on 2026-12-21.

- Check `uptime` before a suite; wait while the load is over 12. When
  the load is high, group `ps` by project before blaming Rig's jobs.

## pup and burst: Ripsaw

```sh
ssh burst 'cd DIR && ripsaw run -l rig:JOB -t LIMIT -- CMD'
ssh burst bash -s FULL_SHA [areas] < tools/burst-core      # the core gate
ripsaw run -l rig:timing --on 6 --solo --why 'instruction count' -t 15m -- perf stat -e instructions:u -- CMD   # pup, P-core 6
```

- Always give `-t`; label jobs `rig:JOB`. Kill only your own jobs. The
  suite's cases run in the shared job `rig:unit`, named for the case,
  here too (the Mac's note above).
- For [timing on pup](#timing-on-pup), prebuild the binary. Use short
  solo intervals with gaps between them. Check the host outside the pool
  before and after each interval.
- burst is billed per minute: shut it down when idle (the idle guard
  does), and never time on it.
- **pup's own housekeeping:** its Ubuntu timers (apt-daily,
  apt-daily-upgrade, man-db, motd-news, anacron, fwupd-refresh) are
  disabled, since they fired inside timings (owner, 2026-11-16). It
  gets no unattended security updates: offer the owner a manual
  `sudo apt upgrade` now and then, outside any timing. ZFS trim and
  scrub still run from `/etc/cron.d` at 00:24 on a month's first and
  second Sunday; time nothing then.
- **pup runs hot:** under load its package has reached 100 °C and
  throttled (2026-11-23). Record throttle counts and the package
  temperature before and after a long timing, and treat a difference
  of 2% or less in one cell as unproven.
- **A binary built on burst for pup** must target pup's CPU: one built
  for burst's AMD CPU dies on pup with exit 132 (illegal instruction).
  Run each binary once on pup before timing it, and have every timing
  script refuse an arm that dies on a signal (arms that all crash
  "match" with empty output).

## burst

burst is stopped almost all the time and costs money while up.

- **One starter.** Only the lead ([rules.md](rules.md#roles)) starts and stops it,
  with the runbook in `~/Data/Code/runbooks/host-gcp-burst/`:
  `./start` (refreshes the `ssh burst` alias; a new IP every start),
  `./stop` (refuses while jobs run), `./verify`. Others ask the starter
  and say when their last job ends.
- **Idle stop.** burst powers itself off after 10 minutes with no Ripsaw
  job running or waiting and no interactive login. Other activity may
  keep it up. Use `ripsaw run` on each unit of work. Start a driver that
  submits its own tasks outside the pool.
  `journalctl -t burst-idle-stop` says when and why it stopped.
- **Correctness only.** Its numbers are never quiet; time on pup or
  the Mac.
- **ZFS mounts only** for work folders (`~/cpuq/worktrees/...`; the
  folders keep the name of cpuq, the scheduler before mete). The one
  exception is scratch that many tasks write at once: burst-core puts
  the generated ownership tests' (`RIG_VIEWS_DIR`, each shard's
  `TMPDIR`) on the tmpfs `/tmp` (95 GB, lost on poweroff), and their
  shards run under `rig:views`, at most `RIG_VIEWS_MAX` at a time (default 32, about 0.3 GB of tmpfs per
  live shard; `RIG_VIEWS_MAX=16` drops it back if burst's disk IO pressure or
  RAM climbs): 190 shards on ZFS
  once blocked on I/O at load 520, which Ripsaw counts as no CPU.
  Release builds fill the build store: scripts call `store-trim`
  (tools/store-trim) to keep it at 40 GB. A build that fails with no
  error logged: check `zfs list burst` first.
- **Its login shell is zsh.** Pipe scripts as `ssh burst bash -s ARGS
  < script`. Give an ssh that runs a full suite a cap over an hour.
- `tools/burst-core` clones Rig at a commit and Trig's main into a
  folder of its own, runs the suite through Ripsaw, and deletes the
  folder; a stopped run leaves it marked `.stopped`. A red run keeps
  its failure list. `--bisect SHA AREA...` does not search for a
  commit: it runs the named areas at one older commit (one that
  predates the per-case runner) as a single Ripsaw job with eight
  workers, so you can test commits one by one; never use it for a
  release gate.
- Copy files to burst with `COPYFILE_DISABLE=1` (macOS AppleDouble
  files break tools there). Fetch large data on burst itself; uploads
  from the Mac are slow.
- burst-core keeps two caches between gates, in `~/cpuq/caches/rig-gate`
  (`RIG_GATE_CACHE`; empty: none, every build cold): the build store,
  trimmed to 40 GB by `tools/store-trim`, and Zig's own cache, which
  starts afresh once it passes 24 GB (`RIG_GATE_ZIG_CACHE_GB`). Both
  name an entry by its contents and lock it, so two gates may share
  them. They hold builds, never results: every test runs in every gate
  (`zig build test` too, which Zig's cache would otherwise skip once it
  had passed: `has_side_effects` in build.zig). For a doubt about a
  cached build, run the gate with
  `ssh burst RIG_GATE_CACHE= bash -s FULL_SHA < tools/burst-core`.
- Each gate's first pass (`times`, `done`, `died`, `errors.log`) is kept
  in `~/gate-logs/runs/SHA10-PID` (`RIG_GATE_RUNS`), so two gates compare
  job by job. When the gate's cases wait over a minute while under half
  the CPUs are busy, `tools/gate-stall` saves one `ripsaw status --json`
  there (`stall-HHMMSS.json`) and the gate prints `STALL:`, what held
  them, and its path. When only its compiler build waits (four at a time
  on burst), the line is `waiting for the build: label limit`, and the
  file `build-wait-HHMMSS.json`.
- Stopping a local `ssh burst ... < tools/burst-core` does not stop the
  suite on burst: find its processes there
  (`ps -eo pid,ppid,args | grep "bash -s SHA"`) and stop those PIDs.

## Timing on pup

pup's CPUs: P-cores as hyperthread pairs (0,5) (1,2) (3,4) (6,7) (8,9)
(10,11), up to 5.1 GHz; E-cores 12-19; low-power cores 20-21. Never
compare times across core kinds.

The method (owner, 2026-12-15) for any cost under a few percent:

1. **Build every arm first,** on burst or pup's E-cores, then copy the
   binaries to tmpfs (`/tmp`), so file-cache state does not move RSS.
2. **Count on CPU 6 with sibling 7 idle.** Before and after each part,
   check `uptime` and `top` outside the pool for competing work. Record
   those checks with the results. Run perf and the prebuilt program
   together in a single short request.
   `ripsaw run -l rig:timing --on 6 --solo --why 'instruction count' -t 15m -- perf stat --no-scale -x, -e cpu_core/instructions/u,task-clock -- BIN ...`.
   Count instructions. Report milliseconds only when pup is quiet.
3. **Interleave:** every arm once per round, in a freshly shuffled
   order, 15 rounds or more (60 for projects of about 25 ms).
4. **An A/A arm:** the base twice per round. A difference inside the
   A/A spread is not a difference.
5. **Report the mean with a 95% confidence interval,** paired by round
   against the base (t with n-1 degrees of freedom); fewest-of-N
   should agree with the mean.

Follow `/zfs/trig-pup/PUP-RULES.md` on pup. Split the rounds into short
solo requests with gaps between them so other projects get a turn.
The timeout is an upper bound. Use your own directory in `/tmp` for
the prebuilt binaries and remove it after the measurement.

The scripts that did this for 0.7.4 are kept:
[records/2026-12/projection/cost/](../../history/records/2026-12/projection/README.md#cost)
(`stat.sh N` runs the rounds, `an.py stat.out` prints the table). For
Trig wall-clock work, Trig's shared harness
`/zfs/trig-pup/trial/time-ab.sh` shuffles and warms up the same way.
Record the CPU and sibling activity along with the host checks.

On the Mac, instruction counts from `/usr/bin/time -l` include kernel
work that grows with load: take the fewest of several runs. Hot loops
are timed on both machines (arm64 on the Mac, x86-64 on pup);
[tests.md](../tests.md), "Timing", has the layout traps.

Traps that each produced a false finding:

- **A suite leaves a checking compiler.** `swarm test/rig.rip` rebuilds
  `bin/rig` with `-Dself-check=true`, which runs 3-4% more instructions
  in `bench/check/guard.py`. Rebuild plainly (`zig build`) before a
  guard or a timing of `bin/rig`.
- **perf starts the program itself,** pinned, with `--no-scale`, as in
  step 2: with perf on another core and `taskset` after it, the program
  started on an E-core and perf scaled its counts.
- **A ceiling measured as an arm of one binary** (switched by an
  environment variable) changes inlining and layout for every arm. Time
  the real change as its own binary against a plain main build before
  building on the estimate; a win only in counters (faults, stalls,
  misses) is a hypothesis until cycles move.
- **Peak RSS is bimodal on Linux,** by whether the allocator got huge
  pages. Report how many runs fell in each mode and each mode's median,
  and record the free 2 MiB blocks (`/proc/buddyinfo`) with the result.
- **Memory per task** is quoted by footprint, page tables included,
  never by `ru_maxrss` alone. To find what grew a peak, build with
  `RIG_HEAP_PROFILE=1` ([INTERNALS](../INTERNALS.md)); a program that
  ends with `os.exit` skips `finish` and prints no report.
- **The Mac's first program after an idle spell** runs bench/tasks'
  `spawn` row in about 9 ms against 14-21 ms otherwise: use medians
  there, not fewest-of-N, and shuffle which arm runs first.
- **Two builds of identical code** have differed by 5% on 25 ms
  projects from layout alone; the A/A arm is what catches it.

## Process hygiene

- Never `pkill`; kill only processes you started, by PID.
- Wait on your own job (its PID, or a background notification), never
  with `pgrep -f`, which matches other sessions' jobs and hangs; bound
  every wait.
- Builds and probes write to `RIG_OUT_DIR` in a scratch folder, so
  parallel jobs do not share a cache.
- Never order jobs by `pgrep -f` or by waiting on another job's log:
  a pattern matches any command line holding it (the waiter's own
  shell, an ssh wrapper, another session's job). Use a `flock` on a
  named lock, the scheduler, or a done-file the earlier job writes.
  Over ssh, write a pattern with a character class (`[b]ench-tasks`)
  so it cannot match its own command.
- Run a sequence of gates as one script, not a chain of background
  waits; never compute a waited-on path from a worktree that may be
  removed.
- Killing a wrapper's PID does not kill its child, which is re-parented
  and runs on. A test that starts background load gives it its own end
  (`perl -e '$e = time + 20; 1 while time < $e'`), and afterwards check
  for leftovers by exact command string.
- Before saying nothing is running, check your own background tasks
  too; unbounded waits have run for hours unseen.
