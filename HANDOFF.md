# HANDOFF: where Rig stands

The resume point for anyone, human or agent, taking over Rig. Read this
page, then [AGENTS.md](AGENTS.md) (the code's rules and the map of the
compiler), then [how work is done](docs/internals/process/README.md)
(gates, machines, releases, the owner's rules). [docs/CORE.md](docs/CORE.md)
is the ownership model every rule derives from; read it before touching
the checker or the language. Every change updates this page.

## Taking over: the first hour

1. Set up the machine with [setup.md](docs/internals/process/setup.md),
   down to a green core suite. Its section 6 lists what lives outside
   the repository and has to be carried over by hand.
2. Run [How to verify the state](#how-to-verify-the-state) below. Every
   line should hold.
3. Read the [rules](docs/internals/process/rules.md): what only the
   owner decides, the speed bar (0.15%), independent review of every
   change, no AI attribution in commits.
4. Start on **item 10** of 0.7.5 (below). Nothing else is in flight.

## State (2026-12-16)

- **Release:** `v0.7.4` = main 9624b1b38 (PR #1515, 2026-12-15; tag
  moved the same night to #1518, which set `build.zig`'s version to
  0.7.4; the first tag, bba976654, still said 0.7.3). The read-view
  projection: a place reached through an established read view is
  itself a read view ([notes](docs/releases/v0.7.4.md),
  [record](docs/history/records/2026-12/projection/README.md)). On by
  default; `RIG_PROJECTION=0` turns it off for this release only.
  `v0.7.3` is 7a571aa52.
- **Since the tag** (on main, not in a release): #1516 (the test runner
  uses Ripsaw only; mete's fallback is gone), #1517 and #1519 (these
  process docs; release.md checks the version before tagging).
- **The plan to 1.0:** 0.7.x the language, 0.8 the standard library,
  0.9 freeze and tooling, then 1.0. 0.7.5 is the last 0.7.x.
- **Branches:** `main` only. A change gets a short-lived branch and
  worktree (`wt new NAME origin/main`), deleted when it lands. Old work
  is kept as `archive/*` tags
  ([archive-tags.md](docs/history/records/archive-tags.md)).
- **Trig** (the TypeScript checker written in Rig, Rig's main workload)
  is pinned to Rig main 236252c0a (trig#697). Its move to `v0.7.4` is
  trig#701, in Trig's own session; its timing goes to the owner before
  it merges. Trig beats tsrs in all 64 cells on pup and the Mac
  ([record](docs/history/records/2026-11/64-of-64/README.md);
  [trig-speed.md](docs/internals/trig-speed.md)).
- **One slowdown accepted for 0.7.4:** Trig's `rig check` runs 0.515 ±
  0.005% more instructions with the rule on (no change in wall time),
  against a 0.15% bar; the owner said "Ship 0.7.4 with it, fix in
  0.7.5" ([slow-rows row 9](docs/internals/slow-rows.md)).
- **Toolchain:** Zig 0.17.0 (`mise.toml`) and Nexus 2.4 beside the
  checkout. **Machines:** the Mac (pop), pup and burst, all on Ripsaw
  since 2026-12-15; mete is retired
  ([machines.md](docs/internals/process/machines.md)).
- **Nothing runs on a schedule:** no CI, no crons, no nightlies. Gates
  run when a change asks for them ([gates.md](docs/internals/process/gates.md)).

## Next, in order: 0.7.5, the language cleanup

The owner approved the plan on 2026-12-15
([PLAN.md](docs/history/records/2026-12/v075-plan/PLAN.md); its items
carry the details and the dated additions). The goal: enter 0.8 with
the language, ownership model, grammar, and diagnostics in excellent
condition. Any soundness issue found on the way comes first. Cost is
measured with the noise method (CIs, absolute times, an A/A arm), and
the bar is never relaxed without the owner.

1. **Item 10, the projection's cost, first:** Trig's `rig check` from
   0.515% to at most 0.15% over 0.7.3, by a per-type "may hold a view"
   answer keyed by the full specialized type (its permission decided
   after the lookup) and a cheaper `project`. Before items 2-4 build on
   the rule. When `RIG_PROJECTION=0` goes, rerun
   `tools/drop-redundant-views`: the 47 marks 0.7.4 kept are there only
   so the rule-off build still checks.
2. **Item 1, missing marks** (breaking, approved): 388 programs main
   accepts without the `?` they need; 256 still need the fix under 0.7.4.
   Migration takes the `?` each error offers
   ([MISSING-MARKS.md](docs/history/records/2026-12/v075-plan/MISSING-MARKS.md)).
3. **Items 2-4, read-view propagation** through `if`, `match`, `loop`,
   `??`, `e?`, and `catch`, as one design. The owner approved its six
   decisions at their defaults on 2026-12-15: adopt the rule; add
   `?if`, `?match`, `?loop`; every literal is static data; `+` of a made
   value takes it; a generic `T` without `Copy` joins as `?T`; build as
   three PRs (unwrapping, joins, grammar) after item 10
   ([DESIGN-propagation.md](docs/history/records/2026-12/v075-plan/DESIGN-propagation.md)).
4. **Item 6, false rejections,** including one the owner approved on
   2026-12-15: `for x in xs` over a read view binds a concrete copied
   element in place too, so `return ?x` works at `Int` as it already
   does generically (sound for every `T`:
   [SWEEP-loop-views.md](docs/history/records/2026-12/v075-plan/SWEEP-loop-views.md));
   SPEC's table row and the reference checker change with it.
5. **Item 7, the reference checker's corrections,** first the final
   review's M1: a generic body returning a `match` binding read in
   place over a view of a local is accepted by test/oracle; carry the
   view's loans into the `return`.
6. **Item 5,** every outstanding diagnostic; **item 8** is closed (a
   call's `?Int` is a copy by design, sound); **item 9,** the earlier
   handoffs' 7 open rows
   ([SCOUT.md](docs/history/records/2026-12/v075-plan/SCOUT.md)).
7. **Closing 0.7.x:** an independent audit of the whole series, the
   first-try usability exercise again, and every release gate on the
   final source, with an account of anything left and why. Then 0.8.

After 0.7.x: bounds-check proofs through handles, the slow rows, the
HashMap layout for text keys, the std pass against the best in each
language, `rig lsp` on Nexus's server, and the LLVM backend
([ROADMAP.md](docs/ROADMAP.md), [backlog.md](docs/internals/backlog.md),
[weak-spots.md](docs/internals/weak-spots.md)).

## Small follow-ups

- Four low findings from #1516's review, for Ripsaw's author:
  AGENTS.md's "submit directly" reads as "bypass the pool";
  `tools/baseline` lacks the build's memory cap and label limit on
  Linux; a custom queueing launcher gets no queue allowance and builds
  under it get `-j1` (undocumented in tests.md); AGENTS.md lost its
  pointer to pup's timing rules (now in machines.md).
- `/zfs/trig-pup/PUP-RULES.md` on pup still describes the retired
  pup-slot; it is Trig's to update.

## Open decisions for the owner, with defaults

1. Nested closures' exponential check time and nested variant patterns
   (SCOUT rows 29 and 30): 0.7.5 or 0.8. Default: a scope estimate to
   the owner first, then 0.7.5 if small.
2. Slow row 3, the small-pages memory trade (fix4), still unlanded.
   Default: measure fix5 before deciding.
3. The projection corpus (3.2 MB) lives outside the repository. Default:
   attach it to the v0.7.4 GitHub release.

## How to verify the state

```sh
git ls-remote --heads origin           # only main
git worktree list                      # only the main checkout
gh pr list                             # open PRs, if any
git describe --tags origin/main        # v0.7.4, or past it
zig build && bin/rig --version         # builds; prints "rig 0.7.4" until 0.7.5's release commit
RIG_UNIT_LAUNCHER="ripsaw run -l rig:unit -t 5m --" swarm test/rig.rip -q -w 4   # the core suite on the Mac, green
ssh burst bash -s "$(git rev-parse origin/main)" < tools/burst-core           # the core suite on burst, GREEN
```

In Trig's checkout, `tools/rig-pin` names the Rig commit Trig uses.

## Where things are

| Need | Page |
|---|---|
| The language | [SPEC.md](SPEC.md), [CORE.md](docs/CORE.md), [SYNTAX.md](docs/SYNTAX.md), [STD.md](docs/STD.md); every doc in [docs/README.md](docs/README.md) |
| What changed | [CHANGELOG.md](CHANGELOG.md), [docs/releases/](docs/releases/) |
| The compiler | [INTERNALS.md](docs/internals/INTERNALS.md), [architecture.md](docs/internals/architecture.md), [tests.md](docs/internals/tests.md) |
| Setting up a new machine | [setup.md](docs/internals/process/setup.md) |
| Gates, machines, releases, rules | [docs/internals/process/](docs/internals/process/README.md) |
| Slowdowns to fix | [slow-rows.md](docs/internals/slow-rows.md) |
| Every speed and memory tweak | [tweaks.md](docs/internals/tweaks.md) |
| Why things are as they are | [records INDEX](docs/history/records/INDEX.md) |
| Decided, not built | the view vocabulary in compiler identifiers ([decisions](docs/history/records/2026-11/loan-vocabulary/decisions.md)); the hash race's open items ([hash-race/](docs/history/records/2026-10/hash-race/)); chains' deferred forms ([chains/](docs/history/records/2026-10/chains/)) |
