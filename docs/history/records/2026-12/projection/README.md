# The read-view projection, Rig 0.7.4 (2026-12-14 to 12-16)

The rule 0.7.4 turns on: a place reached through an established read
view is itself a read view, and means exactly its `?` twin. CORE §2 has
the wording; [v0.7.4's notes](../../../../releases/v0.7.4.md) the
release. This record is how it was decided, built, verified, and what it
costs. The approved spec with its clarifications Q0-Q14
([PROJECTION-spec.md](PROJECTION-spec.md)) and the safety review's
questions they answer ([PROJECTION-questions.md](PROJECTION-questions.md)),
the reviews, the CORE panel, the decision and owner-input pages, the
builder's notes and the drop-views report are copied here (`reviews/`,
`core-panel/`, `NOTES.md`, `DECISION.md`, `OWNER-INPUT-1215*.md`,
`HANDOFF-onepass.md`, `DROPVIEWS.md`). The raw working notes (probes,
gate output) stayed in the lead's notes folder, `~/Data/Code/Claude/rig/rig/v1/r073/`
and `v1/r074/`, outside the repository.

## Decisions

- **12-14, owner:** 0.7.3 ships the generated ownership tests and
  fixes; the projection experiment moves to 0.7.4. Its spec was written
  first ([PROJECTION-spec.md](PROJECTION-spec.md)), and the safety review's corpus
  and traps from the spec, before any code.
- **12-15, the experiment's results** (prototype at 8d24183be, behind
  `RIG_PROJECTION=1`): 14,831 corpus programs main rejected became
  accepted, none main accepted was rejected; 1,982 of Trig's `?` became
  redundant. Cost: Trig's check 2.17% more instructions, as the
  prototype checked each affected statement twice. The default was to
  adopt it if a one-pass build met the 0.15% bar and CORE's wording went
  through the expert process.
- **12-15, the owner's direction** on the wording: "Express read intent
  once along each ownership path"; "A kept read view has one `?`
  between it and its owner" (a panel expert's line); joins by a general
  rule for control flow, not an exception for `if`; iterating a
  collection of read views keeps them read views.
- **12-15, CORE panel** (five experts: purist, writer, veteran,
  engineer, intent; synthesis and the lead's final pass), four
  decisions, all approved at their defaults: (1) the wording of CORE §2,
  landing with the rule on by default; (2) drop the Cell-value exclusion
  (nothing reaches inside a cell, in any spelling); (3) a bare join of an
  owner and a read view stays a type error in 0.7.4 (now 0.7.5 item 2);
  (4) accept both `first(?rs).name` and `?first(rs).name`, teach the
  first, and have errors offer it only where the two are equal.
- **12-15, cost:** Trig 0.53% over main against a 0.15% bar (0.515%
  at the final compiler, [Cost](#cost)). Owner:
  "Ship 0.7.4 with it, fix in 0.7.5" ([slow-rows row 9](../../../../internals/slow-rows.md)).
- **12-15, owner, after:** one `main`, no worktrees, everything in the
  repository's docs, before work moves to another AI after the tag.

## Design

Each place the rule reaches is rewritten in the tree as the `?x` a
programmer could have written, the statement's facts are rolled back,
and the statement is checked again, so the loan check, lowering, and
emit only ever see the twin. The one-pass build (12-15) writes the `?`
during the first check instead of checking twice.
`RIG_PROJECTION=0` turns the rule off; `RIG_PROJECTION_VERIFY=1` checks
each projected place against the twin; `RIG_PROJECTION_STATS=1` prints
each `?` the rule makes redundant, which `tools/drop-redundant-views`
removes.

## Evidence

At 70b3ff74a, on burst, all green:

- **Corpus,** 100,247 programs written from the spec: 0 new rejections,
  14,837 newly accepted; with the rule off, equal to main. 292 labels
  the spec got wrong were corrected and confirmed by the reviewer on a
  seeded sample (`tools/corrections.json`).
- **Traps,** 172 hand-written (11 from the review) and 260 more (m1): 0
  new rejections, 33 and 72 newly accepted.
- **run.py:** 62,210 accepted programs built debug with the sanitizer
  and `--release`: 0 failed, 0 printed differently from their twin.
- **zig.py:** a bare form and its `?` twin behave identically; their
  generated code is identical except where the twin holds a call's
  result in a temporary first (34,235 of 34,370 pairs identical; 135
  differ, in debug and release alike). An earlier "release identical
  in all pairs" was void: its release arm compared two copies of a
  usage error, and was fixed 12-15.
- **Examples and bench:** 0 verdict changes; one known Zig difference.
- **Suites:** core with the rule off green; views-full 10,882, 0 new,
  0 gone; core with it on, only the expected spelling cases; Trig's
  light gate with it on green (131 jobs).

## Reviews

All independent, with probes run under the sanitizer and `--release`;
the reports are in [reviews/](reviews/).

| Review | Head | Verdict | Findings and outcome |
|---|---|---|---|
| The prototype | 5dac6c05b | no unsoundness | M1: a Map loop's value names took no mark over an owner (fixed, badc095dc); M2, a false rejection the fix made (fixed); L1 message (fixed) |
| The one-pass build | d392220d9 | no unsoundness; 189 probes | H1-H3: three new rejections of code 0.7.3 accepts (`$plain(T)` branches, a header through a made value, a `Cell[List[T]]` `get`): fixed in 4ec6d3098, 6e9c2216d, 1712f293a; M1: a bare join a callee keeps took no `?` (fixed, 70b3ff74a) |
| #1510, `.len` of a read view of a String | 384a4c73a | CLEAR | an emit bug the experiment found on main; merged as dfb9f1643 |
| #1511, generic optional views | 2545eb23b, bfa36c722 | NOT CLEAR, then CLEAR | HIGH: a pointer-held name returned into a generic `(?T)?` stopped building (fixed 124229d0b); MEDIUM: strict optionals (fixed); merged as 236252c0a |
| The final review: rule074 (the rule on by default) and `tools/drop-redundant-views` | 61000565b; 7a85dec2b, 950dfa83f | CLEAR | [M1](reviews/REVIEW-final.md#m1-the-oracle-accepts-a-generic-body-that-returns-a-match-binding-viewing-a-local-this-predates-1f0fe9331): the oracle accepts a generic body returning a `match` binding that views a local (0.7.5 item 7); M2: once the tool has run on std, `RIG_PROJECTION=0` stops working (fixed: the tool puts back any file whose edit fails the `RIG_PROJECTION=0` check); L1-L3 |

## Cost

`rig check` instructions against main 7a571aa52, on pup P-core 6, 15
interleaved rounds with an A/A arm, mean and 95% confidence interval
([machines.md](../../../../internals/process/machines.md), "Timing on pup"):

| Arm | Trig's checker | bench/check workload |
|---|---|---|
| A/A (main again) | 0.000 ± 0.006% | 0.001 ± 0.003% |
| rule off, 70b3ff74a | 0.042 ± 0.006% more | 0.004 ± 0.003% fewer |
| rule on, 7a69149d1 (start) | 0.803 ± 0.009% more | 0.155 ± 0.003% more |
| rule on, 70b3ff74a | 0.530 ± 0.008% more | 0.159 ± 0.003% more |
| rule on, after the plainless cut (rule074) | 0.525 ± 0.005% more | 0.119 ± 0.002% more |

About 18 ms of Trig's 3,762 ms check; peak RSS 0.22% more. Where the
rest goes and how to cut it (a per-type answer to "may this hold a
view", keyed by the full specialized type) is 0.7.5's item 10.

**The final figure,** measured again at 3ef47bb5a (rule074's last
compiler change; v0.7.4's compiler is the same) against main 42dce1f74,
the base it merged onto, the same way: **Trig's checker 0.515 ± 0.005%
more, the workload 0.128 ± 0.004% more**; task-clock 1,888 ms against
1,881 ms, within noise; peak RSS 0.08% more. With `RIG_PROJECTION=0`:
0.044 ± 0.006% and none. This is the figure the CHANGELOG, the slow-rows
ledger and HANDOFF give ([cost/final/](cost/final/an.txt): runs and
analysis).

**0.7.5 item 10** cut it, and fixed the emitted code (slow-rows row 9b), in one PR. The owner accepted the rest on 2026-12-16. The figures are in [slow-rows rows 9 and 9b](../../../../internals/slow-rows.md); the runs are in [cost/item10/](cost/item10/README.md); and the breakdown and redesign are in [REDESIGN-projection-cost.md](../v075-plan/REDESIGN-projection-cost.md).

`cost/stat.sh N` ran the rounds (`cost/stat-runs.txt`: label, binary,
rule on or off, input); `python3 cost/an.py cost/stat.out` prints the
table from the kept samples.

## Tools kept here

Each script's first lines give its arguments; they shard by
`RIPSAW_INDEX` of `RIPSAW_COUNT` ([gates.md](../../../../internals/process/gates.md),
"The projection gates", which also names `tools/proj-corpus`, the
Corpus gate's driver).

| File | What |
|---|---|
| `tools/proj.py` | writes the corpus: one JSON row a program, with `want_now`, `want_proj`, its `?` twin, and whether the two are one program |
| `tools/traps.py`, `tools/traps.jsonl`, `tools/traps-m1.jsonl` | the hand-written traps (172) and the second set (260) |
| `tools/chk.py` | `rig check` of every row |
| `tools/judge.py`, `tools/corrections.json` | each row's verdict against its label, by class (0 crash, 1 accepted where it must not be, ... 9 a pair that disagrees), with the confirmed corrections |
| `tools/run.py` | builds and runs accepted rows, debug with the sanitizer and `--release` |
| `tools/zig.py`, `tools/zsum.py` | compares each pair's Zig, debug and the real release package, and sums it |
| `tools/vchk.py` | `RIG_PROJECTION_VERIFY=1` over rows |
| `cost/` | the cost rounds' script, runs, samples, and analysis |
| `release-tag.sh` | how v0.7.3 was merged, tagged, and published ([release.md](../../../../internals/process/release.md)) |
| `tools/sanity.py` | the sanity run on v0.7.2: adds each row's `today` verdict and marks the pairs that test nothing (`drop`) |
| `tools/bplus/` | the 0.7.2 reviewer's B+ generators (`gen.py`, `twins.py`, `loops.py`, `traps.py`) that `proj.py` runs for the `bp.*` and `bptrap.*` rows, already patched by `patch.py` (kept to show the change) |

### The corpus

The corpus (100,247 rows, 3.2 MB gzipped) is attached to the
[v0.7.4 release](https://github.com/shreeve/rig/releases/tag/v0.7.4)
as `projection-corpus-v0.7.4.jsonl.gz`, with its checksum:

```
c03dd70fffaf3327accde8dc1d58a47c141a86e8aee04eb78cebe23c8f09b883  projection-corpus-v0.7.4.jsonl.gz
```

Retrieve and verify it:

```sh
gh release download v0.7.4 --repo shreeve/rig -p 'projection-corpus-*'
shasum -a 256 -c projection-corpus-v0.7.4.jsonl.gz.sha256
```

Regenerate it from `tools/` (any machine with Python 3; the generators
are seeded, so the output is the same each time). Write outside `tools/`,
whose `traps.jsonl` is a different, committed file:

```sh
mkdir -p /tmp/corpus && python3 proj.py /tmp/corpus/corpus.jsonl && python3 traps.py /tmp/corpus/traps.jsonl
cat /tmp/corpus/corpus.jsonl /tmp/corpus/traps.jsonl > /tmp/corpus/all.jsonl
```

That gives the same 100,247 rows, in the same order, with the same
`id`, `fam`, `src`, `want_now`, `want_proj`, `twin`, `equiv`, `line`,
`fix`, `nofix`, `nrep`, `q` and `why` (checked on 2026-12-16). Two kinds
of field come from running a compiler, not from the generators:

- `today` and `drop`: `chk.py` with a v0.7.2 `rig`, then `sanity.py`,
  as `proj.py`'s first lines show.
- `out` on 75 trap rows: what each accepted trap printed under v0.7.2,
  recorded once from a `run.py` pass. No script writes it back; take it
  from the published file.

The essential cases also live in the suites: the traps in
`tools/traps.jsonl` and `tools/traps-m1.jsonl`, the projection's own
tests under the repository's `test/`, and test/views' permanent rows.
