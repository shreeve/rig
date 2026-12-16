# Review of PR #1524 (head dc6acec76): the keeps the header-names rule missed take their `?`

Independent review, 2026-12-16. Builds: the PR head and origin/main c74b92752 (rig 0.7.4), each `zig build` on the Mac
through Ripsaw. The probes, scripts and per-probe verdicts are in `review-probes/` beside this file (`main.txt`,
`pr.txt`, `t-*.txt`, `u-*.txt`, `runs/`).

**Verdict: changes needed (2 Medium findings, 4 Low).** The fix is sound and does what it claims for the four causes, but
the same shapes behind a `for v in <xs`, a `for v in !xs` or an `if !o as v` header still pass bare, and the PR does not
name them as known gaps.

## 1. Soundness: no hole found

20 soundness probes (`p/s*.rig`), each with the `?` placed at the keep or on the header or subject, then a change,
move, reassignment, drop or return of the owner while the view is kept. The shapes covered:

- find/max over an owner, a field (`b.xs`) and a held write view;
- B (`match ?pass_xs(xs)[0]`);
- D (`if mko() as v0` / `match ?v0`, and `while !xs.pop() as v`);
- C (`if !op as v` / `?v`, then `op = …`);
- nested `for v in ?xss` / `v.find`;
- a loop-carried keep (`while`: push, then use last iteration's `k`);
- a task (`work(v)&`, then `!xs.clear()` or `<xs` before `>j`);
- returns (owned parameter, local owner);
- a field store.

Every one is rejected by the loan check on both main and the PR. The same holds for the gap shapes below
(`w/g0*.rig`: change, reassign or clear while kept is rejected).

Runtime: 85 accepted programs ran, each with `RIG_SANITIZE=1` (debug) and with `--release`, and all exited 0 (`runs/`).
They are:

- every offered fix, both placements;
- the over-rejection probes;
- the gap shapes.

The Zig the PR emits for each fixed program (keep `?` and header `?`) is byte-identical to the Zig main emits for the
bare program. 34 programs checked, both placements.

## 2. Completeness

The PR catches every variant I tried that main accepts:

- other consumers: `filter(..).find`, `min`, `min_by`, `max_by`, `take(2).max()`;
- nesting: `find` → `match v` → `w`, and nested `if … as`;
- closures that capture with `!xs` or `<xs`;
- `!@` and `<@` methods;
- loop bodies (`while`, `for`);
- keeps into an array literal, a field, an optional and a return;
- D through `if v0.len > 0`, `if <o as v0`, and `for w in v0`.

Map (`m.get`, `m.values().find/max`, `for v in m.values()`, `for i, v in m`), generic bodies, `reduce`, and
`pass_xs(xs).find` were already rejected on main.

### M1 (Medium): a header over a name that a moving `for` binds is not covered

`for v in <xs` gives `v` what the loop took, just as `if mko() as v0` and `while !xs.pop() as v` do (cause D). Main and
the PR both accept these bare:

- `u/e03`: `for v in <xs` / `match v` / `w =>` / `k = w`
- `u/e06`: `for v in <xs` / `match v` / `w =>` / `j = work(tail(w))&` (the exact D task shape from MISSING-MARKS §3)
- `u/e05`: `for v in <xss` / `if v.find(f) as w` / `k = w` (cause A over it)

Over `if <o as v0` the PR rejects this shape (`u/e08`), so the shape spelled with a `for` gets a different rule. The cause
is in src/check/views.zig `unmarkedIn`: `if (h.marked) return;` comes before the new D branch, and flow.zig:834 sets
`.marked = mode == .write or mode == .move or …` for every `for` that writes `!` or `<`. The `<` there marks a move, not
a view, so the early return skips the D rule. Each shape is sound (a keep that outlives `v` is rejected, `u/e02`).

### M2 (Medium): a header over a `!` header's name is not covered

The rule ("a header that reads … a write view … with no `?` binds names for use") is applied to a local write view:

- `hw = !s` / `match hw` is rejected on main;
- `hw = !xss[0]` / `hw.find(..) as w` is rejected by the PR.

It is not applied when the write view comes from a header. Both main and the PR accept these bare:

- `w/f02`: `if !o as v` / `match v` / `w => k = w`
- `w/f01`: `for v in !xs` / `match v` / `w => k = w`
- `w/f03`: `for v in !xss` / `if v.find(f) as w` / `k = w`
- `w/f07`: `if !o as v` / `if v.find(f) as w` / `k = w`

The `for` cases have the same cause as M1 (`marked`). In `if !o as v` the name is `made` (it has an access), so the new D
branch (`!h.made`) is skipped, and the `.write` case of `unmarkedIn` stops at a write that is not a hidden leaf. The PR's
cause C covers this name only as a branch of a join. Sound in every probe (`w/g01`–`g03`).

Under the owner's principle each of M1 and M2 is the same keep with only the header spelled differently. Neither is in
the PR's "Known gaps" list. Either fix them here or name them there and take them to item 2.

## 3. Over-rejection: none found

- **The 388.** I took main's 388 untagged class 2 rows from the PR's rows file and checked each with both compilers:
  256 want MARK (main accepts, the PR rejects) and 132 want OK (accepted by both). 0 mismatches.
- **Legitimate views, all accepted.** A read-view parameter, a `?@` method returning a find, `vw = ?xs`, `qb.xs.max()`,
  `pass_xs(vw)[0]`, `vw[0..].find`, `xs[1..].find` on a view parameter, `for v in ?xs` / `match v`, `match ?v0`,
  a `|?xs|` closure, a generic view parameter.
- **Plain data and in-statement uses stay accepted.** `List[Int]`, `while !xs.pop()` over Ints, `tail(v).len`,
  `String(v)`.
- **Newly rejected, all consistent with the rule:**
  - nested C (`if c` / `if !op as v` / `v` / `else ?dp`);
  - `match pb(b).xs[0]` with `b` passed bare (B);
  - a find in a `!@` method returning `v`.

## 4. Error text and fixes: correct

Every offered fix compiles, at both placements, for every probe the PR newly rejects. The fixed programs also check
with 0.7.4 (main), as MIGRATING says.

**L1 (Low, already on main).** Over a Map chain (`if m.values().find(f) as v` / `k = v`, and `.max()`), the header
alternative in the message is garbage. `headerMarked` looks back for the word `for` and runs to the top of the file, so
the message quotes the whole file from line 1 up to the header (`q/c06`). The edit, the `?v`, is right. Main prints the
same text. It is not this PR's regression, but it is the same message family.

## 5. Migration tool: correct and safe on what I tried

`tools/migrate-marks.sh`, dry run and then `--apply`, on a git tree of 13 probe files:

- it changed the 11 that need a mark, each with the compiler's own `?`;
- it left the 2 that are legitimate views;
- all 13 check afterwards.

On copies of main's ownership-names.rig.test and the PR's ownership-missing-marks.rig.test, it fixed only main's 3
`test` cases that are now errors (s1_find, s2_call, s2_fld). It left every `fail` case alone (they are KEPT).

The tool does not refuse when it is unsure. It applies the compiler's exact edits, so a wrong edit could only come from
a wrong fixit, and I found none. Note that `--only=view.kept` also makes the older `view.kept` fixes (q/c06 is one main
already rejects). That is harmless, but the docs say "the `?`s 0.7.5 asks for".

## 6. src/check/views.zig

- `keptWriteName` is clear. It is separate from `reportKeptName`, so cause C gets its own message family ("a view of `v`
  is kept here, so it is written `?v`"). That matches the existing typed-binding message (`k: ?P = v`, `t/d05`).
- **L2 (Low).** `h.subject.isKind(.@"while")` ties a spelling rule to the chain lowering ("no header's subject is a
  `while` otherwise"). Name it in a small helper (`chainResult(h)`), or record it in `HeaderName` where the rewrite
  registers it, so a later header form over a `while` cannot inherit it silently.
- **L3 (Low).** The new D line is a four-deep `if … if … if … return` one-liner. It is readable only beside the `.call`
  arm's identical style. `callView(self, n.by.at)` is computed twice in `reportKeptName`.
- The M1/M2 placement issue above is the one substantive code finding: the D branch belongs before the `h.marked`
  return for a move-mode `for`, or `marked` should not be set by `<`.

## 7. Test and label changes

- No safety class gained lines. known.txt adds only class 3 (114, tagged `projection-as-marked`) and class 7 (195). It
  removes 7,537 class 2 lines (the 7,149 `projection` lines and the 388) and 2,441 class 4 lines.
- I spot-checked `lp:slc:idx:asg:none:?-`. Main rejects it the same way ("does not outlive the `match`"), so it is the
  named pre-existing gap.
- The relabels are justified by the projection: `self_*` in a `?@` method, `part_*#?-` over `?ps`, the `tw_view_*` twins,
  and the `ret` rows over a `?` parameter. `self_write` (`!@`) stays MARK.
- **L4 (Low).** views.py `changed(c, r)` now excuses every row whose only difference is a want of MARK→OK or MARK→OWN.
  That makes `--compare`'s "0 rows differ beyond those changed on purpose" partly true by definition for the 7,120.
  Narrow it to the sources and parts the projection names (self, qpar, view, par, cview, sview, twins and `ret`), so a
  generator slip cannot hide in it.

## Not run

- Full test/views (burst is busy, and the PR reports pup runs).
- Trig and loco.
- The full Mac core.

I ran the five touched test files through Swarm (`-q -w 4`), and all passed:

- ownership-missing-marks (39 jobs);
- ownership-missing-marks-off (5);
- ownership-missing-marks-placements (62);
- ownership-names (501);
- projection (108).

## Round 2 (head 4612fa65c)

The probes and results are in `review-probes/`: `pr2.txt`, `main2.txt`, `y/`, `fx2/`, `runs2/` and `compare.log`.

- **Soundness.** All 20 soundness probes and the 4 gap-change probes (`w/g0*`) are still rejected. Runtime: 42 programs
  exit 0 under `RIG_SANITIZE=1` and `--release`. They are the new fixes at both placements, plus the views that stay
  accepted.
- **M1 and M2 are closed.** The following are now rejected, and each offered fix compiles, emits main's Zig for the bare
  program, and checks with 0.7.4:
  - `e03`, `e05`, `e06` and `d02` (M1);
  - `f01`, `f02`, `f03` and `f07` (M2);
  - 7 new variants: `for i, v in <xs`, `for w in v` under `<`/`!`, the name a `match !xs` arm binds, a triple nest, a
    task under `for v in !xs`, and a `w[1..]` keep.

  `heldPlace` now comes before the `marked` return, which is the right place.
- **Still open.** None found. Field, index and `while !o as v` headers over these names were already rejected.
- **Over-rejection: none.** All of these stay accepted:
  - `for v in ?xs` / `match v`, `?v.find`, and `if ?o as v` / `match v`;
  - read-view parameters, `?@` methods and `qb.xs`;
  - plain data, use-only bodies, `!l.push(<v)`, and `v = …` under `!`.

  The 388 still split 256 rejected and 132 accepted.
- **L2 and L3 are fixed**: the `chainResult` helper, the `heldPlace` helper, and `callView` computed once. L1 stays,
  pre-existing.
- **L4 is fixed.** `--compare` gives 0 differ, 9,286 changed on purpose and 7,120 projection. The excuse is now limited
  to the view sources or a `?` in the marks. It is right for gen.py's rows (the projection makes an owned part of a read
  view a view). It is slightly broad: any `?` qualifies, not only one above the level that changed. Acceptable.
- **The 102 oracle rows are justified.** All 102 are `fail` cases of the placements file. They are exactly its 102
  loan-check failures: drop 44, move 22, return 22, change 8, reassign 6. The 12 spelling-only failures are not listed.
  The oracle agrees with the compiler, so the list hides no disagreement.
- **Not run.** Swarm, because Mac load was 12 and burst `all` covers this head.

**Verdict: merge.**
