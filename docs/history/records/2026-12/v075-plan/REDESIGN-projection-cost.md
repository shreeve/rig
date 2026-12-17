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

**The inlining count (0.7.5 item 1, landed later).** A projected read had still counted as one operation, so 11 of Trig's functions changed `inline` status, rule on vs off.
- A first exact fix walked each body that holds a projected read with a second instance of the accounts walker, which counts the read as the place. Its Zig was rule-off's, but it cost about 0.13% more check instructions with the rule on, and 0.04% off: codegen alone, as with the instance compiled out the rule-off cost was main's. A rewritten copy of each such body's LIR (the item 10 patch) cost 0.107% more again: the copy, its bitset, and a second scan.
- What landed copies nothing. Lowering marks each body that holds a projected read (`lir.Func.projected`). Only in those does the one walker read through it, as it goes:
  - an argument of an operation that reads in place (`takesInPlace`: a clone, a comparison, `as`, a template, print and String calls) is walked as its place;
  - a coercion of a projected read is not counted;
  - a `match` subject is walked as its place;
  - a projected method self is walked as the bare self, and a self the method takes by value is copied as the bare self is;
  - a view held inside an optional (lowering's `.viewed` var, `n(o.paths)` to a `(?List[T])?`) holds the place, by pointer, as rule off does;
  - a projected read of a range (`r.name[1..]`) is not stripped: the rule-off body already holds a view op there, which the projected one replaces one for one.
- Every other body pays one flag test; with the rule off the flag is never set. Trig's rule-on Zig is now rule-off's, every function with the same `inline` status (14,267 debug, 14,216 release), but for the 4 temporaries whose drop does nothing (`test/cli/projection_emit.sh` holds it there).
- **The last of row 9b, the call slots (closed by the follow-up PR):** a projected read of a call's result that an in-place operation then reads (`@pragmas()[i].name == name`, with `pragmas(?@) -> []Pragma from @`) was a read view the checker gave a statement slot (`views.checkReadView` → `viewTemp`); lowering held the call there, and emit wrote a slot and a drop that does nothing, where rule off read the call's element in place. In Trig: `ast.get_pragma_from_source_file` (14 vs 13 ops), `ast.get_pragma_argument` (21 vs 20), `compiler.to_diagnostic` (125 vs 124).
  - **Cause:** `viewTempIn` held every temporary base of a read view, a call whose result is itself a view of its arguments included. Such a result holds nothing of its own to drop.
  - **Fix:** `viewTempIn` records no temporary for a call whose result is a read view (`[]T`, `?T`, `?String`) that its callee's `from` ties to its arguments (`viewsArgsOf`). What it views already lives to the statement's end: a place; a temporary argument, which its statement drops at its end (`readLeaf`); or a temporary self of a `?@` method, which `calls.zig` holds when the result may keep a view of it. The slot this removes held only the view value, never an argument, so no lifetime gets shorter. A mutant that also held each temporary argument emitted the same Zig.
  - **The planned fix, ruled out:** an in-place parent giving its projected operand no `viewTemp`. On a probe it removed 1 of the 3 pragma slots: the `.arg(name)` self and the `.args[a].value` clone are reads the in-place set does not cover.
  - **Scope:** a written `?` of such a call (`?f.pragmas()[i].name`) loses its no-op slot too, with the rule on or off; `std`, Trig and loco change only at these sites (the PR lists each).
  - **Guards** (`test/rig/projection.rig.test`): a recursive clobber runs between taking each view and reading it, for a temporary self, a temporary argument, a `?T` from-result and a `?String` from-result. A `!T` from-result and a part of an owned result are unchanged. Correct in debug and `--release`, rule on and off, with `RIG_SANITIZE=1`.
  - **Left, a different case:** `module.try_load_input_file_for_path` (148 vs 146 ops, the same Zig both ways) reads each leaf of `"." if entry == "" else entry` (passed to a `?String` parameter) as `read(leaf)`, one op each, where rule off leaves the leaves bare. No `inline` status changes. It stays in `test/cli/projection_emit.allow`, for 0.8 with the written-`?` count below.
- Frame accounts move with it: a projected body's ops, bytes and reach are now rule-off's (reach of a comparison 40 to 64, a clone 88 to 112, a `match` 48 to 73, a projected `order` self 25 to 49), and reach feeds the frame-reach error, `noinline_reach`, dense-stack depth and task guards. `tools/emit-equal` compares every owner's account in every module (`rig check --facts=frames-all`; `--facts=frames` prints `ops` since) on vs off, exactly, so a count one op apart fails though no function sits at the size limit. The first version of the fix had such a miss (projected String slices, the review of #1538); the Zig alone did not show it.
- What it leaves: a written `?` in a context that reads in place (`?r.name == who`) still counts as a view op, where the implicit one now counts as the place (54 against 56 on a probe). Both emit the same Zig. The cheapest rule that makes them count the same is to lower a written `?` read in place as its bare place, as the projected one is: per-body gating can stay, but it changes `inline` decisions of existing programs by an amount not yet measured (the +12 Trig inlines measured earlier came from the broader "never count a read" variant, not this rule). That is 0.8 material, with its own gates and timing. *(Owner decision; default: accept for 0.7.5 and record here and in slow-rows 9b.)*
