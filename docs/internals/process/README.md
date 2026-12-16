# How work on Rig is done

These pages are the working process: what a change must pass, where it
runs, how a release is cut, and the rules the owner set. The compiler
itself is described in [INTERNALS.md](../INTERNALS.md), the rules for
code in [AGENTS.md](../../../AGENTS.md), and where things stand in
[HANDOFF.md](../../../HANDOFF.md).

| Page | What it answers |
|---|---|
| [setup.md](setup.md) | A new machine from nothing to a green core suite: toolchain, repositories, environment, what the owner carries over |
| [gates.md](gates.md) | Every check a change or a release passes: command, where it runs, how long, and its pass bar |
| [machines.md](machines.md) | The three machines (pop, the Mac; pup; burst), all on Ripsaw, starting and stopping burst, and timing on pup with its noise method |
| [release.md](release.md) | A release, step by step: notes, gates, merge, tag, GitHub release, Trig's pin, cleanup |
| [rules.md](rules.md) | The rules of work: roles, what only the owner decides, who merges, the speed bars, reviews, worktrees, commits, vocabulary, messages, and the owner's principles |
| [../slow-rows.md](../slow-rows.md) | The ledger of benchmark rows kept slower for a larger win, each to be fixed |

Records of past decisions and measurements are under
[history/records/](../../history/records/INDEX.md). The tools of the
0.7.4 projection gates (corpus, traps, judge, run and Zig comparisons,
cost scripts) are kept with its record,
[2026-12/projection/](../../history/records/2026-12/projection/README.md),
and the approved 0.7.5 plan with its design in
[2026-12/v075-plan/](../../history/records/2026-12/v075-plan/PLAN.md).

## What lives outside this repository

A newcomer needs only this repository and the machines. These stay
outside it, and each is described where it is used:

- **The machines' own setup:** burst's runbook,
  `~/Data/Code/runbooks/host-gcp-burst/` (create, start, stop, idle
  stop), and Ripsaw's guide (`ripsaw help`) on each machine.
- **Trig's checkout and its gates** (`tools/pup-rig`, `tools/light`,
  `tools/gate-rig`, `tools/release-check`, `tools/rig-pin`), in Trig's
  repository.
- **The projection corpus,** 100,247 programs (3.2 MB), attached to the
  v0.7.4 release with its SHA-256; how to retrieve, verify, and
  regenerate it is in the
  [record](../../history/records/2026-12/projection/README.md#the-corpus).
- **Session notes** in `~/Data/Code/Claude/rig/rig/`: the running log
  (`round-031-queue.md`), each round's scratch work, and the probes of
  reviews. Everything decided in them is in this repository; they are
  history, not instructions.
- **Claude's memory** for this project
  (`~/.claude/projects/-Users-shreeve-Data-Code-rig/memory/`): history,
  like the notes. Its lasting rules were moved into these pages on
  2026-12-16; some of the rest is stale (mete, `--auto` merges), and
  where it differs from these pages, these pages win. The rules that
  govern the work are in [rules.md](rules.md).

## Terms

- **owner, lead, builders, Trig, Ripsaw, Nexus:** the roles, in
  [rules.md](rules.md#roles).
- **pop, pup, burst:** the Mac, the x86-64 timing machine, and the
  96-CPU correctness VM ([machines.md](machines.md)).
- **mete, cpuq:** the schedulers before Ripsaw, both retired. mete ran
  until 2026-12-15 (old scripts still read `METE_INDEX` and
  `METE_COUNT`); cpuq came before it (burst's `~/cpuq/` folders and
  `RIG_NO_CPUQ` keep its name).
- **slot:** a block of pup time booked under the retired pup-slot. pup
  is now shared through Ripsaw, timing by `--solo` requests.
- **pack:** one executable the suite builds from many `test` cases;
  each case still runs alone ([tests.md](../tests.md)).
- **the matrix:** `test/matrix.py`'s generated programs, each form in
  each context at each type; part of `all`.
- **light gate:** Trig's (or loco's) quick check that a Rig commit
  builds it and its output is unchanged ([gates.md](gates.md)).
- **the reference checker, the oracle:** `bin/rig-oracle`, a second
  ownership checker written from CORE alone (`test/oracle/`); "silent"
  means the suite's oracle jobs pass: nothing the compiler accepts is
  rejected by it, and its rejections and coverage are unchanged.
- **basecheck:** `tools/basecheck BASE`, whether main has touched the
  branch's files since BASE ([gates.md](gates.md)).
- **the noise method:** interleaved rounds, an A/A arm, a mean with a
  95% confidence interval ([machines.md](machines.md#timing-on-pup)).
- **tsrs, Bun's check:** the TypeScript checkers Trig competes with.
