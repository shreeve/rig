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
   On 2026-12-19 the project moved to **dude** (`dude.local`, an
   18-CPU, 64 GiB Mac with its own Ripsaw pool and toolchain in
   `~/Data/Ripsaw/env.sh`), where the core suite runs in 8 to 22 minutes.
2. Run [How to verify the state](#how-to-verify-the-state) below.
3. Read the [rules](docs/internals/process/rules.md): the
   [roles](docs/internals/process/rules.md#roles), what only the owner
   decides, independent review of every change, and no AI attribution in
   commits. Two rules from 2026-12-19: **a clean sanitizer run is
   evidence of successful execution under the conditions tested; it is
   never proof of memory safety**, and a soundness bug goes above every
   feature and speed item, with a public advisory naming the affected
   releases and a checked workaround.
4. Start on **[the first item](#next-in-order-077)** of 0.7.7.

## State (with v0.7.6 tagged)

- **Release:** `v0.7.6` ([notes](docs/releases/v0.7.6.md)), the safety
  release, tagged on the merge of its release commit (`release: v0.7.6`),
  on which every release gate ran. `v0.7.5` is the merge of its release
  commit, `v0.7.4` is 9624b1b38, `v0.7.3` is 7a571aa52.
- **Both memory-safety advisories are fixed in 0.7.6**
  ([docs/advisories/](docs/advisories/)):
  - [a view of a loop over a temporary](docs/advisories/2026-12-19-loop-temporary.md)
    (0.7.2 to 0.7.5): #1594 and #1601. The root cause and lesson:
    [held-header-loan.md](docs/history/records/2026-12/held-header-loan.md).
  - [a generic function can return a view its signature doesn't name](docs/advisories/2026-12-19-generic-view-source.md)
    ("g25", 0.3.0 to 0.7.5): #1604, and #1620 for an API method's result
    and associated types; the advisory's later shapes are #1612. The
    fix, its reviews, sweeps, and lessons:
    [g25-generic-view-param.md](docs/history/records/2026-12/g25-generic-view-param.md).
- **0.7.6 holds** ([CHANGELOG](CHANGELOG.md)): the two safety fixes;
  item 6's flow-precise generic taint (#1596) and false rejections
  (#1601, #1611); views of joins and their messages (#1567, #1584,
  #1588, #1618); `+` over a join and over an optional of a view (#1593,
  #1610, #1614); `_ = w` (#1576); CORE 7a and 7b (#1562, #1563); the
  panic-trace memo (#1617); the runner's shared `rig:unit` job (#1615);
  and the reference checker's 0.7.5 blind spots closed (#1560-#1573,
  #1578).
- **0.7.6 is a safety release** (the owner, 2026-12-22: "Tag safety,
  defer rest"). Moved to 0.7.7: the block sigils (`?if`, `?match`,
  `?loop` and `+if`, `+match`, `+loop`, branch `prop-c`), removing
  `RIG_PROJECTION=0` (ACCEPTANCE §9), the §7 loop case below, and the
  other open [ACCEPTANCE](docs/history/records/2026-12/v075-plan/ACCEPTANCE.md)
  boxes, which stay open there.
- **Trig** moves onto the release commit by its pin PR
  ([release.md](docs/internals/process/release.md) section 5); before
  it, Trig was pinned to a3415225f. Its one g25 body
  (`breadth_first_search_parallel_ex`) already names `neighbors` in its
  `keeps`.
- **A second AI reviewer, OpenCode,** reads the owner's checkout and
  writes to `.git/agents-rig.md` (not in git; copy it when moving). Its
  findings so far were all real. CORE's own text decides a disagreement.
- **Machines:** dude (above), the old Mac (pop), pup (x86 timing, P-core
  6 only) and burst (a billed VM; the owner decides whether it stays up),
  all on Ripsaw ([machines.md](docs/internals/process/machines.md)).
- **Nothing runs on a schedule.** Gates run when a change asks for them.

## Open branches

Every branch is pushed to GitHub. The release cleanup
([release.md](docs/internals/process/release.md) section 6) deletes the
merged ones (`release-0.7.6`, `g25-held`, `g25-api`,
`advisory-writeview`). What is left is 0.7.7 work:

| Branch | PR | State |
|---|---|---|
| `sched-load-tests` | #1619 | Scheduler tests reliable under load; three preemption gaps closed (0.7.7 debt item 4). |
| `prop-c` | none | Block sigils: tests, grammar and oracle done; the checker side not started. |
| `bind-first` | #1595 draft | Bind-first hints. Changes requested: a hint must never suggest code that is rejected **or behaves differently**. |
| `fast-gate` | none | A cached core gate. Not proven yet; adopting it is the owner's call. |

## Next, in order: 0.7.7

0.7.7 is technical debt and the last breaking syntax
([ROADMAP.md](docs/ROADMAP.md)):

1. **The open soundness and agreement items first.** The compiler and
   CORE must agree on a generic loop over a `?` view of a value its
   header makes: the compiler accepts it, safely, where CORE and the
   reference checker reject it ([ACCEPTANCE](docs/history/records/2026-12/v075-plan/ACCEPTANCE.md)
   §7, last box; [weak-spots.md](docs/internals/weak-spots.md)). Then the
   reference checker's remaining generic abstentions go
   ([v0.7.6's known limits](docs/releases/v0.7.6.md#known-limits)).
2. **The seven debt items** in ROADMAP, with #1619 for item 4 and the
   `RIG_PROJECTION=0` removal for item 5.
3. **The block sigils** (`prop-c`) and the remaining diagnostics.
4. **Options by name** and the removal of `task.select`'s closure arms,
   the two breaking items, each with its migration script.
5. **The release gates and the 0.7.7 tag,** then Trig's pin. 0.8 is the
   standard library.

The owner's open decisions and their defaults are in his notes
(`misc/agents/rig/`).

## How to verify the state

Run this from a fresh worktree of `origin/main` (`wt new verify
origin/main`, then `cd` into it), never the main checkout:

```sh
git fetch --tags origin
git ls-remote --heads origin           # main, plus the open branches above
git worktree list                      # the main checkout, plus this one
gh pr list                             # the PRs above
git describe --tags origin/main        # v0.7.6-N-g... (v0.7.6 on the tag)
git rev-parse 'v0.7.4^{commit}'        # 9624b1b38...; v0.7.5 and v0.7.6 are merges of their release commits
ripsaw run -l rig:build -t 30m -- zig build && bin/rig --version   # prints "rig 0.7.6"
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
| What changed | [CHANGELOG.md](CHANGELOG.md), [docs/releases/](docs/releases/), [docs/advisories/](docs/advisories/) |
| The compiler | [INTERNALS.md](docs/internals/INTERNALS.md), [architecture.md](docs/internals/architecture.md), [tests.md](docs/internals/tests.md) |
| Setting up a new machine | [setup.md](docs/internals/process/setup.md) |
| Gates, machines, releases, rules | [docs/internals/process/](docs/internals/process/README.md) |
| 0.7.6's generic fix | [g25-generic-view-param.md](docs/history/records/2026-12/g25-generic-view-param.md) |
| 0.7.5's plan, decisions, and investigations | [v075-plan/](docs/history/records/2026-12/v075-plan/) ([PLAN.md](docs/history/records/2026-12/v075-plan/PLAN.md) first) |
| Slowdowns to fix | [slow-rows.md](docs/internals/slow-rows.md) |
| Every speed and memory tweak | [tweaks.md](docs/internals/tweaks.md) |
| Why things are as they are | [records INDEX](docs/history/records/INDEX.md) |
| Decided, not built | the view vocabulary in compiler identifiers ([decisions](docs/history/records/2026-11/loan-vocabulary/decisions.md)); the hash race's open items ([hash-race/](docs/history/records/2026-10/hash-race/)); chains' deferred forms ([chains/](docs/history/records/2026-10/chains/)) |
