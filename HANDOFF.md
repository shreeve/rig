# HANDOFF: where Rig stands

This is the resume point for anyone, human or agent, picking up Rig
work. Read it first, then [AGENTS.md](AGENTS.md) (the rules) and
[docs/CORE.md](docs/CORE.md) (the ownership model every rule derives
from). What changed is in [CHANGELOG.md](CHANGELOG.md), and what is
planned is in [docs/ROADMAP.md](docs/ROADMAP.md). Why it was decided,
and what was measured, is in the records,
[docs/history/records/](docs/history/records/INDEX.md), whose ledger's
newest entry summarizes the latest rounds.

## Start here

A new session, human or agent, takes these steps in order:

1. **Read** this file to the end, then [AGENTS.md](AGENTS.md) (the
   rules, the map of the compiler, and how a change is made, its gates
   included), then the newest "RESUME HERE" entry of the
   [ledger](docs/history/records/ledger.md). [docs/CORE.md](docs/CORE.md)
   is the ownership model every rule derives from; read it before any
   change to the checker or the language.
2. **The speed brief.** Read
   [docs/internals/trig-speed.md](docs/internals/trig-speed.md): the
   goal and bar against tsrs, what is already known, the paths on pup,
   and what was measured and is not to be redone. The owner's standing
   preferences are in
   `~/.claude/projects/-Users-shreeve-Data-Code-rig/memory/MEMORY.md`.
   The work queue (`queue.md`, kept by Rig - Swiss) and the beat-tsrs
   list (`beat-tsrs-list.md`) are session notes outside the repository,
   in `~/Data/Code/Claude/rig/rig/`.
3. **See what is open:** `gh pr list` (drafts are being measured or
   wait on the owner), "In flight" below, and `git log --oneline -20
   origin/main` for what landed last.
4. **Work** in a worktree (`wt new NAME`, AGENTS.md "How a change is
   made"), never in the main checkout. Run `tools/basecheck BASE`
   before starting, before each gate run, and before asking to merge:
   it lists main's commits since BASE that touch the branch's files.
   Each compiler, emit, runtime, or std change passes the gates of AGENTS.md step 6, std.json's guard
   among them, and a speed change meets Trig's bar (AGENTS.md, "A speed
   feature pays for its lines").
5. **Ask the owner** what the record does not settle: a short message,
   with each decision numbered and a default for each. Only the owner
   approves a merge, a rule change, a name, or a release; an approval
   relayed by another session is not his.
6. **Leave it current.** A change updates its docs, CHANGELOG, and this
   file's status in the same PR; a session that ends adds a "RESUME
   HERE" entry to the ledger.

## Current state

- **Release:** `v0.4.0-rc1` (2026-11-27) is the latest tag, a release
  candidate; v0.4.0 final follows the docs revamp (Zig 0.17.0, Nexus
  2.0.0). Trig beats tsrs in all 64 cells on pup with Rig `rig-64of64`
  ([record](docs/history/records/2026-11/64-of-64/README.md)). Its summary is
  [docs/releases/v0.4.0.md](docs/releases/v0.4.0.md). What changed since
  `v0.3.0`, with every form 0.3.0 accepted that 0.4.0 rejects, is in
  [CHANGELOG.md](CHANGELOG.md), and
  [docs/MIGRATING-0.3.md](docs/MIGRATING-0.3.md) migrates a 0.2 program
  to 0.3 and, in its last section, a 0.3.0 program to 0.4.0.
- **Releases:** every change, fixes included, ships in the current
  line, `v0.4.x`; an earlier line gets no further releases. Rounds land
  on `main` untagged until the next tag; its release notes list each
  form the release rejects that the last one accepted, with its
  migration script.
- **The compiler rebuild is closed** ([docs/internals/rebuild.md](docs/internals/rebuild.md),
  its [ledger](docs/history/records/rebuild/ledger.md)): the compiler
  was rebuilt in place, pass by pass, measured against the tag
  `revamp-base`. `v0.4.0` carries one type store for the program, names
  keyed by leaf id, one constant evaluator, sema checking each module
  once, each module lowered to LIR as it is checked with each
  operation's kind, call record, operand role, and place decided there
  (typed operations), the storage deciders in lowering (`storage.zig`
  is gone), the ownership checker walking each body region by region
  and ending a view at its last use on the LIR's control flow, the
  proofs, frame accounts, and inlining on LIR, and emit printing its
  storage decisions, coercions, and call forms from LIR. `rig check` of
  Trig took 1.95 s and 397 MB at main 87e9b559a, where it took 3.95 s
  and 620 MB at `revamp-base` (fastest of 7 on burst, under load); on
  the Mac it retired 16.41G instructions before typed operations and
  16.18G after the last-use step. Two passes end over the budgets the
  rebuild set (typed-ops design): emit with facts is 13,470 lines
  against about 12,000, reachable only by merging emit's argument path
  and answers into the call record (families E3 and E4; E5, places in
  emit, was decided no), and ownership is 11,508 against about 9,000,
  reachable only by a region-driven transfer, one function per LIR step
  kind, which needs a design round. Both go to the cleanup round.
- **Build modes:** debug (the default, leak-checked) and `--release`
  (Zig's safe mode). No mode drops a check; a program opts out only in
  its source, with `+%`, `-%`, `*%`, or a `raw` block. `--release=fast`
  is a usage error naming those opt-outs, and the benchmarks' Rig rows
  measured in the fast mode wait to be measured again with `--release`.
  The concurrency benchmarks are, on the Mac and on pup
  (docs/history/records/2026-11/concurrency-bench-remeasure/README.md).
- **Branches:** `main` is the one long-lived branch. Work lands through
  short-lived branches and pull requests: plain git, with no CI,
  gates, or required checks.
- **Patterns and chains (built):** a pattern is tested with `x matches P`
  ([design/matches.md](docs/design/matches.md), #883): alternatives in
  parentheses that bind when they agree, `name?` and `none` in a
  payload, and `x as .p` rejected (`tools/migrate-matches.py` rewrites
  it). Fused iterator chains ([design/iterators.md](docs/design/iterators.md),
  #885) run as the loop they mean, with `min_by(key)` and `max_by(key)`
  (ties as Rust's: `min` keeps the first, `max` the last); a chain is
  typed stage by stage and its errors name the stage (#887); a range
  is walked by a cursor both loops continue, its inclusive end without
  overflow (#892, #895); `zip` and `enumerate` end in `count` or a `for`,
  and in `sum`, `min`, or `max` only after a `map` (#893). A clone ends a
  view before the call writes what it viewed (#888, CORE §6):
  `!@m.take(+best.key)` where `best` views `m`. On pup a `trim` written
  as a chain runs 10-13% faster than its hand loop. Deferred by the
  owner: a chain's function that can fail and `catch` on a chain, `T`
  meeting `none` as `T?` in loop and `if` values, and range values
  ([records/2026-10/chains/](docs/history/records/2026-10/chains/)).
- **Toolchain:** Zig 0.17.0, pinned in `mise.toml`. Nexus 2.0.0
  generates the parser at every build, from the sibling checkout's
  `nexus/bin/nexus` (AGENTS.md, "Workflow").
  [ZIG-0.17.md](ZIG-0.17.md) covers the Zig APIs Rig uses, and
  INTERNALS, ["Where Rig meets Zig 0.17"](docs/internals/INTERNALS.md#where-rig-meets-zig-017),
  where Rig depends on them. Its `@intCast` from a signed type to a narrower
  unsigned one miscompiles in release builds (LLVM `trunc nsw`); Rig's
  emitted Zig and runtime cast through the unsigned type of the source's
  width instead, until Zig fixes it.
- **Fork-join against Rayon** (bench/fork): ahead on every row on pup
  (psum 6-21% faster, qsort 30-34%) and on three of four on the Mac
  (qsort 8-9% faster, psum at ten workers 6%; psum at one worker level
  within noise). The free fork-join stack (#1157-#1175), the integer
  sort kernel (#1145), integer folds by vectors (#1146, Zig 0.17 only:
  remove on 0.18 if plain loops vectorize, INTERNALS "Known Zig 0.17
  issues") and the ring join (#1147) carry it.
- **Spawn** (bench/tasks): on pup 103 ns a task, from 150 after the
  fork-join stack and 125-138 before it (#1181, #1183;
  [records/2026-11/spawn-1119](docs/history/records/2026-11/spawn-1119/README.md)).
  On the Mac it is 12% faster at one worker, but slower at ten workers
  since #1181 and #1183, with fewer instructions (in flight, below).
- **Health:** a change lands on a green core suite (`swarm test/rig.rip`:
  the test files, the doc examples, their pending examples the planned
  Core rules, the examples, the unit tests, the oracle floors in
  `test/oracle/coverage`, the scripts of test/cli, and the probes of past
  reviews). A change to the compiler, the runtime, or std
  also passes Trig's light gate (`tools/light`, AGENTS.md step 6) before
  it merges: a debug trig on Trig's six cli projects, four ways each,
  byte-identical to tsc, in about a minute; and loco's (`rig/tools/light`
  in a loc checkout): loco built with that Rig, its output identical to
  the Rust loc's. The full suite (`swarm test/rig.rip all`, the core
  with the matrix's programs whose own Zig changed,
  built in packs), and Trig's full suite
  (`tools/full-main` on pup; the last result is in
  `/zfs/trig-pup/full/LATEST`) run before each major or minor release,
  optionally before a patch. Nothing runs on a schedule: there are no
  crons and no nightlies. A quick check takes under a minute a repo and
  a long one under ten; one that takes longer is a defect to fix. No
  case is marked `known:`; a `known:` names the failure it waits for.

## In flight

- **Inlining keeps drops out of line** (branch `inline-rule`, a draft
  PR): a function a parameter or local of which holds a value it drops
  is inlined only where one call reaches it (INTERNALS, "Inlining").
  Trig's release build runs 13% fewer instructions in Zig and peaks
  1.3 GB lower, its check within 0.05% of the instructions or fewer; it
  changes emitted code, so it lands after a board against tsrs and the
  owner's word.
- **Datetime** (owner's design v3, 2026-11-17, amended 2026-11-20 and 2026-11-22;
  [design/datetime.md](docs/design/datetime.md)): phase 0 measured the
  `Duration` layout, generated and checked the zone tables, and built the
  Jiff oracle (records/2026-11/datetime-phase0). Phase 1 (branch `datetime-p1`) builds
  `std.time`: `Duration` with its forms, its readers,
  arithmetic, rounding and text, `Monotonic`, and waiting; it removes
  `time.now()`, `time.Instant`, and the constants of nanoseconds, with
  `tools/migrate-datetime.py` and a patch for Trig
  (records/2026-11/datetime-phase1). Phase 1b lets a call give several
  unit keywords, which add up, `time.sleep(hours: 1, minutes: 30)`
  (records/2026-11/datetime-phase1b). Phase 2 (branch `datetime-p2`)
  builds `std.datetime`'s `Date`, `Time`, `DateTime`, and `Weekday`
  with Jiff's calendar math and the checks of their arguments
  (records/2026-11/datetime-phase2). Phase 3 (branch `datetime-p3`)
  builds `Instant` and `datetime.now()`, with RFC 3339, and removes
  `time.unix_ns()`, with its migration and a patch for Trig
  (records/2026-11/datetime-phase3). The owner then approved the strategy
  "total or visible" (2026-11-22; records/2026-11/datetime-strategy): no
  call in `std.time` or `std.datetime` panics, each is total or returns
  `!`, and `Duration` takes Jiff's 16 bytes, so `since` and `unix()` are
  total. The constant-argument rule gives `Date.new`, `Time.new`, and
  `DateTime.new` called with constants their plain type, checked as Rig
  compiles (records/2026-11/constant-makers). The keyword rule (branch
  `named-options`; [design/options.md](docs/design/options.md), its build
  plan's step 1) makes a parameter with a default an option, given by
  name, with `tools/migrate-options.py` and patches for Trig and loco; it
  takes `Time.new`'s second as required and names `DateTime.add`'s
  duration `duration`, and replaces std.datetime's position checks
  (records/2026-11/named-options-rule). Total or visible (branch
  `datetime-tov`, on the keyword rule; records/2026-11/datetime-tov)
  applies the strategy to phases 1 to 3: the 16-byte `Duration` with its
  `I128` readers; `!` on each `add`, `round`, `floor`, `Monotonic.at` and
  `add`, and `Duration`'s arithmetic, the `checked_` twins gone; the Unix
  makers and readers; `min()` and `max()`; a duration form with a
  number known only as the program runs folded into a fallible call's
  failure, clamped in a wait, or refused; no `panic(` in std's time
  code, with its test; the oracle with no saturation left out; and
  `tools/migrate-tov.py`, with a patch for Trig.
  Phase 4 (branch `tz-phase4`; records/2026-11/datetime-phase4) builds
  `TimeZone`, written to total or visible: the zone tables of IANA
  2026f committed in std with their freshness test, `named` with its
  check of a literal as Rig compiles, `fixed`, `utc`, `parse`, `name`,
  `offset_at`, equality and hashing by primary identifier, `zone_names`,
  `tzdb_version`, `local()` with `file.read_link`, and the pinned test
  table reached only from `std/datetime/zone_test.rig`; the oracle
  compares every zone's offset about each transition, none different.
  Groups, spreads, object update, and the `name:` shorthand (branch
  `named-groups`, the build plan's step 2;
  records/2026-11/named-options-groups) are a rewrite of the signature
  and the call checked twice, as iterator chains are, with
  std.datetime's `Period`, `DateFields`, and `ClockFields` as groups.
  Owners and read views in groups and object update (branch
  `group-owners`, the build plan's step 3;
  records/2026-11/named-options-owners) put a spread's sigil on each
  field that moves, read a group in its body as an object parameter, and
  let `from net` and `keeps net` name a group's view fields; an update
  of a `drop` type waits on the owner. Phase 5 (branch `zoned-phase5`;
  records/2026-11/datetime-phase5) builds `ZonedDateTime`, written to
  total or visible: `in_zone` from an instant, a date and time
  (`resolve:`), and a date; the readers; `add` (with the group
  `period`), `with` (with `date` and `clock`), `start_of_day`, `round`,
  `floor`, `since`, and the counts; equality, order and hashing by the
  instant; RFC 9557 with `default_zone:` and `conflict:`; and `today`.
  The oracle compares every zoned case, 2,187,579 answers in all, none
  different. Phase 6 (branch `format-phase6`;
  records/2026-11/datetime-phase6) builds `format`, its string checked
  against the type as Rig compiles, and `try_format`, with `%Z` from the
  zone tables; the oracle compares every format case and every zone's
  abbreviation, 2,345,658 answers in all, none different; and journey
  12, on dates, times and zones. The datetime library is complete.
- **The view vocabulary** (owner, 2026-11-20; #1192 landed PR 1):
  places, read and write views, read-only, unusable, and cells are the
  words of the docs, the messages, and the code. PR 1 is the wording; PR 2
  (branch `view-notes`) adds the notes "still used here" and the
  scope-end drop's message; PR 3 renames the compiler's identifiers, PR 4
  the tests' names, and PR 5 (branch `view-runtime`) the names the
  runtime and the emitted Zig carry and the matrix's cells
  (records/2026-11/loan-vocabulary/decisions.md).
- **Spawn on the Mac at ten workers:** 93-96 ns a spawn through #1180,
  116 with #1181, 101-184 (bimodal) with #1183, while instructions fall.
  The cause lies in coordination on Apple cores (wake timing, bursts on
  the ring, or efficiency cores). Concurrency traces it with xctrace and
  designs a fix; the check is a Mac spawn board and the correctness gates.
- **Pingpong on the Mac** against Tokio: the gap is `settle_wait`, the
  poller's 20 µs kevent timeout. Without it pingpong is level with Tokio
  (15.0 µs), but connect is 15% slower (58.8 µs, Tokio 62.4); 5 and
  10 µs are being measured, and the trade goes to the owner. On pup Rig
  makes fewer system calls than Tokio a round trip, and the 2.5% gap
  lies in the kernel.

- **The stable sort** (branch `sort-stable`, then `sort-drift` on
  it; owner, 2026-11-16, "fastest, within 2% of Rust's stable sort"):
  `sort_by`, `sort_by_key`, and `sort` of a type with its own `order`
  sort by driftsort (Rust's `sort`): powersort-merged runs, a stable
  quicksort for input without runs, small sorts by networks, inline so
  the comparator is inlined; std/sort.zig holds the element-moving
  loops. Text `<` compares eight bytes at a time (`rig.textLess`). The
  Zig ceiling (record's `programs/drift.zig`) is within 2% of Rust or
  faster on 39 of 48 rows (reversed input of a few thousand 7 to 8%
  slower); Rig's port is faster than the buffered merge on every row,
  and within 2% of Rust or faster on 58 of 64 (text 1.6 to 1.9 times
  as fast, sorted and reversed input faster, records level), 2 to 9%
  slower on random and small 16-valued Ints.
  Waits on the core suite, the Trig and loco light gates, and the
  owner. Records: `docs/history/records/2026-11/std-sort/drift.md`.
- **`task.poll(...)`** (branch `task-poll`; owner, 2026-11-27): the
  named select's receive, send, and task-end arms, committed only if
  one can complete now, else `none`, taken out with `if ... as r`; no
  waiting point, so it cannot fail, and no deadline arm. `match` on
  the poll with `none =>` waits on `match` of an optional subject, a
  decision for the owner. Lowers to
  `rig.pollValue`. For Trig's file loader, which interns names between
  results (hotspot-webpack item 1b). Waits on the gates and the owner.
- **`task.all` of tasks that give no value** (branch `task-all-subs`;
  owner, 2026-11-03): `task.all(f()&, g()&)!` waits for several `sub`s
  and gives nothing; a mix of tasks that give values and tasks that
  give none stays rejected; a task of a type parameter's type gives a
  value in every instance. It merges `task-all-fixes` (two rejections,
  listed in CHANGELOG), which lands first.
  Records: `docs/history/records/2026-11/concurrency-task-all/notes.md`.
- **FIFO reads on macOS** (branch `fifo-pool`): `file.read` of a FIFO,
  and a `File`'s reads of one, read without blocking and wait in a
  poll of at most 64 ms, since a read parked in the macOS kernel can
  miss a writer that opens and closes, writing nothing, and hang (the
  core suite's `cli.std_file_ops` died so under load). Waits on pup's
  `zig build test`, the Trig and loco light gates, and the owner.
  Records: `docs/history/records/2026-11/concurrency-fifo/notes.md`.
- **Functions that never return** (branch `noreturn-subs`): a `sub`
  whose every path ends in a `panic`, a call of such a function, or a
  `loop` no `break` leaves is emitted with Zig's result `noreturn`
  (`src/returns.zig`), for Trig's shared `debug.fail`, whose `void`
  result cost its parse phase 1.2%. No program's meaning changes. Waits
  on the Trig and loco light gates and the owner. Design:
  `docs/history/records/2026-11/never-returns/design.md`.
- **Allocator rounding** (branch `alloc-rounding`): a span takes its
  4 KiB units and no more, where its length was rounded to four buckets
  a doubling and 16 KiB units; Trig's peak memory on the Mac is 15 MiB
  lower on supabase-studio and 6 MiB on webpack, at the same speed.
  Small blocks to 8 KiB fall in eight classes a doubling, where there
  were four: 12 MiB lower again on supabase-studio, 2 MiB on webpack.
  Waits on pup's `zig build test`, the Trig and loco light gates, and
  pup timing. Design: lever 1 of
  `~/Data/Code/Claude/rig/rig/proposals/mem-census.md`.
- **`par.push`** (branch `par-push`): `par.push(!t, ?sizes, f)` of
  std.par pushes a Table's next slots at once and writes them on
  several tasks, a run each, for Trig's Ids.of (Trig branch `par-ids`).
  The owner approved the name and the build; it lands after the core
  suite, the Trig and loco light gates, and pup timing. Design:
  `~/Data/Code/Claude/rig/rig/proposals/table-par-fill.md`.
- **`shared.Map`** (branch `concurrent-map`, draft PR): a map
  several tasks fill and read, insert-only, lookups that take no lock
  and write nothing shared, values viewed in place. It rests on one
  clause added to Core sentence 9 (a word-Cell object's handles cross
  tasks); the owner approved the clause, after a review of four
  experts, and the name. Waits on pup's `zig build test` and the Trig
  and loco light gates. Design:
  `~/Data/Code/Claude/rig/rig/proposals/std-concurrent-map.md`.
- **A channel's receive of a niche-held `T?`** (branch
  `chan-niche-recv`): `Chan.recv` and a select's receiving arm give
  `rig.Opt(T)`, so a `Chan` of an object with a niche, a box, or an
  object that names its none compiles wherever its receive's value
  goes. Rig merges.
- **A thread with no alternate signal stack stops the program** (PR
  #1050, branch `runtime-hardening`): the main thread, workers and the
  blocking pool's threads exit with a message where they ran on. Level
  with main on both machines.
- **Raising the workers** (PR #1046, branch `raise-workers`):
  `task.workers(n)` after the first task raises the number of workers,
  never lowers it, for Trig, which learns its checker count once it has
  parsed. Level with main on both machines. The owner merges.
- **Dense stacks** (draft PR #1045, branch `dense-stacks`): a direct
  `f()&` whose target cannot need much stack takes a stack from one
  shared reservation, under a guard sealed after the link. Memory per
  task falls from 33.5 to 17.6 KB on the Mac and 9.1 to 5.2 KB on pup;
  `chain` and `spawn` cost a little. Packed slots build on it. The owner
  merges.
- **`task.cpus()`** (draft PR, branch `task-cpus`): the threads, cores,
  fast cores, and fast threads within the affinity mask and the
  container's quota, on macOS and Linux, in place of `task.fast_cores()`;
  Trig moves to `task.cpus().fast_cores`. The worker count is unchanged;
  making it follow `cpus().threads` is its own change.
- **Language review fixes** (draft PR, branch `language-review-fixes`):
  from the 2026-11-08 language review, nothing is written through a
  `!?T` (an element of `for x in !vv` over a `List[?T]`), a view of a
  module constant held in an object or array is a run-time value, and
  SPEC names the slots that make a template fixed text (Int, Bool,
  `Static`). Gates green on the Mac; the owner merges.
- **Small stacks, step 2: the cheap fixes** (draft PR, branch
  `cheap-fixes`; the panel's order is
  [records/2026-11/task-memory/small-stacks.md](docs/history/records/2026-11/task-memory/small-stacks.md)):
  free stacks shared between workers and returned in runs once they are
  idle, small-page advice on stacks, the deadlock walk on the worker's
  stack, every handler on the alternate signal stack. Shootdowns on
  bench-scale's `alloc` as tasks fall from 3,220 to 24-58 a run on pup
  at 8 workers; `spawn` is 47% faster on the Mac. Steps 1a and 1b
  (switch-first preemption, #1020, and the vector state off the stack)
  wait on #1007; step 4's census tool is next.
- **Backtick templates, T1** (owner-approved 2026-11-07; the design is
  [records/2026-11/templates-t1.md](docs/history/records/2026-11/templates-t1.md)):
  T1a, the record and pending rules (draft PR); T1b, lexing, parsing,
  the places, the `?String` buffer, and folding (draft PR, branch
  `templates-t1b`); T1c, `"""`, `'''`, and multi-line backticks (draft
  PR, branch `templates-t1c`). After T1: test files' `'''` results move
  to the closer's-column rule by a script.
- **`loop`, and loops that give no value** (draft PR, branch
  `loop-keyword`, owner-approved 2026-11-06): `loop` is a keyword and
  the one loop that gives a value; `while true`, a loop `else`, a `for`
  or `while` used as a value, and `break v` in one are rejected;
  `List.index_of`; messages for other languages' forms. It rejects
  Trig's 109 `while true` lines and loco's one, so Trig and loco run
  `tools/migrate-loops.py` before it merges.
- **The huge-page test follows the system's mode** (panel item 6): the
  allocator reads Linux's THP mode once and counts only the asking
  thread's node
  ([records/2026-11/huge-pages/gate-modes.md](docs/history/records/2026-11/huge-pages/gate-modes.md));
  no speed claim. Its Linux unit tests pass natively on x86 Linux in
  debug, safe and fast.
- **Parallel teardown at `os.exit` on the Mac** (draft PR, branch
  `exit-teardown`): a release build's `os.exit` stops the workers and
  unmaps Tables, segments and free stacks on four of them before
  `_exit`; Mac Tables take ranges of 32 GiB regions. Trig 9-18% faster
  at four and eight checkers on mitt, neverthrow and superstruct, 4-7% on
  tiny-invariant, level on zod3, ts-pattern and at one checker
  ([records/2026-11/exit/](docs/history/records/2026-11/exit/parallel-teardown.md)).
  Linux keeps its exit until parallel unmapping is measured on pup.
- **A task's maker keeps its worker** (research 29 #6): a yield check
  leaves work to an idle worker it wakes, and yields only when every
  worker is busy
  ([records/2026-11/spawn/](docs/history/records/2026-11/spawn/README.md));
  Trig's parse in waves (research 29 #4) builds on it. Its x86 timing on
  pup waits with the rest.
- **Preemption by signal** (#952), the default on x86-64 Linux and
  arm64 macOS in this change, for a program that makes tasks and no
  local task (docs/internals/scheduler.md, "Preemption"). Yield checks
  stay on other targets, in Linux debug builds, for local tasks, in
  `rig test`, and in the test runner's packs of seeded cases; its
  other packs are preempted, as each program would be built alone
  (`rig batch build --preempt`; `RIG_PACK_PREEMPT=0` turns it off), at
  no cost to the core's time on the Mac. The coverage
  gate is `test/cli/preempt_cover.sh`. On pup, signal against the
  yield checks on Trig is 1.3-3.3% faster with 3.8-4.6% fewer
  instructions at one checker, 4.0-6.4% fewer at many; fork-join's psum
  is 5 times faster on the Mac, near Rayon's; #1001 (four run-next
  slots) ended `hog`'s wait behind preempted tasks
  ([records/2026-11/preempt/](docs/history/records/2026-11/preempt/design.md)).

- **The revamp of the runtime and std**
  ([records/2026-11/revamp-runtime/](docs/history/records/2026-11/revamp-runtime/ledger.md))
  landed in three rounds, #902-#912:
  - the output lock never held across a program's `print` method;
  - panics that leave no lock, mailbox slot, or stack behind;
  - waits that park, and an edge on a socket that reaches every waiter;
  - file I/O with no lock or table, its descriptor and buffer moved
    into the pool call (`io.copy` in a task 2.2 times faster on pup);
  - one completion primitive for a task's end and an actor's answer;
  - one UTF-8 owner in std, and std.terminal's memory bounded;
  - "self" for "receiver" in the compiler.

  The owner decided the
  twelve std questions on 2026-11-04
  ([owner-decisions.md](docs/history/records/2026-11/revamp-runtime/owner-decisions.md)):
  the renames and behaviors of items 1-6, 8, 9, and 10's labels are
  built (`json.parse`, `JsonError` members with offsets, `order` for
  `compare`, BigInt's `Eq + Ord + Hash`, search by `x: ?T`, std.iter
  gone, Lemire's `random.int`, one `math.pow`), with
  `tools/migrate-std-0.3.py`; 7 and 12 stay as they are, and 11 is a
  later measurement.
- **The revamp of the compiler**
  ([records/2026-11/revamp-compiler/](docs/history/records/2026-11/revamp-compiler/ledger.md)):
  - **Phase 1, the front end and the type checker (#914-#917),
    landed.** It fixed nine accepted programs that misbehaved or crashed
    the compiler, among them three crossing holes for tasks and actors,
    and a `select` arm closure that read a dead frame.
  - **Simplifications:** ten type walks share one list of a value's
    parts; built-in type names are found through scope; compile-time
    calls have one argument check.
  - **Check speed:** `rig check` is 4.7% faster; `bench/check/guard.py`
    runs as documented and holds the new baseline.
  - **Its five decisions** were approved after a panel of three
    experts agreed with each
    ([panel-decisions.md](docs/history/records/2026-11/revamp-compiler/panel-decisions.md)).
    They landed in #922, with `select` as a value matched by `match` (#923),
    the conditional-expression binding rule (#924), and a fix for a
    check-speed regression on deep generic chains (#925).
  - **Phase 2 and the rest of v0.3.0's scope (#927-#937), landed:**
    ownership, storage, facts, and emit; the twelve std decisions
    (`tools/migrate-std-0.3.py`); a task returned with read loans;
    the `$type` rule; and by-name patterns (`tools/migrate-patterns.py`).
    Four more holes on main were closed.
  - **Next, right after v0.3.0 (the owner):** `@embed`, a task's end as
    a `select` arm, keyword durations, `as a, b` shadowing, two gaps in
    the oracle, emit's last decisions moved into storage, and the
    test/cli scripts as a gate for compiler PRs.
  - **Emit's last decisions** (branch `emit-facts`): the classifiers
    `Facts` still called are recorded decisions of the storage plan
    (`catch_all`, `match_selects`, `binds_string_bytes`,
    `hoists_results`, `through_write`, `bind_hold`, `compound_call`),
    and a `swap`'s kind is typecheck's record; a unit test holds
    `Facts` to reading records.
- **`select` as a value matched by `match`**, approved and built as
  a test case (records/2026-11/revamp-compiler/panel-select-*.md):
  `match task.select(add: !a.on_recv(), late: time.after(ms: 50))!` with
  arms `.add(v?)`, `.add(none)`, `.late`. A compile-time function that
  builds types may later replace `sema.selectType` without changing
  what programs write. The closure arms are the old spelling for this
  release (`tools/migrate-select.py`). A task's end is an arm too,
  built: `done: ?t.on_end()` views `t`, its variant carries nothing,
  and the body takes the result with `>t`; two task arms are a race.
  A receive or send arm's `!` is checked as a marked method's self
  is, so a read view of a handle, however reached, is rejected there
  as `!ch.recv()` is (records/2026-11/concurrency-lend-doctrine/select-read-view.md).
- **What `!` leaves a shared value** (owner, 2026-11-15, "Approve the
  defaults"; branch `lend-doctrine`), built: `!x` leaves `x` only
  read-only when it makes a write view of a Cell, a Signal, a channel, an
  actor, or a value that holds a Cell, judged by the type where it is
  viewed (Core §4). One fact, `loanOf`, recorded by typecheck, replaces
  the ownership checker's actor and select-arm exceptions; it accepts
  more programs and rejects none. The reference checker learns the rule
  from CORE's text in a change of its own
  (records/2026-11/concurrency-lend-doctrine/build.md).
- **Durations** (owner, 2026-11-04; branch `durations`), built: a bare
  number is seconds, an `Int` or a `Float`, and `ms:`, `us:`, `ns:`
  name the other units, wherever a duration is taken; `per:` is seconds. It changes what a
  0.3.0 program means, so `tools/migrate-durations.py` rewrites one
  (MIGRATING-0.3, "From 0.3.0 to 0.4.0"), and Trig and loco get its
  note before it merges.
- **A ternary's condition binds names** (owner, 2026-11-04), built:
  `v.id if r.decl as v else 0` and `r * r if s matches .circle(r) else
  0`, the names visible in the value before `if` only (SPEC, "Block
  expressions"). A postfix guard still binds none.
- **`$embed(path)`** (owner, 2026-11-04), built: a file's bytes as a
  `Static`, read when the program is compiled, from the directory of the
  file that names it and inside the program's directory (SPEC
  "Builtins"). `rig check` opens the file and reads none of it; the
  package holds a copy at `__rig_embed/PATH`, so other bytes are another
  build (INTERNALS, "Embedded files"). Trig's pre-built libs (its NEEDS
  item 70) can move from literals to files, and `!xs.extend_from_bytes(s)`
  (built) reads their records with one copy, for a `T` whose every bit
  pattern is a value (`sema.bytesRecord`, SPEC "List"). An embed is held
  at 16 bytes (`rig.Embed`, an assembler `.incbin`; Zig's own backends
  place it as `@embedFile` does), and its records may hold `Bool`s and
  enums, whose values the compiler checks when it reads the file
  (owner, 2026-11-04, the zero-copy design's decisions 4 and 6). A
  record is an `exact` object (`obj NodeRec exact`, owner 2026-11-05):
  its fields in declaration order with no padding, a Zig `extern
  struct`; every other object keeps Zig's layout. Zero copy itself
  (decision 1) is built: a large run mapped into an empty List in a Linux
  release build (`alloc.mapRun`; its Zig ceiling on Trig: mitt 17.3%
  fewer cycles, nothing slower)
  ([records/2026-11/zero-copy/design.md](docs/history/records/2026-11/zero-copy/design.md)).
- **The `for` header (t05)**, approved and not started: a use in a
  `for` header belongs to the loop's entry, not its body, where the
  header copies its source out, so `for x in a.arr` with a body that
  writes what `a` viewed is accepted (`review-header-paths-1-t05`, a
  `prod-strict` line of `test/oracle/differences`). The row's goal,
  rule, cases, and gates are in
  [records/2026-10/core-33d/next-handoff.md](docs/history/records/2026-10/core-33d/next-handoff.md)
  (row 2). It follows 33D (#859: a statement's loans end at their last
  use, CORE §6 rewritten) and the oracle taught CORE §6 (#861).
- **The oracle's model of the hidden `E?`** (errors track 2's R3-3) is
  the one piece of errors with data left
  ([round-report.md](docs/history/records/2026-10/consolidation/round-report.md)).
- **The hash race** (`bench/hash`; its panel's decisions in
  [hash-race/](docs/history/records/2026-10/hash-race/)): `Map` and
  `Set` are compiler built-ins over `zig-ordered`'s table, and `HashMap`
  and `HashSet` over `zig-hash`'s (INTERNALS, "The built-in Map and
  Set"). Open: the owner confirms the iterator names (`HashItems` and
  the rest); text-key rows trail zig-hash 1.2-2.6 times (a String key's
  slot is 40 bytes, with no prefetch); the lane fact that would let `for
  k in m.lanes()` index a `[n]T` with no test waits for an array index's
  proven form in emit; and std's Map using a write view returned `from
  @` (`find` handing back the entry, with `edit` and `ensure` on top), a
  1.3-1.9% ceiling on ts-pattern, timed on Trig on its own.
- **Byte equality** (`bytes-eq`, `bench/eql`): text `==`, string
  patterns, and the tables' text keys compare by the runtime's
  `bytesEql`, whose loads stay wide in code a `--pgo` profile finds
  cold, where `std.mem.eql`'s ran byte by byte (2.5% of Trig's cycles
  on zod3). It lands on Trig's zod3 timing under `--pgo`.

## Next, in order

1. **The cleanup round** for Rig and Trig, which the rebuild hands
   on: emit's and ownership's lines (E3 and E4 for emit; a design
   round for ownership's region-driven transfer), the dead and
   duplicate code a coverage run finds, and the docs.
2. **The v1.0 language list,** under review by the owner
   (`~/Data/Code/Claude/rig/rig/v1-review/SYNTHESIS.md`, not yet
   approved): did-you-mean errors that name the std function, one
   spelling each for constructors and membership, `for k, v` over a
   Map, typed std error sets, checked format specs in templates, and
   the rest of its list.

The owner's priority is Trig's speed against tsrs; memory counts where
it buys speed. Trig checks with several checkers in tasks, and its
output equals tsc's at each count. Standing-8
([tsrs-standing-8.md](docs/history/records/2026-10/hash-race/tsrs-standing-8.md),
#882, PGO Trig after rig#873's packed small objects) measured it
against tsrs as shipped: ts-pattern 10.6% slower at one checker and
32.8% at four, zod3 31.8% and 42.9%, with 34-51% more peak memory on
the large projects. Since then Trig has tsrs's lazy member tables
(trig#249: ts-pattern 1.3% faster at one checker, zod3 2.8% and 5.1%
at four, about 10% less peak memory on both), so the next standing,
standing-9, measures from there. The leads, in order:

1. **`get_property_of_type_ex`'s extra calls,** 1.8-2.25 times tsrs's,
   counted by call site.
2. **Flow and name resolution:** their counts match tsrs's, and their
   gap is cost per call (zod3).
3. **The head:** parse and bind cost per node, and file calls off the
   blocking pool.
4. **Trig's full suite in under ten minutes:** split release builds
   (rig#854's units: 3.1 minutes against 28.6 on pup), one shared build,
   and smaller shards. Its two release compiles take 31 and 18 minutes,
   and its 300-test chunks about 15 minutes each.

Waiting on the owner's go, each in a fresh session:

- **Maps second to none.** A new race standing on both machines
  against every competitor in `bench/hash`, then the gaps by size, text
  keys first (they trail zig-hash 1.2-2.6 times). No Map row may get
  slower.
- **The std pass:** each module of std against the best implementation
  in any language (yyjson for std.json, Ghostty for std.terminal), with
  the gap, then the gaps one at a time, each behind a speed guard.
- **A worker cap by default:** the test runner uses about 60% of the
  cores when not under `cpuq run --driver`, and cross-builds go through
  cpuq, so several sessions never overload the Mac.
- **The oracle's value loops:** `test/oracle/lower.zig` decides no
  function whose `while` yields a value, the shape a chain's rewrite
  makes. Measure its share, then lower that loop; its floors rise.
- **Trig's HANDOFF** lists what landed only to #223; it is brought up
  to date in Trig.

What was measured and is not to be redone (table coloring, prefault,
sparse links tables, the relation cache's key and path, Map calls out
of line, store-forward stalls, loop bounds checks, re-checked optionals
and tags, parse-time atoms, broad-corpus PGO, and more) is in the
brief's "Do not redo"
([docs/internals/trig-speed.md](docs/internals/trig-speed.md)).

Beside these, `rig lsp` moves onto Nexus's generated server (`nexus
--editor --lang src/rig.zig rig.grammar DIR`): Rig fills in the
generated `hooks.zig` (tokens, Rig-worded syntax errors, analysis of
the editor's unsaved text, completion words), and analysis needs an
entry to the checker that takes source in memory.

APIs, `api Shape` ([docs/design/apis.md](docs/design/apis.md)), are
built in all five stages. What remains, objects of an API with an
associated type (Stage 4, phase 5), the Lean model's crossing
obligation (Stage 5, phase 3), and owned closures as objects (Stage 5,
phase 4), is in [docs/ROADMAP.md](docs/ROADMAP.md), "APIs, the rest".

`Map`, `Set`, `Hasher`, `Order`, `Printer`, and `Symbol` are built in;
the run-time string interner is `text.Interner` in `std.text`. Trig
moves to these names with `tools/migrate-builtin-map.py` and
`tools/rename-interner.py`.

An object's optional is the size of the object where a field has room
for `none` (a String's, List's, box's, or handle's address, a `Bool`,
an enum's spare tag), an object that is an id names its own
(`none id == 0`), and every other flag optional is written in one
store. On Trig's binder (checker.ts, x86), a 4-byte `Node?` measured
14% faster and the one store alone 7%; Trig takes the first by naming
`Node`'s none and writing `none` for its `Node(id: 0)` placeholders.

Release builds on Linux can be laid out by a workload with BOLT,
`rig build --release --bolt -- WORKLOAD`: 7.6 to 7.9% fewer cycles on
Trig projects it was not trained on. They can also be optimized by
LLVM's profile-guided optimization, `rig build --release --pgo --
WORKLOAD`: Trig 10% faster with 14% fewer instructions on a project it
was not trained on, and 5-9% faster than BOLT alone
([record](docs/history/records/2026-10/perf-stage/pgo.md)). The same
flag works on the Mac: Trig 5 to 15% faster on projects it was not
trained on ([record](docs/history/records/2026-11/mac-pgo/README.md)). Release
builds omit frame pointers and stack canaries; `RIG_FRAME_POINTERS=1`
keeps the first for a profiler, `RIG_STACK_PROTECTOR=1` the second.
`rig build --strip` leaves out debug information, most of a large
release build's time ([INTERNALS, "Stripped builds"](docs/internals/INTERNALS.md#stripped-builds)).

`std.terminal`, a terminal emulator library, matches Ghostty (pinned
at `31bdcd5a7963`) on 416 recorded cases and its fuzzer, scrollback
included, and beats it on every corpus of bench/terminal. Its
decisions, model, checks, and what is left are in
[docs/design/terminal.md](docs/design/terminal.md). Nothing is in
flight; the next piece (a reading API for renderers, OSC, resize, or
`std.tty` last) is the owner's choice.

Compile-time functions (`fun cap[n: Int] -> Int`, called `cap[8]`)
run in the checker (`src/cteval.zig`) over integers, `Bool`, plain
enums, and fixed arrays of them, and a function value goes to any
task (SPEC, "Compile-time functions" and §18). The next forms, a call
over an enclosing generic's parameter (`[cap[n]]T`) and text
parameters, are in docs/ROADMAP.md.

Learn Rig ([docs/learn/](docs/learn/README.md)) has journeys 01 to 11.
Journey 07 teaches generics and built-in bounds, and 08 APIs of a
program's own and API objects of every form, Stages 3 to 5. Journey 12
is written last; how a journey is written, and its outline, are in
[docs/internals/journeys.md](docs/internals/journeys.md). What the
journeys found in the compiler and its docs is at the end of
[docs/internals/backlog.md](docs/internals/backlog.md).

`v0.3.0`'s migration guide is
[docs/MIGRATING-0.3.md](docs/MIGRATING-0.3.md), and CHANGELOG's
"Upgrading from v0.2.9" lists the 74 forms 0.2.9 accepted that 0.3.0
rejects. The scripts:
`tools/migrate-0.3.py` (box, list, string, obj, builtin, label, self,
const), `tools/state-bounds.py`, and, for programs written against
`main` between the releases, `tools/migrate-builtin-map.py`,
`tools/rename-interner.py`, `tools/rarely-body.py`, and
`tools/rename-task-bounds.py`. Over the 4,836 programs `v0.2.9`
accepts, `main` accepts 1,094 as written and 3,495 after the scripts;
the rest need a form of the guide's Step 2 or 4 by hand
([release-0.3.0.md](docs/history/records/2026-10/consolidation-2/release-0.3.0.md)).
Everything after that is in
[docs/ROADMAP.md](docs/ROADMAP.md); the decided engineering items, with
their probe cases, are in [docs/internals/backlog.md](docs/internals/backlog.md).

## Scope

The North Star (AGENTS.md) and `docs/CORE.md` are fixed points.

**In scope:**

- **Building the Core's planned rules.** Each is marked *(planned)* in
  `docs/CORE.md` and shown by a `rig pending` example. Building one
  turns its pending example into an ordinary one, in the same change.
- **The weak spots and open questions** in
  [docs/internals/weak-spots.md](docs/internals/weak-spots.md), bug
  fixes, docs, tests, and speed.
- **Language and library work toward the next release and Trig,**
  listed in [docs/ROADMAP.md](docs/ROADMAP.md). Each fits the Core.

**Needs the design owner first:**

- **A change to a rule.** It goes through `docs/CORE.md` first, as its
  own reviewed change, and needs the owner's agreement.
- **New library modules** beyond those in the roadmap, such as threads,
  and a new type built into the language.

A change that rejects programs a release accepted lists them in the
release notes.

## Conventions

- **Vocabulary:** *a sigil on a place makes a view.*
  - place: a variable, a field, or an element;
  - read view, write view: what `?x` and `!x` make;
  - read-only: what any view leaves its place until its last use;
  - unusable: what a write view of an ordinary value leaves its place;
  - cell: a `Cell`, or a value that holds one, which a write view leaves
    read-only. "Loan" is only the compiler's record; never "lend" or
    "borrow".

- **Commits:** prose, "area: what it now does", with a body of plain
  sentences and no AI attribution (AGENTS.md).
- **Comments:** timeless, describing the code as it is. History belongs
  in git.
- **The parser:** `src/parser.zig` is generated by `zig build` from
  `rig.grammar` and is not tracked; edit the grammar.
  `rig.grammar`, `src/rig.zig`, and `src/diag.zig` are mirrored
  byte-for-byte in Nexus's `grammars/rig`, so a change to them needs a Nexus
  re-sync.
- **Builtins:** a builtin call is `$name(...)`; Rig's own are `$size`,
  `$align`, `$type`, `$name`, `$plain`, `$variants`, and `$embed`. Rig's raw builtins track
  Zig's names exactly (`$fromBackingInt`, `$trunc`). A raw builtin's old
  spelling is rejected with a hint.
- **Speed work:** a speed feature lands when its gain on a real program,
  measured on runs it was not trained on, pays for its lines
  (AGENTS.md, "Working rules").
- **Merging:** after a branch merges, delete it locally and on GitHub,
  and remove its worktree. `main` stays the only branch.

## Who to ask

This file, AGENTS.md, and the records state the current facts, and are
enough to start from. Design intent and Core questions go to the owner,
as decisions with a default each; the records under
[docs/history/records/](docs/history/records/INDEX.md) hold the panels
and measurements behind every past decision.
