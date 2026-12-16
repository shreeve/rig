# CORE panel: the read-view projection's wording (Rig 0.7.4)

The owner adopted, for 0.7.4, the rule "A place reached through a read view is itself a read view. Plain data is still copied."
It is spelling only: a projected place `x` means exactly `?x` (same verdict, loans, Zig). Explicit `?` stays legal.

Read (all read-only):
- docs/CORE.md in ~/Data/Code/worktrees/rig/lead073 (main), especially section 2 ("The core, in ten sentences", line ~189) and the header rule (line ~380-430, B+: "When a header reads an owned value with no `?`, the names it binds are for use ...").
- The rule's spec with its clarifications Q0-Q14: [PROJECTION-spec.md](../PROJECTION-spec.md), and the questions they answer, [PROJECTION-questions.md](../PROJECTION-questions.md) (copied from ~/Data/Code/Claude/rig/rig/v1/r073/).
- The results: ~/Data/Code/Claude/rig/rig/v1/r074/projection/DECISION.md and NOTES.md.

Task: write the CORE text the rule needs, as replacement passages for each place in CORE.md that changes (quote the old text, give the new). Keep every tested fact true; mark each new claim *(built)* only if the projection's tests cover it, else list it as needing a test. Keep CORE's voice: short plain sentences, Rig's words (place, read view, write view, owner; never borrow or reference). Also say what in section 2's ten sentences changes, and how B+ (header names over an owner are for use) and the projection read together without contradiction.

Write your full revision to ~/Data/Code/Claude/rig/rig/v1/r074/core-panel/<your-role>.md. Edit nothing else. Reply with at most 300 words: the key sentence(s) you propose and your main concern.

## Synthesis requirement (owner, 2026-12-15)
The two values that look like read views but do not start one must be stated plainly, each with a 2-3 line example and the exact fix:
(1) a name a `for`/`match` header binds over an owner with no `?` (`for p in ps` / `k = p.name`);
(2) the result of a call given an owner (`k = first(rs).name`).
The error in each case must say exactly what to write. Show the owner the examples with the wording.
- Loop case: show the fix at the header too: `for p in ?ps` then `k = p.name` needs no `?` ("Write `?` where a view begins").
- Call case: name the canonical spelling, `first(?rs).name` (the view begins at `rs`) or `?first(rs).name`; say whether both are accepted; the error suggests only the canonical one.
