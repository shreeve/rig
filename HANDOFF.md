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
4. Start on **[the first item](#next-in-order-076-the-safety-release)**:
   a memory-safety bug that is open on main.

## State (2026-12-19)

- **Release:** `v0.7.5` ([notes](docs/releases/v0.7.5.md)), with two
  safety advisories published against it (below). `v0.7.4` is
  9624b1b38, `v0.7.3` is 7a571aa52.
- **Two memory-safety advisories** ([docs/advisories/](docs/advisories/)):
  - [a view of a loop over a temporary](docs/advisories/2026-12-19-loop-temporary.md)
    (0.7.2 to 0.7.5): **fixed on main** by #1594 and #1601. The 19
    unsafe programs of a 160-program sweep are permanent tests, which
    the compiler and the reference checker both reject. The root cause and
    lesson: [held-header-loan.md](docs/history/records/2026-12/held-header-loan.md).
  - [a generic function can return a view its signature doesn't name](docs/advisories/2026-12-19-generic-view-source.md)
    ("g25", 0.3.0 to 0.7.5): **open on main.** The fix is draft #1604.
    See the first item below.
- **0.7.6 is the safety release.** The owner, 2026-12-19: no 0.7.5.1;
  the safety fixes ship in the next 0.7.x. Its tag waits on #1604,
  #1596, and the view-route audit (below). The `+` and block-sigil work
  (`?if`, `+match`, …) rides along only if it is gated by then.
  Otherwise it moves to 0.7.7, which holds the seven debt items in
  [ROADMAP.md](docs/ROADMAP.md).
- **Merged since 0.7.5:**
  - #1584, joins (CORE rule 2: `?` or `+` over a branching expression
    equals one on each branch);
  - #1586, the "Branching values" guide;
  - #1594, the loop-temporary safety fix;
  - #1601, `for x in xs` binds in place like `for x in ?xs`;
  - #1600, unit tests reserve 2.5 GiB under Ripsaw;
  - #1606, the JSON guard runs again;
  - #1593, `+` over a join lowers per branch. Its last core, on dude, needs triage: two timing cases failed under overload and passed on rerun (`concurrency-supervise.000`, `concurrency-isolate.024`). Rerun them under normal load. See the PR's comment.
  - the hint sweep and ratchet (#1580, #1588), and the advisories (#1597, #1598, #1602,
    #1603, #1605).
  See [CHANGELOG.md](CHANGELOG.md).
- **Trig** is pinned to a3415225f (trig#711, #1594). trig#712 (pin to
  e63f3ad21, #1601) is a draft: its c1 timing (webpack +1.2%, Compiler
  +1.1%) needs a rerun on a quiet pup P-core, and c2, c4 and c8 are left.
  trig#704 (burst setup through Ripsaw) needs a merge from main.
- **A second AI reviewer, OpenCode,** reads the owner's checkout and
  writes to `.git/agents-rig.md` (not in git; copy it when moving). Its
  findings so far were all real. CORE's own text decides a disagreement.
- **Machines:** dude (above), the old Mac (pop), pup (x86 timing, P-core
  6 only) and burst (a billed VM; the owner decides whether it stays up),
  all on Ripsaw ([machines.md](docs/internals/process/machines.md)).
- **burst's old cpuq worktrees** (66 GB) were deleted on 2026-12-19. Their small logs and results were kept first, in `dude:~/Data/Ripsaw/archive/burst-cpuq/` (49 MB, with the survey). Seven memory-spike commits that no ref held became `archive/m-9*-census` and `archive/unit-9*` tags.
- **Nothing runs on a schedule.** Gates run when a change asks for them.

## Open branches

Every branch is pushed to GitHub. The worktrees are removed. Each branch's state, what's left and
its gates are in a STATE.md in the owner's notes folder (`misc/agents/builder/076/`, git-excluded; copied with the
machine).

| Branch | PR | State |
|---|---|---|
| `g25-held` | #1604 draft | The g25 fix. Changes requested. Work-in-progress head 3697e5cde is unbuilt. The last gated head is d9efbbef7. |
| `item6-own` | #1596 draft | Item 6 PR B: generic flow taint. Changes requested: `taintHeld` gives up silently at depth 16, so it must be conservative. Follows #1604. |
| `plus-optview` | none | `+` of an optional view clones. Approved. Left: the hint ratchet (212 to 214), then core. |
| `plus-whole` | none | The last two `+` emit exceptions. Approved, cost neutral. Left: merge plus-optview, then core. |
| `join-hints-2` | none | Hint fixes v13a, v13b, F2b. Left: merge main, then core. |
| `prop-c` | none | Block sigils: tests, grammar and oracle done; the checker side not started. |
| `bind-first` | #1595 draft | Bind-first hints. Changes requested: a hint must never suggest code that is rejected **or behaves differently**. 0.7.7. |
| `fast-gate` | none | A cached core gate. Not proven yet; adopting it is the owner's call. |

## Next, in order: 0.7.6, the safety release

1. **The g25 closure family, open on main.** The view-route audit's
   last run (2,250 closure programs) found **420 unsafe programs that main
   accepts, and 294 that #1604's last gated head still accepts.** These are
   generic functions where a closure stores a captured view (`!d`, `!@`), or
   is passed on or called through `call(?g)`/`run(?g)`. They print freed
   bytes, and the sanitizer reports the read. The oracle abstains on all of
   them.
   - **First,** check on main whether the advisory's workaround
     (naming the parameter in `from`/`keeps`) rejects all 420. Amend the
     advisory if it doesn't.
   - **Then** #1604 must reject all of them, not only the reviewer's 6.
     Gate it in full, with a fresh soundness review. Its repros and
     resume steps are in the audit's STATE.md.
2. **#1596** after #1604, then the item 6 docs PR, which ticks ACCEPTANCE
   §6 and §7 (archive/item6-scout holds 2 draft commits).
3. **The view-route audit,** which blocks the tag (owner, 2026-12-19). Its
   expected verdicts are written from CORE before anything runs. The full
   run on #1604's final head still has to happen. Also left: 12 generic
   `match`-arm false rejections (a small PR), and Cell/Signal, where
   SPEC 4263 is behind the code (no hole; SPEC fix in 0.7.7).
4. **The `+` work, if gated in time:** plus-optview, then plus-whole
   and join-hints-2. Otherwise 0.7.7, with the block sigils (C).
5. **The release gates and the tag,** then Trig's pin.

The owner's open decisions and their defaults are in his notes
(`misc/agents/rig/OWNER-1219.md`).

## How to verify the state

Run this from a fresh worktree of `origin/main` (`wt new verify
origin/main`, then `cd` into it), never the main checkout:

```sh
git fetch --tags origin
git ls-remote --heads origin           # main, plus the open branches above
git worktree list                      # the main checkout, plus this one
gh pr list                             # the drafts above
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
| What changed | [CHANGELOG.md](CHANGELOG.md), [docs/releases/](docs/releases/), [docs/advisories/](docs/advisories/) |
| The compiler | [INTERNALS.md](docs/internals/INTERNALS.md), [architecture.md](docs/internals/architecture.md), [tests.md](docs/internals/tests.md) |
| Setting up a new machine | [setup.md](docs/internals/process/setup.md) |
| Gates, machines, releases, rules | [docs/internals/process/](docs/internals/process/README.md) |
| 0.7.5's plan, decisions, and investigations | [v075-plan/](docs/history/records/2026-12/v075-plan/) ([PLAN.md](docs/history/records/2026-12/v075-plan/PLAN.md) first) |
| Slowdowns to fix | [slow-rows.md](docs/internals/slow-rows.md) |
| Every speed and memory tweak | [tweaks.md](docs/internals/tweaks.md) |
| Why things are as they are | [records INDEX](docs/history/records/INDEX.md) |
| Decided, not built | the view vocabulary in compiler identifiers ([decisions](docs/history/records/2026-11/loan-vocabulary/decisions.md)); the hash race's open items ([hash-race/](docs/history/records/2026-10/hash-race/)); chains' deferred forms ([chains/](docs/history/records/2026-10/chains/)) |
