# 0.7.5 item 1: the missing marks, before the fix (analysis, 2026-12-15)

Builds: main 236252c0a; origin/projection 70b3ff74a, flag off and `RIG_PROJECTION=1`; ad464bf7a (the head just before
8c179f497), flag on. The Mac only, through mete. Data and scripts: `v1/r075/missing-marks/` (class2-388.tsv,
header-call-284.txt, addmark.py, patch.py, analyze.py, mig20.py, mig20.jsonl, migall.py).

## 1. The two populations

**The 345** are test/views' class 2 ("accepted where the spelling rule should ask for a mark"). They are known.txt's
`2` lines at d1a569c87 (0.7.3's first known.txt). 81ca860fb ("gen.py's header mark of `match pass_xs(xs)[0]` goes on the
subject") added 43 `cview` rows, so main's known.txt has **388**: the 345 plus 43, and none removed.

Rebuilt by checking every `want: MARK` row of the generated set (25,641 of 300,907) with each build:

| build | class 2 (B+ wants) | vs known.txt |
|---|---|---|
| main 236252c0a | 388 | identical |
| projection 70b3ff74a, flag off | 388 | identical (same ids) |
| projection 70b3ff74a, flag on | 7,537 accepted that B+ marks MARK. Under the projection's wants: **328 still class 2** (the 256 below, plus 72 label rows, see the note) | all 388 still accepted |

How the projection's wants were made: test/views' gen.py and twins.py were patched (missing-marks/patch.py). The patch is
r073/proj-review's bplus/patch.py, plus one line for 81ca860fb's clarification 1 (`match vw[0]` over a view). With the
flag on, 7,198 of the 7,537 accepted rows are right by the rule, and 11 are traps the review already relabelled OK.

Note: the 72 label rows are `part.*:own:*:ret:none:--`. Each is `fun f(s: ?List[R]) -> ?String` with
`if s.find(...) as v` / `return v.name`. The `s` here is a read-view parameter, so by Q1 and Q2 `v.name` is a view and
OK is right. The review's twins patch marks every bare header MARK, which is a label error and not a missing mark: the
fix's generator should give these rows OK. (The non-`ret` rows of the same families use a local owner `s` and are
rightly MARK; the flag-on build rejects them.)

**The 355.** No run at ad464bf7a was kept, and the gate's "previous on" baseline is not recorded. I checked every row that
full5 (7a69149d1, flag on) rejects (38,037 corpus rows, the 172 traps and the 260 M1 rows) with an ad464bf7a build,
flag on. **284 rows change to accepted**: 264 corpus rows and 20 M1 rows, with 0 traps.

- Against full4 (8d24183be) the count is the same: 264 corpus and 20 M1. Nothing else moved in between.
- Every one is `MARK>MARK` in the labels, and main rejects every one.
- The list is in header-call-284.txt.
- I cannot account for the notes' figure of 355; 284 is the reproducible set. The remaining 71 may have been counted
  against another baseline.

| family | rows | shape |
|---|---|---|
| bp.pd (B+ `pd` nests) | 120 | `if ps.find(\|q\| q.n > 2) as v` / keep `v.name`, `v.name[1..]`, and nests; the start is a field (30), slice (27), write view (24), owner (22), or call given an owner (17) |
| bp.part.find / .get / .vals | 144 | `s.find(f) as v`, `s.get(1) as v`, `for v in s.values()` over a local owner `List[R]` or `Map[Int, R]`; keep `v.name` and the other parts, every keep but `ret` |
| trapm1 | 20 | find_as, ifas_get, map_vals, match_get, while_as × own, fld, wv, wfo |

## 2. Overlap

**0 rows in both.** 101 of the 388 are in the projection corpus (as `bp.<id>`); the 284 hold none of them.

- **The 345 (main is wrong).** Main accepts them with no mark. They are still accepted with the flag on.
- **The 284 (main is right).** Main asks for the mark correctly. Only the projection, between ad464bf7a and
  8c179f497, let them stand bare. `headerViews` took a call result's parts as a start (`partViews`), and 8c179f497's
  `handsOver(...).kind != .place` stops that.
- **The shared shape.** Both are "a header over what a call returns from an owner read bare binds for use" (B+, Q1).
  The 284 hold object or Map elements (`v.name`, `v.q.name`); class A of the 345 holds text elements.
- **One rule, two code paths.** One path is views.zig spelling, the other projection.zig.

## 3. Causes (all 388), each with a minimal example (checked on main)

| class | rows (345 / 388) | shape | probable path |
|---|---|---|---|
| **A** text from a chain consumer | 287 / 287 | `if xs.find(\|q\| q.len > 2) as v` over `xs: List[String]`, any keep (`k = v`, `v[1..]`, `tail(v)`, `v.trim()`), nests `for v in xss` / `v.find(...)` | views.zig keptName's `ownsViewed(owner, ty)` filter (main :2671, proj :2700) beside the cited :2593 / :2622 test. `find` / `max` are chain consumers (rig.zig `chain_consumers`), and for a `?String` element no unmarked owner survives |
| **B** a part of a call's view result, kept in a name declared before the header | 51 / 94 | `k: ?String = "none"` / `match pass_xs(xs)[0]` / `v => k = v` (also `pass_ps(ps)[0].name`) | readBare marks the place `own` because its root is a call (main :2617, proj :2646); reportKeptName then drops the report for a binding declared earlier (main :2688, proj :2717), which leaves it to the ownership checker, but nothing was made, so nothing is caught |
| **C** a `!` header's name as one branch of a value | 5 / 5 | `keep = if !op as v` / `v` / `else ?dp` (also `match !xs [v, ..] => v`) | the value join's leaves; ties to items 2–4 (mixed branches) |
| **D** a made value's header, nested, kept through a call in a task | 2 / 2 | `if mko() as v0` / `match v0` / `v1 => j = work_text(tail(v1))&` | the made-value (`own`) route of B, through a task's argument |

Evidence for A: `xs.find` and `xs.max()` over `List[String]` are accepted with no mark. `ps.find` over `List[P]`,
`xss.find` over `List[List[Int]]`, `m.get(1)`, `for v in xs.filter(..)` and `match xs[0]` are all asked. Within the fd
families, every bare row whose next step is none, late or sib is class 2, except `ret` keeps, which another error
rejects. Every row with chg, mv, re, loop or drop is
rejected by the loan check, so the loans hold and this is spelling only (no soundness gap; checked with a change after
the keep).

Evidence for B: within the same families, keeps declared inside the arm (`new`, `psh`, `stf`, `tsk`, `ret`) are
reported, 0 of 168 class 2. Keeps declared earlier (`asg`, `ctr`, `fld`, `opt`, `val`) are class 2 exactly when nothing
changes the owner after the keep (76 of 76 none/late).

The exact line for A should be pinned by the builder's failing case first.

## 4. Under 0.7.4 (the projection rule; the flag-on build agrees with every row below)

Of the **345**:

- **89 become correct.** They are legitimately views: a field through a read view, `@xs` in a `?@` method (45) or
  `qb.xs` with `qb: ?Box` (44), all class A.
- **256 still need the fix and an error:**

| kind | rows | sources |
|---|---|---|
| owner | 146 | `xs` 51, `b.xs` 45, `xs[0..]` 50 |
| write view | 54 | `hw = !xs` 49, `!` headers 5 |
| call given an owner | 51 | `pass_xs(xs)`, class B |
| made value | 5 | |
| local handle | 0 | test/views has no handle source; Q3's `hnd` rows are in the projection corpus, not class 2 |

The 43 rows that are not in the 345 (`cview`, a call given a read view) also become correct. **The breaking change is
256 programs**, plus the same shapes in user code.

## 5. Migration: automatic, verified

The rule, as implemented in addmark.py:

1. Take the text the error offers for the keep (`?v0`, `tail(?v1)`, `?v0.trim()`, `?v2[1..]`). It must contain exactly
   one `?`.
2. Remove that `?` to get the bare form B.
3. On the error's line, B must occur exactly once as a whole expression: no identifier character, `.`, `?`, `!`, `<` or
   `+` before it, and no identifier character, `.`, `[` or `(` after it.
4. Put the offered text in its place. Anything else is refused, which means a hand fix.

The tool needs the fixed compiler to offer the keep's `?` first. Today's messages do: "write `?v`, or `match ?…`", and
"so it is written `?v.q.name`".

Checks:

- **Text.** On all 388 rows, the rule's output is byte-identical to the corpus's keep-marked twin, which wants OK. It
  refused 0.
- **Zig.** For all 388 (256 MARK and 132 OK under 0.7.4), the emitted Zig before and after is identical on main and on
  projection with the flag on.
- **Runs.** For 20 rows spread over every source, the debug build with RIG_SANITIZE=1 and the --release build both exit
  0 and print the same output before and after (mig20.jsonl).

Verdict: a `--apply` step in the migrate tool can fix every corpus row automatically, with output proven identical. Where
the offered fix does not occur once on the error's line, the tool should refuse and print the line.

## 6. Permanent regression set (with the fix)

**test/rig/ownership-names.rig.test** (or a new `ownership-missing-marks.rig.test`): one `fail` case per row below,
each with the keep's `?` in the message. Each keep-marked twin goes in as a `test` case with its output.

1. A1: `if xs.find(f) as v` / `k = v` over owner `xs: List[String]`. Also `xs.max() as v`.
2. A2: the same over `b.xs`, `xs[0..]` and `hw = !xs`, with keeps `v[1..]`, `tail(v)` and `v.trim()`. Cover
   `keep: ?String` declared earlier (`asg`), a constructor (`ctr`), `!l.push`, and `j = work(v)&`.
3. A3: nested, `for v in xss` / `if v.find(f) as w` / `k = w[1..]`, and `match mkLxss()[0]` / `[v, ..]` / `v.find`.
4. B: `k: ?String = "none"` / `match pass_xs(xs)[0]` / `v => k = v`. Add `pass_ps(ps)[0].name`, plus a `val`
   (`keep = match …`) and an `opt` keep.
5. C: `keep = if !op as v` / `v` / `else ?dp`, and `match !xs [_, ..v] => v`.
6. D: `if mko() as v0` / `match v0` / `v1 => j = work_text(tail(v1))&`.

These stay accepted with no mark (0.7.4 rule), as `test` cases:

7. `if @xs.find(f) as v` / `keep = v` in a `?@` method.
8. `if qb.xs.find(f) as v` with `qb: ?Box`.
9. `match pass_xs(vw)[0]` with `vw = ?xs`.

**test/rig/projection.rig.test**: 8c179f497 has one case (`s.find` / `v.q.name`). Add one each:

10. `s.get(1) as v` / `k = v.name` over a `Map[Int, R]` owner.
11. `for v in s.values()` over that owner.
12. `match s.get(1)` over that owner.
13. `while … as v` over that owner.
14. A write view `w = !s` in place of the owner.
15. `ps.find` / `v.name[1..]` over a field `b.ps`.

**test/views:**

- gen.py and twins.py take the projection's wants. That is patch.py's five lines, fixing the twins' `ret` rows by giving
  a read-view-parameter header OK.
- After the fix, known.txt has no `2` lines. Today 388 is the expected drop: 256 by the fix and 132 by the wants.
- The class-2 population on these builds is 0 → 256 → 0; the 72 `part.*:ret` rows are a label fix, not a compiler one.

## Notes for the builder

- No soundness issue was found: every class-2 shape that changes the owner after the keep is rejected by the loan check.
- Item 2's panel should see class C. It is a `!` header's name joined with a `?` branch.
