# 0.7.5: what "done" means for each remaining item (2026-12-16)

One section per item, in [HANDOFF](../../../../../HANDOFF.md)'s order
("Next, in order", 1-11). Each gives the scope, the done list, the bars,
and the records. Where this page and a record disagree, the record
wins; quotes of the owner are from [PLAN.md](PLAN.md) only.

## Common to every item

**Bars.** A bar is recorded when a 0.7.5 record states it. PLAN's
"Process" states one for all of 0.7.5: "check cost bar 0.15% measured
with noise and CIs". Where no record states a bar, this page gives
[rules.md](../../../../internals/process/rules.md#speed)'s and marks it
*(default; the owner may change)*.

**The noise method** (rules.md, Speed; [machines.md](../../../../internals/process/machines.md#timing-on-pup)):

- build every arm first, copy the binaries to `/tmp` on pup;
- count on P-core 6, sibling 7 idle, `uptime` and `top` checked before
  and after each part:
  `ripsaw run -l rig:timing --on 6 --solo --why 'instruction count' -t 15m -- perf stat --no-scale -x, -e cpu_core/instructions/u,task-clock -- BIN ...`;
- 15 rounds or more, every arm once per round in a freshly shuffled
  order;
- an A/A arm: the base twice per round;
- the mean with a 95% confidence interval, paired by round against the
  base. Milliseconds only when pup is quiet.

"Check cost" means `rig check` instructions on Trig's checker
(`tools/trig/main.rig`) and on bench/check's workload
([gates.md](../../../../internals/process/gates.md#the-check-cost-bar)).
A PR's base is main as it is when the PR is made (HANDOFF item 5).

**Gates for a compiler change** ([gates.md](../../../../internals/process/gates.md#which-gates-when)):
`tools/basecheck BASE` clean; the core suite on the Mac and on burst;
Trig's light gate and unit gate; loco's light gate; the bench guards and
`bench/check/guard.py`. A change to the view checker or the projection
also runs views-full and [the projection gates](../../../../internals/process/gates.md#the-projection-gates).
PLAN's "Process" names core, views-full and Trig unit for every 0.7.5
PR.

**Always:**

- the failing case first, committed before the fix, with its siblings
  (rules.md, "How a change is made");
- an independent review by someone who did not write the change, with
  probes run under `RIG_SANITIZE=1` and `--release`, kept in the
  records or the PR;
- CHANGELOG under "Unreleased", and HANDOFF;
- no new error on code that builds today without the owner's approval
  (rules.md, "What only the owner decides"); a breaking change also
  gets a MIGRATING line, a migration script, and a note to Trig first;
- **any change to [CORE.md](../../../../CORE.md)'s wording**, an
  example's marks included, needs the owner and the core-change process
  (rules.md, "CORE changes": a panel of 4 to 7, their synthesis, the
  lead's final pass, the owner's approval, a test for every claim).

---

## 1. Release blocker: the inlining count (slow-rows row 9b)

**Scope:** a projected read leaves `accounts.zig`'s operation count, so
no Trig function changes `inline` status with the rule on. One walker;
only bodies that hold a projected read walk a rewritten LIR copy. The
patch is [item10/inline-count-wip.patch](item10/inline-count-wip.patch).
Out of scope: any other inlining change, and the projection's check cost
beyond what #1526 measured.

**Done means:**

- [x] #1526 merged first (dd3f6d32a; the patch is taken against its 1bcc147ab).
- [ ] Failing case first: a `test/cli` check (new,
      `test/cli/projection_emit.sh`, or added to `test/cli/inline.sh`)
      that rule-on `rig emit` equals rule-off on `bench/shared` and the
      projection tests (`test/rig/projection.rig.test`), debug and
      `--release`, plus a small program shaped like one of the 11 Trig
      functions whose `inline` status changes, so that it fails on main
      after #1526. (#1526's review, Low 1.)
- [ ] Trig's rule-on release Zig equals rule-off, except the 4
      temporaries whose drop does nothing; every function has the same
      `inline` status.
- [ ] The rule-on check cost brought back from the patch's 0.595% to the
      bar below (INLINE-COUNT-status, "Left" 1, lists four ways).
- [ ] Compiler release-check measured: fix `rtstat.sh` to write
      `perf stat -o FILE` ("Left" 2).
- [ ] Gates: the compiler set, views-full, the projection gates, Trig's
      release-check (a path only a release build takes).
- [ ] Docs: [slow-rows.md](../../../../internals/slow-rows.md) row 9b
      closed with the figures; REDESIGN-projection-cost.md's "What
      landed" (written in the patch; the file comes with #1526);
      CHANGELOG.
- [ ] Independent review.
- [ ] At the 0.7.5 pin, Trig's pr-measure shows row 9b's 0.065% gone
      (HANDOFF, State).

**Bars (recorded, INLINE-COUNT-status "Done means"; PLAN, release
blockers):**

- Trig's release binary: Compiler release-check instructions, rule on
  vs off, within noise: the noise method, 15 rounds, A/A arm, 95% CIs.
- Check cost, rule on and off, no worse than #1526's: Trig on
  0.483 ± 0.009%, off 0.041 ± 0.011%; workload on 0.129 ± 0.002% (all
  against main 42dce1f74). Use one run's figures throughout (#1526's
  review, Low 3, found two sets).
- Run time: no generated-code penalty (PLAN, owner 2026-12-16, item 10:
  "no generated-code penalty").

**Sources:** [INLINE-COUNT-status.md](INLINE-COUNT-status.md),
[item10/REVIEW-1526.md](item10/REVIEW-1526.md), [PLAN.md](PLAN.md)
("RELEASE BLOCKERS"), [slow-rows.md](../../../../internals/slow-rows.md).

## 2. A closure's argument-type cache

**Scope:** give each closure body its own `arg_types`, so
`ap3(|c| id(c.len + 1), |b| String("q"), n)` builds after it checks.
It is part (3) of fix (a) in item 3 and may land with it or first. Out
of scope: the memo.

**Done means:**

- [ ] Failing case first: [closures/probes/stale-argtypes-ice.rig](closures/probes/stale-argtypes-ice.rig)
      as a run case in `test/rig/types-closure.rig.test`; on main
      `rig check` passes and the build fails with an internal error.
- [ ] Siblings, each a run case: the arguments in the other order
      (`ap2` in the same probe), a closure inside a closure, a closure in
      a `??` fallback, a closure argument to a method chain. Every
      variant tried on 2026-12-16 was fixed by the scoping; record
      which were tried.
- [ ] Negative: a closure whose body has a type error still reports it,
      once, at the same place (a `fail` case).
- [ ] Gates: the compiler set; `tools/equiv.py` restricted to programs
      with a closure (`closures/probes/equiv_closures.py`): 0
      differences in check, `--facts`, `--facts=sema` and emit.
- [ ] CHANGELOG (a fix). Independent review.

**Bars:** check cost 0.15% (recorded, PLAN "Process").

**Sources:** [CLOSURES-root-cause.md](CLOSURES-root-cause.md) §4 (a),
[CLOSURES-sites.md](CLOSURES-sites.md) ("Bounded": `argFound`).

## 3. Nested closures' exponential check time (SCOUT row 29)

**Scope:** fix (a): in `checkLambdaGiven`, a clean `expect` for each
closure body, and a memo of quiet closure checks used only in programs
with no diagnostics, cleared at each function body and each rewrite.
Out of scope, with a line each in the record: the error path, closures
that capture a field path, `par.map`/`task.isolate`/`reduce` bodies that
use `!` (still 3x), the non-closure sites E4-E10, and fix (b).

**Owner:** "Prioritize eliminating exponential checking behavior in
nested closures" (PLAN, 2026-12-16). Fix (a) goes into 0.7.5, if
Trig's `rig check` is no slower (owner approved, 2026-12-16).

**Done means:**

- [ ] Failing cases first: `test/rig/types-closure-depth.rig.test`
      (new), one case per shape at depth 24: `argg`, `argg2`, `ownedg`,
      `reduce`, `fb`, `fbg`, `par.map`, `task.isolate` (generator:
      `closures/probes/gen.py`, `gen2.py`). Each must exceed its case's
      time limit on main, as #1496's depth tests did, and take about
      0.02 s with the fix.
- [ ] Controls stay linear: a closure argument to a non-generic
      function, an immediately called closure, nested `??` without
      closures.
- [ ] Negative: a program with an error in a nested closure reports the
      same diagnostics as main (the memo is off once a diagnostic
      exists).
- [ ] The verify mode kept as a debug flag (re-check on every hit and
      compare), and run over the closure corpus and `probes/fuzz.py`'s
      programs: 0 mismatches.
- [ ] `tools/equiv.py` in full: 0 differences.
- [ ] Gates: the compiler set.
- [ ] Docs: INTERNALS (the memo, its key, where it is cleared); the
      record's "What (a) does not fix" kept current; CHANGELOG.
- [ ] Independent review, with attention to a dependency the memo's key
      does not hold.

**Bar:** it removes work, so it must not make Trig's `rig check` slower
(this hand-over's bar): measured with the noise method on Trig's checker
and on bench/check's workload, the paired 95% CI of the change in
instructions includes zero or lies below it on both. The record's outer
limit is 0.15% (CLOSURES-root-cause §4 (a), "Fits 0.7.5?"; PLAN
"Process"). The Mac figures (3.454 G vs 3.455 G on 60 closure-heavy
programs) do not count for the bar. bench/check's workload has no
closures, so its arm is an A/A check on the fix.

**Sources:** [CLOSURES-root-cause.md](CLOSURES-root-cause.md),
[CLOSURES-sites.md](CLOSURES-sites.md), [SCOUT.md](SCOUT.md) row 29,
[closures/probe-memo.patch](closures/probe-memo.patch) (proof code, not
for landing).

## 4. Constants in payloads (SCOUT row 30)

**Scope:** a bare module constant as a payload value, `.circle(K)` and
`.circle(r: K)`, all six sites of NESTED-VARIANTS §1 in one PR. Out of
scope: `m.K` in a payload (optional, a grammar change), and nested
variant patterns with fields (0.8; their "come later" error stays).

**Owner:** "Include nested variant patterns in 0.7.5 if straightforward
and low-risk" (PLAN, 2026-12-16). The record found constants in payloads
straightforward and nested patterns with fields not. Constants go into
0.7.5; nested patterns wait for 0.8 (owner approved, 2026-12-16).

**Done means:**

- [ ] Failing cases first, in `test/rig/types-payload-values.rig.test`
      (NESTED-VARIANTS, "Tests"):
  - run: `.circle(K)` and `.circle(r: K)` in `match`, in a Bool
    `matches`, and in `if ... matches ... and`; alternatives
    `.circle(K), .circle(3)`; a `U8` constant; an enum constant on a
    plain-enum field and on a payload-enum field; `match <s` and
    `match !s`; a field behind a view; an error member
    `e matches .bad(at: K)`;
  - fail: a String constant; a per-target constant; an Int constant on
    a U8 field; `new K` hiding the constant; `.circle(K)` after
    `.circle(2)` with `K = 2` ("never runs"); `.circle(K), .circle(2)`
    overlap; the `:K` shorthand still binds; a function name in a
    payload keeps today's error.
- [ ] A run case that fails if `lower.matchGuarded` is missed: a
      `.circle(K)` arm must not match every circle (risk 1).
- [ ] `b = s matches .circle(K)` no longer gets "`K` is bound but never
      read" (site 5).
- [ ] No accepted program changes: `tools/emit-diff origin/main`
      identical; every payload leaf naming a module declaration is
      rejected today (probes c1-c3, c8).
- [ ] Gates: the compiler set.
- [ ] Docs: [SYNTAX.md](../../../../SYNTAX.md) (payload values, near
      line 2106) and [SPEC.md](../../../../../SPEC.md) (near lines 7958
      and 8204) add "or a module constant's name (`.circle(K)`)";
      CHANGELOG under Added. No MIGRATING line (nothing newly
      rejected).
- [ ] Independent review.

**Bars:** check cost 0.15% (recorded, PLAN "Process"). Run time: no
emitted change for any accepted program (`tools/emit-diff`), so none
applies.

**Sources:** [NESTED-VARIANTS.md](NESTED-VARIANTS.md),
[CLOSURES-root-cause.md](CLOSURES-root-cause.md) §5,
[SCOUT.md](SCOUT.md) row 30.

## 5. Items 2-4: read-view propagation, three PRs

**Scope:** the approved design, built as PR A (unwrapping, item 4), PR
B (joins, item 2), PR C (grammar, item 3), in that order. Out of scope:
`+` of a `(?R)?` giving `R?` (item 6), `?` before a labeled loop or a
block `catch |e|` handler, a handle leaf beside a view (stays an error,
M4), anything inside a cell.

**Owner:** the six decisions approved 2026-12-15 ("approve the
defaults", PLAN). "Do not reopen the fundamental design" (PLAN,
2026-12-16).

**For all three PRs:**

- [ ] Spec first (rules.md): the design is the approved spec. An
      independent safety reviewer writes the tests and traps of the
      PR's part from DESIGN-propagation.md before its code exists, and
      the PR adds its families to `test/views`'s generators first.
- [ ] PLAN's gates: every fix a message offers compiles (a test per
      message compiles it); nothing accepted today is rejected (except
      item 1; see PR B on cause C); every new spelling emits the same
      Zig as its per-leaf spelling; an independent review.
- [ ] The soundness review's required cases, as permanent cases in the
      PR that touches each, each pair of spellings run under
      `RIG_SANITIZE=1` and `--release` and their emit diffed:
      b1/h1, b11/q8, b7b/q5, c1/c2, c4, d1/d1b, a made `catch` left
      that fails and succeeds in one used join (`mk(false)`/`mk(true)`),
      g8 (REVIEW-design-soundness, "Required cases").
- [ ] Gates: the compiler set, views-full, the projection gates.
- [ ] The report the owner asked for (PLAN, 2026-12-16: "items 2-4
      report the marks `?if`/`?match`/`?loop` remove"): a table, per PR,
      of marks removed in std, the docs, examples/, bench/, Trig and
      loco, beside the marks item 1 added there (0 in each, rule on;
      item1/REPORT.md, "Marks the fix adds"). Count with
      `tools/drop-redundant-views` (dry run) and, for PR C, the
      per-arm and per-branch `?` sets one `?match`/`?if`/`?loop`
      replaces (the design counts `=> ?x` 74 and `break ?x` 7 in the
      corpus).

### PR A: unwrapping (item 4)

- [ ] One leaf walk: `Projection.partSlots` built on
      `sema.yieldedLeaves`, with a Zig unit test that, over a fixture of
      every join form nested in every other, the slots distribution
      rewrites are exactly the leaves the loan check sees (design
      §4 (i); soundness review Medium 7).
- [ ] Failing cases first, `test/rig/ownership-propagation-unwrap.rig.test`
      (new), from design §2.3's table:
  - accepted: `k = ?(o ?? d).name`; `k = (?o ?? ?d).name`;
    `v = ?o` / `w = v ?? ?d`; `k = (h.o ?? r2).name`;
    `fun nm(o: ?(R?)) -> (?String)? from o` / `(o?).name`;
    `k = ?(so ?? "none")`; `shown = u.nick ?? "friend"`;
    `k = ?(oi ?? 0)`; `k = ?(x if c else 0)`; `print((mk() catch d).name)`;
    `o: (R?)?` unwrapped once to `?(R?)`, again to `?R`;
  - unchanged: `n = ?oi ?? 0` copies the Int; `print((o ?? d).name)`;
  - rejected: `k = ?(o ?? d).name` / `x = <o`, and `o = none`, `!o`,
    scope end under the view; `k = ?(so ?? String("none"))` (M3);
    `rec = cache.get(k) ?? load(k)` (M3 offering
    `+(cache.get(k) ?? load(k))`, and for an `R` with no clone, M3
    naming the `if cache.get(k) as c` form with no code); `?(c.o ?? d)`
    through a cell.
- [ ] `load` runs only on a miss in `+(cache.get(k) ?? load(k))`, and a
      made leaf is made and dropped only on its path (run cases,
      sanitizer-clean).
- [ ] Every literal is static data; a viewed literal is a constant in
      read-only data (decision 3). Where an owned `String` is expected
      a literal is still a `String`.
- [ ] The reference checker (test/oracle) changed with the compiler in
      this PR, so the oracle job passes with no new allowlist line for
      this PR's accepted cases (the lead's decision, 2026-12-16).
- [ ] Absences M1/M3 must show (no `?` offered for a made leaf, no clone
      half for a type with no clone, never `?match ?r`) checked in this
      PR's message tests or with `errors: 1`.
- [ ] Docs: SPEC's views section (unwrapping through a read view is a
      read; literals); the `?oi ?? 0` (copy) vs `?(oi ?? 0)` (view) row
      in the QINT examples (design §9, round 2, item 4), which PLAN
      places in CORE §4: a CORE change; CHANGELOG.

### PR B: joins (item 2)

- [ ] Failing cases first, `test/rig/ownership-propagation-join.rig.test`
      (new), from design §2.1's table:
  - accepted: `print((a if c else b).name)`; `nm(a if c else b)` with
    `fun nm(p: ?P)`; `n = (a if c else b).age`;
    `k = ?(a if c else b).name`; `q = pa if c else pb` of a plain
    `Point`; `print(t if c else "lit")`; a generic body's bare join or
    unwrap through a view as `?T` without `T: Copy` (decision 5; c9 is
    rejected today);
  - still accepted: w1b, w1c, w9 (an owned `String` expected, so the
    literal is one);
  - rejected: `k = (a if c else b).name` and `x = a if c else b` (M1);
    `k = t if c else "lit"` (M1); the reassign of `b` under
    `k = ?(a if c else b).name`; `k = ?(a if c else h).name` with
    `h: *P` (M4); `cfg = load(p) catch dflt` (M1 with a made leaf:
    `catch <dflt` or `catch +dflt`).
- [ ] M1 in every form by leaf kind (design §2.4): no `?` offered when a
      leaf is made; a clone offered on every non-made leaf or on none
      (w4, w5); none for a type with no clone (w2, w7, w8). A test
      compiles each offered fix.
- [ ] `??` and `catch` keeps go through M1, not today's per-leaf errors
      whose `?o` fails (soundness review Medium 4).
- [ ] `+` of a made value takes it (decision 4): a census of `+` over
      made values across the corpus shows fewer clones and the same
      output (design §6).
- [ ] Item 1's cause C, narrow residue (`keep = if c` / `w` / `else ?dp`
      with a local `w = !dp`, accepted today; item1/REPORT.md, "Not
      done"). Rejecting it is a new error on code that builds today and
      is not among the 256; the owner approved rejecting it, with the
      `?` fix-it, on 2026-12-16. Report its counts (std, docs, examples,
      bench, Trig, loco, test/views) in the PR, and add a MIGRATING line.
- [ ] The reference checker (test/oracle) changed with the compiler in
      this PR, so the oracle job passes with no new allowlist line for
      this PR's accepted cases (the lead's decision, 2026-12-16).
- [ ] Absences M1/M3 must show (no `?` offered for a made leaf, no clone
      half for a type with no clone, never `?match ?r`) checked in this
      PR's message tests or with `errors: 1`.
- [ ] Docs: SPEC (the meet of `T`, `?T`, `!T`, `Static`); CORE's rule
      text (design, "The rule (CORE text)"): a CORE change; CHANGELOG.

**Open Lows at B's merge (2026-12-19), remaining 0.7.6 work.** Each has a
test pinning today's verdict and message (ownership-propagation-join, its
"open Lows" section, and ownership-propagation-blocks for L2):
- [ ] h18c: `+(mkq(?t) if c else mkq(?u))`, `+` over made values that
      hold views, is rejected as a temporary's view, as on main.
      Accepting it is additive.
- [ ] L2: for an owned `match r`, "may give `dflt`" leaves out `p`,
      though the fix puts `?p` on it. Both fixes compile.
- [ ] L6 (pre-existing): s13 and s15, "keeps a view of `a`", name the
      view leaf, not the owner `b`.
- [x] v13: after `k = a if c else b`, `k.n += 1` gets M1's right fix,
      then a redundant "cannot assign through a read view". Fixed in the
      cleanup PR; its follow-ups in join-hints-2: v13a (`set(!k)` after M1
      gets no second error) and v13b (a name M1 reported and assigned
      again is checked again).
- [x] F1 (pre-existing, as on main): `bump(!(mke(true) catch b))`
      offers `mke(true) catch !b`, which does not compile. Fixed in the
      cleanup PR: a made leaf takes no write view, so no sigil on each
      branch is offered ("a write view over `catch` with an owner
      handler").
- [x] F2 (pre-existing, as on main): `<(a if c else b)` says "move it
      inside the branch: `<a`", naming one leaf; the fix that compiles
      is `<a if c else <b`. Fixed in the cleanup PR ("a move over a join
      of two owners"); F2b in join-hints-2: `<` goes on each branch only
      where no name it moves is used later, else the `<` is dropped (a
      value that copies) or `+` goes on each branch (one that clones),
      and the 9 `hint:` lines test/hints-allow kept for it are gone.

### PR C: grammar (item 3)

- [ ] `rig.grammar`'s three lines; Nexus generates the parser with no
      conflict (exit 0); `src/rig.zig` regenerated.
- [ ] Failing cases first, `test/rig/ownership-propagation-blocks.rig.test`
      (new), from design §2.2's table:
  - accepted: `k = ?match n` / `1 => a` / `_ => b`; `k = ?if n == 1`
    / `a` / `else` / `b`; `k = ?loop` / ... / `break a`; a jump as an
    arm (`_ => return none`); `1 => ?match m` nested inside a
    `?match n` (q11, rejected today);
  - rejected: `?if c` with no `else` (today's message, q7);
    `?match n` with a made arm (M3); `k = match n` / `1 => s` /
    `_ => b` (M1 offering `?match n`); `k = match ?r` with an owner leaf
    (M1 on the leaf, `.missing => ?dflt`, never `?match ?r`); `?` before
    a labeled loop (a parse error). Not `?` before a block `catch |e|`:
    it parses as `(?e) catch`, and main's check error is right (the
    lead's decision, 2026-12-16).
- [ ] Byte-identical emit, debug and `--release`, of every
      `?match`/`?if`/`?loop` case against its per-leaf twin (new
      `test/cli/view_blocks_emit.sh`): no `__rig_tmp` slot, live flag
      or `rig.drop` (soundness review Medium 6).
- [ ] M1's block forms; the soundness review's Medium 8 notes in SPEC.
- [ ] The reference checker (test/oracle) changed with the compiler in
      this PR, so the oracle job passes with no new allowlist line for
      this PR's accepted cases (the lead's decision, 2026-12-16).
- [ ] Absences M1/M3 must show (no `?` offered for a made leaf, no clone
      half for a type with no clone, never `?match ?r`) checked in this
      PR's message tests or with `errors: 1`.
- [ ] Editors: TextMate, hljs and Vim regenerated from Nexus
      `--describe`.
- [ ] Docs: SPEC and [SYNTAX.md](../../../../SYNTAX.md) (`?if`,
      `?match`, `?loop`; not inside parentheses); the teaching line "a
      `?` views what follows it", in CORE if it goes there (a CORE
      change); CHANGELOG under Added.

**Bars (recorded):** check cost 0.15% for each PR against main as it is
when the PR is made (PLAN "Process"; design §6; HANDOFF item 5). Run
time: zero by construction (design §6), proved by the identical-emit
gates; the one intended change, PR B's `+` of a made value, makes fewer
clones; the bench guards within 2% of `guard.txt` (gates.md).

**Sources:** [DESIGN-propagation.md](DESIGN-propagation.md),
[REVIEW-design-soundness.md](REVIEW-design-soundness.md),
[REVIEW-design-usability.md](REVIEW-design-usability.md),
[MISSING-MARKS.md](MISSING-MARKS.md), [item1/REPORT.md](item1/REPORT.md),
[DIAGNOSTICS.md](DIAGNOSTICS.md) (the messages these PRs add).

## 6. Item 6: false rejections

**Scope:** accept what is safe and rejected today. First the
owner-approved change: `for x in xs` over a read view binds a concrete
`Copy` element in place too, so `return ?x` works at `Int` as it does
generically. Then the rest of PLAN's item 6 list, each checked first:

- SCOUT row 11: `match` with a literal arm, or `.at(3)`, on a `?Int`
  payload ("expected `?Int`, got `Int`"; probes b08, f10);
- the projection spec's [Q6 and Q13](../projection/PROJECTION-spec.md)
  (a copied view field; a `?T` value taken for an owner or a
  temporary);
- "safe loop g01" (the 0.7.3 review of #1506, in the previous lead's
  notes): a loop over a `?List` field held by `firstv(?vs)`, with `vs`
  cleared in the body, safe by CORE sentence 7;
- PLAN's item 1 add: `+cache.get(k)` keeps a view instead of cloning
  the record (verify first: a `+` that does not clone is a meaning
  bug), and the design's `+` of a `(?R)?` giving an `R?`;
- PLAN's scout note: a one-word object's `?W` keeps a loan though Zig
  holds a copy (look at; maybe over-strict).

Candidates, in scope only if the lead confirms each is a false
rejection the current rules allow: [weak-spots.md](../../../../internals/weak-spots.md)'s
four review over-rejections (`review-b4b-2-p22`, `p24`, `p25`, `p43`);
[backlog.md](../../../../internals/backlog.md)'s `best = ?b.hit()` over
a `for` element and `f(4 + 1)` given a `?Int`. A change that needs a
CORE rule goes to the owner.

**Owner:** "approve the default" (PLAN, 2026-12-15 22:49): bind concrete
Copy loop elements over a read view in place; "update the SPEC table row
and the oracle to match. Non-breaking."

**Done means:**

- [x] Failing cases first, `test/rig/ownership-loop-views.rig.test`
      (new), from SWEEP-loop-views §2-3 (#1535, merged 368db81ff: the
      cases be371e835 before the fix e3dbdbcc9; the parts c1e51a28c before
      f192e7ed8):
  - accepted, run under `RIG_SANITIZE=1` debug and `--release`, each
    function `called`, recursing before the loop, with a clobbering
    call before the result is read: `return ?x` for Int, a small and a
    large object, `[4]Int`, an object holding a `?String`, `Int?`,
    `Large?`, `Simd[Bool, 32]`, over `?[3]T`, `?List[T]`, `?xs[..]`, a
    `[]T` parameter, and `?xs[1]`;
  - rejected: `x = xs[0]` / `return ?x`; a source the header makes
    (`for x in ?mk3(v)`); a by-value `[3]T` parameter; a local array or
    List; a `*List[T]` parameter; a `!it` iterator; a write to the
    source while a kept `?x` lives; `x = y` in the loop; bare
    `return x` / `k = x` / `push(x)`.
- [ ] One case (or a sibling family) per other false rejection taken,
      each accepted and run clean in both modes, and a neighbour that
      must stay rejected. (#1596: Q6, a plain object copied through a
      read view (e06), and a by-value generic parameter's values tracked
      by flow (o15, o14, o09); the cases in
      test/rig/ownership-oracle-returns.rig.test and projection.rig.test,
      the neighbours rejected, the projection corpus's 86 newly accepted
      rows clean under `RIG_SANITIZE=1` and `--release`. The rest of the
      list is open.)
- [x] The reference checker follows: an `# oracle:` verdict line on
      each new accepted shape; `test/oracle/differences` has no line for
      them (#1535: `slot_elems` in test/oracle/lower.zig, e3dbdbcc9).
- [x] Emitted code: `tools/emit-diff origin/main` lists every accepted
      program whose Zig changes (loops that bind `|*x|` where they bound
      `|x|`); each listed with its reason in the PR (#1535 at 64c2389c0:
      identical over 40 programs and 1,425 files; of the corpus's 9,567
      accepted rows that view a loop name, one binds `|*v0|`).
- [x] Gates: the compiler set, views-full, the projection gates.
      test/views class 3 (safe, rejected) goes down and nothing else
      moves (#1535: core `all` on burst at 05fc3ba00, views-full 0 new
      and 0 gone, the projection gates over the 44,386 loop rows with 0
      verdict changes, Trig's unit gate and loco's light gate GREEN,
      check cost +0.016% on Trig). Note: views-full class 3 count
      unproven for #1535 (its PR gives "0 new, 0 gone", no class counts).
- [x] Docs: [SPEC.md](../../../../../SPEC.md)'s table row (line 9293,
      "plain data | is a copy"); CHANGELOG under Added. No MIGRATING
      line (non-breaking). (#1535, e3dbdbcc9.)
- [x] Independent review (#1535: merge with Lows, and the root fix
      1816b0e32 sound; the lead's `v1/r075/reviews/REVIEW-1534-1535.md`).

**Bars:** check cost 0.15% (recorded, PLAN "Process"). Run time: the
general bar, nothing slower by more than 0.15%, and the bench guards
within 2% of `guard.txt` *(default; the owner may change)*.

**Left after #1537** (the lead, 2026-12-17; neither is an escape):

- *False rejection:* `k: H = r.h`, a typed copy of an object that holds
  a view, is rejected where the untyped `k = r.hv` is accepted. Taking
  it needs a path-level copy rule, not #1537's change.
- *Oracle gap:* wider than probe `b08`, and older than #1537. With a
  `?Int` or `?Bool` call result as a `match` subject (`match at(?xs)`),
  the reference checker gives a binding arm no loan of the subject, so
  it accepts the name kept (`b08`, `e05`, `d03`) or used (`d02b`) after
  the viewed List changes (`!xs.clear()`); main's oracle accepts `e05`
  too. The compiler rejects each (CORE sentences 5 and 6). A `?String`
  subject, a named subject, and a payload are rejected by both. No
  run-time hazard: these views are held by value. The oracle is the
  looser of the two here; item 7 owns it, and a suite case that reaches
  it is classed `ref-gap` (probes in the lead's
  `v1/r075/reviews/1537-probes/`).
- *Oracle gap, the other way (oracle-field-view):* the reference
  checker ties a view read through a view field to the field's holder,
  not to what the field views. In `p1_ms:own:hsl:{asg,fld,val}:chgh`
  (12 placements), `keep = v0.hv[1..]` with `v0` an element of `ms` and
  `hv: ?String` a view of `t` is reported as "cannot move `ms` while a
  read loan of it is live", but CORE §5 says "A view reached through a
  read view that a value holds counts as that view, not as a view of
  the holder". #1537 accepts them, and all 12 run clean under
  `RIG_SANITIZE=1` and `--release` with 64 Strings allocated over the
  freed `ms` before the view is read. They are in `known.txt` as oracle
  lines (`--reason` tags check classes only); item 7 owns the oracle's
  fix. gen.py now wants OK, by the same rule, for a keep inside a
  `match` arm read through a view field when the holder changes
  (`p1_{ms,hs}:own:hv:{new,tsk}:chgh`, 16 placements), as it already
  did for the keeps outside the arm; it had deferred them to the
  base (REF), which wrongly rejected p1_ms's (its `bv … OWN` lines
  stay as the record; views.py's `changed`). Inside a `for` header
  (`fr_*`) they stay REF: reassigning what the loop walks is rejected
  for the loop's own view, which the base's OWN settles.

**Sources:** [SWEEP-loop-views.md](SWEEP-loop-views.md),
[PLAN.md](PLAN.md) (item 6, its adds), [SCOUT.md](SCOUT.md),
[QINT-EXAMPLES.md](QINT-EXAMPLES.md),
[PROJECTION-spec.md](../projection/PROJECTION-spec.md) (Clarifications).

## 7. Item 7: the reference checker's corrections

**Scope:** `bin/rig-oracle` only. First the final review's M1: when an
arm returns a binding read in place, carry the view's loans into the
`return`. Then the rest PLAN and the records list:

- `match ?pass1(?t)[1..]` / `v => k = v`: the oracle rejects with C5,
  the compiler accepts, and accepting is right (CORE §3) (0.7.3 review
  of #1508, in the previous lead's notes);
- the two shapes the oracle accepts and the Core rejects (weak-spots,
  "Review findings not fixed"): a `?@` result reaching an owned field
  beside a held view, and re-pointing a write view a closure captured;
- the generic `for x in xs` / `return ?x` the oracle rejects
  (PLAN, item 6 add), as item 6 lands.

Out of scope: changes to the compiler.

**Done means:**

- [ ] Failing cases first: `# oracle: pick reject` verdict tests for the
      M1 probes g13, g05 and r01 (and the other spellings the review
      lists: `match (?a if c else ?l).o`, `match ?(a if c else ?l).o`,
      `match getw(?l).o`, `match ?getw(?l).o`), in a new
      `test/rig/ownership-oracle-returns.rig.test`; each gives a DIFF on
      main's oracle.
- [ ] Non-generic controls stay rejected with C5 (g08, r03), and
      `k = v` then `return k` (r04).
- [ ] The 3 ref-gap lines PLAN names dropped from
      `test/oracle/differences`; `test/cli/oracle_differences.sh`
      green.
- [ ] `# oracle:` lines for the other listed shapes; none left in
      `differences` as a known gap.
- [ ] Gates: the core suite (it runs the oracle); the oracle is silent.
- [ ] Docs: the oracle's notes in INTERNALS or tests.md if a rule
      changes; CHANGELOG under Tools.
- [ ] Independent review.
- [x] Oracle entry loan for by-value generic values: clears #1596's 8
      ref-gap `differences` lines (and the 4 `gen.*`), plus the closure
      neighbours `|<mk|` and `|?x|`. Right after C; start from
      misc/agents/builder/076/item6/own/oracle-wip.patch. 0.7.6 does not
      tag with more `differences` lines than it started with. Blocks the
      tag. (Met by #1604's made-value rule instead of the patch: a `T`
      made in a generic body carries what the `T`s it was made of carry
      (`core.Op.made`, test/oracle/lower.zig). The oracle rejects #1596's
      p1-p9 and the chain cases d15-d20 with C6, so they are in
      `test/oracle/rejections`, not `differences`; the 8 `gen.*` lines
      (4 pairs) are gone, and `differences` went from 170 entries
      (main d39040cc2, before #1604) to 129. The oracle rejects `|<mk|`
      and `|?x|` (probes nb_q6, and ret1's g6 and g7).)
- [ ] Moved to 0.7.7 (owner, 2026-12-22).
      Generic bare loop views over a header's made value
      (check/flow.zig ~820): prod accepts, safe because emit keeps the
      temporary alive, but CORE and the oracle reject. The cases are
      g_q_body, g_q_plain, g_q_copy (noted in test/oracle/differences by
      #1594), hg05 and g_for_kept_b (#1594's REVIEW-2 and the workaround
      probe; evidence in misc/agents/builder/076/item6/held/). Owner
      rule: the compiler and the oracle must agree. After the fork
      releases check/flow.zig. Blocks the tag.

**Bars:** none. The oracle is not the compiler; no record sets a bar
for its run time.

**Sources:** [REVIEW-final.md](../projection/reviews/REVIEW-final.md)
(M1), [PLAN.md](PLAN.md) (item 7),
[weak-spots.md](../../../../internals/weak-spots.md).

## 8. Item 5 (diagnostics) and item 9 (the earlier handoffs' rows)

### Item 5

**Scope:** every row of [DIAGNOSTICS.md](DIAGNOSTICS.md) marked "in
0.7.5". Rows that come with another item (items 2-4's messages, item
4's site 5) are done there. Out of scope: rows marked "can wait",
unless the lead moves one in.

**Done means:** (0.7.8: a tick is done in #1638, with #1595 and the
messages left from #1618 in the PR after it)

- [x] For each row: a `fail` case with the exact new message, in the
      area's test file, its name starting with the row's id (`D3 ...`),
      failing on main first.
- [x] Every fix a changed message offers compiles: a `fix` case, or the
      fixed twin as a run case.
- [ ] No verdict changes: only text. `tools/emit-diff` identical, and
      test/views moves only in class 5, 7 or 8 (message classes).
- [ ] A new word in a message's vocabulary goes to the owner (rules.md:
      names, "messages' vocabulary").
- [ ] Gates: the compiler set; views (sample) and views-full if the
      view checker's messages change.
- [x] DIAGNOSTICS.md updated: each row done with its PR, or moved with
      a reason.
- [ ] CHANGELOG. Independent review.

**Bars:** check cost 0.15% (recorded, PLAN "Process"). Most of this
runs only on rejected programs.

### Item 9

**Scope:** close SCOUT's 7 open rows, each done, still open, or
obsolete, with evidence (PLAN item 9):

| SCOUT row | State on 2026-12-16 (to confirm) | Goes to | Result 2026-12-19 ([SCOUT.md](SCOUT.md) §C) |
|---|---|---|---|
| 6, buildLauncher `-c 4` | looks done by #1516: test/rig.rip's `buildLauncher` runs `ripsaw run -l rig:build ... --max-label 1` | confirm, close | done: #1516 dropped `-c`; `rig:build --max-label 2` since #1529 (test/rig.rip:512); closed |
| 11, `?Int` payload literal | open | item 6 | done: #1537, test "view value matched by literal, range, and payload patterns"; probes `item9/probes/r11_*`; closed |
| 26, 45 GB case: name | half: the 4 GiB cap is there; the label is still `rig:unit` with no case name | small tools fix | done: #1590, each case runs as `rig:unit/<JOB>` (`test/cli/runner_labels.sh`); closed |
| 27, tools/baseline outside the pool | looks done by #1520/#1523: `ripsaw run -l rig:baseline` | confirm, close | done: #1516 (into the pool), #1520 (16 GiB on Linux), #1529 (`rig:build --max-label 2`); closed |
| 28, emit.zig cleanup (~450 lines) | open, optional | lead decides | still open: 0.7.7, with the debt items, after the fork's plus-lower lands (both touch emit; lead, 2026-12-19) |
| 29, nested closures | open | item 3 | done, fix (a): #1533, test/rig/types-closure-depth.rig.test (11 cases); probe `r29_depth24_argg`; the record's leftovers 0.8 |
| 30, payload constants, nested patterns | open | item 4 (constants); 0.8 (nested patterns) | constants done: #1531, test/rig/types-payload-values.rig.test, probe `r30_const`; nested patterns still "come later" (probe `r30_h03_nested`), 0.8 |

Also from PLAN's scout results: the generator's `break` after `return`
in `test/views` part.while (the rows tagged `gen-break-after-return` in
known.txt, 25 lines today), and the use-after-free traps of 0.7.4 not
yet in `test/views/traps.py` (SCOUT, "Already on PLAN"). Result
2026-12-19 (SCOUT §C): #1591 fixed the generator, taking out the 104
rows of that cause (the 24 tagged ones and 80 tagged `baseline-0.7.4`)
and the tag's comment line; #1589 added the traps.

**Done means:** [SCOUT.md](SCOUT.md) (or its successor in the closing
audit) gives each row a disposition and evidence (a commit, a test, or
a probe); the generator fix lands with known.txt's 25 lines gone and no
other finding moved; each tools fix with its own small PR.

**Bars:** none for tools; a generator change: views-full 0 new, 0 gone
apart from the lines it targets.

**Sources:** [DIAGNOSTICS.md](DIAGNOSTICS.md), [PLAN.md](PLAN.md) (items
5 and 9), [SCOUT.md](SCOUT.md),
[item1/REVIEW-1524.md](item1/REVIEW-1524.md) (L1).

## 9. Remove `RIG_PROJECTION=0`, then drop the redundant marks

Moved to 0.7.7 (owner, 2026-12-22).

**Scope:** delete the one-release off switch and its code paths; then
run `tools/drop-redundant-views` over the trees whose 47 marks 0.7.4
kept only so the rule-off build checks (std 29, prelude.rig's
`?@t.get(k)` family among them; SPEC 5; CORE 2; design/apis 3;
learn/08-apis 4; bench shared/par-push 4). Out of scope: marks in
`test/` and `*_test.rig` (the tool skips them).

**Done means:**

- [ ] The switch removed: `RIG_PROJECTION` no longer read in `src/`
      (16 places today); `test/rig/ownership-missing-marks-off.rig.test`
      (runs under `# env: RIG_PROJECTION=0`) removed or folded into the
      rule-on file; gates.md's "Rule off" projection gate removed.
- [ ] A test that the variable has no effect: one program checked with
      and without `RIG_PROJECTION=0`, the same verdict.
- [ ] Then the tool, dry run first: each removal keeps the file
      checking and its Zig byte-identical (the tool reverts a file
      otherwise). The final review's M2 is resolved by this order.
- [ ] CORE's 2 marks: a CORE change; take them to the owner (or pass
      `--exclude docs/CORE.md` and leave them).
- [ ] Gates: the compiler set, views-full, the projection gates less
      "Rule off"; the docs' examples (core suite).
- [ ] Docs: CHANGELOG (the switch is gone); the release notes say so.
- [ ] Independent review.

**Note (item 1):** since #1524, Trig itself needs one `?` to check
with `RIG_PROJECTION=0` (`return ?c` at src/module/resolver.rig:950;
0.7.4 accepted it bare). Item 1's comparisons (`tools/emit-equal
--trig`) add it, with `tools/migrate-0.7.py` run rule off, only in
their scratch copy; Trig is not changed. Removing the switch ends the
need.

**Bars:** check cost 0.15% (recorded, PLAN "Process"); the change
removes work, so expect fewer. Run time: Zig identical for every edited
file, so none applies.

**Sources:** [PLAN.md](PLAN.md) ("Item 10 add"),
[REVIEW-final.md](../projection/reviews/REVIEW-final.md) (M2, L3),
[gates.md](../../../../internals/process/gates.md#the-projection-gates).

## 10. Slow row 3: the small-pages memory trade

**Scope:** measure fix4, fix5 and the 2 MiB-half variant against main on
matched hardware, memory and time with CIs together. The owner decides
with the numbers. Out of scope: landing any variant before he does.

**Owner:** "Measure fix5 against both the current baseline and fix4
using matched hardware and workloads. Evaluate memory savings,
execution time and confidence intervals together." (PLAN, 2026-12-16.)

**Done means:**

- [ ] The precondition: pup has 256 or more free order-9 blocks after
      compaction, and base shows AnonHugePages above 0 on Compiler c4
      (`fix5/scripts/probe.sh`). Getting there may need a pup reboot or
      ZFS ARC limits: the owner's call.
- [ ] The rerun plan of FIX5-report.md, steps 1-5: the patches on
      current main; builds on pup through `rig:build`; c1 parts on CPU 6
      (`ripsaw run -l rig:timing --on 6 --solo`), multi-core parts on
      mask 0,1,3,6 at `--checkers 4` and `8`; Compiler, date-fns,
      supabase-studio, mikro-orm; 15 scored rounds, 5 arms shuffled
      (base, an A/A copy of base, fix4, fix5, half); parts logged
      fragmented dropped.
- [ ] The report: each variant against base, and fix5 and half against
      fix4: medians, peak RSS, paired bootstrap 95% CIs
      (`fix5/scripts/score.py`).
- [ ] The decision to the owner as numbered choices with a default.
- [ ] If a variant lands: the 6-9 Linux alloc unit tests that assert
      huge pages for a non-leading heap updated; Trig's release-check;
      the runtime timed on pup (gates.md); slow-rows row 3 closed.

**Bars (recorded, FIX5-report "Rerun plan" step 5):** no median more
than 1.5% slower, and the CI's upper bound under 2%. Memory: no bar is
recorded; the owner decides the trade (rules.md: memory traded for speed
is his).

**Sources:** [FIX5-report.md](FIX5-report.md), `fix5/`,
[slow-rows.md](../../../../internals/slow-rows.md) row 3.

## 11. Closing 0.7.x

**Scope:** PLAN's "Closing 0.7.x": a final independent audit of the
whole series, the first-try usability exercise again, every release
gate on the final source, an account of anything left and why; then the
release and Trig's pin.

**Done means:**

- [ ] The audit reconciles every deferred item, known regression,
      soundness concern, open review finding and unresolved language
      decision (PLAN), including: SCOUT's 31 rows each with disposition
      and evidence; everything found during 0.7.4; the slow-rows
      ledger; DIAGNOSTICS.md's "can wait" rows; weak-spots and backlog
      items 0.7.x touched. Kept in the records.
- [ ] The usability exercise rerun on the build (REVIEW-design-usability's
      12 tasks): the design expects 12/12 after one message (design §9).
- [ ] [release.md](../../../../internals/process/release.md) in full:
      the release commit (`build.zig`, README, CHANGELOG, the notes,
      HANDOFF); on that commit, `all` on burst and the Mac, Trig's unit
      gate, release-check and full gate with its sign-off, loco's light
      gate, the bench guards, the projection gates.
- [ ] The release notes list every form 0.7.4 accepted that 0.7.5
      rejects (item 1's 256 shapes, and cause C), with
      `tools/migrate-marks.sh`; Trig warned first (rules.md).
- [ ] **Open release check: wall-time solos on pup.** Each timing below ran
      first as non-solo `--on 6` parts judging user-mode instructions only
      (as C123 and C127, while pup was held quiet for emdb's landing
      gates); its PR could merge on that and its gates. Each still owes
      its solo parts (`ripsaw run -l rig:timing --on 6 --solo`, the noise
      method, an A/A arm) before the 0.7.5 tag:
      - [x] item 1 (#1538): check cost, base 42dce1f74 / main 5ca54586e /
            head 0d495fe11 (the merged head), rule on and off, Trig and
            bench/check's workload. Met 2026-12-17: a host-wide solo just
            after pup's reboot, 15 shuffled rounds on P-core 6, A/A arm.
            Trig, head vs main: wall 0.51% faster ± 0.48 with the rule on
            (instructions +0.007 ± 0.007%), 0.06% faster ± 0.36 off; A/A wall
            ± 0.45%. The workload: level within its ± 3% A/A. No wall loss.
            Results: pup `/zfs/trig-pup/rig-stage/results-1217-0926/`
            (`an-1538-wall.txt`, `stat-1538-wall.out`);
      - [ ] items 2 and 3 (#1532, #1533): the closures pair in one solo,
            three shuffled arms (main / #1532 / #1533);
      - [ ] item 10 (§10, slow row 3): after the one `compact_memory` the
            owner approved.
- [ ] The owner approves the release and the tag.
- [ ] Trig's pin PR, with pr-measure showing row 9b's 0.065% gone.

**Bars:** each gate's own pass bar. For the record in the release notes,
0.7.5's check cost and Trig's run time against v0.7.4 with the noise
method, within 0.15% beyond what slow-rows row 9 accepts *(default; the
owner may change)*.

**Sources:** [PLAN.md](PLAN.md) ("Closing 0.7.x"),
[release.md](../../../../internals/process/release.md),
[SCOUT.md](SCOUT.md), [REVIEW-design-usability.md](REVIEW-design-usability.md).
