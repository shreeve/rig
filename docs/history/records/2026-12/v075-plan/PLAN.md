# Rig 0.7.5: the language cleanup release (owner-approved 2026-12-15)

Goal: enter 0.8 (std only) with the language, ownership model, grammar and diagnostics in excellent condition.
0.7.x = a clean, coherent systems language; 0.8 = the standard library; 0.9 = freeze, polish, tooling, release readiness.
0.7.4 stays focused (projection rule, safety, cost, independent verification, the use-after-free traps).
Any soundness issue found while investigating a 0.7.5 item is brought forward at once.

Teaching model (fixed): Use a value without a mark. Write `?` to keep a read view. Once established, a read view
flows naturally through subsequent reads. Plain data is copied. No view outlives what it views.

## Items
1. Missing-marks fix (~345 programs that should be asked for a `?`; breaking): with migration assistance (verified
   automatic fixes where possible) and clear upgrade docs. First reconcile the 345 with the 355 wrongly accepted
   rows found in the 0.7.4 gating (8c179f497): overlap, causes classified, permanent regressions kept.
2-4. ONE design problem, by a panel: read-view propagation across value-producing expressions.
   2. mixed owner/read-view branches; 3. `?match`; 4. owned optionals, `??`, `e?`, `catch`.
   Question: can an outer `?` consistently establish read intent across every eligible value-producing expression
   (branching, matching, optional unwrapping, recovery)? Minimize new syntax and special cases; require explicit
   intent where needed; preserve evaluation order; protect every possible backing source; never implicit clone,
   allocation, ownership transfer, or write access. The design and representative examples go to the owner BEFORE
   any new syntax is committed.
5. All outstanding diagnostics: #1507's three Low wordings; generic "copies a T"; the iterator message.
6. All identified false rejections: safe loop g01; projection spec Q6/Q13; and any found since.
7. Reference checker (rig-oracle) corrections: `match ?pass1(?t)[1..]` and others listed.
8. The `?Int` result holding no loan: investigate (started early, during 0.7.4).
9. Verify every outstanding item from previous handoffs (0.7.3 HANDOFF follow-ups (2)-(6), #1499's leftovers, the
   round-031 queue): done, still open, or obsolete, each with evidence.

## Closing 0.7.x
A final independent audit of the whole series: reconcile every deferred item, known regression, soundness concern,
open review finding and unresolved language decision. Rerun the first-try usability exercise and all release gates on
the final source. A clear accounting of anything left outstanding, with the reason for each.

## Process
Failing case first; independent review per PR; gates (core, views-full, Trig unit); no-new-rejections except item 1,
which is the owner-approved breaking change with counts; check cost bar 0.15% measured with noise and CIs.

## Scout results (2026-12-15, SCOUT.md)
- Item 8 is NOT a soundness bug: a call's `?Int` result is a copy by design (CORE §4, SPEC 8572; ReadView(Int) is the
  value); every place a `?Int` is kept as a view holds its loan (58 probes, sanitizer + --release). Closes as
  "documented, sound"; one smaller note: a one-word object's `?W` keeps a loan though Zig holds a copy (over-strict
  maybe, not a hole) -> look at under item 6.
- Item 9: 31 rows, 23 done, 7 open, 1 already 0.8. Added to 0.7.5:
  - item 6: `match` with a literal arm / `.at(3)` on a `?Int` payload rejected ("expected `?Int`, got `Int`").
  - tooling: test/rig.rip buildLauncher still asks `-c 4 --max 1`; the runner does not pass the case name to mete
    (45 GB case); tools/baseline runs `zig build` outside mete.
  - optional: the ~450-line emit.zig cleanup.
  - generator fix: test/views part.while writes `break` after `return` (unreachable code); 24 rows known as
    `gen-break-after-return` (12 class 4, 12 class 9) until fixed.
  - stays 0.8 (owner's earlier calls, to confirm in the final audit): nested closures' exponential check time;
    nested variant patterns ("come later" error).

## Added 2026-12-15 (owner: "Ship 0.7.4 with it, fix in 0.7.5")
10. Projection check cost: bring Trig's `rig check` from +0.53% to <=0.15% vs 0.7.3-era main (per-type "may hold a
    view" answer keyed by the full specialized type, permission after lookup; cheaper `project`). In the slow-rows
    ledger. Same noise/CI method. First in 0.7.5, before items 2-4 build on the rule.

## Added 2026-12-15 (owner relayed another AI's review; owner asked "is any of it still relevant?")
- Definitive ledger of the 31 handoff rows: SCOUT.md rows 1-31 = 23 done, 7 open (6, 11, 26, 27, 28, 29, 30), 1 obsolete
  (row 31: five std items decided for 0.8). In the final audit: each with disposition and evidence.
- Evaluate for 0.7.5 (not 0.8): row 29 nested closures' exponential check time; row 30 nested variant patterns and
  constants in payloads. Scope + recommendation to the owner before placing either if substantial.
- `?Int` copy vs kept view: QINT-EXAMPLES.md; goes into the docs (CORE §4 example) in 0.7.4's docs.
- The final 0.7.x audit includes everything found during 0.7.4 (review findings, gating finds, the slow-rows entry).

## Item 1 findings (MISSING-MARKS.md, 2026-12-15)
- 388 rows main wrongly accepts (the 345 + 43 from 81ca860fb); the 0.7.4 gating's "355" reproduces as 284 rows the
  projection briefly let through (fixed 8c179f497); NO overlap (same shape: header over a call result from an owner;
  text vs objects). Causes: A 287 (`if xs.find(f) as v` / `xs.max()` over List[String]), B 94 (`match pass_xs(xs)[0]`,
  views.zig 2617/2688), C 5 (`!` header name as a branch value), D 2 (made value kept through a call in a task).
  No soundness gap (any later change to the owner is still rejected).
- Under 0.7.4: 89 become correct; 256 still need the fix (owner 146, write view 54, call given an owner 51, made value 5).
- Migration: verified: take the `?` the error offers; output = marked twin on all 388; Zig identical.
- Lead decision: the 72 `part.*` return rows labelled MARK are a generator label question; verify, then relabel OK in
  item 1's PR with its review (test labels, not language).
- Regressions: the 284 go into the permanent set (with the 388's fixed forms).
- Item 6 add (usability review, 2026-12-15): `+cache.get(k)` reportedly keeps a view instead of cloning the record;
  verify first (a `+` that doesn't clone is a meaning bug; loans still checked, so not a memory hole).
- (MOVED INTO 0.7.4 by lead 2026-12-15 later: the cascade suggests a wrong fix; builder suppresses it on rule074) Item 5 add: with the rule on, a generic body that lacks `T: Copy` prints a confusing first error ("cannot make a view
  of `x if x > best else best`" / "expected `?T`, got `T`") before the complete bound hint (`[T: Copy + Ord]`).
  Suppress the earlier error in a body that also gets the bound error, or print the bound first. (0.7.4 shipped with
  the full bound in one run; lead decision 2026-12-15.)

## Owner 2026-12-15: before any AI transition
Finish 0.7.4 -> then: one `main` branch, no worktrees, EVERYTHING documented in clean repo docs, one very clear
HANDOFF.md (the owner may move this work to another AI after the 0.7.4 tag).

## OWNER APPROVED (2026-12-15 21:05, typed in the lead session): "approve the defaults" -> the propagation design's six decisions
1. Adopt the rule (leaf by leaf; unwrapping through a read view is a read; a kept view holds every leaf's loan).
2. Add `?if`, `?match`, `?loop` ("a `?` views what follows it").
3. Every literal is static data; where an owned String is expected, a literal still becomes a String.
4. `+` of a made value takes it (no clone), in or out of a join.
5. In a generic body, a `T` without `T: Copy` joins and unwraps as `?T`.
6. Three PRs (A unwrapping, B joins, C grammar) after 0.7.4's rule is default and after item 10 (cost).
Gates for each PR: every offered fix compiles; nothing accepted today is rejected (except item 1); new spellings emit
the same Zig as the per-branch spelling; independent review per PR.
