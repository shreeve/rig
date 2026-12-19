# Rig 0.7.5: the plan, its design, and its investigations (as of 2026-12-16)

Copies of the 0.7.5 working papers, taken when 0.7.4 was finished, so
the next lead has them in the repository. [HANDOFF.md](../../../../../HANDOFF.md)
gives the order of work and the open decisions; these give the detail.
The probes they name are in `probes/` (`scout-probes/`, `missing-marks/`,
`soundness-probes/`, `usability-probes/`, `sweep-loop-views-probes/`),
copied from the previous lead's notes folder (`v1/r075/`; a path written
`notes:` points there; on the owner's Mac that folder is
`misc/agents/rig/` in the main checkout, git-excluded); the 2026-12-16 investigations keep their probes
and patches beside their pages (`closures/`, `fix5/`, `item10/`, `item1/`).

The copies were checked against `v1/r075/` on 2026-12-16 and match it,
except for paths and the notes added to PLAN.md (item 1's reconciled
count, item 10's final cost, item 6's link to the copied projection
spec).

| File | What |
|---|---|
| [PLAN.md](PLAN.md) | The owner-approved plan: items 1-10, closing 0.7.x, process, the scout's results, item 1's findings, the design's approval |
| [ACCEPTANCE.md](ACCEPTANCE.md) | What "done" means for each remaining item, in HANDOFF's order: scope, the failing cases and gates, the docs to change, the bars and how they are measured |
| [DIAGNOSTICS.md](DIAGNOSTICS.md) | Item 5: every outstanding error-message problem, with its reproduction and source, and whether it belongs in 0.7.5 |
| [DESIGN-propagation.md](DESIGN-propagation.md) | Items 2-4 as one design, read-view propagation across value-producing expressions; its first page is the owner's, with six decisions, approved at their defaults on 2026-12-15 |
| [REVIEW-design-soundness.md](REVIEW-design-soundness.md), [REVIEW-design-usability.md](REVIEW-design-usability.md) | The two independent reviews of that design; the design's section 8 answers them |
| [MISSING-MARKS.md](MISSING-MARKS.md) | Item 1: the 388 programs main accepts without the `?` they need, by cause, and their migration |
| [SCOUT.md](SCOUT.md), `item9/` | Item 9: the 31 rows of earlier handoffs, 23 done, 7 open, 1 obsolete; item 8's finding (sound, by design); section C, the 7 open rows on main 2026-12-19 (5 done, 30 in part, 28 the lead's call) with probes in `item9/probes/` |
| [QINT-EXAMPLES.md](QINT-EXAMPLES.md) | A call's `?Int` result is a copy; a kept `?Int` view holds its loan |
| [SWEEP-loop-views.md](SWEEP-loop-views.md) | Item 6: `for x in xs` then `return ?x` over a read view is sound for every `T` (10 element kinds, 5 sources, real frames, sanitizer); the owner approved binding concrete copied elements in place too, so `Int` matches the generic form |
| [ORACLE-GAPS-076.md](ORACLE-GAPS-076.md) | Item 4: views-full compared with the oracle both ways (2026-12-18): Rig accepts nothing the oracle rejects; 563 real violations the oracle misses in 8 families (one example each), the open oracle gaps for 0.7.6; the loop-rule and known-limit rest |
| [causes/CAUSES.md](causes/CAUSES.md) | The 0.7.5 release's breakdown, by underlying cause, of the 563 oracle blind spots and the 792 over-strict rejections views-full keeps (2026-12-18): each cause labelled conservative rejection or verification limitation, with a safety rating; full inventories `oracle-blind-563.tsv` and `rig-strict-792.tsv`, and the probes |
| [CLOSURES-root-cause.md](CLOSURES-root-cause.md), [CLOSURES-sites.md](CLOSURES-sites.md), `closures/` | SCOUT row 29: why nested closures check in exponential time, its architectural lesson, every site that re-checks a subtree, the fix options; and a found bug (a closure's argument-type cache) |
| [CLOSURES-fix.md](CLOSURES-fix.md) | Items 2 and 3 as built: what a closure body's check keeps, the variants tried, the memo of quiet closure checks, and their measurements and gates |
| [NESTED-VARIANTS.md](NESTED-VARIANTS.md) | SCOUT row 30: constants in payloads (straightforward, 3-5 h) and nested variant patterns with fields (not low-risk; 0.8) |
| [REDESIGN-projection-cost.md](REDESIGN-projection-cost.md) | Item 10: where the projection's check cost goes, by site, and the redesign left for later (estimate, floor, and whether it would simplify anything; it would not) |
| [INLINE-COUNT-status.md](INLINE-COUNT-status.md), `item10/` | 0.7.5's release blocker: the inlining count's fix, its design, its unfinished patch, and #1526's review |
| [FIX5-report.md](FIX5-report.md), `fix5/` | Slow row 3: fix4, fix5 and the 2 MiB-half variant, their patches, and the plan to measure them on matched hardware |
| [release-gates/RELEASE-GATES.md](release-gates/RELEASE-GATES.md) | 0.7.5's release gates: the actor tests' abort and its review, concurrency-isolate.024's timeout, and the bench guards, each with its report |
| `item1/` | Item 1 (#1524): the builder's report, the owner's checkpoint, and the two review rounds |
