# The 563 oracle blind spots and the 792 over-strict rejections, by cause

For the 0.7.5 release (2026-12-18), at the owner's request: the residue of views-full that 0.7.5 keeps, by
underlying cause, with each cause labelled C (conservative rejection: Rig rejects a safe program), V (verification
limitation: the reference checker, test/oracle, cannot see it), and an S rating (could a Rig change in this area
slip through unseen). Rig 2c2b377e5 (`bin/rig` and `bin/rig-oracle` built at f34c2513b, with the same src/, std/
and test/oracle); the 0.7.5 candidate 2e675d4e9 differs from it in test data only. Programs come from
`test/views/views.py --set full` (rows key e9ab492b65d26959); everything ran on pup under Ripsaw.

The inventories, one row per ID (`id`, `cause_key`, `label`), are `oracle-blind-563.tsv` and `rig-strict-792.tsv`
in this folder; the 28 rows of the 820 that #1537 fixed are listed under "fixed-by-1537" below. `probes/` holds
the probe programs and minimal examples this record cites.

## Summary

| Key | List | Count | Label | S rating |
|---|---|---:|---|---|
| `arm-view-unnamed-slice-subject` | 820 | 792 | C | low |
| `fixed-by-1537` | 820 | 28 | (none) | none |
| `oracle-chain-over-view-slice` | 563 | 468 | V | medium |
| `oracle-rest-element-call-or-held` | 563 | 87 | V | medium |
| `oracle-map-value-match-binding` | 563 | 8 | V | low |

There is no REAL HOLE. Every program Rig accepted in this work ran clean in a debug build with `RIG_SANITIZE=1` and
in `--release`, with a clobber before the use: a 16-deep recursion, each frame holding a 32-element local array,
then 64 heap Strings. That covers 5 probes and 14 C1 programs with their match subject named. Every danger-direction
probe near the five causes was rejected by Rig: 63 probes in all, listed under "Safety probes" below.

## Independent review

A fresh reviewer, given only the two S-medium families' shapes, examples and code paths (not this analysis's
verdict), and the one probe Rig accepted, argued each from CORE and the checker's code and probed about 15,700
programs, counting a rejection only when the safe twin (the use moved before the change) was accepted. Result: the
chain family SOUND, the rest family SOUND, and the accepted probe SOUND; no hole. Its limits: two pattern shapes do
not parse in this candidate (`[_, ..r] | [..r]`, a slice pattern inside a variant payload), and the liveness engine
(`src/ownership/live.zig`) is relied on, not proved. Full text: REVIEW-independent.md.

## How members were assigned

- **820:** `rig check` gives all 792 of the remaining rows one message, `a view of X does not outlive the match that
  reads S`, with S always an unnamed slice. The 28 accepted rows are exactly those the
  candidate's views-full found gone (bisected to #1537: rejected at 4115f5edc, accepted at d2041922b).
- **563:** members were assigned by outer header: `fd`, `pd` and `rv` go to the chain cause, `rs` and `lp` to the
  rest cause, `mi` to the Map cause.
- **Checking each cause:** every member was rewritten to remove only the suspected trigger.
  - Blind spots: with the trigger removed, Rig still rejects and the oracle now rejects too. This held for all
    468 + 87 + 8 members, with no exceptions.
  - The 792: Rig accepts the rewritten program, for all 792.

## arm-view-unnamed-slice-subject (792, C, S low)

**Cause.** Rig rejects keeping a binding past its match arm when the match subject is a slice expression nobody
named: `match vw[0..]`, `match ?vw[0..]`, `match xs[0..]` or `match ?xs[0..]`. The binding can be an element whose
view type is `?P`, `?List[String]` or `?Tok`, or a rest (`..r`, a `[]T`).

**Code path.**
- `src/check/patterns.zig:93` sets `arm_local` for a read match that `lower.matchesInPlace` (src/lower.zig:4082)
  does not match in place. An unnamed slice is no place, so `arm_local` is set.
- `patterns.zig:998` then marks each binding of a view or slice type `arm_view`.
- `src/ownership/transfer.zig` (near line 4186) gives that binding a loan on the arm's hidden var, which ends with
  the arm. `notes.reportArmView` (src/ownership/notes.zig:676) reports it.
- A `?String` element is not a read-view type at line 998, so it is not marked. `match ?xs[0..]` keeping a String
  element is accepted.

**Split.**
- By binding: element 544, rest 248.
- By subject: slice of a read view (`sview`) 464, slice of the owner (`slc`) 328.

**Why it is safe.** CORE §4: "A slice `x[a..b]` is the same view, of part of `x`." CORE §3: "A header's temporaries
end with the header; what the header binds lives through the body." The emitted Zig for each binding points into
the storage the slice views, not into the header's copy of the slice:
`const v0 = rig.patElemPtr(__rig_subject.*, 0, false)` and `rig.patRest(__rig_subject.*, 1, 0)`. Both index
`items.ptr` (rig/runtime.zig:5389 and 5402). The binding also keeps the owner's loans (`scrut_value.loans`), so a
later change of the owner is still rejected. Naming the slice (`sl = ?xs[0..]`, then `match sl`) makes Rig accept
all 792. Fourteen of those renamed programs, chosen across families, ran clean with the clobber in both modes.

**S (low).**
- Relaxing this rule for slice subjects would not, by itself, open the dangerous case. A slice of a made value is
  rejected first by the header-temporary rule ("this header binds a copy of its subject, since a temporary it
  makes ends with the header": probes `c1_temp_elem`, `c1_temp_rest`, `c1_temp_call_slice`).
- Keeping a binding past a change of the owner is caught by the oracle: the OWN rows of `rs:sview`, `pp:sview`,
  `lp:sview` and `rs:slc` are not on the blind list, and probes `c1_view_chg`, `c1_view_chg_bare` and
  `c1_xss_slice` are rejected by both checkers.

**Minimal example** (Rig rejects at `keep = r`; the oracle accepts):
```rig
sub main()
  xs = mkxs()
  dx = mkxs()
  keep: []String = ?dx[0..]
  match ?xs[0..]
    [_, ..r] =>
      keep = r
    _ => print("other")
  print(keep.len)
```

## fixed-by-1537 (28, no label)

These are `loop:{Int,String,P}:{elem,field}:-:point:x:{use,chg}:{-,?}` (24) and `fr_vs:own:self:fld:chgh:*` (4). At
the candidate, Rig and the oracle both accept all 28. `views.py --show` ran each one clean in debug with sanitize
and in release. Clobbered copies of 4 of them also ran clean.

Their danger-direction neighbours are all rejected by both checkers:
- `f_loop_point_chg`: change the walked owner after re-pointing the view.
- `f_loop_point_drop`: the walked owner dropped while its element is kept.
- `f_vs_owner_re`: reassign the String the held views see.

Their `ostrict … # rig-known-limit` lines left test/views/known.txt in #1551 (5303b8c59). The 28:

```
fr_vs:own:self:fld:chgh:--
fr_vs:own:self:fld:chgh:-?
fr_vs:own:self:fld:chgh:?-
fr_vs:own:self:fld:chgh:??
loop:Int:elem:-:point:x:chg:-
loop:Int:elem:-:point:x:chg:?
loop:Int:elem:-:point:x:use:-
loop:Int:elem:-:point:x:use:?
loop:Int:field:-:point:x:chg:-
loop:Int:field:-:point:x:chg:?
loop:Int:field:-:point:x:use:-
loop:Int:field:-:point:x:use:?
loop:P:elem:-:point:x:chg:-
loop:P:elem:-:point:x:chg:?
loop:P:elem:-:point:x:use:-
loop:P:elem:-:point:x:use:?
loop:P:field:-:point:x:chg:-
loop:P:field:-:point:x:chg:?
loop:P:field:-:point:x:use:-
loop:P:field:-:point:x:use:?
loop:String:elem:-:point:x:chg:-
loop:String:elem:-:point:x:chg:?
loop:String:elem:-:point:x:use:-
loop:String:elem:-:point:x:use:?
loop:String:field:-:point:x:chg:-
loop:String:field:-:point:x:chg:?
loop:String:field:-:point:x:use:-
loop:String:field:-:point:x:use:?
```

## oracle-chain-over-view-slice (468, V, S medium)

**Cause.** The oracle drops the owner's loan from an element a chain takes out of an unnamed slice of a read-view
variable (`vw[0..]`, `vw[1..]`, `?vw[0..]`). The affected chains are:
- consumers `find`, `min_by` and `max_by`;
- any chain whose first stage is `reverse`, and `zip`.

A chain that walks its source through the loop that `filter`, `map`, `take` or `skip` produce keeps the loan.
Members: `fd*` 198, `pd*` 158, `rv*` 112. Rig rejects each one correctly, under CORE s5 and s6 (or s3 for a drop,
s7 for a return).

**What the oracle lacks.**
- The desugared chain binds its source as a plain `copy` of `vw`, with no read of the place: src/rig.zig,
  `chain_source`, around line 7954.
- It then takes the element by indexing that source (`chain source[at]`, around line 7548), and so does find's
  result (8098–8131) and min/max (`lowerPeel`, 8088).
- In the explained core, the element is a copy out of `chain source` with no read. In the oracle's flow, a view
  copied out through a slice carries only non-pointer loans (`Op.carry`, test/oracle/core.zig; `gainOnly`,
  flow.zig:285). The loan `vw` holds on `xs` is still a pointer loan, so it is dropped.
- When the slice is named first (`sv = vw[0..]`), the source copy reads `sv` and the loan survives. That last step
  is the likely path, not traced op by op; the trigger itself is verified.

**Extent probed** (oracle accepts the unsafe program):
- missed: find, `vw[1..]` find, `?vw[0..]` find, min_by, max_by, reverse, reverse+find/take/skip+find/map/filter,
  enumerate over reverse, zip, `find(...) ?? d`, kept past a drop, returned;
- caught: map, take, skip, a call's slice (`pass_sl(?vw[0..]).find`), the owner's slice (`xs[0..].find`), a
  temporary's slice.

**Minimal example** (Rig: "cannot change `xs` while a read view of it is still in use"; the oracle accepts):
```rig
sub main()
  xs = mkxs()
  vw = ?xs
  keep: ?String = "none"
  if vw[0..].find(|q| q.len > 2) as v0
    keep = v0
  chg_xs(!xs)
  use_text(keep)
```

**S (medium): reviewed independently, SOUND** (REVIEW-independent.md; this analysis's notes below were written before it).
- Nothing independent checks Rig's rejections across this whole family of shapes: every chain consumer and
  reverse/zip stage over `vw[..]`, with any keep. A change that made Rig accept one would be caught only by
  views.py class 1, for the shapes the generator makes, or by a sanitizer run that happens to crash.
- All 22 neighbouring probes (`sp/v1_*`) were rejected by Rig. That is evidence, not proof.
- Rig code paths to review:
  - `src/ownership/transfer.zig`: `LoopSpec`, where "A source made in the header and walked in place … the loans
    its value carries, which the loop holds"; and the chain consumers' result loans, from d66fe4025, "a view of a
    chain's made value kept past the chain names that value".
  - The shared desugaring in `src/rig.zig` (`lowerForChain`, `lowerPeel`, the `find` lowering), because both
    checkers read its output.
- Verdict, kept separate: I found no case where Rig accepts.

## oracle-rest-element-call-or-held (87, V, S medium)

**Cause.** The oracle drops the owner's loan from an element read through a named rest (`[_, ..r]`, then
`?r[0]`, `?r[r.len - 1]`, `?r[0][1..]`, a rest of `r`, or `?r[0..]` then indexed). This happens only when the
match subject is a call's result (`pass_xs(xs)`, `pass_xs(?xs)`, `pass_xs(vw)`, `pass_xss(xss)`, then a nested
match) or a held write view (`hw`, `?hw`).

Members:
- `rs:held` 18, `rs/mw.idx:held` 14, `rs/mw.idx/sp:held` 15;
- `rs:cview` 16, `rs:call` 9;
- `lp/rs/mw.idx:call` 15.

When the subject is the owner (`match ?xs`) or a named read view (`match vw`), the oracle catches it, as it does for
a `for` or `find` over the rest and for a nested match on the rest's first element. Rig rejects every member
(CORE s5, s6; s3 for a drop; s7 for a return).

**What the oracle lacks.**
- A named rest calls `unpointViews(h.v, 8)` (test/oracle/lower.zig:2044), which turns the header's loans into
  loans on what the slice views.
- `unpointViews` (lower.zig, around line 4630) walks back only through the defs `view`, `copy` (non-carry) and
  `move`. It stops at a `call`, and for a held write view it does not reach the loan on `xs`.
- That loan therefore stays a pointer loan, and the element read through the rest (a carry copy) drops it.
- This is the likely path. The trigger is verified on all 87, and #1552 recorded the same function's handling of
  named rests.

**Minimal example** (Rig rejects; the oracle accepts):
```rig
sub main()
  xs = mkxs()
  keep: ?String = "none"
  match pass_xs(?xs)
    [_, ..r] =>
      keep = ?r[0]
    _ => print("other")
  chg_xs(!xs)
  use_text(keep)
```

**S (medium): reviewed independently, SOUND** (REVIEW-independent.md; this analysis's notes below were written before it).
- Rest patterns on a call's result or a held write view are common, and the oracle cannot see any keep through
  their elements.
- All 17 `sp/v2_*` probes were rejected by Rig: change, move, scope drop, return, nested, last element, the
  middle rest `[_, ..r, _]`, `?hw`.
- Rig code paths to review: `src/ownership/transfer.zig`, the pattern binding (around lines 4140–4200, "The
  binding views the matched value unless the match takes it", `alias_of` / `through` / `info.via`), and the rest's
  slice type from `src/check/patterns.zig` around line 990.
- Verdict, kept separate: I found no case where Rig accepts.

## oracle-map-value-match-binding (8, V, S low)

**Cause.** In a `for` over a Map (`m`, `?m` or `vw`), a `match e.value` whose catch-all binding (`v1 =>`, with or
without a guard) is kept loses the loan on the Map. So does a rest of a `List` value (`[_, ..r]`, which overlaps
the rest cause). Members: `mi/mw.val:view` 8. Rig rejects all of them (CORE s5).

The oracle catches these:
- a direct `?e.value`;
- `if topt(e.value) as`;
- `match e.value[1..]`;
- `for e in m.values()`;
- an element of a List value (`[v1, ..]`).

**What the oracle lacks.**
- It binds the catch-all as a carry copy of the `?String` subject (test/oracle/lower.zig around line 1836, "A
  `?String` payload of a read view carries the `?String`'s loans, not the loan on what holds it").
- The entry's `value` field, made by the `for` desugaring over a Map (src/rig.zig `items`/`key`/`value`), holds
  the Map's loan as a pointer loan, which that copy drops.
- This is the likely path. The trigger is verified: replacing the match with `v1 = ?e.value` makes the oracle
  reject all 8.

**Minimal example** (Rig rejects; the oracle accepts):
```rig
sub main()
  m = mkm()
  keep: ?String = "none"
  for e in m
    match e.value
      "" => print("e")
      v1 =>
        keep = ?v1
  chg_m(!m)
  use_text(keep)
```

**S (low).** The shape is narrow: one header over one field of a Map entry. Rig rejected all 10 `sp/v3_*` probes,
which cover a guard, `?m`, a slice, a reassignment, a rest and an element of a `List` value. Unresolved for the
reviewer: the same code paths as the rest cause, plus Rig's Map `for` entry binding in transfer.zig.

## Safety probes

63 programs were written, each one a use after free or a read of changed memory if Rig's verdict were wrong in the
dangerous direction:
- `c1_*` 7, `f_*` 4, `v1_*` 25, `v2_*` 17, `v3_*` 10.

Rig rejected every one except `f_vs_holder_clob`, which this work judged safe; the independent review (REVIEW-independent.md, item 3) argued it SOUND from CORE and the checker's code: the copied element carries the loans on `t`, not a loan on `vs`. Its view is of `t`, which stays alive; it ran clean
with the clobber. The oracle's verdicts on the same probes set the extents given above. The probe sources are in `probes/` in this folder.
The `fx_*` files are the clobbered copies of fixed-by-1537 rows, `C1*.rig` and `V*.rig` are the minimal
examples, and each probe file's name gives its cause.
