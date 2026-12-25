# AGENTS.md: working on Rig

What Rig is, what the compiler must guarantee, where things live, how to
build and test, how a change is made, and the traps. This page changes
only when a rule does; where Rig stands and what comes next is
[HANDOFF.md](HANDOFF.md), read next.

## What Rig is

Rig is an indentation-sensitive systems language that compiles to Zig.
It aims for the readability of Python and Ruby, the cost model of Zig
and C, and the memory safety of Rust: no garbage collector, no hidden
allocation, no hidden reference counting, no silent control flow. The
compiler checks a program, writes Zig, and Zig optimizes and links.
Ownership is visible where it happens, as one-character sigils that mean
the same thing everywhere; words are libraries.

The six families of sigils are on one page in [docs/QUICK.md](docs/QUICK.md),
and each is taught in [docs/learn/01-sigils.md](docs/learn/01-sigils.md).

Brackets after a name are compile time (`List[Int]`, `cap[8]`), parentheses run
time. The whole ownership model is [docs/CORE.md](docs/CORE.md).

## The North Star: what the compiler must guarantee

These are about the compiler, not the process. They do not bend.

1. **Accept means correct.** If `rig check` accepts a program, the
   emitted Zig compiles, runs, and does what the source says. Anything it
   cannot lower correctly is rejected with a Rig diagnostic: never a Zig
   error, an `@compileError` placeholder, or a construct silently dropped.
2. **Safe code cannot corrupt memory.** Use after move, double free, use
   after free, dangling views, and leaks in safe Rig are compiler bugs.
   Only `raw` code may break this. "Runs clean" means clean under
   `RIG_SANITIZE=1`, which the test runner sets.
3. **Effects stay visible.** Every sigil survives as a named node in the
   IR. No feature hides a move, clone, allocation, failure, or mutation.
4. **One classifier per fact.** Whether an expression is a place, a made
   value, or a view is decided once, by a positive list, and
   recorded. The checker checks exactly what is emitted: emit decides
   nothing the checkers did not walk.
5. **Ownership features fit the Core.** A change that touches ownership
   fits `docs/CORE.md` in a paragraph (CORE §10), or changes the Core
   first, as its own reviewed change the owner agrees to.
6. **Docs claim only what runs.** Every `rig` example in the docs is a
   test. A rule decided but not built is shown in a `rig pending` block.

## The map

The compiler is one pipeline; [docs/internals/INTERNALS.md](docs/internals/INTERNALS.md)
("Pipeline", "Source map") describes each pass.

| Path | Role |
|---|---|
| `rig.grammar` | the Nexus grammar: tokens, the IR schema, the rules and the node each makes |
| `src/parser.zig` | generated from `rig.grammar` by `zig build`; not tracked |
| `src/rig.zig` | the `Lexer` wrapper (layout, line joins, token classes) and the `Parser` wrapper (rewrites the tree into the semantic IR) |
| `src/diag.zig` | the diagnostics every pass collects and the CLI prints |
| `src/fixits.zig` | the fix-it table: each old spelling the compiler knows a new one for, as data; the error that meets one carries its fix, which `rig check --fixes=json` prints, and an exact one is checked on as its new spelling |
| `src/modules.zig` | loads `use`d files and checks modules in dependency order |
| `src/sema.zig`, `resolve.zig`, `typecheck.zig`, `cteval.zig` | names, declarations, types, effects, the facts table, and compile-time functions |
| `src/lower.zig`, `lir.zig` | lowering: each body to its LIR, which emit and the ownership checker read, and the storage deciders, which say once what hidden storage emit makes |
| `src/ownership.zig`, `src/ownership/` | the ownership checker: moves, loans, drops, one file per part of the Core |
| `src/proofs.zig` | the index, byte, and add checks known to pass, which emit omits |
| `src/accounts.zig` | each frame's account, its values, reach, and operations, counted on its LIR |
| `src/inlining.zig`, `returns.zig`, `symbols.zig` | program-wide inlining decisions; which functions never return (Zig's `noreturn`); the program's `:name` symbols |
| `src/facts.zig` | emit's read-only view of a checked module: the checkers' recorded decisions, and how each type is held in Zig |
| `src/emit.zig` | Zig code generation, one file per module |
| `src/table.zig`, `nametable.zig` | how a `Table[T, n]`'s slots are held; the constant table that finds an enum's variant by its text (`E.from_text`) |
| `src/units.zig`, `split.zig` | split builds: which unit owns each function, and the runtime's state shared across units |
| `src/runtime.zig`, `sched.zig`, `tasks.zig`, `net.zig`, `alloc.zig` | the runtime, scheduler, tasks and actors, sockets, and the allocator of release builds (a heap per thread), embedded in `bin/rig` and written beside each program |
| `src/ordered.zig`, `unordered.zig` | the hash tables behind `Map` and `Set` (ordered) and `HashMap` and `HashSet` (unordered), written beside the runtime |
| `src/fp/` | float formatting and parsing, vendored from Zig's coming `std.fmt.float` (MIT, its notice in `fp.zig`); written beside the runtime, and dropped for `std` once Rig's Zig ships it |
| `src/main.zig`, `lsp.zig`, `editor.zig` | the CLI (`rig --help`), the language server, editor support |
| `src/fastmap.zig`, `stable.zig`, `timing.zig`, `map_trace.zig`, `lib.zig` | the compiler's own integer-keyed hash maps; its stable sort; the per-pass times of `rig check --time`; the Map trace of `RIG_MAP_TRACE=1`; the compiler as a library for `bin/rig-oracle` |
| `src/frames.zig`, `bolt.zig`, `pgo.zig` | what `rig build` does to an executable: reads each function's frame to warn of one larger than a page, lays it out again with BOLT (`--bolt`, Linux), and optimizes it by a profile (`--pgo`) |
| `std/` | the standard library (`.rig`, with Zig shims), embedded in `bin/rig`; `std/prelude.rig` is the built-in `Map` and `Set`, which no program imports |
| `test/rig/*.rig.test` | the behavior and rejection cases, one file per area |
| `test/cli/*.sh`, `test/torture/`, `test/oracle/` | command-line scripts, bad input, the reference ownership checker |
| `test/views/` | the generated ownership tests: the generators of programs that keep views through the names headers bind, each with the verdict its rule gives, the base compiler's verdicts frozen (`filter.txt`), today's findings (`known.txt`), and the driver, `views.py` |
| `test/search/` | by hand: generators of programs that move, store, and keep views, the judges that hold a compiler to CORE's verdict on each, and the faults that try the judges |
| `examples/` | whole programs, each run by the suite against its `# expect:` block |
| `bench/` | benchmarks against Zig, Tokio, Go, serde_json and others; each has a README, and the concurrency ones a PROGRESS.md |
| `tools/` | generators, migration scripts (`migrate-0.3.py`, `migrate-builtin-map.py`, `rename-interner.py`, `rarely-body.py`, `rename-task-bounds.py`, `state-bounds.py`, `migrate-float-min.py`, `migrate-matches.py`, `drop-write-parens.py`, `migrate-select.py`, `migrate-patterns.py`, `migrate-durations.py`, `migrate-loops.py`, `migrate-datetime.py`, `migrate-constant-makers.py`, `migrate-options.py`, `migrate-tov.py`; docs/MIGRATING-0.3.md says which to run; `migrate-0.7.py`, which applies every exact fix `rig check --fixes=json` gives until none is left and runs the once-steps, each file once by its committed `migrate-0.7.ledger`: docs/MIGRATING-0.7.md), `equiv.py`, the generators and their `--check`s (`gen-unicode.py`, `verify-unicode.py`, `x25519-table.zig`), the oracles the tests run (`terminal_ghostty.*`, `text_go.py`, `text_int_go.go`, `utf8_zig.zig`, `markers.py`, `map-trace.py`, `inline_budget.py`, `inline_grid.py`, `to-rig-test.py`, `zig-next.py`), `fetch-json-data.sh`, `json-undecided.py` (the JSON numbers std.json's Eisel-Lemire leaves undecided, found exactly), `fp-diff.py` (src/fp, Zig std's float parse and print, and Rig's `print` of a float, `math.shortest`, `Float.parse`, and float literals, against an exact reference; its halves `fp_diff.zig` and `fp_diff.rig`), `basecheck BASE`, which lists main's commits since BASE that touch the branch's files (docs/internals/process/gates.md), `gitdir`, which finds Rig's git directory for the suite's build store and `baseline`, `baseline SHA`, the path of a `rig` built at a commit (cached), and `emit-diff BASE`, whether `bin/rig` emits the same Zig as `BASE` for the examples, benches, std, and Trig: an identical emit skips the timing round (docs/internals/tests.md, "Emit diffs"); `store-trim`, which keeps the build store under 40 GB; and `gate-select`, which picks a gate's jobs by the files a change touched (docs alone run their examples and the scripts that read them; the rest is shadow mode: docs/internals/process/gates.md, "Selection") |
| `ZIG-0.17.md` | the Zig 0.17 reference every project's agents read, edited only here; after a change lands on `main`, `gh gist edit 57a74df35e17dacb30dcaa5d5164a27f -f ZIG-0.17.md ZIG-0.17.md` copies it to the gist the other projects link (where Rig meets Zig is INTERNALS, "Where Rig meets Zig 0.17") |
| `formal/` | λRig in Lean 4 (`cd formal && lake build`) |

Which document answers which question:

| Question | Document |
|---|---|
| Where does Rig stand, what is in flight, what comes next? | HANDOFF.md |
| What does a form mean? | SPEC.md (§1 Programs to §19 Reserved forms) |
| How is a form written? | docs/SYNTAX.md |
| What are the ownership rules, built and planned? | docs/CORE.md |
| How does the compiler work? | docs/internals/INTERNALS.md |
| What does the standard library offer? | docs/STD.md |
| How does std.terminal work, and how is it checked against Ghostty? | docs/design/terminal.md |
| How do tasks, actors, and the scheduler work? | docs/CONCURRENCY.md (the overview), then docs/design/concurrency.md, docs/internals/scheduler.md |
| How are tests written and run? | docs/internals/tests.md, test/README.md |
| Why is Rig this way? | docs/DESIGN.md, docs/design/mantras.md |
| Which Zig 0.17 APIs does Rig use? | ZIG-0.17.md; docs/internals/INTERNALS.md, "Where Rig meets Zig 0.17" |
| What is decided but not started? | docs/ROADMAP.md, docs/internals/backlog.md |
| Which ideas are kept but not decided? | docs/IDEAS.md |
| What problems have the docs found in the compiler? | the end of docs/internals/backlog.md |
| Why was it decided so, and what was measured? | docs/history/records/INDEX.md, and its ledger |
| What are APIs (`api Shape`), and which stage is built? | docs/design/apis.md |
| How is a Learn Rig journey written, and which remain? | docs/internals/journeys.md |

## Workflow

The toolchain is Zig 0.17.0 (`mise.toml`) and Nexus, which generates the
parser at every build. `zig build` uses `-Dnexus=PATH`, else `$NEXUS`,
else `nexus/bin/nexus` in the nearest parent directory
(`~/Data/Code/nexus` here). Run everything from the checkout's root.

```bash
zig build                          # bin/rig, ReleaseSafe; -Doptimize=debug for compiler work
zig build test                     # the Zig unit tests of the compiler and the runtime
zig build test-bin && tools/unit-run   # the same, built and run as two steps (pup)
bin/rig run f.rig                  # check, build (debug, leak-checked), and run
bin/rig emit f.rig                 # the root module's Zig
bin/rig check --time f.rig         # every checker; time per pass
bin/rig check --facts=sema f.rig   # what sema recorded (also =storage, =proofs, =frames)
bin/rig test --seeds=20 f.rig      # test blocks, deterministically, under seeds 1 to 20
RIG_SANITIZE=1 bin/rig run f.rig   # crash at any use of freed memory
RIG_LEAK_TRACE=1 bin/rig run f.rig # leaks with allocation stack traces
RIG_STD=$PWD/std bin/rig run f.rig # read std/ from disk, not the copy built in
```

Tests run with Swarm (`swarm`, from Rip):

```bash
swarm test/rig.rip                 # the core: every test file (the probes too), doc examples,
                                   #   examples, torture input, unit tests, oracle, test/cli
swarm test/rig.rip std-text        # one file: test/rig/std-text.rig.test
swarm test/rig.rip doc-SPEC        # one doc's examples (doc: every doc's)
swarm test/rig.rip cli.lsp         # one script of test/cli
swarm test/rig.rip views           # the sample of the generated ownership tests (test/views)
swarm test/rig.rip all             # core, the matrix (test/matrix.py's form x context x type
                                   #   programs), and `views-full`, every generated
                                   #   ownership test: the full suite, before a release
swarm test/rig.rip proofs          # by hand, after a change to src/proofs.zig
swarm test/rig.rip all -q          # -q, after the script, whenever the run is backgrounded or piped
```

The runner first rebuilds `bin/rig` with `-Dself-check=true`. The core
takes two to three minutes warm on the Mac, more after a compiler change
rebuilds every pack (the executables cases are built into; tests.md).
Failures land in `.swarm/died`, reasons in `.swarm/errors.log`.

**A test file** (`test/rig/AREA.rig.test`) holds cases: a header at the
left margin, then an indented body run as `main`'s statements:

| Verb | Passes when |
|---|---|
| `test "name", RESULT` | it runs, prints what `print(RESULT)` prints, and exits clean (no leak, no panic) |
| `bomb "name", "TEXT"` | it panics with a message containing TEXT |
| `fail "name", "L:C: TEXT"` | `rig` rejects it with each error given (position optional) |
| `fix "RULE", "LINE"` | `rig check --fixes=json` gives one error, with the fix of RULE (src/fixits.zig); the line fixed, or replaced by LINE for a suggestion, is LINE, and the program checks (and, with `prints:`, runs and prints that) |
| `code "name", "ZIG"` | the emitted Zig contains ZIG, spacing and `linksection(rig.preempt_section)` ignored |

A body that prints nothing has its last line printed; `'''` opens a
result of several lines. Options follow as `key: value`: `seeds: 20`,
`release: true` (also Zig's safe mode), `whole: true`, `exit: N`,
`errors: N`, `timeout: S`, and `known: "TEXT"` (a known bug: passes
while it fails with TEXT, fails the day it works or fails otherwise). Each case runs as its own process.

**A doc example** is every ```` ```rig ```` block in a Markdown file at
the root or in `docs/`, `docs/learn/`, `docs/launch/`, `docs/design/`, `docs/internals/`, `examples/`, or
`test/`. Followed by an
```` ```output ```` block it must print exactly that; ```` ```rig reject ````
with an ```` ```error ```` block must be rejected so; alone it must check;
```` ```rig fragment ```` only parses; ```` ```rig pending ```` must fail
until its rule is built. docs/internals/tests.md has the rest.

## How a change is made

The gates' commands and pass bars, the machines, the release steps, and
the owner's rules of work are in [docs/internals/process/](docs/internals/process/README.md).

1. **Worktree.** `wt new NAME` makes `~/Data/Code/worktrees/rig/NAME`,
   branched from `origin/main`. Never work in the main checkout.
2. **Design first,** for anything beyond a small fix: what it fits in
   the Core, what it desugars into, which tests show it. A change to an
   ownership rule, or a new std module outside the ROADMAP, goes to
   the owner before code.
3. **A failing case first.** A bug fix starts with a case that fails;
   mark it `known: "TEXT"` only if it will not be fixed in the same change.
   Fix the class, not the instance: check its siblings and add the case
   that would catch the next one.
4. **Implement** in the pass that owns the decision (the map), recording
   facts once rather than re-deriving them downstream.
5. **Docs in the same change.** SPEC, CORE, STD, and the others say what
   is true. Building a planned rule turns its `rig pending` example
   into an ordinary one and its *(planned)* into *(built)*. CHANGELOG gets
   the change, and HANDOFF the status.
6. **The gates.** Rig's core suite, `swarm test/rig.rip`, the scripts
   of `test/cli` among it, green; the
   full suite (`all`, with `views-full`, every generated ownership
   test, among it) runs before each major or minor Rig release
   (optional for a patch), not per change. A change to an ownership
   rule adds its family to test/views's generators before its code is
   written, and a finding it ends comes out of test/views/known.txt.
   A change to the compiler, the runtime, or std also passes Trig's
   light gate before it merges: from a Trig checkout, `tools/pup-rig
   COMMIT` builds the Rig under test on pup in its own folder,
   `/zfs/trig-pup/rig-<sha>` (reused when already built), and prints
   the `PUP_RIG=` to use; then `TRIG_RIG_OVERRIDE=1
   PUP_RIG=/zfs/trig-pup/rig-<sha>/bin/rig tools/light` runs a debug
   trig on Trig's six cli projects four ways
   each (own config, Trig's, `--pretty`, `--checkers 4`),
   byte-identical to tsc, in about a minute, and ends GREEN or RED.
   A change to the compiler also passes Trig's unit job, which caught
   what the light gate missed in 0.7.2 (rig#1503): from a Trig checkout
   on main, `tools/gate-rig --unit SHA BRANCH` (the full commit and its
   branch on Rig's origin) builds that Rig on burst and runs Trig main's
   light gate and unit suite with it, ending `gate-rig GREEN` or `RED`
   with the jobs that died (about 10 minutes; burst must be up, and the
   commit must have no `~/cpuq/worktrees/rig-<sha10>` there yet). Its unit
   tests run under RIG_SANITIZE=1. It does not replace Trig's full gate
   (its other suites and corpus) before a release.
   Trig's tools refuse a Rig other than the one in its `tools/rig-pin`
   unless `TRIG_RIG_OVERRIDE=1` says the Rig under test is meant (with
   `PUP_RIG` on pup, or `RIG` on the Mac).
   The light gate runs a debug Trig, which never uses the release
   allocator, so a change to `src/alloc.zig`, `src/sched.zig`, or
   another path only a release build takes also passes a release Trig:
   from a Trig checkout, `tools/release-check SHA BRANCH` (the full
   commit and its branch on Rig's origin) builds that Rig on burst,
   Trig's main in release on it, and checks Trig's output against tsc on
   26 projects at 1, 2, 4, and 8 checkers, ending `release-check SHA9
   GREEN` or `RED` (about 21 minutes).
   It also passes loco's light gate:
   from a loc checkout (`~/Data/Code/loc`, pulled), `rig/tools/light
   RIG=/path/to/bin/rig` builds loco with that Rig, runs its tests, and
   compares its output with the Rust loc's on 122 runs over several
   trees, Rig's and Trig's as frozen exports (`LIGHT_TREES`, gates.md),
   ending GREEN or RED (about two minutes). A change to tools, tests, or
   docs alone needs neither light gate, and its PR says so. A change to the
   runtime or scheduler is also checked on pup (below). A change to the
   compiler, emit, the runtime, or std also shows std.json's numbers in
   its PR: `bench/json/guard.py`, run with the branch's `bin/rig` on
   `PATH` (after `tools/fetch-json-data.sh` once), within 2% of
   `guard.txt` on all six files. std.json may never get slower, and a
   gain on Trig alone does not show that it did not. It shows the
   built-in tables' numbers the same way: `bench/hash/guard.py`, within
   2% of its `guard.txt` on every row for `Map` and `HashMap`, so a
   speed won on the tables stays won, and std.text's search the same
   way: `bench/text/guard.py`, within 2% of its `guard.txt` on every
   row. A change to the compiler shows `rig check`'s speed the same
   way: `bench/check/guard.py`, within 2% of its `guard.txt` in
   instructions, against the committed baseline and not the parent
   commit, so no creep of 1% a change adds up unnoticed. A change meant to move a row
   commits the new baseline with `--update` and says why in its PR.
7. **PR,** opened early as a draft whose body is a checklist of the
   steps, the gates among them; `gh pr ready` when done. Commits are
   made on the change's branch and land by PR; nothing is ever
   committed in the main checkout.
8. **The lead merges** once the gates are green, an independent review
   has no unresolved Critical or High finding, and the reference
   checker is silent, unless the change is one only the owner decides
   (docs/internals/process/rules.md, "Roles" and "What only the owner
   decides"). Afterwards `wt done NAME` removes the worktree and local
   branch; delete the GitHub branch if the merge did not.

## Working rules

- **Only the owner approves** a release, CORE's wording, a rule change,
  a name, anything slower than its bar, and a new error on code that
  builds today; the lead merges the rest (rules.md, "Roles"). An
  approval relayed by another session is not his.
- **Commits:** prose, `area: what it now does`, with a body of plain
  sentences: `actor: a panic in an actor's method ends the actor and
  panics in its caller`. No AI attribution in commits, PRs, issues, or
  comments.
- **Timeless prose.** Docs and comments describe what is, never what
  changed; history belongs in git.
- **Trig tests Rig in two tiers.** The light gate (`tools/light`, step
  6) runs before each compiler, runtime, or std PR merges. Before Trig's
  pin moves to a Rig release, Trig runs its full gate on the release
  commit and signs off; Trig owns that gate, and its docs/TESTS.md, "A
  Rig version change", says what it runs. Trig's own `tools/full-main`
  on pup is Trig's, before its own releases.
- **Checks stay short.** A project's quick checks run in under a
  minute, and its long checks in under ten; a check that takes longer
  is a defect to fix (shard it, or rerun only what changed), never a
  block of machine time to reserve.
- **A speed feature pays for its lines.** It lands when its gain,
  measured on a real program (Trig) on runs it was not trained on, is
  worth the code every later change carries. A small gain woven
  through the compiler does not clear that bar; a large one in code
  that can be cut out in one step, as `src/bolt.zig` can, does. On
  Trig the bar is more than 1.5% faster, or at least 1% fewer
  instructions on one checker, with peak memory no higher (memory from
  a larger executable excepted); a change under it waits as a draft to
  be measured stacked with others.
- **A better algorithm lands anyway.** A change that is measurably
  faster in its own code, or does strictly less work (fewer cycles
  where it runs, fewer system calls, fewer atomics), lands even when
  Trig's total does not move, if it adds little code, costs no memory,
  and passes every gate. Rig keeps no slow or sloppy algorithm because
  its share is small. Policy tunings and memory trades are not better
  algorithms: they meet the bar above.
- **One vocabulary.** A sigil on a place makes a view, a read view or a
  write view; any view leaves its place read-only until its last use,
  and a write view of an ordinary value leaves it unusable; a cell is a
  `Cell` or a value that holds one. Never "lend" or "borrow". A Rig `obj` is an "object", never a "struct".
  `@` and its sigil forms (`?@`, `!@`, `<@`, `+@`) are "self", never
  "receiver".
- **Taste.** Dissolve a problem rather than patch it; simplify; one
  word and one mechanism per idea. A second round of soundness fixes
  stops a feature for redesign ([RIG-MANTRAS](docs/design/mantras.md)).
- **Verify empirically.** Run the program, measure, read the code.
  Report results as they are, with numbers ("12% faster", never "+12%").
- **Speed:** measure time, interleaved, fastest of N; fewer instructions
  can be slower, and moving code shifts a hot loop by 5-7% on Apple
  cores, so `bench/`'s instruction guards cannot judge one. One
  comparison within 2% is noise ([tests.md, "Timing"](docs/internals/tests.md#timing));
  a gain of 1.5 to 2% counts only when it holds over at least 20
  interleaved rounds, with cycles backing the time.
- **Speed and memory changes are listed.** A PR that makes Rig faster or
  lighter adds its own row at the top of its part of
  [tweaks.md](docs/internals/tweaks.md).
- **Concurrency** cases run under `seeds: 20`, deterministic schedules
  that fail the same way twice.
- **Messages to the owner** are short, with decisions as a numbered list
  and a default for each.
- **Naming** is the owner's call, from a few candidates, each shown in
  a declaration, an error message, and a sentence of prose. His taste:
  short plain words, three letters where they read well (`obj`, `sub`,
  `fun`, `api`, `add`); a mark for a mechanic and a word for a library
  (`?{Shape}` for an API object); a word people already know, used for
  what it already means, over a coined one; no punctuation doing a
  keyword's job.
- **Sessions** (roles in docs/internals/process/rules.md): the owner
  approves what is his; the session that designed a change
  briefs the one that builds it, quoting his words; the builder takes
  it to "ready #N" for the lead to merge and sends its design questions
  back to the designer, who answers
  from the record and takes what the record does not settle to the
  owner. Sessions settle the rest between themselves, and an FYI needs
  no reply.
- **A change that rejects programs a release accepted** lists them in
  the release notes, and before it merges Trig gets a one-line note and
  a migration script.

Machine-specific practice (the owner's machines):

- **Running work.** Use `~/.local/bin/ripsaw` on the Mac, pup and burst.
  On the Mac run `swarm test/rig.rip -q` outside the pool, with no `-w`:
  Ripsaw caps the live tasks (`-w` only with another launcher).
  Leave `RIG_UNIT_LAUNCHER` unset so the driver submits each build and
  case to Ripsaw. On burst, `tools/burst-core` runs the release at a
  commit. An unavailable scheduler is an error. An explicitly empty
  `RIG_UNIT_LAUNCHER` opts out for local development. Pup has no Swarm
  or Rip. Submit each supported build and gate through `ripsaw run` on pup.
  Every command test/rig.rip and tools/baseline start
  runs with none of git's variables that name a repository, so a script
  that makes a scratch repository never writes into Rig's. The suite's
  build store lives in Rig's git directory, which `tools/gitdir` finds:
  from a plain copy of Rig with no `.git` of its own, set `GIT_DIR` (or
  `RIG_BUILD_STORE`), never a repository that encloses the copy. While
  iterating, run single areas; the core suite runs once, before landing.
- **dude** (`dude.local`) is an 18-CPU, 64 GiB Mac with its own Ripsaw pool
  and toolchain (`. ~/Data/Ripsaw/env.sh`). Since 2026-12-19 it is the main
  machine, and the core suite runs there in 8 to 22 minutes.
- **pup** (`ssh pup`) is a 22-core x86-64 Linux machine. A change to the
  runtime or scheduler runs `zig build test` there with
  `-Doptimize=debug`, `safe`, and `fast`, and the benchmarks
  `bench/tasks`, `bench/actors`, `bench/net`, and `bench/http`, whose
  PROGRESS.md files get a row for the Mac and for pup. Time arm64 on the
  Mac and x86 on pup, never on burst, a shared VM.
- **Sharing pup.** Run each build, gate or suite in the shared pool
  using the tool's default parallelism. The unit tests build and run
  apart. Use `ripsaw run -l rig:unit-build -t 20m -- zig build test-bin -Doptimize=…`,
  then `ripsaw run -l rig:unit -t 30m -- tools/unit-run`. For a short
  timing interval follow [Timing on pup](docs/internals/process/machines.md#timing-on-pup).
  Use prebuilt binaries on one P-core thread and check its sibling is idle.
  `ripsaw run -l rig:timing --on 6 --solo --why "scheduler timings" -t 15m -- KIT`.
  Solo drains this pool before starting the command. Check for other
  activity on the host before accepting a measurement. Keep the
  Mac otherwise idle. `/tmp` is a 16 GB tmpfs shared with other projects'
  gates: builds and outputs go on `/zfs`; only the timed binaries are
  copied to a folder of your own in `/tmp`, removed after (machines.md). `tools/pup-rig COMMIT` builds
  the Rig under test in its own folder. Never pause a running job
  (SIGSTOP) that has a timeout: it is killed the moment it resumes.
- **The Mac** uses `~/.local/bin/ripsaw`. Run standalone commands with
  `ripsaw run -l rig:build -- zig build`. Only the outer driver submits
  work. Keep Swarm outside the pool to allow per-case scheduling.
- **burst** (`ssh burst`) is a 96-CPU x86-64 Linux VM, shared, and
  billed by the minute: use it in short bursts, for correctness only,
  never timing. With healthy status and no other activity its timer
  allows shutdown after ten quiet minutes. A queued or sleeping job
  keeps it up.
  `ssh burst bash -s SHA [AREA...] < tools/burst-core` runs the core
  suite there at a pushed commit: a fresh clone of Rig and of Trig's
  main (for the oracle) on burst's ZFS, the build and every job through
  Ripsaw, deaths rerun with eight workers. It ends `GREEN` or
  lists what died twice. burst's bun, rip, and swarm are in
  `~/.bun/bin`, which a plain ssh command's `PATH` lacks. Work there
  only on its ZFS mounts (`~/cpuq/worktrees`, `~/cpuq-spill`,
  `~/.cache`); its root disk is small.
- **One session per worktree and branch.** A session never rebases,
  pushes to, or merges another live session's branch; it asks that
  session, or waits.

## Pitfalls

- **`src/parser.zig` is generated.** Edit `rig.grammar`; `zig build`
  regenerates the parser through Nexus. The grammar has no LALR(1)
  conflicts and Nexus fails on an undeclared one (INTERNALS, "Conflicts
  policy"). Nexus keeps verbatim copies of `rig.grammar`, `src/rig.zig`,
  and `src/diag.zig` in its `grammars/rig/`; its refresh copies Rig's
  main whole, so a change needs no note to Nexus.
- **The tree is not what the grammar says.** The Parser wrapper rewrites
  it before any pass runs (INTERNALS, "The parser wrapper"): a statement
  `<x` becomes `(drop x)`; `!x.v.push(1)` becomes `(!x.v).push(1)`; a
  `for` source sigil moves into the loop's mode unless it makes a view of a method
  call's self (`for x in !b.drain()`); `pub` on a member is
  stripped and recorded; a module-level `x = v` is a constant. Typecheck
  rewrites what only types decide where it finds it, and checks the
  rewrite in place: a `for` over an iterator becomes a `while`; a byte
  literal, a chain, and a spread are rewritten with the statement or
  declaration that holds them, which is rolled back and checked again;
  a group becomes its fields' parameters before any body is checked.
  `sema.check` runs once per module. Use `rig parse` and `rig
  normalize` to see both trees.
- **Hidden leaves.** A bare `for` and a closure padded to its type get
  synthetic `_` leaves whose span lies outside the source. Read a leaf
  through `rig.leafText` (which gives `_`) and slice source only through
  `diag.textBetween` or `diag.textOf`, which clamp to it.
- **The lexer decides by position:** newlines in brackets are spaces, a
  deeper `.` line continues the statement, a prefix sigil touches its
  operand. `rig tokens` shows the result.
- **Embedded sources.** `bin/rig` carries `std/` and the runtime inside
  it: after editing either, rebuild (or set `RIG_STD` for std).
  `bin/rig-oracle` in a worktree goes stale too; the runner rebuilds it,
  `zig build oracle` does by hand.
- **Docs are tests.** Editing any `rig` block can fail the suite, and an
  example that starts working while marked `pending` fails it too. A doc
  example's oracle entry is keyed by a hash of its text, so changing the
  text renames its line in `test/oracle/rejections`.
- **The oracle** (`bin/rig-oracle`, `test/oracle/`) is a second
  ownership checker written from CORE alone. The suite fails when the
  compiler accepts what it rejects, when its rejections change from
  `test/oracle/rejections`, or when it decides fewer functions than
  `test/oracle/coverage`. Never weaken it to make a run pass;
  compiler-only rejections are recorded in `test/oracle/differences`.
- **Emit decides nothing.** Emit reads `src/facts.zig`, not sema; a
  decision it needs is a recorded fact. Never take the address of a Zig
  temporary no storage fact names (docs/internals/weak-spots.md).
- **Timeouts under load** are not failures until a case times out alone.
- **Zig's `@intCast` from a signed type to a narrower unsigned one
  miscompiles in release builds** (LLVM `trunc nsw`). Rig's emitted Zig
  and runtime cast through the unsigned type of the source's width
  instead, until Zig fixes it.
- **Builtins.** A builtin call is `$name(...)`. Rig's own are `$size`,
  `$align`, `$type`, `$name`, `$plain`, `$variants`, and `$embed`; its
  raw builtins track Zig's names exactly (`$fromBackingInt`, `$trunc`),
  and a raw builtin's old spelling is rejected with a hint.
