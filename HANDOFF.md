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
3. Read the [rules](docs/internals/process/rules.md): the
   [roles](docs/internals/process/rules.md#roles) (taking over, you are
   the lead: you merge on green gates and a clean review, and you
   start and stop burst), what only the owner decides, the speed bars
   (0.15% in general), independent review of every change, no AI
   attribution in commits.
4. Start on **item 10** of 0.7.5. Nothing else is in flight.

## State (2026-12-16)

- **Release:** `v0.7.4` = main 9624b1b38, the merge of #1518. The
  release PR, #1515, merged as bba976654 on 2026-12-15 and was tagged
  there, but its `build.zig` still said 0.7.3; #1517 (these process
  docs) merged on top, then #1518 set the version to 0.7.4 and the tag
  moved to it (2026-12-16 00:11, owner-approved). So the tag holds
  #1515, #1517 and #1518. A clone fetched before the move keeps the
  old tag until `git fetch --tags --force`. The read-view
  projection: a place reached through an established read view is
  itself a read view ([notes](docs/releases/v0.7.4.md),
  [record](docs/history/records/2026-12/projection/README.md)). On by
  default; `RIG_PROJECTION=0` turns it off for this release only.
  `v0.7.3` is 7a571aa52.
- **Since the tag** (on main, not in a release): #1516 (the test runner
  uses Ripsaw only; mete's fallback is gone), #1519 (release.md
  checks the version before tagging), and #1520 (Linux baseline builds
  bounded at 16 GiB, one at a time; the suite and pup-timing pages
  agree; a custom launcher's `-j1` documented).
- **The plan to 1.0:** 0.7.x the language, 0.8 the standard library,
  0.9 freeze and tooling, then 1.0. 0.7.5 is the last 0.7.x.
- **Branches:** `main` only. A change gets a short-lived branch and
  worktree (`wt new NAME origin/main`), deleted when it lands. Old work
  is kept as `archive/*` tags
  ([archive-tags.md](docs/history/records/archive-tags.md)).
- **Trig** (the TypeScript checker written in Rig, Rig's main workload)
  is pinned to the `v0.7.4` tag, 9624b1b38 (trig#701, merged
  2026-12-16 on the owner's OK), with the 0.065% of slow-rows row 9b in
  Trig's slow-cells ledger; at the 0.7.5 pin Trig's pr-measure checks it
  is back to about 1.000. On pup, ZFS's cache (ARC) can hold the memory
  Trig's release builds wait for, so pup unit runs may wait; that is
  with Ripsaw's author. Trig beats
  tsrs in all 64 cells on pup and the Mac ([record](docs/history/records/2026-11/64-of-64/README.md);
  [trig-speed.md](docs/internals/trig-speed.md)).
- **One slowdown accepted for 0.7.4:** Trig's `rig check` runs 0.515 ±
  0.005% more instructions with the rule on (no change in wall time;
  v0.7.4's compiler, 3ef47bb5a, against main 42dce1f74), against a
  0.15% bar; the owner said "Ship 0.7.4 with it, fix in
  0.7.5" ([slow-rows row 9](docs/internals/slow-rows.md)).
- **Toolchain:** Zig 0.17.0 (`mise.toml`) and Nexus 2.4 beside the
  checkout. **Machines:** the Mac (pop), pup and burst, all on Ripsaw
  since 2026-12-15; mete is retired
  ([machines.md](docs/internals/process/machines.md)). On Linux,
  standalone baseline builds share one `rig:baseline` slot, each with a
  16 GiB limit. Leave `RIG_UNIT_LAUNCHER` unset.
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
   0.515% to at most 0.15% over main 42dce1f74, the base the rule
   merged onto, by a per-type "may hold a view" answer keyed by the
   full specialized type (its permission decided after the lookup) and
   a cheaper `project`. Before items 2-4 build on
   the rule. With it, the emitted-code side (slow-rows row 9b): a
   String clone of a projected place emits `place.clone()` again, and
   projected reads leave the inlining count (Trig's binary 0.065%).
   When `RIG_PROJECTION=0` goes, rerun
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
   review's
   [M1](docs/history/records/2026-12/projection/reviews/REVIEW-final.md#m1-the-oracle-accepts-a-generic-body-that-returns-a-match-binding-viewing-a-local-this-predates-1f0fe9331)
   (REVIEW-final.md, not the earlier reviews' M1s): a generic body
   returning a `match` binding read in place over a view of a local is
   accepted by test/oracle; carry the view's loans into the `return`.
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

## Decided by the owner on 2026-12-16 (the former open decisions)

1. Nested closures' exponential check time and nested variant patterns
   (SCOUT rows 29 and 30): estimate both; the closures' root cause and
   its architectural lesson are written up even if the full fix waits;
   nested variant patterns go into 0.7.5 if straightforward and
   low-risk.
2. Slow row 3, the small-pages memory trade (fix4): fix5 is measured
   against the current base and fix4 on matched hardware and
   workloads, memory and time with their confidence intervals together.
3. The projection corpus: attached to the v0.7.4 release with its
   SHA-256; retrieval, checking, and regeneration are in the
   [record](docs/history/records/2026-12/projection/README.md#the-corpus).

## How to verify the state

Run this from a fresh worktree of `origin/main` (`wt new verify
origin/main`, then `cd` into it), never the main checkout:

```sh
git fetch --tags --force origin        # takes the moved v0.7.4 tag
git ls-remote --heads origin           # main, plus the branches of the open PRs above
git worktree list                      # the main checkout, plus this one
gh pr list                             # the open PRs above
git describe --tags origin/main        # v0.7.4, or past it
git rev-parse 'v0.7.4^{commit}'        # 9624b1b38...
ripsaw run -l rig:build -t 30m -- zig build && bin/rig --version   # prints "rig 0.7.4" until 0.7.5's release commit
swarm test/rig.rip -q -w 4             # the core suite on the Mac, RIG_UNIT_LAUNCHER unset: green
# optional, only while burst is up (the lead starts it: setup.md section 5, machines.md "burst"):
ssh burst bash -s "$(git rev-parse origin/main)" < tools/burst-core   # the core suite on burst, GREEN
```

Then `wt done verify` removes the worktree.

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
