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
4. Start on **[the first item](#next-in-order)** below.

## State (with v0.7.14 tagged)

- **Release:** `v0.7.14` ([notes](docs/releases/v0.7.14.md)), tagged on the
  merge of its release commit, on which every release gate ran
  (`tools/release-gates`). `v0.7.13` to `v0.7.5` are the merges of their
  release commits, `v0.7.4` is 9624b1b38, `v0.7.3` is 7a571aa52.
- **0.7.14 holds** ([CHANGELOG](CHANGELOG.md)): one memory-safety hole closed, in every release from 0.4.0
  on: after `t = <t`, a program could read what `t` viewed once it was gone
  ([advisory](docs/advisories/2026-12-25-name-moved-to-itself.md)); tests that hold two lines of the compiler which
  no test held; and three tests of `std.net` and `std.http` that no longer race the system.
- **0.7.13 holds** ([CHANGELOG](CHANGELOG.md)): an error passed on with `!` drops a
  task that can fail, held by a name, only where `errdefer <u` says so; the reference
  checker's differences from the compiler, each with its line, down from 226 to
  136 in the test suite, and two more kinds in no list yet ([backlog](docs/internals/backlog.md)); ready arms of a `task.select` take turns, and the first task to
  end wins a race of tasks; a task that gives a write view has a rule of its own, and
  `task.all` takes one.
- **0.7.12 holds** ([CHANGELOG](CHANGELOG.md)): three memory-safety holes closed: a task that
  writes through a `(!X)?` or an associated type
  ([advisory](docs/advisories/2026-12-25-task-that-writes.md)), an associated type
  that is a write view in a generic body
  ([advisory](docs/advisories/2026-12-25-item-that-is-a-write-view.md)), and
  an `errdefer` counted on ways out that succeed
  ([advisory](docs/advisories/2026-12-25-which-ways-out-fail.md), which also has a
  failure reported as success); a method may bound its type's parameters; a task
  that can fail, held by a name, is settled on every path, though an error passed on with `!`
  still dropped it (until 0.7.13), and so does a value that holds the task (a List, a Map, an
  array, an optional, a field, or an enum's payload), whenever that value drops it: at its
  end, when it is cleared, or when something else is written in the task's place; `<t` throws away a task that writes; the compiler stops where it has no
  answer; `rig check` ends on two kinds of types; and the gates `wrong` and the
  stricter `guards`.
- **0.7.11 holds** ([CHANGELOG](CHANGELOG.md)): six memory-safety holes closed: a
  type parameter that a task that can fail made a `String!`, taken for plain data, in
  every release ([advisory](docs/advisories/2026-12-24-task-that-can-fail-as-t.md)); two
  where a type's method was held against one of two APIs that declare it, in every
  release since 0.3.0, and a Cell of an error set, a
  generic enum, or an enum with a variant `b()`, shared between tasks; two
  bounds written in another order than the API's; and two `$plain` answers that
  changed places
  ([advisory](docs/advisories/2026-12-24-two-apis-and-shared-cells.md)); APIs that
  share a name; answers that do not depend on where a type is declared; a task
  that can fail and a `Cell[T]`'s `compare_swap` asked at each instance.
- **0.7.10 holds** ([CHANGELOG](CHANGELOG.md)): nine memory-safety holes
  closed ([advisory](docs/advisories/2026-12-23-views-of-gone-values.md), in seven
  parts), one of them new in 0.7.5; a call that could mean an API's method or
  the type's own is an error; `List.sum(xs)` reaches every method; a `for`
  names its variable; `for x in names()` walks a List of owners; and a
  `$plain` that cannot be answered is an error.
- **0.7.9 holds** ([CHANGELOG](CHANGELOG.md)) memory-safety fixes only: a
  generic body is checked again at each instance whose types matter to it,
  a call is checked the same however it is written, a closure stores no
  view of what it captures in it, C data needs `raw`, what a generic
  body needs of its type is asked of additions and defaults too, and a method
  has its API's bounds on an associated type
  ([advisory](docs/advisories/2026-12-23-generic-and-called.md)). Most of the
  holes are in every release from 0.3.0 on; five parts are regressions of
  0.7.0, 0.7.1, 0.7.2, 0.7.5, and 0.7.8.
- **0.7.8 holds** ([CHANGELOG](CHANGELOG.md)): four memory-safety holes
  closed, all in every release tested, 0.3.0 through 0.7.7
  (advisories: [temporaries](docs/advisories/2026-12-22-branch-temporary.md),
  [deferred code and moved values](docs/advisories/2026-12-22-deferred-and-moved.md)); `?` and
  `+` before a block (#1632); the reference checker's gaps (#1646); a generic that names a
  `Signal[T]` states `T: Copy` (#1636); `Float(x)` of a BigInt place
  counts right (#1637); error messages (#1638, #1641); the undo of a
  spread `+` (#1639); option groups and spreads in a method written
  outside its type (#1644); scheduler and exit tests that hold under
  load (#1634, #1645); `rule-off` for programs only the new release has
  (#1647); and four compiler builds at once on burst (#1643).
- **0.7.7 holds** ([CHANGELOG](CHANGELOG.md)): `RIG_PROJECTION=0` gone
  (only a self-check build keeps the off mode, for `tools/emit-equal`);
  `task.select`'s closure arms gone; three memory-safety fixes
  ([advisories](docs/advisories/)); the scheduler's tests and three preemption gaps
  (#1619); and a faster test suite and release (`tools/release-gates`,
  `tools/burst-core`'s kept builds).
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
- **Trig** moves onto the release commit by its pin PR
  ([release.md](docs/internals/process/release.md) section 5); before
  it, Trig was pinned to v0.7.12's 63fc75695. Its one g25 body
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

`trial-rewrites` is not on GitHub yet; the other two are kept there as tags, `archive/NAME`. The release cleanup
([release.md](docs/internals/process/release.md) section 6) deletes the
merged ones. What is left:

| Branch | PR | State |
|---|---|---|
| `trial-rewrites` | none | Text viewed after `??` or `catch` beside a String made there. Later than 0.7.12, until every program that it newly refuses is explained (owner, 2026-12-24): [ROADMAP](docs/ROADMAP.md#moved-to-later-and-tracked). |
| `archive/debug-trial` | none | The everyday core with a Debug `rig`; parked until it is timed and the owner decides. |
| `archive/fast-gate` | none | A cached core gate. Not proven yet; adopting it is the owner's call. |

## Next, in order

0.8.0 is next, the standard library only ([ROADMAP.md](docs/ROADMAP.md)); 0.7.13 was the
last of 0.7.x's language work, and 0.7.14 a safety release. A memory-safety hole goes
before every item below, with an advisory.

1. **What moved to later, and is tracked:** [the ROADMAP's list](docs/ROADMAP.md#moved-to-later-and-tracked).
2. **Deferred code:** a `defer` that changes what a view of a value with a
   name still holds is rejected, also where that is safe.
3. **The reference checker's generic abstentions**
   ([v0.7.6's known limits](docs/releases/v0.7.6.md#known-limits)).
4. **The allocator's settings and the dead variables** (ROADMAP debt
   items 3 and 6), which need not hold the tag.
5. **Smaller:** Trig's checker driver as one unit or 32, and a test of the
   Trig that ships (one unit, PGO, and BOLT), which no gate builds.
6. **Check cost:** 0.7.8 checks Trig with 0.32% more instructions, which the
   owner accepted, 0.7.9 with 0.57% more again, 0.7.10 with
   0.39% more and about 0.5% more time, whose cause is open, and 0.7.11 with
   0.087% more (instructions, at 0713b3b72); the counts of 0.7.12 to 0.7.14 are on their release pages; `rig check` is slower than 0.4.0's too, an open regression ([ROADMAP.md](docs/ROADMAP.md#moved-to-later-and-tracked)); find it, and bring the sum back under 0.15% ([slow-rows.md](docs/internals/slow-rows.md), rows 11 to 13).
7. **The release gates and the tag,** then Trig's pin.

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
git describe --tags origin/main        # v0.7.14-N-g... (v0.7.14 on the tag)
git rev-parse 'v0.7.4^{commit}'        # 9624b1b38...; v0.7.5 to v0.7.14 are merges of their release commits
ripsaw run -l rig:build -t 30m -- zig build && bin/rig --version   # prints "rig 0.7.14"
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
