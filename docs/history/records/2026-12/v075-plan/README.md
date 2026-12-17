# Rig 0.7.5: the plan and its design (as of 2026-12-15)

Copies of the 0.7.5 working papers, taken when 0.7.4 was finished, so
the next lead has them in the repository. [HANDOFF.md](../../../../../HANDOFF.md)
gives the order of work and the open decisions; these give the detail.
The probes they name (`scout-probes/`, `missing-marks/`,
`soundness-probes/`, `usability-probes/`) are in
`~/Data/Code/Claude/rig/rig/v1/r075/`.

The copies were checked against `v1/r075/` on 2026-12-16 and match it,
except for paths and the notes added to PLAN.md (item 1's reconciled
count, item 10's final cost, item 6's link to the copied projection
spec).

| File | What |
|---|---|
| [PLAN.md](PLAN.md) | The owner-approved plan: items 1-10, closing 0.7.x, process, the scout's results, item 1's findings, the design's approval |
| [DESIGN-propagation.md](DESIGN-propagation.md) | Items 2-4 as one design, read-view propagation across value-producing expressions; its first page is the owner's, with six decisions, approved at their defaults on 2026-12-15 |
| [REVIEW-design-soundness.md](REVIEW-design-soundness.md), [REVIEW-design-usability.md](REVIEW-design-usability.md) | The two independent reviews of that design; the design's section 8 answers them |
| [MISSING-MARKS.md](MISSING-MARKS.md) | Item 1: the 388 programs main accepts without the `?` they need, by cause, and their migration |
| [SCOUT.md](SCOUT.md) | Item 9: the 31 rows of earlier handoffs, 23 done, 7 open, 1 obsolete; item 8's finding (sound, by design) |
| [QINT-EXAMPLES.md](QINT-EXAMPLES.md) | A call's `?Int` result is a copy; a kept `?Int` view holds its loan |
| [SWEEP-loop-views.md](SWEEP-loop-views.md) | Item 6: `for x in xs` then `return ?x` over a read view is sound for every `T` (10 element kinds, 5 sources, real frames, sanitizer); the owner approved binding concrete copied elements in place too, so `Int` matches the generic form |
| [REDESIGN-projection-cost.md](REDESIGN-projection-cost.md) | Item 10: where the projection's check cost goes, by site, and the redesign left for later (estimate, floor, and whether it would simplify anything; it would not) |
