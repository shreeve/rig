# HANDOFF: where Rig stands

The resume point for anyone, human or agent, taking over Rig. Read this
page, then [AGENTS.md](AGENTS.md) (the code's rules and the map of the
compiler), then [how work is done](docs/internals/process/README.md)
(gates, machines, releases, the owner's rules). [docs/CORE.md](docs/CORE.md)
is the ownership model every rule derives from; read it before touching
the checker or the language. Every change updates this page.

On 2026-12-16 the owner moved the project to another machine and
another AI model, in the middle of 0.7.5. Nothing depends on the
previous agents' private notes: what was decided is in this repository.

## Taking over: the first hour

1. Set up the machine with [setup.md](docs/internals/process/setup.md),
   down to a green core suite. Its section 6 lists what lives outside
   the repository and has to be carried over by hand (ssh keys for
   GitHub, pup and burst; gcloud for burst; `gh`; the `wt` helper).
2. Run [How to verify the state](#how-to-verify-the-state) below. Every
   line should hold.
3. Read the [rules](docs/internals/process/rules.md): the
   [roles](docs/internals/process/rules.md#roles) (taking over, you are
   the lead: the owner directs you directly; you merge on green gates
   and a clean independent review, and you start and stop burst), what
   only the owner decides, the speed bars, independent review of every
   change, and no AI attribution in commits.
4. Start on the **release blocker** (the inlining count). No PRs are
   open ([PRs at the hand-over](#prs-at-the-hand-over)).

## State (2026-12-18)

- **Release:** `v0.7.5` ([notes](docs/releases/v0.7.5.md)), tagged on
  the merge of its release commit (`release: v0.7.5`), on which every
  release gate ran
  ([CAUSES.md](docs/history/records/2026-12/v075-plan/causes/CAUSES.md)
  holds the views residue by cause). `v0.7.4` is 9624b1b38 (its tag was moved
  once, #1518: a clone fetched before 2026-12-16 00:11 needs
  `git fetch --tags --force`); it carries the projection corpus and its
  SHA-256 ([record](docs/history/records/2026-12/projection/README.md#the-corpus)),
  which the projection gates still read. `v0.7.3` is 7a571aa52.
- **0.7.5 holds** ([CHANGELOG](CHANGELOG.md)): the missing marks
  (#1524, breaking, `tools/migrate-marks.sh`), the projection's cost and
  its effect on inlining removed (#1526, #1546), constants in payloads
  (#1531), fewer false rejections of views (#1537), and the
  stabilization pass: views.py's reviewed reasons (#1551), the scheduler
  tests' timeouts (#1548, cold compiles, not the scheduler), stale
  checker state (#1547), the reference checker's gaps (#1549, #1550,
  #1552), the actor panic tests' late-task abort (#1557, a test fix), and
  a gate that no longer reads a crash or a hang passing on rerun as green
  (#1556, `FLAKY-CRASH`/`FLAKY-HANG`, exit 3).
- **Next: 0.7.6**, then 0.8. 0.7.6 is planned to finish the language
  work kept in 0.7.x (unwrapping through `??`, `e?` and `catch`; joins of
  `if`, `match` and `??` branches; `?if`, `?match` and `?loop`; the
  remaining diagnostics; `_ = w` of a write view), accept the 792
  conservative rejections, close the reference checker's 563 blind spots
  and the other gaps [ORACLE-GAPS-076.md](docs/history/records/2026-12/v075-plan/ORACLE-GAPS-076.md)
  lists, and remove `RIG_PROJECTION=0` last. Also planned: cache the
  parsed debug information on a debug build's first panic, since each
  caught panic's trace scans it again (since 0.7.4, ba8643b40; about
  0.3 s a panic in a 284-case test pack; `--release` compiles the trace
  out), then restore concurrency-isolate.024's time limit
  ([its triage](docs/history/records/2026-12/v075-plan/release-gates/RELEASE-GATES.md)),
  and bring bench/json's program to 0.7's text rules, so its guard runs.
  In 0.8's std work (owner, 2026-12-18): a range search,
  `index_of(pat, from:, to:)`, that skips the rune-boundary check a
  slice pays (about 7 instructions: bench/text's `short` and `line`
  rows, +10.9% and +15.2% since 0.7.0's ae3fc01ab and 64e0756b2).
- **After 0.7.6:** six technical-debt items (owner, 2026-12-18), listed
  in [ROADMAP](docs/ROADMAP.md), "The way to 1.0".
- **The plan to 1.0:** 0.7.x the language, 0.8 the standard library,
  0.9 freeze and tooling, then 1.0. 0.7.6 is the last 0.7.x
  ([PLAN.md](docs/history/records/2026-12/v075-plan/PLAN.md): every
  item, and every owner decision, dated and verbatim).
- **Branches:** `main` only. A change gets a short-lived branch and
  worktree (`wt new NAME origin/main`), deleted when it lands. Old work
  is kept as `archive/*` tags
  ([archive-tags.md](docs/history/records/archive-tags.md)).
- **Trig** (the TypeScript checker written in Rig, Rig's main workload,
  its own repository) is pinned to `v0.7.4` (trig#701). Trig's gate
  (`tools/gate-rig --unit SHA BRANCH`, from Trig's checkout) passed on
  #1524 and #1526. At the 0.7.5 pin, Trig's pr-measure checks that its
  binary's 0.065% (slow-rows row 9b) is gone, which needs the release
  blocker. Trig beats tsrs in all 64 cells on pup and the Mac
  ([trig-speed.md](docs/internals/trig-speed.md)).
- **loco** (`shreeve/loc`, a Rust program ported to Rig, compared byte
  for byte with the Rust original) is green with main
  ([shreeve/loc#18](https://github.com/shreeve/loc/pull/18) migrated
  it; it had not built since Rig #1495). Its gate is in
  [gates.md](docs/internals/process/gates.md).
- **Toolchain:** Zig 0.17.0 (`mise.toml`) and Nexus 2.4 beside the
  checkout. **Machines:** the Mac (pop), pup and burst, all on Ripsaw
  v0.2.0 ([machines.md](docs/internals/process/machines.md)). burst
  powers itself off after 10 idle minutes; the lead starts it
  (setup.md section 5). Leave `RIG_UNIT_LAUNCHER` unset.
- **Nothing runs on a schedule:** no CI, no crons, no nightlies. Gates
  run when a change asks for them ([gates.md](docs/internals/process/gates.md)).

## PRs at the hand-over

None are open. The three the previous lead left open have landed, and
their branches and worktrees are gone:

- **#1526, item 10** (branch `proj-cost`), merged as dd3f6d32a. Two
  rounds of independent review: round 1's two Highs and round 2's one
  Medium (a module-qualified variant test, `lib.Tok.eof == r.name`) are
  fixed, each with a failing test first. On its head 77f6be941, burst
  all was GREEN (15,144 jobs, views-full 18,309 findings, 0 new, 0 gone)
  and Trig's `gate-rig --unit` GREEN (light 129 of 129, unit, none died).
  The reviews: [item10/REVIEW-1526.md](docs/history/records/2026-12/v075-plan/item10/REVIEW-1526.md).
- **#1527** (the agents' private notes moved into the docs) merged on
  2026-12-16 with the owner's OK on its three defaults.
- **#1528,** this hand-over, merged after #1526 (it links #1526's
  records).

## Next, in order: the list written during 0.7.5

What 0.7.5 did not finish of this list moves to 0.7.6.

The goal: enter 0.8 with the language, ownership model, grammar and
diagnostics in excellent condition. Any soundness or correctness issue
found on the way comes first. Cost is measured with the noise method
(CIs, absolute times, an A/A arm). The owner's principles for this
work are in [rules.md](docs/internals/process/rules.md); two from
2026-12-16 matter most here: "the complexity of an expression should
never change the ownership rules governing it", and "be relentless
about performance without becoming prisoners of arbitrary
performance thresholds" (correctness, simplicity, predictable
ownership, and the speed of the programs users run come first).
Each item's scope, done list and bars are in
[ACCEPTANCE.md](docs/history/records/2026-12/v075-plan/ACCEPTANCE.md),
one section per item below.

1. **Release blocker: the inlining count (slow-rows row 9b).** A
   projected read still counts as an operation in `accounts.zig`, so 11
   of Trig's functions change `inline` status with the rule on, and
   Trig's own release run costs 0.12% more instructions. The owner
   accepted the check cost only with no generated-code penalty, so 0.7.5
   does not ship until this is fixed. Design, work in progress (a
   patch), what's left, and the done criteria:
   [INLINE-COUNT-status.md](docs/history/records/2026-12/v075-plan/INLINE-COUNT-status.md).
2. **A correctness bug found on 2026-12-16:** the per-node
   argument-type cache is not cleared inside a closure, so a program
   such as `ap3(|c| id(c.len + 1), |b| String("q"), n)` passes
   `rig check` and then fails to build with an internal error. Giving
   each closure body its own cache fixed every variant the record
   tried; a sibling found while building it, a chain in such a closure
   rewritten from types the first check lacked, is fixed with it. In
   review: #1532 ([CLOSURES-fix.md](docs/history/records/2026-12/v075-plan/CLOSURES-fix.md)).
3. **Nested closures' exponential check time** (SCOUT row 29). Root
   cause: the checker checks a closure quietly to learn its type, rolls
   back, then checks it for real, so the level-k closure is checked 2^k
   times (3^k in a `??` fallback). The owner asked for the estimate and
   the write-up, then approved fix (a) for 0.7.5 on 2026-12-16, if
   Trig's `rig check` is no slower.
   Fix (a), a memo of quiet closure checks plus a clean context at each
   closure body, is about 85 lines and 4-6 hours. Fix (b)
   (pure typing keyed by node and context) is 0.8 or later. The write-up
   and its architectural lesson:
   [CLOSURES-root-cause.md](docs/history/records/2026-12/v075-plan/CLOSURES-root-cause.md),
   [CLOSURES-sites.md](docs/history/records/2026-12/v075-plan/CLOSURES-sites.md).
   In review: #1533 (fix (a), with a hash of the closure's tree in the
   key; [CLOSURES-fix.md](docs/history/records/2026-12/v075-plan/CLOSURES-fix.md)).
4. **Constants in payloads** (`.circle(K)`; SCOUT row 30; done in
   #1531): the owner
   said nested variant patterns go into 0.7.5 if straightforward and
   low-risk. The estimate split the row: nested patterns with fields are
   not (2-4 days; 0.8); constants in payloads are (3-5 hours, 6 sites
   together). The owner approved constants for 0.7.5 on 2026-12-16. [NESTED-VARIANTS.md](docs/history/records/2026-12/v075-plan/NESTED-VARIANTS.md).
5. **Items 2-4, read-view propagation** through `if`, `match`, `loop`,
   `??`, `e?`, and `catch`, as one design. The owner approved its six
   decisions on 2026-12-15: adopt the rule; add `?if`, `?match`,
   `?loop`; every literal is static data; `+` of a made value takes it;
   a generic `T` without `Copy` joins as `?T`; build as three PRs
   (unwrapping, joins, grammar)
   ([DESIGN-propagation.md](docs/history/records/2026-12/v075-plan/DESIGN-propagation.md)).
   Report the marks they remove next to the marks item 1 added (zero in
   real code). Cause C of item 1 (`w = !dp` used as a branch, still
   accepted) would be rejected by the join PR: a new error beyond item 1's
   256; the owner approved rejecting it, with the `?` fix-it, in the
   join PR (2026-12-16). Their cost bar is read against
   main as it is when each PR is made.
6. **Item 6, false rejections,** including the owner-approved one:
   `for x in xs` over a read view binds a concrete copied element in
   place too, so `return ?x` works at `Int` as it already does
   generically ([SWEEP-loop-views.md](docs/history/records/2026-12/v075-plan/SWEEP-loop-views.md));
   SPEC's table row and the reference checker change with it.
7. **Item 7, the reference checker's corrections,** first the final
   review's
   [M1](docs/history/records/2026-12/projection/reviews/REVIEW-final.md#m1-the-oracle-accepts-a-generic-body-that-returns-a-match-binding-viewing-a-local-this-predates-1f0fe9331).
8. **Item 5,** every outstanding diagnostic (plus #1524's L1: a header
   fix over a Map chain quotes the file from line 1, as on 0.7.4): the
   list, with reproductions and what can wait, is
   [DIAGNOSTICS.md](docs/history/records/2026-12/v075-plan/DIAGNOSTICS.md);
   **item 9,** the earlier handoffs' open rows, each disposed with
   evidence in [SCOUT.md](docs/history/records/2026-12/v075-plan/SCOUT.md),
   section C: rows 6, 11, 26, 27, and 29 done; 30's constants done and its
   nested patterns 0.8; row 28 (the emit.zig cleanup) joins 0.7.7's debt
   items, after the fork's plus-lower lands, since both touch emit.
9. **Remove `RIG_PROJECTION=0`,** then rerun
   `tools/drop-redundant-views`: the 47 marks 0.7.4 kept exist only so
   the rule-off build still checks.
10. **Slow row 3, the small-pages memory trade:** measure fix4, fix5
    and a 2 MiB-half variant against main on matched hardware, memory
    and time with CIs together (owner, 2026-12-16). It was not measured:
    pup's 2 MiB pages were fragmented. The rerun plan and the patches:
    [FIX5-report.md](docs/history/records/2026-12/v075-plan/FIX5-report.md).
    The owner decides with the numbers.
11. **Closing 0.7.x:** an independent audit of the whole series, the
    first-try usability exercise again, and every release gate on the
    final source ([release.md](docs/internals/process/release.md)), with
    an account of anything left and why; then the release, and Trig's
    pin. Then 0.8.

After 0.7.x: bounds-check proofs through handles, the slow rows, the
HashMap layout for text keys, the std pass against the best in each
language, `rig lsp` on Nexus's server, and the LLVM backend
([ROADMAP.md](docs/ROADMAP.md), [backlog.md](docs/internals/backlog.md),
[weak-spots.md](docs/internals/weak-spots.md)).

## How to verify the state

Run this from a fresh worktree of `origin/main` (`wt new verify
origin/main`, then `cd` into it), never the main checkout:

```sh
git fetch --tags origin
git ls-remote --heads origin           # main only
git worktree list                      # the main checkout, plus this one
gh pr list                             # none
git describe --tags origin/main        # v0.7.5-N-g... (v0.7.5 on the tag)
git rev-parse 'v0.7.4^{commit}'        # 9624b1b38...; v0.7.5 is the merge of its release commit
ripsaw run -l rig:build -t 30m -- zig build && bin/rig --version   # prints "rig 0.7.5"
swarm test/rig.rip -q                  # the core suite on the Mac, RIG_UNIT_LAUNCHER unset: green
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
| 0.7.5's plan, decisions, and investigations | [v075-plan/](docs/history/records/2026-12/v075-plan/) ([PLAN.md](docs/history/records/2026-12/v075-plan/PLAN.md) first) |
| Slowdowns to fix | [slow-rows.md](docs/internals/slow-rows.md) |
| Every speed and memory tweak | [tweaks.md](docs/internals/tweaks.md) |
| Why things are as they are | [records INDEX](docs/history/records/INDEX.md) |
| Decided, not built | the view vocabulary in compiler identifiers ([decisions](docs/history/records/2026-11/loan-vocabulary/decisions.md)); the hash race's open items ([hash-race/](docs/history/records/2026-10/hash-race/)); chains' deferred forms ([chains/](docs/history/records/2026-10/chains/)) |
