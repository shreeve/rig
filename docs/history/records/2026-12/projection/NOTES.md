# Rig 0.7.4 experiment: the implicit read-view projection (builder's notes)

Branch `projection` on origin (no PR), worktree ~/Data/Code/worktrees/rig/projection.
Rule: a place reached through a read view is itself a read view; plain data is still copied.
Spec: [PROJECTION-spec.md](PROJECTION-spec.md) (+ Clarifications Q0-Q14), copied from ~/Data/Code/Claude/rig/rig/v1/r073/. Corpus: ../r073/proj-review/.

## The switch

`RIG_PROJECTION=1` (environment), read once in `main` into `sema.projection`. Chosen over `-Dprojection=true`
because one binary then serves both arms (flag off is main, byte for byte), and mete tasks inherit the environment.
`RIG_PROJECTION_STATS=1` (with it) prints each written `?` the rule makes redundant, for the Trig count.

## Flagged test area (how the suite runs flagged cases)

There was none, so I added one: a `.rig.test` file whose first line before any case is `# env: NAME=VALUE ...`
checks, builds, and runs every case in that environment (test/rig.rip: `cases()` reads it into `c.env`; fail, warn,
code, run, and pack builds merge it; such cases go into packs of their own, `FAMILY.env-N`; the oracle list and
tools/equiv.py skip them, as neither sets the environment). The area is test/rig/projection.rig.test
(`swarm test/rig.rip projection`): 25 cases, written first, failing on main, passing now.

## How it works (pure spelling)

All of it is src/check/projection.zig; hooks are one line each.

1. Find. `ExprCheck.synthList` passes every typed field/element/slice to `Projection.noteValue`; every resolved
   method whose self mode is `read` passes its receiver to `noteSelf` (`StdFormCheck.noteMethod`). A place is
   noted when it is not plain (`sema.copies != .yes`), not a view, not a `Cell`, and its path walks
   (fields, elements, slices; through handles) to a start: a value typed `?T`/`[]T`/`?String`
   (parameter, local view, `@` of `?@`, a field/element holding a view: Q2), but
   - a name a header binds reading an owner or a held write view bare is "for use" (B+), not a start
     (`headerViews`): `for r in rs` stays MARK; `for r in ?rs`, `if ?o as v`, `match ?e`, and headers
     over a view are starts;
   - a call's `?T` result is a start only when each input its result may view is a view, written `?`, or
     itself a projected place (Q1, `callViews`), so `first(rs).name` and `pass(mkr()).name` stay MARK;
   - a slice is noted when its object needs a view to be sliced (`sliceViewsObject`).
2. Write. `Checker.checkUnderMark` (every statement is checked under a mark when the switch is on): when a round
   noted places, `Projection.rewrite` writes each as `(read x)` in the tree where it stands (a value, an argument,
   a header subject, a `match` subject, an array element, a clone's operand, a whole statement), as the self of
   `?x.m()` (the parser's `self_sigil` mark set on the new node), or as a `for`'s source read (mode `read`). Left
   bare where `?x` means something else: the object of a longer path, under a sigil, an assignment target, `??`'s
   left (Q4), a capture, a drop, a destructure. If it wrote anything, the round's facts and found rewrites are
   rolled back and the statement is checked again; the new nodes (and their places, and loop sources) go into
   `Checker.projected`.
3. Spelling checks that read the source for a `?` (`markedBefore`, `unmarkedIn`'s `.read`) count `projected`
   nodes as written. No message says "implicit".
4. Messages: a projected place where an owner type is expected says "`r.name` is reached through a read view, so
   it is one: write `+r.name` to clone it" (Q11: `+x` only, never `?x`); a generic call that infers `T = ?String`
   from such an argument says the same after "takes `T = ?String` from argument 1" (trap gen_idv_own).
5. One fix outside the rule, found by Trig (below): generic inference reads `?(T?)` as `?T` where `(?P)?` goes,
   as a concrete `(?P)?` already accepts. Behind the switch.

6. One fix outside the rule, found by Trig's light gate (5dac6c05b), not behind the switch: main emitted
   `?@value.is_empty()` (a String field's read view as a method's self) as `rig.lenOf(self.value)`, which does not
   build. The rule writes that `?` on Trig's `@value.is_empty()` (src/tspath/pathkey.rig); main fails the same with
   it written. Case in test/rig/emit-misc-2.rig.test. It belongs on main whatever happens to the rule.

Every later pass (lower, ownership, emit) sees only `?x` trees, so the verdicts, loans, and Zig are the twin's.

## Results

Commits on origin/projection (each one step): 410ea4489 test area; 6411e0955 the projection; b29cdeeee merge
(#1507); 1858c29e3 optional generic inference; 0123cd7e7 stats switch; db2e06086 starts follow B+ (`isStart`);
0977da389 clone offered for a call's view; b27073c03 merge (#1508); b139202c5 marks only where a statement holds
a field or element (cost); 5dac6c05b emit fix (item 6).

### Corpus (judge.py --proj, all 100,247 rows + 161 traps, burst, at b27073c03)

No class 0 or 1, in the corpus or the traps. Flag off == main byte for byte (chk over the whole corpus, at
0123cd7e7; nothing since touches a path the switch does not guard).

Groups used below: **A** the row's errors are main's, byte for byte (the rule does not touch it: a gap or false
rejection of today's checker, or of the corpus); **B** changed, and the bare row's verdict is now its `?` twin's
(the spelling is right; the twin is rejected too, for a reason main already has); **C** corpus label, see below;
**D** other, listed.

| class | rows | A | B | C | D |
|---|---|---|---|---|---|
| 2 no mark asked | 271 | 202 | | 69 | |
| 3 safe, rejected | 663 | 453 | 204 | 6 | |
| 4 MARK, loan check rejects | 220 | 87 | | 133 | |
| 5 `?` offered where owner expected | 184 | 184 | | | |
| 5 error not at the keep | 277 | 259 | | 18 | |
| 5 not one report a keep | 2 | 2 | | | |
| 5 fix not offered | 7280 | 6998 | 132 | 150 | |
| 9 bare not twin's verdict | 703 | 668 | | | 35 |

Why, by group:

- **2 A (202)**: 190 want MARK where main (and the projection) accept and the twin is accepted: owner and write-view
  starts (`path.wpar/wself/wpay/held/own/obind/ofld/oif/hnd/box`, `mget`, `hvs`) - Q14's known follow-up rows; 12
  `path.ocall/opass` whose twin is rejected too.
- **2 C, 3 C, 4 C, 5 C (376)**: `bp.part.*:...:ret:*` and `bptrap.part_*#?-`. The header reads a read view: `fun f(s:
  ?(R?))` / `if s as v` / `return v.name`, and `for x in ?ps` / `k = x.name`. Under the rule `v` and `x` are views, so
  `v.name` is one: OK, and then OWN where the owner changes after (`chgo`, `chgt`). The labels come from bplus's
  twins.py patch (`wf(mark and hm == '-')`: a bare header is "for use" even over a `?` parameter) and from traps'
  `PROJ_OK` list, which lacks `part_*`. I read these as label errors; the reviewer should confirm.
- **3 A (453)**: today's false rejections, unchanged: 449 want OK today too (`want_now` OK: plain `int`/`dint` parts
  under `?`, `bp.rs/lp/pp` slices kept past an arm, `bp.part.vals`), 4 `hdr.res:forsl` whose twin is rejected too.
- **3 B (204)**: the rule now spells the place as its twin, and the twin is rejected by today's checker for the same
  reason (`a view of _ does not outlive the _ that reads _` on `bp.lp/pp/rs` slices, 117; `a view reached through
  pass(r) outlives its statement` on `path.pas/res:nsl`, 60; `r is dropped ... still in use` on `hdr.forv/ifas`,
  20; `gen.slice` type mismatch, 2...). Q13: false rejections of the `?` form stay.
- **4 A (87)**: unchanged from main (`hdr.made/mres` and the like; twin rejected too).
- **5 A**: messages main already gives (Q14; owner/write starts; `?` offered for a made value).
- **5 B (132)**: `path.*:inn/xs:oret` (`return r.inn` where `String` is expected): the message is the twin's,
  "expected `String`, got `?In`" - a type mismatch with no clone hint, as for `?r.inn` itself (the types differ
  beyond the view, so Q11's clone hint does not apply).
- **9 A (668)**: unchanged from main: 569 `path.made/mres/mpas` and the traps `uaf_pass_fld/idx` (a field of a
  made value: no start, Q1 - MARK; the twin `?mkr(?t).name` is OWN), 40+43 `hdr.res`, 14 `path.pas/res:mth`, 2 `bp.part.vals`.
- **9 D (35)**: twins that are not the bare row's spelling. `?first(rs).name.lines()` in a `for` header is the
  loop's `?` (a view of an iterator made there: rejected), and `?pass(r).name.trim()` views the call's result,
  while the rule writes the self's `?` (`(?pass(r).name).trim()`), which has no other spelling there. The bare rows
  are accepted, and sound: the self is a view of a `?` parameter's part.

The rule's effect on the corpus: 14,831 rows main rejects are accepted; none main accepts is rejected.

### Running and Zig (burst, at b27073c03, flag on)

- run.py: 56,056 rows built and run (`rig batch build`, debug with RIG_SANITIZE=1, and --release): every row the
  rule newly accepts (14,831), every accepted row whose twin is accepted, and 3,000 other accepted rows. All exit 0
  in both modes; 35,453 twin pairs among them, every pair printing the same in both modes.
- zig.py: 34,370 accepted equivalent pairs. --release: the same Zig for all. Debug: 135 differ, none from the
  rule: 131 `path.pas/res/made/mpas/mres` pairs whose twin is not the bare row's spelling (`?pass(r).m.get(1) ??`,
  `?pass(r).name.trim()` view the call's result, which debug holds in a temporary; `+mkr(?t).name` and
  `+?mkr(?t).name` clone a made value's owner and its view: Q1 makes no start of a made value), and 4
  `bp.part.rev/fori:dint` whose twin source differs (`zero` where the bare row has `k`).

### Cost (`rig check` instructions, fewest of 5, Mac; main f2a181979, projection b139202c5)

| program | flag off | flag on |
|---|---|---|
| bench/check workload | -0.30% | +0.52% |
| Trig's checker (tools/checker/driver.rig) | +0.06% | +2.17% |

Off is main (noise). On misses item 7's 0.15%. Before b139202c5 every statement and declaration was checked under a
mark (+1.76% on the workload; a variant that finds nothing cost +1.70% there and +0.45% on Trig). Now a statement
is marked only when its own parts hold a field or element. What is left on Trig is finding places (`projectable`
walks to a start for every non-plain field read) and checking each statement that has one twice (rewrite, roll
back, check again: the design of the checker's other rewrites). Getting to 0.15% needs the `(read x)` written
while the statement is first checked (no second check), which needs the parent's slot where `synthList` sees the
place: a larger change, for adoption, not the experiment.

### Trig (flag on)

- `rig check` of Trig's checker driver: exit 0 (after 1858c29e3: inference of `?(T?)` for `(?P)?`).
- Light gate (tools/gate-rig on burst, RIG_PROJECTION=1, Trig main 3748ece5): RED at b139202c5 (every pack: the
  emit bug of item 6, which proves the switch reached Trig's builds); GREEN at 5dac6c05b, 129 of 129 jobs, none
  died, OVERRIDE in use. (`--unit` not run.)
- Redundant `?` marks the rule makes (RIG_PROJECTION_STATS=1, distinct positions): 1,982 at b139202c5
  (`?x.f` values and arguments, `?x.m()` selves; a loop's `for v in ?x.f` source is not counted). None removed.

### Flag off

- Corpus: flag off == main byte for byte (0123cd7e7).
- Core on burst (tools/burst-core, core + views-full): GREEN at b139202c5; views-full 10,882 findings, 0 new,
  0 gone. At 5dac6c05b (the emit fix, the branch's last commit): GREEN, 14,951 jobs, views-full
  10,882 findings, 0 new, 0 gone.
- Flag on, the corpus and traps at b139202c5 give the same results as at b27073c03 byte for byte (the mark filter
  changes nothing found). run.py and zig.py ran at b27073c03; the emit fix changes only Zig that did not build.

### Open for the lead / owner

1. The 376 class C rows: confirm they are label errors (a header over a `?` parameter, or `for x in ?ps`, binds
   views, so `v.name` is one).
2. Cost: +2.17% `rig check` on Trig with the switch on (item 7 asks 0.15%); off is main. Getting there means
   writing the `?` in the first check (no second check of the statement).
3. 5dac6c05b (emit of `?s.f.is_empty()`) is a main bug: land it on main on its own?
4. Twins that are not the bare row's spelling (9 D, zig debug diffs): the self's `?` in `for v in ?f(x).name.lines()`
   and `?pass(r).name.trim()` has no surface spelling distinct from the loop's or the call's `?`.

Burst folder ~/cpuq/worktrees/rig-proj and the gate clones deleted; results kept in work/corpus/full2/.


## Fix round after the review (12-15; review/REVIEW-projection.md)

- **M1** (badc095dc): a path rooted at a loop's hidden item (`for a, v in m` binds `v` to `item.value`), or at a name
  a loop binds to what its hidden iterator gives (`for e in m`), is no longer a view found part-way (Q2): it is
  what the loop reads (`hiddenViews`, following `(!it).next()` and `?m.items()` to the source; the `?` of
  `for k, v in ?m`, which tableLoop moves to the loop, counts where it stands). Cases first in the area (3 fail, 2
  test). Gain on the way: `for v in m.values()` with `m: ?Map` now binds views (it asked for a `?`).
- Probes of every form that binds a hidden field (scratch `hf/gen.py`, `hf/eval.sh`), each over five starts (local
  owner, owner's field, `!` parameter, `?` parameter, owner with `?` written); flag-on bare must equal main's bare
  (owner, field, write view) or the `?` twin (read view, `?` written). Before / after the fix, agreeing of 5:

  | form | before | after |
  |---|---|---|
  | Map `for a, v in m` | 2 | 5 |
  | Map `for e in m` (`e.value.name`) | 2 | 5 |
  | Map `values()` | 4 | 5 |
  | Map `keys()` | 5 | 5 |
  | List `for i, v`, `for v` | 5, 5 | 5, 5 |
  | slices `for v in x[0..]`, `for i, v in x[0..]` | 5, 5 | 5, 5 |
  | `if x.get(1) as v` | 5 | 5 |
  | `match` over a call's payload (`if x.get(1) as t` / `match t`; `match firstt(x)`) | 5, 5 | 5, 5 |
  | `while x.get(j) as v` | 5 | 5 |
  | `if x.find(..) as v` | 5 | 5 |

  (Map `items()` itself is rejected on main and flag on alike: "write `for e in m`".) These 65 pairs are traps now:
  traps-m1.jsonl (130 rows, object-valued Maps), judged with the corpus.
- **L1** (ccb640fa4): where the expected type is a type parameter, `ownerExpected` stays out; the message is the
  twin's (`[T: Copy]`). Case first.
- **Corpus corrections**: corrections.json, UNCONFIRMED; judge.py does not read it until the reviewer has checked a
  sample of each class. A: 198 rows (330 judge lines), header bare over a `?` parameter; B: 4 rows, `for x in ?ps`;
  C: 72 `bp.part.while:*:ret` rows, invalid (`return` then `break`), 24 of them among the 376 (42 lines).
- Trig's checker flag on: exit 0; redundant `?` still 1,982.
- Rerun at ccb640fa4 (burst, flag on): corpus, traps, traps-m1 — no class 0 or 1. Traps-m1: 130 of 130 as labelled
  (39 MARK, 91 OK). Corpus vs b27073c03: 24 rows changed, none newly rejected: 18 `bp.part.vals:*:ret` (a bare
  `for v in s.values()` over `s: ?Map` now binds views: class A, added to corrections.json, 216 rows / 406 lines
  now) and 6 `gen.copyT`/`trap.gen_copyT` (L1: the twin's `[T: Copy]` message). run.py: the 6 newly accepted rows
  and the 91 accepted M1 trap rows run clean, debug+sanitize and --release; 26 of 26 twin pairs print the same.
- Flag off at ccb640fa4: core on burst GREEN (14,957 jobs), views-full 10,882 findings, 0 new, 0 gone. Burst folder
  deleted again.

## Round 2 (review 12-15, "Round 2")

- **M2** (8d24183be): a read the rewrite made over a field or element that holds a view (`?hv.m.items()` of a Map
  loop over `hv.m: ?Map`) is a start, as the field is (Q2); it went to `through(hv.m)`, which starts at `hv`. Case
  first (area: a holder of an owner and a `!HV` parameter).
- Probes: 13 hidden-field forms over ten starts now (adds a view in a field of an owner `hv.m`, of a write view
  `w.m`, at depth `ab.b.m`, in an element `vs[0].m`, and an owner field behind a write view `pw.m`): 130 of 130 as
  main (owner, field, write view, owner field behind one) or the twin (the rest). traps-m1.jsonl: 260 rows.
- judge.py with corrections: r074/projection/judge.py, a copy of the reviewer's with `--corrections FILE`
  (relabels 220 rows, drops 72). The reviewer confirmed the three classes (seed 20261215).
- At 8d24183be, flag on, Mac: traps (161) only the 2 known class 9 (`uaf_pass_fld/idx`, Q1); traps-m1 260 of 260
  as labelled (52 MARK, 208 OK); the 19,689-row corpus subset with corrections: no class 0 or 1, 0 rows changed from
  ccb640fa4 (class 2 now 202: Q14's rows only). run.py on the 104 accepted view-field trap rows: all clean, debug
  with sanitize and --release; 52 of 52 twin pairs print the same.
- NOT DONE: the whole corpus and flag-off core on burst at 8d24183be. Burst stopped answering (ssh timeout) when
  this round began; only the Rig session starts it. The script is ready: scratchpad burst-r3.sh (corpus + traps +
  traps-m1 with corrections, run.py on what changes vs ccb640fa4), then `burst-core 8d24183be... core views-full`.

## Round 2 on burst (8d24183be, 2026-12-15)

burst-r3.sh then burst-core, back to back. Results in work/corpus/full4/.
- Whole corpus with corrections (220 relabelled, 72 dropped): class 0: 0, class 1: 0.
  Class 2 202, 4 87, 9 703 (569 MARK/twin OWN, 64 OK/twin MARK, 40 OWN/twin MARK, 28 OK/twin OWN, 2 MARK/twin OK).
- Rows changed since ccb640fa4: 0 (0 newly accepted, 0 newly rejected).
- traps.jsonl: only the 2 known class 9 rows. traps-m1: 260/260 as labelled.
- run.py: 208 traps-m1 rows clean, 78/78 twin pairs print the same.
- Flag off: burst-core core GREEN; views-full 10,882 findings, 0 new, 0 gone.
Burst folder deleted; worktree .zig-cache cleared.

## One-pass build (0.7.4; coordinator 12-15, design approved with conditions 1-5)

Merged origin/main v0.7.3 (34ccc34f8). The decision is made where the place is checked, once its object is typed
(`Projection.place` from `ViewCheck.synthMember`, `CallCheck.synthIndex` (both paths), `slicePlace` from
`synthSlice`). Order: the field's or element's type by lookup, recording nothing (`placeType`: a data field, a List's,
an array's, a slice's element; anything else is left as written); no plain data (`plainless`); the path walk
(`through`); then where it stands (`locate`: the slot in the statement being checked, found from `stmt_root`, and
`contextOf`, which is `walk`'s table of slots exactly). A place made `?x`: the node every holder has becomes
`(read x')` in place (x' a new node, the place as written), its statement slot gets the read's length, and it is
checked by `ExprCheck.synthView` as the twin is, the object's type taken once (`typedObject`) instead of checked
again. No mark, no rollback, no second check. `RIG_PROJECTION_VERIFY=1` keeps the old finder (every typed place,
every reading self, every chain root) and reports any place the rule finds that the one pass left as written
(`miss`, `miss-self`, `miss-for`), a self made `?x` whose method does not read (`over-self`), and a place whose
looked-up type differs from its checked one (`type`).

### Audit (condition 1): syntax read before a child is checked

Full list: AUDIT-twin.md (independent agent, read-only; ~60 functions see `?x` because they run after the check,
~95 cannot see a projectable place or give the same answer). The seven that could differ, and what the build does:

| # | site | verdict |
|---|---|---|
| C1 | method receivers (`synthMemberCall` → `methodOn` → `noteMethod`) | fixed: decided early. The receiver is decided at its own check (`self_obj` is it), by the method's self mode looked up first (`selfMode`, methodOn's order: reduce, element ops, String writers, the type's method, hash/order, the prelude's, `is_empty`, a sequence's `get`); `synthMemberCall` then holds `?x` and `?T`, as the twin's. A Cell's `get` (5279) cannot arise: a Cell is no place the rule projects. |
| C2 | chain roots (`chainCall`, `synthSource`, `tableRoot`, `ownReverse`) | fixed: a root typed to learn its type stands where `walk` puts a self; it is noted (`chain_root`) and made `?root` with the self mark in `chainSource`, where `chainRoot` was, before the chain is checked. A quiet check of a root never makes it a value `?x`: its slot is a callee's object. |
| C3 | `madeBase` before a header's subject is checked (`checkOptionalBinding`, `checkFor`, `checkMatchSubject`) | fixed: decided early. Where a subject is a part of a value it makes, it is checked quietly first with no base (`Projection.madeBase`); a `?x` made there stays, and the base is then the twin's (none). |
| C4 | stale `mode` in `checkFor` | fixed: the mode is read again from the node once the source is typed. |
| C5 | `synthSlice`'s `used`/`arg` read before the decision | fixed: they only choose how a temporary's object is typed; the decision is made only for an object with storage, typed as the twin types it. A slice of a temporary is left as written (listed below). |
| C6 | the object typed twice | fixed: typed once; `typedObject` hands its type to the twin's check. |
| C7 | direct checks of a path's object or a receiver (`skipArms`, flow.zig:668) | fixed: where a place stands is read from its slot, never assumed. |

No LSP hover exists in this tree; the editor's semantic tokens read their own parse (b).

### Never projected, conservatively (condition 2)

Each is left as written, which is today's checker on the bare program (a needless `?`, never unsound):
- a field read of a group parameter in a group body (`g.f`; `synthMember`'s group path);
- a slice of a temporary (`f(x)[1..]`): its object has no storage;
- a receiver whose method's self mode `selfMode` does not know (a task's `wait`, an actor's handle, `push_bytes`,
  anything methodOn finds after the forms listed above);
- a place in a declaration (a field's default, a constant): no statement is being checked;
- a place not in the statement's tree (an elaboration's hidden part).
VERIFY reports every such place the old finder would have made `?x`.

### Generics (condition 4)

A function's body is checked once, at its declaration (`Checker.checkFunction`, called once per declaration and per
method of a type, typecheck.zig:1006/1492/1501/1566/1588); an instance is never checked again, only emitted. So no
node is decided twice under different `T`. A place of type `T` (copies: `depends`) is no plain data, so it is made
`?x` in the generic body, once, as its twin writes it, for every instance.

### Cell (owner 12-15: the Cell-value exclusion is dropped, 4e1cdcf3c)

A Cell reached through a read view is a read view of it: bare `k = s.c` with `s: ?C` means `?s.c`, the same verdict
and Zig (debug and --release checked for `s.c`, `s.h` (`*Cell`), `s.i.c` (nested, `i: *In`), `s.oc` (`(*Cell)?`),
`s.cs[0]` (element handle)); each prints the twin's output (the value set through another handle after the view was
taken: 5). Nothing reaches inside a Cell in any spelling: `through` stops at a Cell read through views, handles,
boxes, and optionals (`isCellValue`), and `s.hl[0]` (an element of a Cell's List) is today's error in every arm.
An owner's or a local handle's Cell field still takes its `?` (Q3): `s = *C(..)` / `k = s.c` is rejected offering
`?s.c`. A Cell's own call through a read view (`s.c.get()`) reads it as before. Cases at the end of the area.

Before the decision (for the record): the exclusion made bare `k = s.c` rejected (v0.7.3's "write `?s.c`") while its
twin was accepted and sound; bare was never a copy keeping an old value, since a Cell cannot be copied.

Other excluded types (each is left as written, which is today's verdict):
- read views, `[]T`, `?String`, `Static`: already views; a field holding one is copied as the view it is (CORE §1).
- write views: a `!` field is never read as `?` implicitly (spec: every `!` is written).
- functions and callables: `?f` makes a callable view, a different value; nothing to read through.
- values that copy (plain data): copied, spec item 3.



## Joins (0.7.4, coordinator 12-15: Rule J approved)

- d5d2ba78d. A `?` written over an `if` or `match` value, or over a field, element, or method call of one, is a `?` on
  each branch (`Projection.distribute`, before the operand is checked): `?(a if c else b).name` is
  `?(?a if c else ?b).name`. Owners, views, and a mix all take one `?`; the view loans every branch's source (the loan
  check already unions them). A made branch takes the `?` too and is judged as a view of a temporary, named:
  "a view of the temporary `mk()` outlives its statement". A branch that is already a read view (`?R`, or `(?R)?`
  unwrapped by `??`) holds no value a view of the join would copy (`viewLeaf` in `viewsBranch`), so the join the
  projection makes `?x` (every branch a start) is accepted: E1's regression is gone, `print((a if c else b).name)`,
  `(o ?? d).name`, and `k = (a if c else b).name` all work.
- c33c54c64. A join given bare where a read view of a non-plain type goes (`ln(a if c else b)`, `ln(s: ?String)`) is
  `ln(?a if c else ?b)`, as `ln(a)` is `ln(?a)`. The `?`s are not written (`bare_parts`), so a kept result that may
  view the argument still asks: "`id(a if c else b)` keeps a view of `a` while `k` lives; write `id(?a if c else ?b)`".
  A `?Int`-like parameter still takes a copy of a plain branch, as today.
- Same Zig: bare `k = (a if c else b).name`, `?(a if c else b).name`, and `?(?a if c else ?b).name` emit the same Zig
  (debug and --release), and the same for `ln(a if c else b)` vs `ln(?a if c else ?b)`; all run clean with
  RIG_SANITIZE=1 and --release.
- Cost: `distribute` runs only under a written `?` whose operand roots at an `if`/`match`; `distributeArgs` only for an
  argument that is an `if`/`match` where a `?T` goes. Nothing else changes.
- 16a5b4e09 (main bug, not behind the switch): ownership messages dropped a branch's parentheses
  (`?a if c else b.name`); the object is now shown in parentheses. Case in ownership-misc-2.

Exceptions that survive, and why:
- `??`, `e?`, `e!`, `catch` over an owned optional or result: `?(o ?? d).name` with `o: R?` has no twin, since no
  spelling views an optional's payload in an expression (`?o ?? ?d` is "a view cannot give up the resource inside
  it"). The message offers `if ?o as x`. Removing it needs a new form, not a rule. With view payloads it works.
- `match`: `?match ...` and a multi-line match in parentheses do not parse, so a `?` cannot be written over one. Bind
  then project (`v = match n ...` / `k = v.name`) works with view arms. Rule J handles a match where one can appear.
- A join of an owner and a view, bare: today's type error ("incompatible types `?R` and `R`"); a `?` over it is the
  explicit intent and is accepted. Making the bare use type as a view would be a new typing rule (analyst row 13).
- A join with a for-use header name or a call given an owner (not a start): a use is accepted as today; a keep is
  MARK, and the fix `?(a if c else r).name` is now accepted.

## Calls, `.age`, and what is left (12-15 afternoon)

- `first(?rs).age` (age: Int) copies the Int; `?first(rs).age` keeps a `?Int` view: reassigning `rs` after is accepted
  for the first and rejected for the second, on main and flag on alike (area cases). They are two programs, and no
  message moves the `?` between them: the kept-call fix (`reportKept`) only fires for a value that may hold a view,
  which a plain field never does. For a resource field, `first(?rs).name`, `?first(rs).name`, and `?first(?rs).name`
  emit the same Zig (debug and --release). No style hint is built (owner): both spellings compile silently.
- `?match`: no spelling exists (`?match`, `?(match ...)` over lines, braces all fail to parse). A `?` on each arm and
  bind then project works (`v = match n` / `1 => ?a` / `k = v.name`). One `?` over a match is a grammar change: a 0.8
  item for the owner.
- `rig normalize` prints the semantic IR, not source, so there is no source round trip to run.
- Generic traps: one body at `T = Int` and `T = String` in either order, and a nested `?Box[Box[T]]`: same Zig as the
  `?` twin, debug and --release, sanitizer clean. Errors at projected places name them as written (no `?` added):
  "cannot move out of `r.name`: `r` is a view", "`r.name` is reached through a read view, so it is one: write `+r.name`".

## Cost, one pass (pup, 12-15; main 7a571aa52, projection 7a69149d1)

`rig check` cpu_core instructions:u on P-core 6 (taskset -c 6), fewest of 5, arms interleaved, through pup's mete
(scratchpad cost.sh). Both arms built the same way on burst through mete: a fresh clone, `zig build -j4
-Dcpu=meteorlake` (default safe mode, as `zig build` gives), copied to pup; the burst folders are deleted.
Pup's own release builds were not used (they wait on slots).

| program | flag off vs main | flag on vs main |
|---|---|---|
| bench/check workload (gen.py `workload()`) | -0.006% | +0.156% |
| Trig's checker (tools/checker/driver.rig at Trig 4a9fa239, checked as src/checkdriver.rig) | +0.036% | +0.799% |

Off meets 0.05%. On misses 0.15% on Trig, and is just over it on the workload (8c179f497: +0.794% / +0.153%). At 4e1cdcf3c it was +0.97%. ad464bf7a,
which walks a call's arguments only when one is a branch, took 0.18 points off. An instruction-sampled profile
(perf -c 200000, off vs on) spreads what is left thin. Projection's own functions (place, locate, through) are about
0.15 points. Their callers add about 0.1 each: `sema.handsOverKind`, `SemContext.viewOf`, `checkArgs`, and the
arena. No one function is worth a fix: most of it is the decision at every field read. Getting to 0.15% needs `place` to reject before `placeType` (a
data-field lookup that `memberOf` repeats) and a cheaper `through`. That work is for adoption.

## Gates (8c179f497, burst)

- Corpus 100,247 rows: 0 new rejections (main accepts, flag rejects); 14,837 newly accepted; flag off == main.
  Traps 161: 0 new, 33 newly accepted. M1 260: 0 new, 72 newly accepted; judge m1 clean.
- Judge traps: the 9 known rows whose twin differs (MARK vs twin OWN: 2), unchanged.
- examples + bench: 38 programs, 0 verdict changes. One Zig diff, bench/shared/shared.rig `+s[i]`, equals main's
  Zig for the twin `+?s[i]` byte for byte.
- zig.py 34,370 pairs: release identical in all; debug identical in 34,235 (135 are the known spelling-only rows).
- run.py: 62,210 rows run, 0 failed, 35,453 output pairs, 0 differ; traps 77/33, m1 208/78, 0 differ.
- Found and fixed while gating (8c179f497): `if s.find(f) as v` over an owner read bare let `k = v.q.name` stand
  bare (355 rows had changed to accepted). A header subject that a call makes is not a start by the parts it
  holds. All 355 are back to their previous verdicts, and the area has a case for it.

### Cost round (coordinator 12-15 evening): table

Same method as above (pup P-core 6, fewest of 5, arms interleaved, built on burst the same way). Each change
passed the area and the 10,025-row verify subset (every 10th corpus row; RIG_PROJECTION_VERIFY reports: 0) first.

| head | change | workload off | workload on | Trig off | Trig on |
|---|---|---|---|---|---|
| 7a69149d1 | (start) | -0.006% | +0.156% | +0.036% | +0.799% |
| d826e9e3d | O1+O2: `place` asks `through` (from the object's known type) before `placeType`; `through` looks for a Cell only below its root | -0.007% | +0.144% | +0.036% | +0.600% |
| b0ba2615f | O4: a path's object being checked (`expect.path_object`) is left before `locate` walks the statement | -0.005% | +0.147% | +0.042% | +0.548% |
| 0b34201a5 | O3: field place type cached per (type, name); reverted in d392220d9 | -0.005% | +0.162% | +0.039% | +0.542% |
| probe | b0ba2615f + no rewrite (decision only; measurement build, not committed) | -0.006% | +0.167% | +0.032% | +0.332% |

- `memberOf`'s lookup is not reused. With O1, `placeType` runs only for a place reached through a read view.
  Handing a field from `place` to `memberOf` would change how `memberOf` records its result, for no measured
  share: after O1 the projection's own functions (place, locate, through, isStart, headerViews) are about
  0.08 points of the profile.
- A cache of "no field of this type projects" helps only for types whose every field copies. Trig's hot types
  (the checker, nodes) hold resources, so the per-field cache (O3) was tried instead. It saves nothing on Trig
  and costs its hashing on the workload, so it is reverted.
- What is left on Trig (+0.548%): the rule writes 2,341 places as `?x` in Trig's checker. The workload has 0.
  The probe puts the views' own cost (ownership, lowering, proofs of 2,341 more reads) at about 0.21 points,
  the same work the `?` twin costs main. The other 0.33 points (0.15 on the workload, which makes no view) are
  the flag's hooks across the checker, spread thin (`ir.get`, `slotOf`, `checkArgs`, `handsOverKind`; no
  function over 0.11 points). Candidates: `distribute`'s `branchRoot` walk under every written `?`; `heldLeafIn`'s
  `viewLeaf`; `madeBase`; `checkProjecting` per statement. Getting under 0.15% on Trig needs the views' 0.21
  counted against the twin, not main, or a cheaper read node downstream (ownership/lower). That is a design
  question, not a hot spot.

### Gates at 7a69149d1 (burst; work/corpus/full5)

Corpus 0 new rejections (14,837 newly accepted); flag off == main; traps 0 new / 33; m1 0 new / 72; zig.py
34,370 pairs (release identical in all, debug in 34,235); run.py 62,210 rows, 0 failed, 0 differ; examples+bench
0 verdict changes (shared.rig Zig == main's `+?s[i]` twin). Core flag off GREEN (views-full 10,882, 0 new, 0
gone). Core flag on: 0 `test` cases die (no accepted program rejected); the deaths are `fail` cases now
accepted (10), reworded, or with one more error, and views samples' "accepted; wants the mark" rows. Trig
light gate flag on: GREEN, 131 jobs, none died. The cost commits after it passed the area and verify subset only.

### The `?` twin of Trig, measured (pup, d392220d9)

Trig's sources were rewritten with every place the rule makes written as `?x`. That is 2,364 of 2,412, listed by a
local RIG_PROJECTION_STATS probe build. Left out: 36 places in Rig's std, 10 already behind a sigil (`?@d(x).f`),
and 1 self whose `?` spells a view of the call (`?f(x).a.b.m()`). The twin checks clean with the flag off. Counts
are cpu_core instructions:u, fewest of 5, P-core 6:

| run | vs main bare |
|---|---|
| flag off, bare | +0.038% |
| flag off, twin | +0.048% (the views cost nothing: twin == bare with the flag off) |
| flag on, twin (nothing left to make) | +0.343% |
| flag on, bare | +0.547% (+0.499% over the twin) |
| probe p1: `place` returns at once | +0.103% |
| probe p2: `place` stops before `locate` | +0.287% |
| probe p3: `distribute`, `distributeArgs` off | +0.547% (no share) |

My earlier inference was wrong: the 2,341 views cost nothing downstream. Over the twin, `place` is 0.44 of the 0.50
points. Of that, 0.18 is before `locate`: the path-object test, `through`, `placeType`, `plainless`. The other 0.26 is
`locate`, `decide` and `project`. There are only 4,868 locates of about 18 nodes each, so most of the 0.26 is
`project` re-checking the place it makes, and the receivers' `selfMode` method lookup. The workload makes no view:
there, `place` before `locate` is the whole 0.12 points (p1 +0.025%, p2 +0.146%). `madeBase`'s quiet check runs 64
times on Trig and 0 on the workload: no share.

42fa9d97a (O5): a view's operand is read as written, so it is left before `locate`. That is the twin-on case:
Trig's written `?x.f` all paid for `through`, `plainless` and `locate` before.

### Review fixes (REVIEW-onepass.md), each with its area case and traps rows (traps.jsonl, now 172)

- 4ec6d3098 H1: `copiesAlways` honors `$plain(T)` narrowing (`sema.copiesNarrowed` at the place's position).
- 6e9c2216d H2: a header subject whose start is a view field of a made value (`wrap(r).r.o`, `W(r: r).r.tk`) is left
  as written. A call's own view result (`first(rs).o`, Q1) still projects; a first, broader version gave 44
  verify reports.
- 1712f293a H3: a Cell's own calls never project their self (`s.log.get(0) ?? -1`).
- 70b3ff74a M1: a bare join of owners a call stores asks for `?` on each (`!vs.push(?a if c else ?b)`).
Each probe of the review now matches v0.7.3 (same output); the verify subset gives 0 reports and the area is green.

## Cost, with noise (owner direction 12-15; pup P-core 6, main 7a571aa52, head 70b3ff74a)

Method: `cost-1215/stat.sh 15` runs every arm once per round in a fresh shuffled order, 15 rounds, through mete on
pup, `taskset -c 6 perf stat -e cpu_core/instructions/u,task-clock` under `/usr/bin/time` (peak RSS). Main runs
twice per round (mainA, mainA2) for an A/A arm. Figures are paired by round against mainA: mean ± 95% CI (t, 14 df).
`cost-1215/an.py stat.out` reproduces the table. Samples: cost-1215/stat.out.

Noise: instructions A/A is 0.000 ± 0.006% (Trig) and +0.001 ± 0.003% (workload); fewest-of-15 agrees with the
mean to 0.01 pt. task-clock A/A was +16.6 ± 19.7%: pup ran others' work (load 11-26), so milliseconds are not
measurable there today; the ms below are main's median times the instruction %.

| arm (flag on unless said) | Trig ins vs main | workload ins vs main |
|---|---|---|
| A/A (main again) | 0.000 ± 0.006% | +0.001 ± 0.003% |
| head, flag off | +0.042 ± 0.006% | -0.004 ± 0.003% |
| start 7a69149d1 | +0.803 ± 0.009% | +0.155 ± 0.003% |
| O1+O2 d826e9e3d | +0.597 ± 0.008% (-0.206) | +0.144 ± 0.004% (-0.011) |
| O4 d392220d9 | +0.546 ± 0.007% (-0.051) | +0.145 ± 0.003% (+0.001) |
| O5 42fa9d97a | +0.512 ± 0.008% (-0.034) | +0.147 ± 0.002% (+0.002) |
| H1-H3, M1: head 70b3ff74a | +0.530 ± 0.008% (+0.018) | +0.159 ± 0.003% (+0.012) |
| `?` twin, flag off | +0.052 ± 0.008% | |
| `?` twin, flag on | +0.277 ± 0.008% | |

O3 (per-(type, name) cache, reverted d392220d9): fewest-of-5 Trig -0.006, workload +0.015; no gain, so no cache is
in the tree and none needs keying.

Absolute: main checks Trig in 3,762 ms task-clock (median) and the workload in 373 ms. Head, flag on, writing bare
places: Trig +0.48 pt over its `?` twin as main checks it (+0.25 pt over the twin with the flag on), about 18 ms;
workload +0.159%, about 0.6 ms.

Memory: peak RSS on Trig's check is 422.1 MB on main, 422.5 MB flag off (+0.15%, the larger binary), 422.8 MB flag
on (+0.22%, so the flag's own data is about 0.3 MB). Workload 73.9 -> 74.1 MB, same split.

Runtime: unchanged. Twins emit byte-identical release Zig (zig.py: all 34,370 pairs identical, release), so the
compiled programs run the same code.

Complexity: 1,230 lines added in src (projection.zig 969, of which the verify mode is a part; the rest 261 lines in
10 files), 36 `sema.projection` hooks (28 outside projection.zig).

Targets: workload 0.159 vs 0.15 (0.01 pt out); Trig 0.48 over its main-checked twin vs 0.15 (0.33 pt out), 0.25 over
the flag-on twin. Where the rest goes (probes at d392220d9): `place` before `locate` (the type, `through`,
`plainless` walk on 62k calls) about 0.18 pt, `locate`/`decide`/`project` (re-check, `selfMode`) about 0.26, the rest
(`distribute`, joins) under 0.05. Work left: the workload's 0.01 pt is likely one small cut (a cheaper `plainless`
first test), about 1-2 h. Trig to twin+0.15 needs about 0.33 pt; with `place` off entirely Trig still reads +0.10,
so it means a per-type "may hold a view" answer computed once (a cache keyed by the specialized type id, which
covers generics, nested types, handles and permissions only if the key is the full specialized type and the
permission is decided after the lookup) plus a cheaper `project` that reuses the parent's check. Estimate 1-2 days
with a full gate pass after each, and moderate risk; past that it would mean folding projection into the view
checker's own walk, which I would call disproportionate.

### Final gates at 70b3ff74a (burst; work/corpus/full6), all GREEN
Corpus 100,247 rows: 0 new rejections (14,837 newly accepted), flag off == main. Traps (172, with the 11 review
rows) 0 new / 33; m1 0 new / 72; judge unchanged from full5 (the same 2 MARK-vs-twin-OWN traps rows). zig.py: release
identical in all 34,370 pairs. run.py: 62,210 rows, 0 failed, 0 differ. Examples+bench: 0 verdict changes, the one
known Zig diff (shared.rig `+s[i]`). Core off GREEN (views-full 10,882, 0 new, 0 gone). Core on: the same 40 test
ids as full5 (expected flag-on spelling cases), 0 new. Trig flag on GREEN (131 jobs, died none).

### Correction (12-16): zig.py's release arm was invalid
`rig emit --release` is a usage error, so zig.py's release arm compared two copies of the same error text. Every
"release identical in all 34,370 pairs" above (lines ~122, 388, 426, 502, 521) is unproven, and so is "runtime
unchanged" in the cost section. What stands: debug Zig identical in 34,235 of 34,370 pairs (135 known spelling-only
rows) and run.py 62,210 rows with 0 differing output. The dropviews agent is fixing zig.py and rerunning the real
release comparison; the claim waits on that.
Update (coordinator, fixed zig.py from v1/r073/proj-review/zig.py, at 70b3ff74a): 34,235 pairs identical, 135 differ
in both debug and release: the twins that hold a call's result in a temporary (131 path.*, 4 bp.part). So the
runtime is unchanged except in those 135 twins, where the emitted Zig differs. Every gate from now on uses the fixed
zig.py.

## The plainless cut (coordinator 12-15: bring the workload under 0.15%)
Where the cost is (pup, instructions vs main 7a571aa52, 15 rounds, mean ±95% CI; probe arms stop `place` early):

| arm | workload | Trig |
|---|---|---|
| head 274ab1f1a | +0.159 ±0.002 | +0.535 ±0.005 |
| v3: `place` returns before `throughTyped` | +0.039 | +0.117 |
| v1: returns after `throughTyped` | +0.093 | +0.222 |
| v2: returns after `placeType` | +0.144 | +0.258 |
| cut 1: a `copies` test of the declared field before everything | +0.138 ±0.002 | +0.544 ±0.005 (slower: rejected) |
| cut 2: `placeType` of a type of no parameters uses `lookupDataFieldConst` | +0.155 ±0.002 | +0.528 ±0.004 (not enough) |

The workload's 1,000 `p.fN` (`p: ?P`, 500 Int fields) each pass `through` and are plain data; `through` and
`placeType` + `plainless` cost about 0.05% each there. Cut 3: an object that is itself a view looks up its place's
type first and leaves plain data before `through`; any other object keeps the old order (Trig's places are mostly
left by `through`). Results below.

Cut 3 (pup, 15 rounds, same method; arms built on burst from 274ab1f1a + patch):

| arm | workload | Trig |
|---|---|---|
| head 274ab1f1a on | +0.156 ±0.003 | +0.533 ±0.005 |
| cut 3 on | +0.119 ±0.002 | +0.525 ±0.005 |
| cut 3 off | −0.003 ±0.003 | +0.043 ±0.005 |
| A/A (mainA2) | +0.001 ±0.003 | +0.002 ±0.007 |

RSS: the cut binaries read +0.8% on the workload and +0.11% on Trig with the flag OFF as well (cut 2 the same), so
it is the binary, not the rule; on vs off of one binary: workload 0, Trig +0.07%. Task-clock CIs ±11–19%: noise.
Area + projection_stats green, verify subset 0 reports. Committed on projection as be2a50f9d (cut 2) and
41209f82f (cut 3), merged into rule074 (8ad136ac8). Samples: cost-1215/statc2.out, statc3.out.

### zig.py rerun with the fixed script at 70b3ff74a (burst, flag on, 12-16)
34,370 pairs: 34,235 identical in debug and release; 135 differ in both (path.pas 46, path.res 46, path.mpas 13,
path.mres 13, path.made 13, bp.part 4: the twins that hold a call's result in a temporary); the release root module
equals `rig emit` in all 34,370. Matches the coordinator's run. Script: gate/zr.sh (burst rig-proj/res-70b3ff74a).
