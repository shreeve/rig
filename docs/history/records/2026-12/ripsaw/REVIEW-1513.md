# Review: PR #1513, tools/burst-core through Ripsaw (2026-12-15)

Commit 117b1d981, on main 15c5c4f6a (#1512 merged). The PR touches only
tools/burst-core: 20 lines added, 7 changed. I read the diff, old and new
scripts, main's test/rig.rip, tools/no-swap, Ripsaw's RUNNERS.md and
`ripsaw run --help`. Not run on burst, which is mid-cutover.

Local checks:
- `bash -n` passes.
- The revision check refuses 236252c0a (the commit just before #1512) and
  a9800df50, and accepts 15c5c4f6a.
- The SHA regex accepts 40 hex characters in either case. It rejects short
  SHAs and a trailing space.

## Verdict: merge after small fixes

The gate semantics are unchanged and nothing runs unpooled. M1 and L2 are
cheap, and I'd fold them in. M2 (bisecting) can be a follow-up PR.

## 1. Gate semantics: unchanged

- Areas, `-w ${RIG_SUITE_W:-64}`, the death-to-area mapping, the rerun at
  `-w 8`, the stuck list (build.*, matrix.*), the views report, GREEN on 0,
  RED on 1 and the `ran()` "DID NOT RUN" check are byte-identical. Only the
  echo text changed, from "rerunning alone" to "rerunning", which is more
  accurate.
- Refusals return 2. The new revision check runs after the clone, with
  `finished=1`, so the EXIT trap deletes `$D`. The RIPSAW_ACTIVE refusal runs
  before `D` and the trap exist, so there is nothing to clean up.
- Interrupts behave better than they did under mete. A ^C or a killed swarm
  takes its `ripsaw run` clients with it, and per RUNNERS.md a disconnect
  cancels the job. The `.stopped` and one-hour sweep logic is unchanged.
- Caches: RIG_BUILD_STORE and .zig-cache sit inside `$D` and are deleted.
  rig.rip removes its own `$TMPDIR` err files in a `finally`. The global zig
  cache was shared before and still is.

## 2. Pooling: correct

The driver itself submits nothing. Main's rig.rip pools all of the suite's
work:
- builds: `rig:build --memory-max 16G --max-label 1 -t 30m`, wrapped in
  tools/no-swap on Linux;
- cases: `rig:unit -t <case>ms --memory-max 4G`, or 8G for the oracle,
  views and matrix oracle;
- Trig: `rig:oracle-trig --max-label 1 48G`;
- unit: `zig build test` via buildLauncher. It gets two `-t` flags; Go's
  flag package keeps the last, which is the case's own timeout, and that is
  fine.

Swarm runs outside the pool, and the driver refuses to start inside a
Ripsaw task (RIPSAW_ACTIVE=1). `unset RIG_UNIT_LAUNCHER` is right: burst's
~/.zshenv could otherwise supply an empty opt-out.

Failure modes:
- A pool that is not delegated (cgroup fallback, wrong RIPSAW_HOME) makes
  no-swap exit 125 on the very first build. rig.rip then throws, and the
  gate ends with "DID NOT RUN" within about a minute. That is loud and fast.
- Neither tool present: rig.rip throws.
- mete installed but its pool down: rig.rip throws.

## 3. Idle guard: Swarm is not wrapped; one pre-existing gap (M1)

The suite's builds and cases are separate Ripsaw jobs, so the pool's
starts counter and live or waiting jobs keep changing all through the run.
A `rig:build` waiting behind another session's `--max-label 1` counts as a
waiting job. The unpooled stretches are short:
- the clone,
- rig.rip's init and mirror,
- the gap between the first run and the rerun,
- the views report.

## 4. Refusals

- **Invalid SHA:** correct. Nit: uppercase hex passes the check and ends up
  in the folder name. Lowercase it with `SHA=${SHA,,}`.
- **Nested launch:** correct. RIPSAW_ACTIVE does not cross ssh, so this only
  catches a run started on burst from inside a task. Without the refusal,
  rig.rip would run the whole suite inside that one task.
- **Missing client:** correct.
- **Old revisions:** correct as a safety rule, because a pre-#1512 runner
  with no mete on PATH falls back to direct execution in silence. It does
  block every older SHA, though (see M2).

## Findings

### M1. Medium (pre-existing, cheap): the guard can fire during setup

The sweep, the rig clone (full history), the fetch and the trig clone all
run before the first Ripsaw submission. If burst has sat idle for nearly
10 minutes when a gate starts, the guard can power it off mid-clone. Mete
had the same window.

Fix: right after the tool checks, add

```bash
ripsaw run -l rig:gate -t 1m -- true ||
  { echo "burst-core: Ripsaw refused a no-op task; is the pool up?"; return 2; }
```

- This resets the guard's token, which gives the run a fresh 10 minutes
  before the build's own submission.
- It doubles as a pool preflight before the clone, so a pool problem shows
  up immediately.
- Optional: repeat it before the views report.

### M2. Medium: bisecting across #1512 is impossible

Every SHA before 15c5c4f6a is refused, including 883 commits that have
`RIG_UNIT_LAUNCHER` (a9800df50, 2026-11-30, onward). Proposal: an explicit
flag,

```bash
ssh burst bash -s -- --legacy SHA AREA... < tools/burst-core
```

that the driver handles in one of two ways.

**(A) The target's rig.rip mentions RIG_UNIT_LAUNCHER.** Export
`RIG_UNIT_LAUNCHER="ripsaw run -l rig:unit -t 30m --"`. The `-t 30m` is
needed because the old runner sends the zig build through the same launcher
at -j1. This mode:
- requires explicit AREAs and refuses `cli*`, since wide CLI cases
  (`cpus > 1`) run unpooled in the old runner;
- adds "(legacy runner)" to the header line and the verdict;
- has these caveats:
  - queue time counts against each case's timeout, with no 3600 s grace,
    though the `-w 8` rerun absorbs most spurious timeouts;
  - there are no memory caps;
  - builds are not serialized.

**(B) Older targets (no RIG_UNIT_LAUNCHER).** Wrap the narrowed swarm as
one task:

```bash
ripsaw run -l rig:bisect -t 2h -- swarm test/rig.rip AREA... -w 16 -q
```

- It stays pooled, its whole process family is measured, and the guard
  sees it.
- Inside the task, the old rig.rip finds no mete and runs its cases
  directly, inside that one task.
- Mark this verdict "(legacy, one task)".

Both modes stay opt-in. A plain run of an old SHA keeps refusing.

### L1. Low: mete on PATH during the cutover

`/usr/local/bin` is still on PATH. While a mete pool runs there, rig.rip
picks mete, not Ripsaw, even though the comment says "through Ripsaw". Once
that pool is stopped with the binary still in place, every gate throws
after the clone. The PR body already says to use it only after mete leaves
PATH. Two fixes:
- fail fast before the clone with `command -v mete` and a clear message;
- name the chosen pool in the header line.

### L2. Low (pre-existing lines): `rm` with variables lacks `:?`

- The trap's `rm -rf "$D"` should be `rm -rf "${D:?}"`.
- The sweep's `rm -rf "${f%/.stopped}"` should be
  `d=${f%/.stopped}; rm -rf "${d:?}"`.

Neither can be empty today, but the house rule asks for both.

### L3. Low: the revision check is a brittle string match

It greps for `ripsaw run -l rig:unit --` and `--max-label`. A harmless
refactor of rig.rip, such as adding `-t` to the default launcher, would make
every new SHA refuse. The failure is loud, but it would be confusing. Use a
sentinel instead, for example `# burst-core: native-ripsaw-runner 1` in
rig.rip, or grep for the "refusing an unpooled suite" guarantee itself.

### L4. Low: unexplained PATH reorder

`~/.local/bin` now comes before `~/.bun/bin`. If both folders hold `bun`,
`rip` or `swarm`, the version used changes silently. Confirm what burst has
in each, or keep the old order: ripsaw lives only in ~/.local/bin, which was
already on PATH.

### L5. Low: inherited RIPSAW_HOME

Also `unset RIPSAW_HOME`, so a test-pool setting in burst's environment
cannot divert the gate to a private pool. That would fail loudly anyway,
through no-swap.

### L6. Low: no whole-run cap

Each case gets 3600 s of queue grace. With a wedged pool, its jobs keep
"waiting", the guard keeps holding, and burst keeps billing. Optional fix:
`timeout -k 60 3h swarm …`. Without `--foreground`, timeout signals its
whole process group, so the clients die and their jobs cancel.

### Bash notes

- `set -euo pipefail` is absent by design. The script handles each failure
  itself, and `-e` would break `dead=$(ls .swarm/died 2>/dev/null)` when
  nothing died. Keep `set -u` only.
- The unquoted `$dead`, `$areas` and `$t` are intentional word splits over
  names with no spaces.
- The refusal messages go to stderr while the others go to stdout. ssh
  forwards both, so this is cosmetic.

---

# #1514: Codex's follow-up (draft, 95e3331be, on main 42dce1f74)

Read-only review of the full new tools/burst-core. I checked it against
main's test/rig.rip and against swarm.rip: Swarm returns to its script,
and rig.rip's `verdict()` and `leftBehind()` call `process.exit(1)`.

## Verdict: merge after one fix (N1)

N2 is small and worth folding in. The rest are optional.

## Earlier findings

| Finding | Status |
| --- | --- |
| M1: guard during setup | **Settled.** The rig clone, fetch and checkout, and the trig clone, each run as a `rig:setup -t 20m` Ripsaw task. The guard sees each one live, and v4 resets its clock on a fresh launch. I have not reviewed guard v4 itself. One thing to confirm on the first real gate: that the task inherits HOME and the ssh key access that `git@github.com` needs. |
| M2: bisecting | **Settled, differently from my proposal, and acceptable.** `--bisect SHA AREA...` wraps each Swarm run (first run and rerun) in one `rig:bisect --max-label 1 --memory-max 48G -t 2h` task with `-w 8`. It needs specific areas (it refuses none, `-*` and `all`) and ends with "BISECT passed", never GREEN. Inside the task every runner era runs its cases directly: main's sees RIPSAW_ACTIVE, and older ones find no mete. Zig keeps its own -j there, not -j1. Even wide CLI cases stay inside the one task. See N3 for caveats. |
| L1: mete on PATH | **Settled.** The script refuses before the clone. Nit: the message says "obsolete launcher"; name mete. |
| L2: `:?` on rm | **Settled, and stronger than asked.** `rm -rf -- "${D:?}"`. The sweep now uses `-print0`, and its basename must match `rig-core-<10 hex>-<pid>`. |
| L3: brittle check | **Partly settled.** The script accepts a `# burst-core: native-ripsaw-runner 1` marker, but main's rig.rip does not carry it yet. Until it does, the fallback strings decide: "refusing an unpooled suite" plus `--max-label`, which is a better pair than before. Add the marker line to test/rig.rip in a follow-up. |
| L4: PATH order | **Settled.** `~/.bun/bin` is first again. |
| L5: RIPSAW_HOME | **Settled.** It is unset. |
| L6: whole-run cap | **Open,** in the native mode only; bisect has `-t 2h`. Still optional. |

## New findings

### N1. Medium, must fix: a RED after the rerun now skips its report and leaves its folder

Line 151: `((rc == 0)) || { echo "burst-core: rerun failed ($rc)"; …; return 1; }`.

When a job dies twice, rig.rip's `verdict()` exits 1. So the normal RED path
always takes this branch, and it:
- prints "rerun failed (1)" and a tail of rerun.out, instead of the
  "died twice, or not rerun" list, the `stuck` build.* and matrix.* deaths,
  and errors.log;
- skips the views-full report;
- returns with `finished=0`, so the trap only marks the folder `.stopped`.
  The full clone and build store then stay on burst's ZFS until a later
  run sweeps them, at least an hour on. That is every RED, and ZFS has
  filled before.

Fix: treat the rerun like the first run.

```bash
rc=$?
ran rerun.out || return 1
finished=1
if ((rc != 0)) && [[ -z $(ls .swarm/died 2>/dev/null) ]]; then
  echo "burst-core: rerun exited $rc without a failed area"; tail -20 rerun.out; return 1
fi
```

### N2. Low: the folder is kept after an ordinary failure

`finished=0` is set while the setup task and the trig clone run, and
`finished=0` is still in effect when the first run's "suite exited $rc
without a failed area" check returns. So all three failures leave the
folder for the sweep instead of deleting it:
- a typo'd or unknown SHA (the setup task fails);
- a failed trig clone;
- a `leftBehind()` failure.

Once `ripsaw run` or swarm has returned, nothing of this run is still
writing into `$D`: Ripsaw kills what is left in the attempt. So set
`finished=1` right after each such command returns, before testing its
status. The leftBehind path should also `tail -20 suite.out`, so the
stray files are named.

The new first-run rc check itself is a real improvement: before #1514, a
run that left files in the checkout printed GREEN.

### N3. Low: bisect caveats

- The 48G family cap fits most areas. But a Trig oracle alone peaks near
  45 GB on Linux, so an oracle-trig bisect with `-w 8` will likely be
  OOM-killed as a group. That shows as "DID NOT RUN", which is loud. Either
  refuse oracle areas in `--bisect`, or raise the cap to about 96G.
- There is no `no-swap` wrapper, so the bisect task can swap if burst has
  swap.
- Trig is always main. Oracle results at old SHAs therefore compare an old
  Rig against a Trig pinned to a newer one, and are not meaningful.

### Bash and nits

- Quoting, the traps and `set -u` are clean.
- `mkdir -m 700 "$D"` needs `~/cpuq/worktrees` to exist. It does on burst,
  where it is a ZFS mount.
- A setup failure exits 1 while refusals exit 2. That is fine.
- The bisect suite ignores RIG_SUITE_W by design.

## #1514 re-review at b93f2a204

`bash -n` passes. Verdict: **merge as is.** No new findings.

**N1: settled.** One `run_suite` now handles both Swarm runs. It sets
`finished=1` once `ran()` reads a summary, and it returns 1 only when the
exit code is nonzero and nothing died. I read the code paths and ran
`run_suite` against a stubbed Swarm:
- **RED (jobs died):** returns 0 with `finished=1`. The script then
  prints the first-run list and reruns, then prints the views report, the
  "died twice, or not rerun" list and errors.log. It returns 1, and the
  trap deletes `$D`.
- **Nonzero with no failed area** (for example `leftBehind()`): prints the
  exit code and the last 20 lines of output, then returns 1 with
  `finished=1`, so the folder is deleted.
- **Missing summary or jobs left over:** returns 1 with `finished=0`, so
  the folder is marked `.stopped`. That is unchanged and correct.
- **Pass:** returns 0.

**Other findings:**
- **N2: settled.** A failed setup (rig clone, fetch or checkout) or a
  failed Trig clone sets `finished=1` once the client returns, then
  returns 1. The folder is deleted. A signal there still marks it
  `.stopped`.
- **N3: settled as a help warning.** It covers the 48 GiB cap and the
  Trig pin. `RIG_BISECT_T` overrides the 2-hour limit and is quoted.
- **L3: settled.** test/rig.rip gains the line
  `# burst-core: native-ripsaw-runner 1`.
- **L6:** still open in the native mode, and still optional.

**Revisions without the marker are still accepted.** The script refuses a
revision only when the marker is absent *and* the #1512 pair ("refusing an
unpooled suite" plus `--max-label`) is absent too. With the script's own
test:

| Revision | Marker | Result |
| --- | --- | --- |
| rule074 (44711ba2e) | no | accepted |
| 15c5c4f6a (#1512 merge) | no | accepted |
| b93f2a204 | yes | accepted |
| 236252c0a (pre-#1512) | no | refused |

Keep the fallback pair for as long as rule074, or any commit between
#1512 and the marker, still needs gating.
