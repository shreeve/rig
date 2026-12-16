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
| [machines.md](machines.md) | The Mac (pop, Ripsaw), pup and burst (mete), starting and stopping burst, and timing on pup with its noise method |
| [release.md](release.md) | A release, step by step: notes, gates, merge, tag, GitHub release, Trig's pin, cleanup |
| [rules.md](rules.md) | The rules of work: what only the owner decides, the speed bar, reviews, worktrees, commits, vocabulary, messages |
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
  stop), and the schedulers' guides, mete's `~/Data/Code/mete/GUIDE.md`
  and Ripsaw's on pop.
- **Trig's checkout and its gates** (`tools/pup-rig`, `tools/light`,
  `tools/gate-rig`, `tools/release-check`, `tools/rig-pin`), in Trig's
  repository.
- **The projection corpus,** 100,247 programs,
  `~/Data/Code/Claude/rig/rig/v1/r073/proj-review/final.jsonl.gz`
  (3.2 MB; its generator is in the record's tools).
- **Session notes** in `~/Data/Code/Claude/rig/rig/`: the running log
  (`round-031-queue.md`), each round's scratch work, and the probes of
  reviews. Everything decided in them is in this repository; they are
  history, not instructions.
- **The owner's standing preferences** in Claude's memory
  (`~/.claude/projects/-Users-shreeve-Data-Code-rig/memory/`). The ones
  that govern the work are restated in [rules.md](rules.md).
