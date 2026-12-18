# Rig 0.7.5: the language cleanup release (owner-approved 2026-12-15)

Goal: enter 0.8 (std only) with the language, ownership model, grammar and diagnostics in excellent condition.
0.7.x = a clean, coherent systems language; 0.8 = the standard library; 0.9 = freeze, polish, tooling, release readiness.
0.7.4 stays focused (projection rule, safety, cost, independent verification, the use-after-free traps).
Any soundness issue found while investigating a 0.7.5 item is brought forward at once.

Teaching model (fixed): Use a value without a mark. Write `?` to keep a read view. Once established, a read view
flows naturally through subsequent reads. Plain data is copied. No view outlives what it views.

## Items
1. Missing-marks fix (~345 programs that should be asked for a `?`; 388 on main since 81ca860fb, 256 still under 0.7.4's rule: MISSING-MARKS.md; breaking): with migration assistance (verified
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
6. All identified false rejections: safe loop g01; projection spec Q6/Q13 ([PROJECTION-spec.md](../projection/PROJECTION-spec.md), Clarifications); and any found since.
7. Reference checker (rig-oracle) corrections: `match ?pass1(?t)[1..]` and others listed.
   - Final review M1 (0.7.4): a generic body returning a `match` binding read in place over a view of a local
     (`lv = ?l; match lv.o`, `?(a if c else ?l).o`, `getw(?l).o`; probes g13/g05/r01) is accepted by the oracle; carry
     the view's loans into the `return`, then drop the 3 ref-gap lines and add `# oracle: pick reject` verdict tests.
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
  - stays 0.8 [superseded 2026-12-16: closures fix (a) and payload constants go into 0.7.5; see the end] (owner's earlier calls, to confirm in the final audit): nested closures' exponential check time;
    nested variant patterns ("come later" error).

## Added 2026-12-15 (owner: "Ship 0.7.4 with it, fix in 0.7.5")
10. Projection check cost: bring Trig's `rig check` from 0.53% more (final: 0.515 ± 0.005% at 3ef47bb5a vs main 42dce1f74, slow-rows row 9) to <=0.15% vs 0.7.3-era main (per-type "may hold a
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
- Item 10 add (2026-12-15): when RIG_PROJECTION=0 (the one-release off switch) is removed in 0.7.5, rerun
  tools/drop-redundant-views: the 47 marks kept in 0.7.4 (std 29 incl. prelude.rig's `?@t.get(k)` family, SPEC 5,
  CORE 2, design/apis 3, learn/08-apis 4, bench shared/par-push 4) were kept only so the rule-off build still checks.
- Item 6 add (2026-12-15, probes in scratchpad side/): `for x in xs` over `xs: ?[3]T` then `return ?x`:
  main ACCEPTS at generic `T: Copy` (emits |*x|, sound) and at a resource P, but REJECTS at concrete Int
  ("cannot return a view of `x`, which belongs to this function"). The oracle rejects the generic one.
  Lead recommendation to the owner: x names the element in place; bare use copies plain data; `?x` keeps a view of
  the element (like `?xs[0]`). Non-breaking (newly accepts Int), Int = generic = resource; oracle follows.
  Alternative: make the generic reject like Int (breaking). Owner decides.
  SWEEP (SWEEP-loop-views.md, 2026-12-15): verdict (b) SOUND for every T. Typecheck makes `x` a copy at generic and
  Int alike; lower.bindsInPlace (src/lower.zig ~3908) binds a read loop in place when the body writes `?x`, the header
  didn't make the source, and moves(bound) == .depends (only a type parameter passes); emit (|*x|) and ownership
  (in_slot) read that one IR decision. Tested 10 element kinds x 5 sources, real frames (recursion, function values),
  stack clobbered, debug+release+sanitizer, main and rule074. Header-made/owned/local/handle/!it sources and
  `x = xs[0]` correctly rejected. Proposed (owner): bind concrete Copy elements in place too (SPEC row + oracle);
  oracle strictness does not block 0.7.4 (logged).
  OWNER APPROVED (2026-12-15 22:49, typed in the lead session: "approve the default"): in 0.7.5 (item 6), bind concrete Copy
  loop elements over a read view in place too, so `for x in xs: return ?x` is accepted at Int as it is generically;
  bare use still copies plain data; update the SPEC table row and the oracle to match. Non-breaking.

## Owner 2026-12-16 (relayed review, owner asked to follow it)
- Item 1 target: with the rule on, reject the 256; keep the 132 (89 + 43 cview) accepted, with regression tests.
- Every newly required `?` must be explainable from the three teaching sentences (kept exactly).
- Report the marks item 1 adds in std, docs, bench, Trig, loco; items 2-4 report the marks `?if`/`?match`/`?loop` remove.
- Objective: the smallest number of explicit marks that makes consequential ownership decisions visible and predictable.
- Do not reopen the fundamental design.

## OWNER APPROVED 2026-12-16 (pasted in the lead session): item 1's two defaults
1. The three hand tests (ownership-names h98e s1_find / s2_call / s2_fld) become `fail` cases.
2. Siblings of D stay rejected, tested, with a MIGRATING line.
Plus: positive and negative regression tests for both cases, including both legitimate placements of `?` (`?v` at the keep
and `?` on the header/subject); confirm neither placement lets a kept view outlive its owner.
Principle (owner, for all of 0.7.5 and after): "The complexity of an expression should never change the ownership rules
governing it." Nesting, intermediate calls, pattern matching and control flow all obey the same underlying principles.

## OWNER DECIDED 2026-12-16 (pasted in the lead session): item 10 = option 2
Land the checker cuts and the row 9b runtime fix; accept the remaining ~0.47% check-instruction cost in the slow-rows
ledger, subject to the final 15-round measurement with CIs, no meaningful wall-clock regression, no generated-code
penalty. Before closing the redesign question: say whether it would materially simplify the architecture, improve
correctness, reduce maintenance, or make items 2-4 substantially easier; if so, present that case separately; otherwise
document the opportunity and proceed. 0.15% stays an aspiration. Verify items 1 and 10 together (both edit views.zig);
reconcile the loco failure (pre-existing walk.rig:435 on main) with the clean count.
Principle: "relentless about performance without becoming prisoners of arbitrary performance thresholds. Prioritize
correctness, simplicity, predictable ownership semantics and the performance of the programs our users actually run."

## OWNER 2026-12-16 (pasted in the Rig coordinator's session, relayed verbatim; release upload awaits his direct OK here)
"Approve all three defaults, with these clarifications.
1. Estimate both independently. Prioritize eliminating exponential checking behavior in nested closures. I'd like to
understand its root cause and the architectural implications, even if the complete fix is deferred. Include nested
variant patterns in 0.7.5 if straightforward and low-risk.
2. Measure fix5 against both the current baseline and fix4 using matched hardware and workloads. Evaluate memory
savings, execution time and confidence intervals together.
3. Attach the projection corpus to the v0.7.4 GitHub release. Include a SHA-256 checksum and document how to
regenerate, retrieve and verify it. Retain the generator and essential regression cases in the repository.
Continue with items 1 and 10 as planned.
Our goal is to finish 0.7.x with a clean, coherent and thoroughly verified foundation. Avoid expanding the scope
unnecessarily, but take genuine architectural weaknesses seriously."
Also: a write-up of the nested-closure root cause and the architectural lesson, for a future compiler design.

## OWNER 2026-12-16 (typed in the Rig coordinator's session, relayed): #1526 "Merge, then fix"
Merge #1526 (item 10 cuts + clone/compare/hash emit) on the usual bar; it makes checking faster and does not add to the
generated-code cost main already has. Then the no-cost inlining-count fix (one walker, a rewritten LIR copy for bodies
holding a projected read) as a follow-up.
### RELEASE BLOCKERS for 0.7.5 (the release may not ship until each is done)
- [ ] Inlining-count fix: Trig's rule-on release Zig equals rule-off (but the 4 no-op drops); Compiler release-check
      instructions rule on vs off within noise (slow-rows 9b closed).

## Status at the hand-over (2026-12-16, the owner moved the project to another machine and AI)
- Item 1 (missing marks): landed, #1524.
- Item 10 (cost): #1526 (cuts, emit of projected clones/compares/hash, the `Tok.eof == r.name` fix). The owner accepted
  the remaining ~0.48% check cost (option 2), 0.15% kept as an aspiration.
- RELEASE BLOCKER, open: the inlining count ([INLINE-COUNT-status.md](INLINE-COUNT-status.md), patch in item10/).
- Closures (row 29): [CLOSURES-root-cause.md](CLOSURES-root-cause.md), [CLOSURES-sites.md](CLOSURES-sites.md);
  includes a found bug (a per-node argument-type cache not cleared inside a closure: `rig check` passes, the build
  fails internally). Fix (a) is 4-6 h; the owner approved it on 2026-12-16 (below). Nested variants and payload constants (row 30):
  [NESTED-VARIANTS.md](NESTED-VARIANTS.md) (constants: yes, 3-5 h; nested patterns with fields: 0.8).
- fix5 vs fix4 (slow row 3): not measured on matched hardware (pup's huge pages fragmented):
  [FIX5-report.md](FIX5-report.md), patches in fix5/.

## OWNER APPROVED 2026-12-16 (typed in the Rig session: "Approve the defaults")
1. Nested closures: fix (a) goes into 0.7.5, if Trig's `rig check` is no slower.
2. Constants in variant payloads (`.circle(K)`) go into 0.7.5; nested variant patterns with fields wait for 0.8.
3. Item 1's cause C (`w = !dp` used as a branch) is rejected in the join PR, with the `?` fix-it.
4-6. #1527: its rules.md changes (the "Owner's principles" section) approved; its two principles stay in rules.md,
     not CORE.md; the panic-drops decision stays in the backlog until it is built.

## OWNER APPROVED 2026-12-18 10:54 (typed in the lead session: "approve the defaults", for OWNER-1218 items 1-7)
1. CORE text for 7a and 7b (#1562, #1563) and for `_ = w` (decision 5, built after PR A): approved; the PRs merge when their gates are green.
2. CORE text for PR A (#1567): approved; A merges only after its re-review passes.
3. Join split: spelling must not matter (rule 2), in PR B, with a census first and a MIGRATING line; back to the owner if more than a handful of programs change.
4. Range search `index_of(pat, from:, to:)`: in 0.8's std work, not 0.7.x.
5. Ripsaw holds a task until the disk has room for it (`run --disk-need`, Ripsaw 0.4.1); rig.rip passes it.
6. The 12-17 technical-debt list: all six items go into the plan to 1.0, after 0.7.6 (ROADMAP, "The way to 1.0").
7. A bare `-<literal>` passed as a view argument becomes static like `<literal>`, in a later 0.7.6 PR (an emit check and one test flip).
