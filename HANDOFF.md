# HANDOFF: where Rig stands

The resume point for anyone, human or agent, taking over Rig. Read this page,
then [AGENTS.md](AGENTS.md) (the code's rules and the map of the compiler), then
[how work is done](docs/internals/process/README.md). [docs/CORE.md](docs/CORE.md)
is the ownership model every rule derives from; read it before touching the
checker or the language. Every change updates this page.

## State

**Rig entered maintenance mode on December 25, 2026 (the owner).** The latest release is
`v0.7.14` ([notes](docs/releases/v0.7.14.md)). `main` has a little more than the tag:
mends of the reference checker, and tests ([CHANGELOG](CHANGELOG.md)). `rig` itself is
the same, so its version stays 0.7.14 and no release is due.

**Still done:**

- **A memory-safety hole** is mended at once, and gets a release and an advisory ([below](#a-safety-release)).
- **What Trig needs.** Trig, the TypeScript checker written in Rig, is Rig's main workload.
  It is pinned to 0.7.14; its own repository's `tools/rig-pin` names the commit.

**Unscheduled:** new language features, standard library development, speed work for its own sake,
and the releases 0.8, 0.9, and 1.0. All designs and proposals are preserved ([below](#where-the-rest-is-kept)).
Only the owner takes one up again.

Nothing runs on a schedule. Gates run when a change asks for them.

## A safety release

[release.md](docs/internals/process/release.md) has every step, and
[rules.md](docs/internals/process/rules.md) what only the owner decides. In short:

1. **Keep it private.** No branch, issue, PR, or message on GitHub until the release.
   `tools/release-gates start ... --private --pin COMMIT` runs the gates on a commit that GitHub doesn't have.
2. **The failing program first,** then the mend, and then its siblings: fix the class. In doubt, refuse.
   No rule accepts more than CORE says.
3. **Search around it** with the generators of [test/search](test/search/README.md).
   A clean run with the sanitizer is evidence of successful execution under the conditions tested.
   It is never proof of memory safety.
4. **An independent review,** by someone who didn't write the mend.
5. **The advisory,** in [docs/advisories/](docs/advisories/): the affected releases, each one tried,
   and a workaround that was checked.
6. **All 13 gates** of `tools/release/gates` green on the release commit itself. The limits on the cost of
   `rig check` are among them ([gates.md](docs/internals/process/gates.md#the-check-cost-bar)).
7. **The owner approves** the release, in their own words. Then the merge, the tag, the page, and Trig's pin.

## Known limits

They stand in the release notes: [0.7.14's](docs/releases/v0.7.14.md#known-limits), which lead back to
[0.7.13's](docs/releases/v0.7.13.md#known-limits) and those before. We know of no unsafe program that 0.7.14 accepts, and
we do not claim that there is none. The ones to keep in view:

- **The reference checker, our second one, is blind in places** that the compiler judges alone: a change
  that a `break` follows; generic bodies whose associated type is a write view; and bounds of a call other
  than `Copy` and `Owned` ([ROADMAP](docs/ROADMAP.md#moved-to-later-and-tracked)). It also abstains on some generic
  shapes ([v0.7.6](docs/releases/v0.7.6.md#known-limits)).
- **`rig check` takes more than 0.4.0's:** 1.71% more instructions on x86-64, and 3.5 to 3.6% more time in three runs on
  dude, measured shortly before 0.7.13. The cause is not found. This stays recorded and open: the owner called it worth recovering, and the work is
  unscheduled ([ROADMAP](docs/ROADMAP.md#moved-to-later-and-tracked); [slow rows](docs/internals/slow-rows.md), rows 11 to 14).
- **Some safe programs are refused,** such as those with a `defer` that changes what a view of a value with a
  name still holds. The notes give the rewrites.
- **A seeded test that uses the network can fail on a busy machine.** Under a seed the virtual clock waits for
  bytes on their way, but not for a new connection or a close.
- **No gate builds the Trig that ships,** with a profile and BOLT.

Smaller work, with its programs, is in the [backlog](docs/internals/backlog.md).

## What waits

`main` is the only branch, here and on GitHub. Work that isn't in it is kept under `refs/keep/` in the owner's
repository, **not on GitHub**, and in a git bundle. `git for-each-ref refs/keep` lists it, and
`git worktree add -b NAME PATH refs/keep/NAME` starts work from it:

| Under `refs/keep/` | What it holds | Why it isn't in `main` | What it would need |
|---|---|---|---|
| `cheaper`; each step alone: `cheaper-trial-1` to `-10` | Ten small speed-ups of the compiler. Together the check takes 0.83% less time on our workload, and 0.57% less on Trig | It is speed work, and no single one is shown to help by itself. A review found the same answers with the ten as without them | Two small corrections that the review asks for, then the gates |
| `trial-rewrites` | Text viewed after `??` or `catch`, given to a generic call, is accepted | It newly refuses some programs, about 1 in 4,000 in parts of the test grid | Each of those explained, the test areas, the count of its cost, a review |
| `writing-tasks-all` | `task.all` takes tasks that write and give no write view | It only accepts more, which is a feature | The owner's yes, then a review and the gates |
| `guard-second` | Another baseline for the check guard, taken on a quiet machine | It tightens the times, but loosens the limit on instructions by 0.7% | Limits set from calibration runs, never looser than today's |
| `ref-9-map-keys` | The reference checker accepts a slice taken out of a Map's value, once the Map changes, as `rig` does | It lets a check accept more: 72 more of 1,734 test programs. `rig` refuses 64 of those; let through by a test build, all 72 ran clean | The owner's yes |
| `swap-views-kept-back` | Generators and tests of swaps of values that hold views | The tests would fix what `rig` accepts, and SPEC says otherwise | An answer to the question on swaps below |

Two tags on GitHub also wait: `archive/debug-trial`, the everyday core with a Debug `rig`, which nobody has timed, and
`archive/fast-gate`, a cached core gate that is not proven. The other `archive/*` tags are closed
work; [archive-tags.md](docs/history/records/archive-tags.md) says what they hold.

**Open questions for the owner.** None is urgent, and until there is an answer all stays as it is:

- SPEC forbids a swap of values that hold views, and `rig` accepts some of them
  ([0.7.14's known limits](docs/releases/v0.7.14.md#known-limits)). Which of the two is to change?
- When is the loss of `rig check` since 0.4.0 to be worked on? The ten speed-ups of `cheaper` would win back a part: take them in?
- New limits for the time of `rig check`, once the calibration runs are done? With them comes a gate that compares with 0.4.0, which none does yet.
- Take in `ref-9-map-keys`?
- The test `oracle.trig` takes 199 to 217 seconds of its 300: split it, or raise the limit?
- One review of how the reference checker treats views held in other values?
- Is the compiler to accept the safe programs that it refuses and CORE allows? The [backlog](docs/internals/backlog.md) has each kind with its program.
- A write view given to a call that `keeps` it, where the holder can hold no write view: CORE's sentence 7 and the compiler
  say that it lasts, and the reference says that it has ended ([backlog](docs/internals/backlog.md)). Which is to change?
- The questions on the language are in the [ROADMAP](docs/ROADMAP.md#open-questions), and those on the ideas beside each in [IDEAS](docs/IDEAS.md).

### Where the rest is kept

| What | Where |
|---|---|
| Designs of features, not built | [ROADMAP](docs/ROADMAP.md) (approved) and [IDEAS](docs/IDEAS.md) (not decided), with [docs/design/](docs/design/) and the [records](docs/history/records/INDEX.md) |
| The design of 0.8's standard library, its order of work, and its open decisions | The owner's notes folder ([setup.md](docs/internals/process/setup.md#6-what-the-owner-carries-over)), not in this repository |
| Speed-ups of the compiler and of what it emits | `cheaper` above, the ROADMAP under [Speed](docs/ROADMAP.md#speed), the [backlog](docs/internals/backlog.md), and [tweaks.md](docs/internals/tweaks.md) for what is built |
| Slowdowns still to be explained | [slow-rows.md](docs/internals/slow-rows.md): rows 11 to 13 (`rig check`) and row 14 (Trig on ts-pattern, 0.26%); the [record of the check guard](docs/history/records/2026-12/check-guard-dude/README.md); [trig-speed.md](docs/internals/trig-speed.md) for Trig |
| What the second checker is to learn, and where the two differ | [ROADMAP](docs/ROADMAP.md#moved-to-later-and-tracked), the lists in [test/oracle/](test/oracle/), the [backlog](docs/internals/backlog.md) |
| The Lean model, and what it leaves out | [formal/](formal/README.md) and [weak-spots.md](docs/internals/weak-spots.md) |
| Generators of test programs, their judges, and the faults that try them | [test/search/](test/search/README.md) and `swap-views-kept-back` above. The random generators `genwide.py` and `genown.py`, and the older ones, are in the owner's notes folder |

## How to verify the state

Run this from a fresh worktree of `origin/main`, never the main checkout:

```sh
git fetch --tags origin
git ls-remote --heads origin           # main alone
git for-each-ref refs/keep             # in the owner's repository: what waits, above
git worktree list                      # the main checkout, plus this one
gh pr list                             # none
git describe --tags origin/main        # v0.7.14-N-g...
git diff --stat v0.7.14 origin/main -- src std build.zig rig.grammar   # nothing: `rig` is what was released
ripsaw run -l rig:build -t 30m -- zig build && bin/rig --version   # prints "rig 0.7.14"
swarm test/rig.rip -q                  # the core suite, RIG_UNIT_LAUNCHER unset: green
```

## Machines and neighbors

- [setup.md](docs/internals/process/setup.md) takes a new machine to a green core suite; its section 6 lists
  what lives outside the repository. [machines.md](docs/internals/process/machines.md) has the Mac (pop), pup, and
  burst, a billed VM that only runs when it is needed.
- **dude** (`dude.local`, an 18-CPU, 64 GiB Mac) is the fourth. Its Ripsaw pool and toolchain are in
  `~/Data/Ripsaw/env.sh`. The gates `guards`, `dude-all`, `order`, and `loco` run there.
- **OpenCode, a second AI reviewer,** reads the owner's checkout and writes to `.git/agents-rig.md`, which is not
  in git: copy it when moving. CORE's text decides a disagreement.

## Where things are

| Need | Page |
|---|---|
| The language | [SPEC.md](SPEC.md), [CORE.md](docs/CORE.md), [SYNTAX.md](docs/SYNTAX.md), [STD.md](docs/STD.md); every doc in [docs/README.md](docs/README.md) |
| What changed | [CHANGELOG.md](CHANGELOG.md), [docs/releases/](docs/releases/), [docs/advisories/](docs/advisories/) |
| The compiler | [INTERNALS.md](docs/internals/INTERNALS.md), [architecture.md](docs/internals/architecture.md), [tests.md](docs/internals/tests.md) |
| Slowdowns, and every speed and memory tweak | [slow-rows.md](docs/internals/slow-rows.md), [tweaks.md](docs/internals/tweaks.md) |
| Why things are as they are | [records INDEX](docs/history/records/INDEX.md); the largest safety fixes: [g25](docs/history/records/2026-12/g25-generic-view-param.md), [loop headers](docs/history/records/2026-12/held-header-loan.md) |
| Decided, not built | the view vocabulary in compiler identifiers ([decisions](docs/history/records/2026-11/loan-vocabulary/decisions.md)); the hash race's open items ([hash-race/](docs/history/records/2026-10/hash-race/)); chains' deferred forms ([chains/](docs/history/records/2026-10/chains/)) |
