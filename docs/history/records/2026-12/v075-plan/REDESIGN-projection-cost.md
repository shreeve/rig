# The read-view projection's check cost: where it goes, and the redesign left for later

0.7.5 item 10, 2026-12-16. On 2026-12-16 the owner accepted the remaining cost of `rig check` with the rule on
(option 2, [slow-rows row 9](../../../../internals/slow-rows.md)). The PR that landed the cuts and the emitted-code
fix (row 9b) is described in [item 10's notes](#what-landed). This page keeps the measured breakdown and the
assessment of the redesign that was not done, for whoever takes up the 0.15% aspiration again.

## Where the cost goes

Trig's `rig check` runs about 80M more user instructions with the rule on than main 42dce1f74 did, out of 15.60G.
The counts below come from exact per-site user-instruction counters: a probe build reading `perf_event_open`
around each site, on pup P-core 6. Probe binaries that turn sites off agree with them.

| Site (`src/check/`) | Calls | Instructions | Each |
|---|---|---|---|
| `projection.zig` `place`, total | 62,426 | 57.5M | 921 |
| - the filter before `decide` | 62,426 | 23.6M | |
| -- `throughTyped`: the walk to the view a path starts at (`isStart` 1.8M of it) | 33,458 | 10.2M | 305 |
| -- `placeType`: the field's type, looked up again by `memberOf` after | 10,372 | 6.0M | 577 |
| -- `plainless` | 7,802 | 0.9M | 116 |
| -- entry and other tests | | ~6.5M | ~100 |
| - `decide` | 2,971 | 33.9M | 11,415 |
| -- `project`: the 2,341 places made `?x` | 2,341 | 24.7M | 10,558 |
| --- `ExprCheck.synthView`, `views.zig` `makeViewOf` on the new `?x` | | 22.1M | 9,451 |
| ---- the place checked again (synth of the inner node) | | 12.8M | 5,608 |
| ---- `placeOf` 3.4M, `readViewOf`/`recordUse` 1.9M, `checkReadView` 1.5M, other tests 1.3M, entry 1.0M | | 9.1M | |
| -- `selfMode` (a method's self) | 1,144 | 4.7M | 4,101 |
| -- `locate` and `contextOf` (the walk of the statement to the place's slot) | 2,972 | 3.6M | 1,204 |
| `calls.zig` `argBranches` | 71,385 | 7.5M | 105 |
| `madeBase` (64 quiet checks are 2.3M of it) | 4,596 | 4.3M | 925 |
| `distribute` | 56,891 | 2.3M | 41 |
| `slicePlace` | 979 | 0.6M | 650 |
| main since 42dce1f74 with the rule off (no projection code) | | 7.7M | |

Probe binaries, total over 42dce1f74 (the rule on: 0.52%):

| Probe | Total |
|---|---|
| `place` returns at once | 0.149% |
| no `decide` | 0.279% |
| `locate` only | 0.299% |
| every hook off as well | 0.063% |

The cuts that landed are worth 0.03%:
- `synthMember` takes the projection's pretyped object first (`project` 24.7M to 20.8M);
- `argBranches` reads each argument's kind once;
- the Cell test on a path waits until a view is found;
- `distribute` tests its branch first.

The plan's per-type "may hold a view" answer would replace only `placeType` and `plainless`: about 6.9M, 0.044%.

## The redesign

1. **Carry "reached through a read view" with each place.**
   - Where: `projection.zig` `place`, `throughTyped`/`throughFrom`; `views.zig` `synthMember`; `calls.zig` `synthIndex`; a field in `typecheck.zig`'s `Checker`.
   - How: as the checker types a path, each member or index records whether its object is reached through a read view, so the place asks in O(1) and does not walk to the root. This needs state that stays right through quiet checks, rewrites (`checkUnderMark`) and rollbacks.
   - Saves about 8M.
2. **Record a projected place's `?` directly.**
   - Where: `projection.zig` `project`; `views.zig` `makeViewOf`.
   - How: type the inner node once with `memberOf`/`indexInto` and record the view facts the `?x` check records, without re-entering `makeViewOf` through `pretyped`/`typedObject`. Then `locate` can take the slot from the parent being checked.
   - Saves about 10-12M.
3. **Cheaper filters and hooks.**
   - A per-type answer keyed by the full specialized type, for `placeType` + `plainless` (about 5M).
   - `selfMode` looks the method up without substituting types (about 3M).
   - `argBranches` folded into `checkArgs`'s argument loop (about 5M).

**Expected result:** about 0.25% over 42dce1f74, in a range of 0.20-0.35%.

**Floor:** about 0.17%, which even an ideal design pays.

| Unavoidable cost | Instructions |
|---|---|
| main's 7.7M drift since 42dce1f74 | 7.7M |
| a filter on 62K places at ~100 instructions each | ~6M |
| recording 2,341 views at 3-4K each | ~8M |
| the later passes over the new `?x` nodes | ~4M |

## Would it pay for itself beyond speed?

**A simpler architecture? No.**
- Part 2 would remove two fragile pieces: the single-slot `pretyped`/`pretyped_ty` hand-off, which `synthMember` and `synthIndex` must test before anything else, and `locate`'s walk of the whole statement.
- But it adds a second way to record a read view beside `makeViewOf`. Each later change to the checks of a view (`placeOf`, `checkReadView`, `readViewOf`, `recordUse`) would then be made twice.
- Part 1 moves a stateless, recomputed answer into checker state.
- Net: the same number of concepts, spread over more places.

**Better correctness? No.**
- Today a projected place is checked by exactly the code that checks a written `?x`. That is the strongest guarantee that the rule means what writing the `?` means, and `RIG_PROJECTION_VERIFY` tests it.
- A direct recording path can drift from `makeViewOf` and would need its own differential test against the written form.
- Part 1's cached answer can go stale where a statement is rewritten in place, as `project` itself rewrites it.

**Less maintenance? No.**
- Part 1's state must be kept right in every path that types a member or an index (quiet checks, `checkUnderMark`'s re-checks, generic instances).
- Part 2 doubles the view-recording code.
- Today's design keeps the projection in one file, `projection.zig`, with hooks of one line each.

**Items 2-4 substantially easier? No, only slightly.**
- Item 3 (`?if`/`?match`/`?loop`) builds on `spread`/`distribute`, which the redesign does not touch.
- Item 2 (joins) types the meet of its leaves; it asks whether a leaf is an established read view, which `isStart` answers today.
- Item 4 (unwrapping through a view, `??`, `e?`, `catch`) would use part 1's ready answer for "is this optional reached through a read view", but `throughFrom` answers the same question now.
- That is a day's convenience, not an enabler.
- One note for their gates: [DESIGN-propagation.md](DESIGN-propagation.md) gives each of those PRs "the 0.15% check-cost bar". With row 9 accepted, that bar is read against main as it is when each PR is made, not against 42dce1f74.

**Verdict:** the redesign is worth doing for the ~0.2-0.3% of check instructions it would save, and for nothing else.

## What landed

The final measurement is in [slow-rows rows 9 and 9b](../../../../internals/slow-rows.md). Its runs and analysis are in [../projection/cost/item10/](../projection/cost/item10/).

**The checker cuts:**
- `synthMember` takes the pretyped object first;
- `argBranches` reads each argument's kind once;
- the Cell test waits until a view is found;
- `distribute` tests the branch first.

**The emitted-code fix (row 9b):**
- A new parser mark, `projected`, is set on each `(read place)` the projection makes. Emit reads it through `SemContext.isProjected`.
- Emit writes the bare place where it is read in place: a clone (`x.clone()`, the 133 String sites), a comparison, and `hash`.

**Not landed: the inlining count.** A projected read still counts as one operation, so 11 of Trig's functions still change `inline` status, rule on vs off.
- An exact fix walked each body that holds a projected read with a second instance of the accounts walker. That instance counts the read as the place.
- It made Trig's Zig equal to rule-off output, except 4 temporaries whose drop does nothing.
- But it cost about 0.13% more check instructions with the rule on, and 0.04% with it off. In rule-off mode the cost is codegen alone: with the second instance compiled out, rule-off cost returned to main's.
- The way to land it at no cost is to keep one walker and give it a rewritten copy of the LIR, only for bodies that hold a projected read:
  - an in-place argument becomes the place;
  - a coercion of a projected read becomes the read;
  - a choice subject becomes the place;
  - a projected self of a method is not counted, as the bare self is not.
