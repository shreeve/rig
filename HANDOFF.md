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

- **Release:** `v0.7.2` (2026-12-15) is the latest tag (Zig 0.17.0,
  Nexus 2.4.0). It settles the rule for views ("Write `?` to keep a
  view. Leave it out to use one."), with the names a header binds kept
  by a `?`; adds `-> Never` and `reverse()`; and rejects nine kinds of
  program that read freed or changed memory. Its summary is
  [docs/releases/v0.7.2.md](docs/releases/v0.7.2.md); 0.7.1's and
  0.7.0's, the "syntax and errors" release of the plan to 1.0 (0.6
  names, 0.7 syntax, 0.8 std, 0.9 freeze, 1.0), are beside it. Every
  form 0.6.0 accepted that 0.7 rejects is in
  [CHANGELOG.md](CHANGELOG.md), and
  [docs/MIGRATING-0.7.md](docs/MIGRATING-0.7.md) migrates a 0.6
  program with `tools/migrate-0.7.py`. 0.7.3 follows with the
  generated ownership tests in the suite and an experiment: a place
  reached through a read view as a read view itself.
- **Trig against tsrs:** Trig beats tsrs in all 64 cells on pup, on one
  full board (slot 777: 64 win, 0 level, 0 loss), and in every cell of
  the Mac board of the same build (56 of 56 exact cells, 7 of 7 fast
  cells) ([record](docs/history/records/2026-11/64-of-64/README.md)).
  What is known about Trig's speed, and what is not to be redone, is in
  [docs/internals/trig-speed.md](docs/internals/trig-speed.md).
- **Releases:** every change, fixes included, ships in the current
  line, `v0.7.x`; an earlier line gets no further releases. Work lands
  on `main` untagged until the next tag; its release notes list each
  form the release rejects that the last one accepted, with its
  migration script.
- **The compiler** was rebuilt in place, pass by pass, from the tag
  `revamp-base` ([docs/internals/rebuild.md](docs/internals/rebuild.md)):
  one type store, names keyed by leaf id, one constant evaluator, each
  module checked once and lowered to LIR, which the ownership checker,
  the proofs, frame accounts, inlining, and emit read. `rig check` of
  Trig is 2.07x faster than at `revamp-base` on the Mac and 1.93x on
  pup, in 40% and 36% less memory; building Rig takes 18% longer on the
  Mac and 6% on pup
  ([record](docs/history/records/2026-11/v0.4.0-rc1-vs-revamp-base/README.md)).
  Emit with facts and ownership stand at their line budgets
  (architecture.md, "Line budgets").
- **Build modes:** debug (the default, leak-checked) and `--release`
  (Zig's safe mode). No mode drops a check; a program opts out only in
  its source, with `+%`, `-%`, `*%`, or a `raw` block. Release builds
  can be laid out by a workload with BOLT (`--bolt`, Linux) and
  optimized by a profile (`--pgo`, Linux and the Mac); `--strip` leaves
  out debug information, most of a large release build's time.
- **Branches:** `main` is the one long-lived branch. Work lands through
  short-lived branches and pull requests: plain git, with no CI,
  gates, or required checks.
- **Toolchain:** Zig 0.17.0, pinned in `mise.toml`. Nexus 2.4.0
  generates the parser at every build, from the sibling checkout's
  `nexus/bin/nexus` (AGENTS.md, "Workflow").
  [ZIG-0.17.md](ZIG-0.17.md) covers the Zig APIs Rig uses, and
  INTERNALS, ["Where Rig meets Zig 0.17"](docs/internals/INTERNALS.md#where-rig-meets-zig-017),
  where Rig depends on them. Its `@intCast` from a signed type to a narrower
  unsigned one miscompiles in release builds (LLVM `trunc nsw`); Rig's
  emitted Zig and runtime cast through the unsigned type of the source's
  width instead, until Zig fixes it.
- **Health:** a change lands on a green core suite (`swarm test/rig.rip`:
  the test files, the doc examples, their pending examples the planned
  Core rules, the examples, the unit tests, the oracle floors in
  `test/oracle/coverage`, the scripts of test/cli, and the probes of past
  reviews). A change to the compiler, the runtime, or std
  also passes Trig's and loco's light gates (AGENTS.md step 6). The
  full suite (`swarm test/rig.rip all`) and Trig's full suite
  (`tools/full-main` on pup; the last result is in
  `/zfs/trig-pup/full/LATEST`) run before each major or minor release,
  optionally before a patch. Nothing runs on a schedule: there are no
  crons and no nightlies. A quick check takes under a minute a repo and
  a long one under ten; one that takes longer is a defect to fix. No
  case is marked `known:`; a `known:` names the failure it waits for.

## In flight

- **Bounds checks** (Route A): they cost Trig 3.3 to 4.8% of its wall
  time in a build with `--pgo` and BOLT, and 3.4 to 5.2% in one with no
  profile. Trig's single node store (its item 16) is closed: a parallel
  parse cannot fill one store in place. Rig's proof steps come next, in
  a design round that first measures how many hot checks they reach, as
  a handle read from data is not provable by them.
- **0.7's fix-its** (item 10): the table, a diagnostic's fix, `rig
  check --fixes=json`, and resolution (an old spelling checks on as the
  new one, and a `fixed` module's importers are checked, so one run
  gives every fix) are built (docs/internals/INTERNALS.md, "Fix-its").
  The habit rows (another language's methods on built-in types, a
  module named with no `use`, `pair.0`) are built, and
  `tools/migrate-0.7.py` applies the exact fixes until none is left.

Nothing else is on a branch. Decided and not built:

- **The view vocabulary, PRs 3 to 5** (owner, 2026-11-20): the words
  of the docs and the messages are built; the compiler's identifiers,
  the tests' names, and the names the runtime and the emitted Zig carry
  are not (records/2026-11/loan-vocabulary/decisions.md).
- **The oracle's model of the hidden `E?`** (errors track 2's R3-3)
  ([round-report.md](docs/history/records/2026-10/consolidation/round-report.md)).
- **The hash race's open items** ([hash-race/](docs/history/records/2026-10/hash-race/)):
  the owner confirms the iterator names (`HashItems` and the rest);
  text-key rows trail zig-hash 1.2 to 2.6 times (a String key's slot is
  40 bytes, with no prefetch); and std's Map using a write view returned
  `from @` (`find` handing back the entry), a 1.3 to 1.9% ceiling on
  ts-pattern.
- **Deferred by the owner** ([records/2026-10/chains/](docs/history/records/2026-10/chains/)):
  a chain's function that can fail and `catch` on a chain, `T` meeting
  `none` as `T?` in loop and `if` values, and range values.
- **Slow rows kept for larger wins,** to fix now that the push has
  landed: `~/Data/Code/Claude/rig/rig/slow-rows-ledger.md`.

## Next, in order

1. **Mac builds past 128 MiB of code:** fixed in 0.5.0. A preempted
   program is linked with its code in `__text` and preempted at any
   size (`linkSealed`); a `--strip` debug build past the reach builds
   without preemption (`pastReach`). Left: a report to Zig, its text
   shown to the owner first
   (`~/Data/Code/Claude/rig/rig/zig-macho-thunks-report.md`).
2. **The v1.0 language list,** under review by the owner
   (`~/Data/Code/Claude/rig/rig/v1-review/SYNTHESIS.md`, not yet
   approved): did-you-mean errors that name the std function, one
   spelling each for constructors and membership, `for k, v` over a
   Map, typed std error sets, checked format specs in templates, and
   the rest of its list.
3. **The slow rows** kept for larger wins
   (`~/Data/Code/Claude/rig/rig/slow-rows-ledger.md`), each back to
   level or better.
4. **HashMap's layout:** a String key's slot of 40 bytes and no
   prefetch, where text-key rows trail zig-hash 1.2 to 2.6 times.
5. **Checks the checker proves,** through handles into stores
   (docs/ROADMAP.md).
6. **The LLVM backend,** planned for December 2026 (docs/ROADMAP.md).

Waiting on the owner's go, each in a fresh session:

- **Maps second to none.** A new race standing on both machines
  against every competitor in `bench/hash`, then the gaps by size, text
  keys first. No Map row may get slower.
- **The std pass:** each module of std against the best implementation
  in any language (yyjson for std.json, Ghostty for std.terminal), with
  the gap, then the gaps one at a time, each behind a speed guard.
- **The oracle's value loops:** `test/oracle/lower.zig` decides no
  function whose `while` yields a value, the shape a chain's rewrite
  makes. Measure its share, then lower that loop; its floors rise.
- **`rig lsp` on Nexus's generated server** (`nexus --editor --lang
  src/rig.zig rig.grammar DIR`): Rig fills in the generated `hooks.zig`,
  and analysis needs an entry to the checker that takes source in
  memory.

Where the rest stands:

- **APIs,** `api Shape` ([docs/design/apis.md](docs/design/apis.md)),
  are built in all five stages; what remains is in
  [docs/ROADMAP.md](docs/ROADMAP.md), "APIs, the rest".
- **`std.terminal`** matches Ghostty (pinned at `31bdcd5a7963`) on 416
  recorded cases and its fuzzer, and beats it on every corpus of
  bench/terminal ([docs/design/terminal.md](docs/design/terminal.md)).
  The next piece (a reading API for renderers, OSC, resize, or
  `std.tty`) is the owner's choice.
- **Compile-time functions** (`fun cap[n: Int] -> Int`, called
  `cap[8]`) run in the checker over integers, `Bool`, plain enums, and
  fixed arrays of them; the next forms are in docs/ROADMAP.md.
- **Learn Rig** ([docs/learn/](docs/learn/README.md)) has journeys 01
  to 12; how a journey is written is in
  [docs/internals/journeys.md](docs/internals/journeys.md). What the
  journeys and the docs found in the compiler is at the end of
  [docs/internals/backlog.md](docs/internals/backlog.md).
- **Everything else planned** is in [docs/ROADMAP.md](docs/ROADMAP.md);
  the decided engineering items, with their probe cases, are in
  [docs/internals/backlog.md](docs/internals/backlog.md).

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
