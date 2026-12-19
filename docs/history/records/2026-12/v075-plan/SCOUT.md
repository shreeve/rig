# 0.7.5 scout: items 8 and 9 (2026-12-15)

Main = 236252c0a (#1511 merged), built fresh in worktree scout075 (`rig 0.7.3`). Every probe: `rig check`, then
`RIG_SANITIZE=1 rig run` and `rig run --release`, through mete. Probes and their outputs: `scout-probes/`
(`runone.sh` runs one; h01 needs a 12 MB `big.txt`, not kept).

## A. Item 8, "a `?Int` result holds no loan": NOT unsound. Plain `?Int` is deliberately a copy.

Where noted: round-031-queue.md 12-14 17:28 and 23:22 (REVIEW-1507: "a ?Int call result holds no loan (safe: copied)"),
v1/r073/HANDOFF-pause.md:22, proj-review QUESTIONS.md Q7 (trap gen_int_view).

The rule is written down: CORE §4 (docs/CORE.md:1504) "A view of a value that copies is copied out where that value
is expected … as with a call's `?Int` result"; SPEC.md:8572 "a binding with no type read[s] a view of a number, `Bool`,
`?String`, or plain enum as the value".

The representation agrees: src/runtime.zig:1413 `ReadView(T)` is `T` itself when `copiedByReadView(T)` (ints, floats,
bools, enums, optionals of those). `fun at(xs: ?List[Int]) -> ?Int` emits `fn at(...) i64`; `print(at(?xs) + grow(!xs))`
emits `rig.rt(at(&xs)) + rig.rt(grow(&xs))`, a value read before `grow` runs. There is no pointer to dangle.

Where the `?Int` is kept as a view, the checker keeps the loan (conservatively, since Zig holds a copy):

| Form | Verdict |
|---|---|
| bare `x = at(?xs)`, method `x = c.get()`, generic `x = at[T](?xs)` at Int, `at(?mk())` temp, closure result, Float/Bool/Symbol/Static/plain enum | accepted, prints the old value, sanitizer clean, both modes (a01 a10 b02 b11 b12 d04 d06 e02 e03 b07) |
| same-statement order: `at(?xs) + grow(!xs)`, ctor/array/call args, `<`, `+=`, `(find ?? 0) + …`, method; `?W`/`?Pt` `.n`/`.x` | accepted, 211 = old 11 + 200, clean (c01 c03-c06 c08-c10 d07 d08) |
| `x: ?Int = at(?xs)`, `?at(?xs)`, `H(v: at(?xs))`, `[at(?xs)]`, `(?Int)?` held, `if find(?xs) as v`, `?? ?z` typed, generic typed, reassign, scope end, arg aliasing | rejected with the right loan (a02-a06 a08 a12 a13 a15-a19 b01 b13 b14 c02) |
| typed `?Int` from a `?@` method | rejected: "write `?c.get()`" (a09 a11) |
| keeps into an earlier `keep: ?Int` (`if as`, `for`, Map.get, generic) | rejected (b09 b10 b14 b15) |
| one-word object `?W`, `?Pt`, `?Int?`, payload enum, generic at Pt/W | loan kept, rejected (d01-d03 d05 a23 b06 e01) |
| generic body `v = at(?xs)` at `T: Copy` then `!xs.clear()` | rejected (b03) |

58 programs, 0 accepted programs reading freed or changed memory. Nothing to bring forward to 0.7.4. Item 8 can close
with a regression case or two (a01, c01) and, if wanted, the Q7 asymmetry stated in docs (`?Int` copies, `?Pt` and
one-word `?W` keep the loan though `?W` is also a copy in Zig: a possible false rejection, not a hole).

## B. Item 9: old follow-ups

| # | Item | Status | Evidence |
|---|---|---|---|
| 1 | HANDOFF (2) `match hw`/`keep = ?v` placement | done | #1507 |
| 2 | HANDOFF (3) generic-body error | done | #1507; f01 accepted, prints `a`, `4` |
| 3 | HANDOFF (4) oracle too strict x4 | done | #1508 fixes a-c; cases at ownership-names.rig.test:33146/33227/33324, traps.py:100 |
| 4 | HANDOFF (5) migrate-0.7 loops on 0.7 files | done | #1504 (READS-0.7, test/cli/migrate_07.sh) |
| 5 | HANDOFF (6a) exit_teardown "sudden" | done | #1504 |
| 6 | HANDOFF (6b) buildLauncher `-c 4` | **open** | test/rig.rip:513-518 still `-c min(4,pool) --max 1` |
| 7 | also: `?bs[..].len` message | done | #1507; f02 prints 2 |
| 8 | #1499-1 `((f catch none) ?? z)[0]` | done | #1508; f03 prints 2 |
| 9 | #1499-2 copy in a value block | done | #1508; f04 prints 3, 2 |
| 10 | #1499-3 generic `(?T)?` at one-word | done | #1511; f05 prints 1 |
| 11 | 12-14 15:21 `.at(3)` / `match` with literal on a `?Int` | **open** | b08, f10: "expected `?Int`, got `Int`" |
| 12 | 12-14 06:45 `(fb(q,true) ?? z).len` Zig fail | done | f06 prints `3 1` |
| 13 | 12-14 `.at(.dot)` under a view payload Zig fail | done | f07 prints `dot` |
| 14 | 12-14 02:13 closures.zig l03 | done | g01, g02 print 3 |
| 15 | 12-14 00:00/00:08 (a)-(d) | done | #1496 |
| 16 | 12-14 16:46 oracle `match ?o.name`, `?r[..]` rest | done | #1508 fixes d, e |
| 17 | 12-14 22:56 generator artifact (151 families) | done | 81ca860fb |
| 18 | 12-13 `rig test std.file` | done | 94cb5d6e6; builds, 0/0 |
| 19 | 12-13 `NONE: NodeId? = none` | done | test types-const-tables.rig.test:235 |
| 20 | 12-13 `print($embed(..))`, const `$embed` | done | f08, f09 |
| 21 | 12-13 12 MB `$embed` relocation | done | h01 (12,582,912 bytes) |
| 22 | 12-13 MIGRATING: fix loop can't resolve | done | docs/MIGRATING-0.7.md:37-40 |
| 23 | 12-13 matrix generator UTF-8 | done | a7f1bd0d4; floor 71,838 |
| 24 | 12-13 burst-core on ssh drop | done | #1504 (`.stopped`) |
| 25 | 12-12 B1 `x = x ?? return` note | done | h02 |
| 26 | 12-12 45 GB case: memory cap + case name | **open (half)** | `-m 4G` done (rig.rip:864); the label is still `rig:unit` |
| 27 | 12-13 tools/baseline builds outside mete | **open** | tools/baseline:52 plain `zig build` |
| 28 | 12-13 emit.zig ~450-line cleanup | **open** (optional) | copyRun/lineColText/left_outer still there |
| 29 | 12-14 04:05 nested closures: exponential check time | **open** (marked 0.8) | #1496 body |
| 30 | 12-13 nested variant patterns, constants in payloads | **open** (marked "later") | h03: "nested variant patterns come later" |
| 31 | http.text; read_line; VS channel; WTF-8; open-error defaults | obsolete for 0.7.5 | decided: view+copy / 0.8 std |

Totals: 23 done, 7 open (6, 11, 26, 27, 28, 29, 30), 1 row of decided 0.8 items. Already on PLAN, not counted: uaf traps
(0.7.4; not yet in test/views/traps.py), #1507's three Lows, iterator message, "copies a T", oracle `match ?pass1(?t)[1..]`,
Q6/Q13, missing marks.

Open and not on PLAN: 11 (a false rejection, fits item 6), 6, 26, 27 (runner/tools), 28 (cleanup), 29 (check time,
0.8), 30 (feature, later).

## C. Item 9's open rows on main (2026-12-19)

Main = 7b5a5fd0c (#1585 merged), `rig 0.7.5` with 0.7.6's merged work, built in a worktree of it. Probes are in
`item9/probes/` (`runone.sh RIG FILE`: `rig check`, timed, then `RIG_SANITIZE=1 rig run` and `rig run --release`, each
through Ripsaw), each with its `.out`.

| # | Item | Disposition | Evidence | Owner |
|---|---|---|---|---|
| 6 | buildLauncher `-c 4` | **done** | #1516 (6afe9b15f) deleted mete's `-c k --max 1` launcher; on main `buildLauncher` (test/rig.rip:512) is `ripsaw run -l rig:build --disk-need 512M --max-label 2 -t 30m` (Linux adds `--memory-max 16G`), the one `rig:build` cap of 2 that #1529 (45cdda24f) set and `tools/baseline` shares | closed |
| 11 | `.at(3)` / a literal arm on a `?Int` payload | **done** | #1537 (d2041922b, 0.7.5 item 6, part 2); test "view value matched by literal, range, and payload patterns" (test/rig/types-view-values.rig.test:7). Probes: `r11_f10_int_payload_at` (SCOUT's f10) prints `three`, and `r11_b08_kept_ok` prints `11`, both clean in both modes; SCOUT's b08 (`r11_b08_match_keep`) now passes the literal arm and is rejected only for its real loan (`!xs.clear()` while `keep` views `xs`) | closed (item 6) |
| 26 | 45 GB case: memory cap and case name | **done** | The cap: `run` gives every pooled task `--memory-max 4G` on Linux unless the case says more (`# memory:`), the oracle 8G, and the Trig oracle, which was the 45 GB task, runs as `rig:oracle-trig` with 48G, one at a time (#1485). The name: #1590 labels each task `rig:unit/JOB` (`rig:unit/errors-apis.000`, `rig:unit/cli.lsp`), and `test/cli/runner_labels.sh` tests it | closed |
| 27 | tools/baseline builds outside the pool | **done** | #1516 (6afe9b15f) put the build under `ripsaw run`, #1520 bounded it at 16 GiB on Linux, and #1529 (652d807dc) moved it under `rig:build --max-label 2` (tools/baseline:52-58) | closed |
| 28 | emit.zig cleanup (~450 lines, #1489's) | **still open**, optional | src/emit.zig is 13,951 lines on main (13,796 at 236252c0a). `copyRun` (3 mentions), `lineColText` (5), and `left_outer` (3) are all still there | 0.7.7, with the debt items, after the fork's plus-lower lands, since both touch emit (lead, 2026-12-19) |
| 29 | nested closures: exponential check time | **done** (fix (a)) | #1533 (285492590): a quiet check of a closure body is memoized. test/rig/types-closure-depth.rig.test has 11 cases 24 deep (8 shapes and 3 controls). Probe `r29_depth24_argg` checks in 0.015 s and prints `2`. Still exponential, by the record ([CLOSURES-root-cause](CLOSURES-root-cause.md), "What (a) does not fix"): the error path, field-path captures, `!` bodies of `par.map`/`task.isolate`/`reduce`, sites E4-E10, and fix (b) | item 3 closed; the rest 0.8 |
| 30 | constants in payloads; nested variant patterns | constants **done**; nested **still open** | #1531 (5d17e3bdd): `.circle(K)` tests the field, test/rig/types-payload-values.rig.test; probe `r30_const` prints `K`, `three`, `other`. Nested patterns with fields: probe `r30_h03_nested` (SCOUT's h03) still gets "nested variant patterns come later", as decided (ACCEPTANCE §4: 0.8); its `.circle(r)` arm also gives a second error, "use of unbound name `r`", where the first already names the fix (DIAGNOSTICS D36) | constants item 4 closed; nested 0.8 |

PLAN's two extras from this scout:

- **The generator's `break` after `return`:** #1591 (the lead set its bar 2026-12-19: exactly these 104 rows go, with the
  `gen-break-after-return` tag's comment line in known.txt's head, and nothing else moves). twins.py's `part.while` rows that return no longer write a
  `break` after the `return`. All 132 of them had been rejected as unreachable code, which gave 104 rows of known.txt
  (52 class 3, 52 class 9). 24 were tagged `gen-break-after-return` and 80 `baseline-0.7.4`, all of the same cause. With
  the fix, the 132 take exactly the check verdicts of `part.if`'s ret rows, which give no finding. The item 9
  builder checked it on 2026-12-19 from #1591's branch, with the rig and rig-oracle of main 7b5a5fd0c (`zig build`,
  `zig build oracle`): `test/views/views.py --set full --only 'pa*.while:*:ret:*' --rig RIG --oracle ORACLE` gave
  198 programs (the `part.while` ret rows and their `parm.while` twins), 78 accepted and run, 0 findings, 0 new, 0 gone.
- **The use-after-free traps:** #1589. test/views/traps.py, section 18, holds the 0.7.3 projection review's
  `trap.uaf_*`: 13 programs wanting OWN plus 2 safe neighbors. Main rejects all 13 and accepts and runs both
  neighbors; `--only 'trap:uaf*'` gave 0 findings, oracle included.

Totals: of the 7 open rows, 5 are done (6, 11, 26, 27, 29), 1 is done in part (30: constants done, nested patterns for
0.8), and 1 is still open and optional (28, which the lead put in 0.7.7). None is obsolete. Row 30's probe
also showed a diagnostics nit, now DIAGNOSTICS.md's D36.
