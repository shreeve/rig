# Rig 0.7.5 item 1: the missing marks

Branch `missing-marks` (worktree ~/Data/Code/worktrees/rig/missing-marks), from main c74b92752. It is committed locally and **not pushed**: the push is held until the owner decides on the points in CHECKPOINT.md (the rejections beyond the 256).

## Commits

1. a6daee982 `test: the missing marks, failing first`.
   - test/rig/ownership-missing-marks.rig.test: a `fail` case per shape A-D, each followed by its marked twin; then the shapes the projection keeps accepted.
   - test/rig/ownership-missing-marks-off.rig.test: runs under `# env: RIG_PROJECTION=0`.
   - test/rig/projection.rig.test: 6 cases for the 284 shapes main already rejects (the permanent regression set).
   - On main, its 20 `fail` cases are accepted.
2. 400a38223 test: two more D siblings, `while !xs.pop() as v` / `match v`, and a keep in a new name.
3. 83114e60a check: the fix, in src/check/views.zig only. projection.zig, accounts.zig and emit are untouched.
   - A and D are handled in `unmarkedIn`:
     - A chain's result (the `while` the rewrite makes) is held as a name its header made.
     - A header over a name that owns or copies what its own header took reads an owner.
   - B is handled in `reportKeptName`: a part of a call's view (`callView`) is not left to the loan check.
   - C is handled by the new `keptWriteName`: the write-view name a `!` header binds, as a branch of a join that is a read view.
   - The existing rule `view.kept` (exact) is used. There is no new name or wording, and no CORE change.
   - ownership-names h98e s1_find, s2_call and s2_fld become `fail` cases. CHECKPOINT point 1.
4. a756ac4ca test/views:
   - The generators want what the projection gives.
   - known.txt is updated.
   - `views.py --compare` counts the relabel apart: 7,120 corpus rows differ only in want, and 0 differ for any other reason.
5. ed948323f tools and docs:
   - `migrate-0.7.py --only=RULES`, and `tools/migrate-marks.sh`.
   - A new MIGRATING-0.7 section, "The keeps 0.7.4 let stand bare (0.7.5)".
   - A CHANGELOG entry under Unreleased.

## test/views, full set (300,907 programs, pup; main against the fix)

Rule on:
- 256 programs are newly rejected, all of them in class2-388.tsv. 0 others are newly rejected, 0 are newly accepted, and there are 0 crashes.
- How the 388 split:

  | Cause | Rejected | Accepted |
  |---|---|---|
  | A | 198 | 89 |
  | B | 51 | 43 (cview) |
  | C | 5 | 0 |
  | D | 2 | 0 |

- 325 already-rejected programs change their message:
  - 212 want MARK: the mark's error now comes before the loan check's.
  - 113 want ANY.

Rule off (`RIG_PROJECTION=0`):
- All 388 are rejected.
- 47 more are rejected, all `vw[0..].find(f) as v` with `vw = ?xs`. With the rule off, main already rejects `for v in vw[0..]` the same way. Details in views-verdicts-diff-off.json.

## Projection corpus (100,247 programs, pup)

- 75 programs are newly rejected. All 75 have `want_proj` MARK (`find` over a write-view parameter or field, `?@`/`!@` self, held write views).
- 0 programs are newly accepted.
- 39 messages change.
- File: projection-corpus-diff.json.

## known.txt (check classes): 18,309 lines become 8,640

Diff: known-diff.json.

- **Class 2: 7,537 to 0.**
  - 7,149 `projection` lines are relabelled OK.
  - Of the 388: 256 are now rejected and 132 are now OK.
- **Class 4: 3,080 to 639.**
  - 2,024 `projection-conflict` lines are relabelled OWN.
  - 131 are now rejected by the mark's error.
  - 94 are relabelled OWN.
  - 78 move to class 7.
  - 114 move to class 3 (102 `projection-as-marked` and 12 `gen-break-after-return`).
- **Class 7: 5,318 to 5,513.** The message offers `?v` where the keep is `tail(?v1)` or `?v.trim()`.
  - 117 come from the 256.
  - 78 come from class 4.
- **Class 3: 1,600 to 1,714.**
  - The 114 have the same verdict as on main and now want OK.
  - They are headers over a temporary slice view (`match xss[0..]`) and part.while's `break` after `return`. Main already rejects them, with and without marks.
- Class 9 and `place`: unchanged.
- The tags `projection` and `projection-conflict` are dropped.

## The offered fix and the Zig

- tools/migrate-marks.sh on the 388, laid out as a tree:
  - It changes 256 files, each byte for byte equal to its twin.
  - It leaves the 132 OK programs untouched.
- `rig emit`, rule on and off, all 256:
  - The bare program on main and the marked program on the fix give identical Zig.
  - The marked program gives identical Zig on main and on the fix.

## Marks the fix adds, rule on: all 0

- std (every .rig), examples/, bench/: `rig check` gives the same errors on main and on the fix, with the rule on and off.
- Docs' examples: the core suite passes. The only failures were the 3 hand tests, now converted.
- Trig 158ae827:
  - Exported with git archive. libtrees was generated in scratch with main's compiler (override).
  - `rig check tools/trig/main.rig`, the 33 modules' `rig check --tests`, and the 19 other .rig files are identical on main and on the fix.
- loco cefee14, which is in the tree:
  - Identical on main and on the fix.
  - Both give the same one error, at walk.rig:435 (`sender.kid()`). It existed before this change and is unrelated.

Rule off:
- Trig: 1 site, src/module/resolver.rig:950, `?c`.
  - With it, main.rig and 11 modules fail `check --tests`.
  - std, examples, bench, loco and the docs: 0.
- Docs: 7 doc failures with the rule off, the same on main and on the fix. They come from 0.7.4 and are unrelated.

## Check cost (Mac, load about 7)

| Workload | Main (instructions) | Fix (instructions) | Change |
|---|---|---|---|
| bench/check guard workload | 1,714,625,709 | 1,714,309,204 | 0.02% fewer |
| Trig `rig check main.rig` (least of 5) | 17,349,692,811 | 17,335,361,211 | 0.08% fewer |

- Scaling exponents are unchanged (1.00-1.02).
- Both differences are noise.

## Teaching sentences

Every new `?` follows from sentence 2.
- In each case the header read an owner, a write view, or an owning name with no `?`, so no read view was established and sentence 3 does not apply.
- The keep is a read view.
- C: the `!` header's name is a write view, and the join is kept as a read view.

## Review

An independent review found no soundness gap and nothing over-rejected beyond the siblings (CHECKPOINT point 2).

Taken from it:
- `writeNameRead` is renamed `keptWriteName`.
- The comments now say "owns or copies", and state that the chain rewrite is the only source of `while` subjects.
- A test for the `while !xs.pop()` sibling is added.

Noted, not changed: with `if !op as v` and `keep = ?dp if c else v`, the message now offers `?v`, where main offered `<v` (both reject).

## Not done / left

- Rejections beyond the 256: the owner decides (CHECKPOINT.md).
- C is narrow: `keep = if c / w / else ?dp` with a local `w = !dp` is still accepted, left to item 2.
- Not run: Trig light and unit gates, loco light gate, burst views-full.
  - Trig and loco check identically, and the change touches only checker diagnostics (no emit).
- Not pushed; no PR.

Scratch: /private/tmp/claude-501/s/323570147689/scratchpad/mm. Cases and generators: cases/.

## Update: owner approval, placement tests, PR

- The owner approved CHECKPOINT points 1 and 2. The lead allowed point 3, which happens only with the projection off.
- dc6acec76 adds test/rig/ownership-missing-marks-placements.rig.test, 61 cases:
  - the bare keep is rejected, and the error offers the fix;
  - the `?` at the keep and the `?` on the header both compile, run clean under RIG_SANITIZE=1, and emit the same Zig;
  - the owner changed, moved or dropped while the view is kept, and the view returned or stored past the owner, are all rejected, with either placement.
- The generator and results are in cases/../ (scratch c3).
- Pushed. PR #1524, head dc6acec765d1857af2952d2a6e9b02b96bc839d7. Not merged.

## Update 2: review fixes (head 4612fa65c)

- 4b28b5138 adds tests first: 77 placement cases for M1 and M2.
  - Without the fix, the 7 bare keeps are accepted.
  - Shapes: `for v in <xs` / `match v`, `for v in <xss` / `v.find`, a task, `if !o as v` / `match v` or `v.find`, `for v in !xs(s)` / `match v` or `v.find`.
- 562d86f02 is the fix.
  - `heldPlace`, checked before a `for`'s `marked`: a header over a name another header bound reads it bare if the name owns what it took or is a write view.
  - `chainResult` helper (L2).
  - `callView` computed once (L3).
- d6cb7817c: `--compare` excuses the projection's relabel only for the view sources (5,821 rows) or a `?` header (1,299 rows) (L4).
- 8663faf81: the oracle's rejections file lists the 102 functions the placement tests make it reject.
- Counts with the new build:
  - test/views full: still 256, and the same 8,640 findings;
  - projection corpus: still 75;
  - std, examples, bench, Trig, loco (copy with walk.rig:435 fixed): 0 new, rule on and off. With the rule off, Trig still has only resolver.rig:950.
- L1 is listed in the PR as a follow-up.
