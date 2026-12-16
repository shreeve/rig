# HANDOFF: where Rig stands

The resume point for anyone, human or agent, taking over Rig. Read this
page, then [AGENTS.md](AGENTS.md) (the code's rules and the map of the
compiler), then [how work is done](docs/internals/process/README.md)
(gates, machines, releases, the owner's rules). [docs/CORE.md](docs/CORE.md)
is the ownership model every rule derives from; read it before touching
the checker or the language. Every change updates this page.

## State

- **Release:** `v0.7.4` <!-- TODO(post-tag): commit, date, PR number -->,
  the read-view projection: a place reached through an established read
  view is itself a read view ([notes](docs/releases/v0.7.4.md),
  [record](docs/history/records/2026-12/projection/README.md)). It is on
  by default; `RIG_PROJECTION=0` turns it off. `v0.7.3` is 7a571aa52.
  The plan to 1.0: 0.7.x the language, 0.8 the standard library, 0.9
  freeze and tooling, then 1.0.
- **Branches:** `main` only, and no worktrees
  <!-- TODO(post-tag): confirm rule074, projection, docs074, dropviews and every worktree are gone -->.
  Old work is kept as `archive/*` tags
  ([archive-tags.md](docs/history/records/archive-tags.md)).
- **Trig** (the TypeScript checker written in Rig, Rig's main workload)
  is pinned to <!-- TODO(post-tag): Trig's pin to v0.7.4, its PR -->.
  It beats tsrs in all 64 cells on pup and the Mac
  ([record](docs/history/records/2026-11/64-of-64/README.md);
  [trig-speed.md](docs/internals/trig-speed.md) says what is known).
- **One slowdown accepted for 0.7.4:** Trig's `rig check` costs 0.53%
  more instructions with the rule on, against a 0.15% bar; the owner
  said "Ship 0.7.4 with it, fix in 0.7.5" ([slow-rows row 9](docs/internals/slow-rows.md)).
- **Toolchain:** Zig 0.17.0 (`mise.toml`) and Nexus 2.4 beside the
  checkout. Machines: the Mac (pop) on Ripsaw; pup and burst on mete
  ([machines.md](docs/internals/process/machines.md))
  <!-- TODO(post-tag): pup and burst after their move to Ripsaw -->.
- **Nothing runs on a schedule:** no CI, no crons, no nightlies. Gates
  run when a change asks for them ([gates.md](docs/internals/process/gates.md)).

## Next, in order: 0.7.5, the language cleanup

The owner approved the plan on 2026-12-15
([PLAN.md](docs/history/records/2026-12/v075-plan/PLAN.md)). The goal:
enter 0.8 with the language, ownership model, grammar, and diagnostics
in excellent condition. Any soundness issue found on the way comes
first.

1. **Item 10, the projection's cost, first:** Trig's `rig check` from
   0.53% to at most 0.15% over 0.7.3, by a per-type "may hold a view"
   answer keyed by the full specialized type (its permission decided
   after the lookup) and a cheaper `project`. Measured with the noise
   method. Before items 2-4 build on the rule.
2. **Item 1, missing marks** (breaking, approved): 388 programs main
   accepts without the `?` they need; 256 still need the fix under 0.7.4.
   Migration takes the `?` each error offers
   ([MISSING-MARKS.md](docs/history/records/2026-12/v075-plan/MISSING-MARKS.md)).
3. **Items 2-4, read-view propagation** through `if`, `match`, `loop`,
   `??`, `e?`, and `catch`, as one design
   ([DESIGN-propagation.md](docs/history/records/2026-12/v075-plan/DESIGN-propagation.md)):
   built only after the owner decides below, as three PRs.
4. **Item 5,** every outstanding diagnostic; **item 6,** every known
   false rejection; **item 7,** the reference checker's corrections;
   **item 8** is closed (a call's `?Int` is a copy by design, sound);
   **item 9,** the earlier handoffs' 7 open rows
   ([SCOUT.md](docs/history/records/2026-12/v075-plan/SCOUT.md)).
5. **Closing 0.7.x:** an independent audit of the whole series, the
   first-try usability exercise again, and every release gate on the
   final source, with an account of anything left and why. Then 0.8.

After 0.7.x: bounds-check proofs through handles, the slow rows, the
HashMap layout for text keys, the std pass against the best in each
language, `rig lsp` on Nexus's server, and the LLVM backend
([ROADMAP.md](docs/ROADMAP.md), [backlog.md](docs/internals/backlog.md),
[weak-spots.md](docs/internals/weak-spots.md)).

## Open decisions for the owner, with defaults

1. Propagation design 1: adopt the rule (a `?` over a value-producing
   expression establishes read intent for each value reaching it).
   Default: yes.
2. Design 2: add `?if`, `?match`, `?loop`. Default: yes.
3. Design 3: every literal is static data, so `?(oi ?? 0)` works.
   Default: yes.
4. Design 4: `+` of a made value takes it, in or out of a join, with no
   clone. Default: yes.
5. Design 5: in a generic body, a `T` without `T: Copy` joins and
   unwraps as `?T`. Default: yes.
6. Design 6: build as three PRs (unwrapping, joins, grammar) after item
   10. Default: yes.
7. Nested closures' exponential check time and nested variant patterns
   (SCOUT rows 29 and 30): 0.7.5 or 0.8. Default: a scope estimate to
   the owner first, then 0.7.5 if small.
8. Slow row 3, the small-pages memory trade (fix4), still unlanded.
   Default: measure fix5 before deciding.
9. The projection corpus (3.2 MB) lives outside the repository. Default:
   attach it to the v0.7.4 GitHub release.

## How to verify the state

```sh
git ls-remote --heads origin           # only main
git worktree list                      # only the main checkout
gh pr list                             # open PRs, if any
git describe --tags origin/main        # v0.7.4, or past it
zig build && bin/rig --version         # builds, and names the version
swarm test/rig.rip -q -w 4             # the core suite, green (on the Mac with Ripsaw's launcher)
```

In Trig's checkout, `tools/rig-pin` names the Rig commit Trig uses.

## Where things are

| Need | Page |
|---|---|
| The language | [SPEC.md](SPEC.md), [CORE.md](docs/CORE.md), [SYNTAX.md](docs/SYNTAX.md), [STD.md](docs/STD.md); every doc in [docs/README.md](docs/README.md) |
| What changed | [CHANGELOG.md](CHANGELOG.md), [docs/releases/](docs/releases/) |
| The compiler | [INTERNALS.md](docs/internals/INTERNALS.md), [architecture.md](docs/internals/architecture.md), [tests.md](docs/internals/tests.md) |
| Gates, machines, releases, rules | [docs/internals/process/](docs/internals/process/README.md) |
| Slowdowns to fix | [slow-rows.md](docs/internals/slow-rows.md) |
| Why things are as they are | [records INDEX](docs/history/records/INDEX.md) |
| Decided, not built | the view vocabulary in compiler identifiers ([decisions](docs/history/records/2026-11/loan-vocabulary/decisions.md)); the hash race's open items ([hash-race/](docs/history/records/2026-10/hash-race/)); chains' deferred forms ([chains/](docs/history/records/2026-10/chains/)) |
