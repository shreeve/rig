# inline-count: the inlining-count fix for slow-rows row 9b (work in progress, stopped 2026-12-16)

The required follow-up to #1526, needed before 0.7.5 ships. Patch: `inline-count-wip.patch`, taken against proj-cost 1bcc147ab. It applies cleanly to that commit; the later 9766d6369 touches only emit/test/docs.

## Design

`accounts.zig` `Bare` keeps one walker, unchanged. Only bodies that hold a projected read walk a copy of their LIR. Lowering marks those bodies: `lir.Func.projected` is set in `lower.zig` `op`.

In the copy:
- **Arguments.** An argument read in place becomes the place. That covers `takesInPlace` (clone, comparisons, `as`, template, print/String calls), and the projected read under any coercion.
- **Match subjects.** A `match` subject becomes the place, in both the `.choice` expr and the `.match` step.
- **What the count leaves out (`uncounted`).** Each remaining coercion of a projected read is not counted, and neither is a projected read that is a method's self (`SemContext.isSelfSigil`, re-added).
- `ownerFrame` stores `ops - uncounted`.

## Done

- Trig's rule-on release Zig equals rule-off, except the 4 temporaries whose drop does nothing. All functions have the same `inline` status.
- Rule-off `rig check` cost is level with #1526: 0.034-0.053% vs 0.041-0.050%.

## Left

1. **Rule-on check cost is too high.** It is 0.595%, against #1526's 0.488% (3 rounds). The bare3 probe (does the copy work, then discards it) costs the same, so the rewrite work itself is the cost (~15M instructions). Ideas:
   - one pass that subtracts the uncounted count as reads are passed, in place of the passed bitset and second scan;
   - dupe `exprs` lazily, only on the first rewrite;
   - share one copy between `ownerFrame` and `inlineFrame`;
   - or record the sites in lowering.
2. **The Compiler runtime check is unmeasured.** Trig was built with rig-bare, but the run failed: `rtstat.sh` sent `perf stat` output into the program-output file. Fix: `perf stat -o FILE`.
3. Tests: a `test/cli` check that rule-on emit equals rule-off emit on bench/shared and the projection tests.
4. Docs: REDESIGN "What landed" is written in the patch. Slow-rows 9b still needs its update.

## Done means

- Trig's rule-on release Zig equals rule-off, except the 4 no-op drop temporaries.
- Compiler release-check instructions, rule on vs off, are within noise: 15 rounds, A/A arm, 95% CIs.
- `rig check` cost, rule on and off, is no worse than #1526's: Trig on 0.483 ± 0.009%, off 0.041 ± 0.011%; workload on 0.129 ± 0.002%.
- Mac core and views are green.
