# REPORT (emit and source): bench/text `short` +10.9%, `line` +15.2%

## Verdict
0.7.5 did not change these rows. The gap predates v0.7.4. It comes from the
UTF-8 rune-boundary check on text slices (0.7 item 17, 2026-12-13, shipped in
v0.7.0). That check was meant to run in every build mode. It is not a regression
in search code.

## 1. v0.7.4 (9624b1b38) vs 0.7.5 (daaef69d9): the same on this path
- `rig emit` (no `--release`: emit refuses it, "`--release` applies to run, build,
  and test"). Run through ripsaw with RIG_OUT_DIR set, it writes the whole package.
- Root module guard.zig: identical (183 lines each).
- Package `diff -rq`: only 3 files differ, and none of them is on the path:
  - `__rig_std_prelude.zig:1918`: `List[T].index_of` drops a `readView`/`viewed`
    wrapper. That is the List method, not `String.index_of`.
  - `rig/alloc.zig`: the first segment's huge pages (#1545). The code is Linux-only
    (`builtin.os.tag == .linux and ...`), and it runs once per new segment, not per
    search.
  - `rig/sched.zig`: test code only.
- `String.index_of` -> `find` (std/text.zig), `rig.textSlice`, `runtime.zig`, and
  `rig/std/*`: all identical.
- `git diff v0.7.4 daaef69d9 -- std bench/text`: empty. Nothing in src/ makes the
  emitted Zig depend on release mode, apart from `--pgo`.

## 2. 204d5b5ff (baseline, 11-06) to v0.7.4: two changes
I could not emit this range: there is no 204d5b5ff compiler binary, and the brief
forbids building compilers. So this part comes from reading the source.
1. **The rune-boundary check in text slices (the cause).** Commits ae3fc01ab
   ("WIP: UTF-8 groundwork…") and 64e0756b2 ("…rune-boundary proofs for text
   slices"), both 2026-12-13. `s[o..o+N]` now emits `rig.textSlice`, and it calls
   `textSliceProven`. When both ends fall inside the text, it does a compare of
   `b[1] < n`, two byte loads, two `continues` compares, an OR, and a branch. That
   is about 7 instructions per slice. Both rows slice once per search at an
   arbitrary offset, so no proof applies.
   - short: +7.33 per search. line: +7.44. The two rows rose by the same amount,
     even though their searches differ: line is a 1-byte `findScalar`, short is
     3-byte `many`. That points to the slice they share, not the search.
   - medium-miss: +7 on 2845 is +0.25%, which is in the noise. The long and count
     rows do not slice, so they are unchanged.
   - The 204 guard called `text.find(s[o..o+32], ...)`. At that point textSlice did
     not exist in src.
2. Search refactor: `find` became `findPlain`/`findApart` (preempt section), and
   `many`'s 32-byte step moved into `step(...)`. `search()` itself is identical.
   This cannot explain an equal rise in the 1-byte row.

## Proposed fix (text only)
Not a revert: the check is a deliberate safety guarantee ("panics in every build
mode", CHANGELOG 0.7). Instead:
- Re-baseline guard.txt (`guard.py --update` on the Mac) in a PR that cites
  ae3fc01ab/64e0756b2. Log it in the slow-rows ledger (about +7 instructions per
  text slice).
- Optional forward fix later: a search over a range that does not build the slice,
  such as `index_of(pat, from:, to:)`, or a bench that slices at proven
  boundaries. This needs the owner's call.
