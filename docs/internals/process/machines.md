# Machines and scheduling

Three machines run Rig's work. Each has a scheduler that every
CPU-heavy job goes through, so jobs from many sessions share the CPUs
fairly and nothing runs unseen.

| Machine | What it is | Scheduler | Use it for |
|---|---|---|---|
| **pop** (the Mac) | the owner's laptop, Apple M-series, arm64 | Ripsaw (`~/.local/bin/ripsaw`) | builds, suites at `-w 4` at most, arm64 timing, loco's gate |
| **pup** | Linux, Intel Core Ultra 9 185H, x86-64 | Ripsaw | x86-64 timing on a P-core, Trig's light gate, Trig's release builds |
| **burst** | GCP Spot VM, 96 CPUs, 192 GB, billed per minute | Ripsaw | correctness at scale: core and `all` suites, views-full, Trig's unit gate and release-check, the projection gates. Never timing |

All three moved from mete to Ripsaw on 2026-12-15; mete is retired.

## pop: Ripsaw

Since 2026-12-15 the Mac runs Ripsaw; mete is not on its `PATH`.

```sh
ripsaw run -l rig:build -t 30m -- zig build
swarm test/rig.rip -w 4 -q
```

- Label each job `rig:JOB` and set its attempt timeout with `-t`.
- Leave `RIG_UNIT_LAUNCHER` unset. The driver submits each build and
  case separately. A cold pool starts on demand. A missing Ripsaw
  executable stops the suite. Start Swarm outside the pool.

- Check `uptime` before a suite; wait while the load is over 12.

## pup and burst: Ripsaw

```sh
ssh burst 'cd DIR && ripsaw run -l rig:JOB -t LIMIT -- CMD'
ssh burst bash -s FULL_SHA [areas] < tools/burst-core      # the core gate
ripsaw run -l rig:instructions --solo --why 'instruction count' --on 6 -t 30m -- perf stat -e instructions:u -- CMD   # pup, P-core 6
```

- Always give `-t`; label jobs `rig:JOB`. Kill only your own jobs.
- For pup timing, use `--solo` with a prebuilt binary on P-core thread 6.
  Verify its sibling 7 is idle. Work outside the pool can still interfere.
  Keep each timing interval short so other projects can run.
- burst is billed per minute: shut it down when idle (the idle guard
  does), and never time on it.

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
  folders keep the name of cpuq, the scheduler before mete).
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
  files break tools there).

## Timing on pup

pup's CPUs: P-cores as hyperthread pairs (0,5) (1,2) (3,4) (6,7) (8,9)
(10,11), up to 5.1 GHz; E-cores 12-19; low-power cores 20-21. Never
compare times across core kinds.

The method (owner, 2026-12-15) for any cost under a few percent:

1. **Build every arm first,** on burst or pup's E-cores, then copy the
   binaries to tmpfs (`/tmp`), so file-cache state does not move RSS.
2. **Count on one P-core thread with its sibling idle.** Pin perf and
   its children with the same request that holds the pool.
   `ripsaw run -l rig:instructions --on 6 --solo --why 'instruction count' -t 30m -- perf stat --no-scale -x, -e cpu_core/instructions/u,task-clock BIN ...`.
   Instructions are the measure; milliseconds only when pup is quiet.
3. **Interleave:** every arm once per round, in a freshly shuffled
   order, 15 rounds or more (60 for projects of about 25 ms).
4. **An A/A arm:** the base twice per round. A difference inside the
   A/A spread is not a difference.
5. **Report the mean with a 95% confidence interval,** paired by round
   against the base (t with n-1 degrees of freedom); fewest-of-N
   should agree with the mean.

Run it as pup's rules (`/zfs/trig-pup/PUP-RULES.md`) say: every timed run is
`ripsaw run -l PROJECT:timing --on 6 --solo --why "WHY" -t LIMIT -- KIT`,
on CPU 6 with its sibling 7 idle, over binaries built beforehand (copied
into a folder of your own in `/tmp`, removed after). Split the rounds
into short solo requests with gaps between them, since every other
project waits while one runs, and before each check the host from
outside the pool (`uptime`, nothing heavy running outside Ripsaw).

The scripts that did this for 0.7.4 are kept:
[records/2026-12/projection/cost/](../../history/records/2026-12/projection/README.md#cost)
(`stat.sh N` runs the rounds, `an.py stat.out` prints the table). For
Trig wall-clock work, Trig's shared harness
`/zfs/trig-pup/trial/time-ab.sh` shuffles and warms up the same way.
Use a single short Ripsaw solo request for the measurement interval.
Record the CPU, sibling activity and any load outside the pool with the results.

On the Mac, instruction counts from `/usr/bin/time -l` include kernel
work that grows with load: take the fewest of several runs. Hot loops
are timed on both machines (arm64 on the Mac, x86-64 on pup);
[tests.md](../tests.md), "Timing", has the layout traps.

## Process hygiene

- Never `pkill`; kill only processes you started, by PID.
- Wait on your own job (its PID, or a background notification), never
  with `pgrep -f`, which matches other sessions' jobs and hangs; bound
  every wait.
- Builds and probes write to `RIG_OUT_DIR` in a scratch folder, so
  parallel jobs do not share a cache.
