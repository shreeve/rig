# 0.7.4 projection: the owner's decision (2026-12-15)

The rule: "A place reached through a read view is itself a read view. Plain data is still copied."
Branch origin/projection 8d24183be, behind RIG_PROJECTION=1. No PR, no CORE or doc edits.

## What it gives
- 14,831 corpus programs main rejects become accepted; none that main accepts is rejected.
- In Trig, 1,982 written `?` marks become redundant (none removed).

## Evidence that it is sound
- Spec-first corpus (100,247 rows, written before the code) and 161 + 260 traps: no program reads freed or changed memory (class 0/1 = 0), with 292 confirmed label corrections (reviewer's seeded sample).
- Every accepted program run in debug + sanitizer and --release; every bare form prints, and emits, what its `?` twin does.
- Independent review, 3 rounds: CLEAR on soundness. M1 (a missing `?` accepted) and M2 (a false rejection) found and fixed; L1 message fixed.
- Flag off = main: core GREEN, views-full 0 new / 0 gone, corpus byte-identical.
- Design: each projected place is rewritten as the `?x` a user could write, then rechecked, so loans, lowering and emit only ever see the twin.

## Cost
| `rig check` instructions vs main | flag off | flag on |
|---|---|---|
| bench/check workload | -0.30% | +0.52% |
| Trig's checker | +0.06% | +2.17% |
The prototype checks each affected statement twice. Meeting the 0.15% bar needs a one-pass build (write the `?` during the first check).

## Decisions (defaults first)
1. Adopt the rule in 0.7.4? Default: yes, on two conditions: the one-pass build meets 0.15% on Trig, and CORE's wording goes through the 4-7 expert process. No means it stays an experiment and 0.7.4 ships without it.
2. If adopted, remove Trig's 1,982 redundant marks? Default: no; they stay valid, and Trig removes them when it likes.
3. The missing-marks fix (345 programs, adds errors), tied to this: default: decided after 1, with the counts under each answer.
Spun off already: #1510, the emit bug the experiment found on main (CLEAR, gates GREEN), merging after the v0.7.3 tag.
Details: NOTES.md here; review: v1/r074/review/REVIEW-projection.md.
