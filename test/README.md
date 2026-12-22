# Rig test suite

`test/rig.rip` runs Rig's tests with Rip's Swarm
([docs/internals/tests.md](../docs/internals/tests.md) is its spec): the cases of
`test/rig/*.rig.test` (every behavior and rejection test), every
```` ```rig ```` block of the docs, `examples/`, `test/torture/`, the
unit tests, the reference ownership checker's sets, the scripts of
`test/cli/` (alone as `cli`), the probes of past reviews,
`test/rig/probes-*.rig.test` (alone as `probes`), and a sample of the
generated ownership tests, `test/views/` (alone as `views`), all in its
core. Run it from the Rig directory:

```bash
swarm test/rig.rip                 # the core
swarm test/rig.rip cli             # the scripts of test/cli alone
swarm test/rig.rip probes          # the probes of past reviews alone
swarm test/rig.rip matrix          # the matrix's programs whose own Zig changed, built and run
swarm test/rig.rip views           # the sample of the generated ownership tests alone
swarm test/rig.rip views-full      # every generated ownership test (hours of CPU: burst)
swarm test/rig.rip all             # the core, the matrix, and views-full: the full suite, before a release
swarm test/rig.rip std-text        # test/rig/std-text.rig.test alone
swarm test/rig.rip doc             # the doc examples alone (doc-SPEC: SPEC.md's)
swarm test/rig.rip cli.lsp         # one script of test/cli, by its name
swarm test/rig.rip full            # by hand: every script with its sweeps whole
swarm test/rig.rip proofs          # by hand: the proven checks' differential run
test/matrix.py                     # by hand: the whole matrix, built and run
bench/json/check/compare.py        # by hand: std.json against Python's json
```

The core gates each change. `all` is the full suite, run before each
major or minor Rig release, and optionally before a patch; nothing runs
it on a schedule.

A case that fails lands in `.swarm/died`, with its reason in
`.swarm/errors.log`; the run lists each failure at its end and exits 1.

## Layout

| Path | What it holds |
|---|---|
| `test/rig/<area>.rig.test` | the behavior and rejection tests, as cases (docs/internals/tests.md) |
| `test/cli/<name>.sh` | a script that drives the `rig` command line (below) |
| `test/torture/<name>.rig` | bad input `rig run` must reject with a `file:line:col` diagnostic, never crashing |
| `test/rig/probes-*.rig.test` | the probes of past reviews, as cases (below) |
| `test/oracle/` | the reference ownership checker and its lists (docs/internals/tests.md) |
| `test/lanes/` | the SIMD lane grids `test/cli/lane_grid.sh` generates and checks |
| `test/matrix.py`, `test/hints.py`, `test/hints-allow` | the matrix; the check that a hint never suggests code that is rejected or that behaves differently (each fix an error offers compiles, and a binding runs and ends), and the wrong fixes it allows |
| `test/views/` | the generated ownership tests: generators, the base's frozen verdicts, the known findings, and the driver (below) |

Beside them, by hand: `bench/json/check/` compares `std.json` with
Python's `json` module, and `tools/equiv.py` proves a refactor changed
nothing (below).

## Examples

An example, `examples/<name>.rig`, is a whole program whose `# expect:`
block (the comment lines after it, `# ` taken off each) is what it
prints. `test/rig.rip` runs each as a `test` case. The cases of
`test/rig` give their results on their headers (docs/internals/tests.md).

## Doc examples

Every ```` ```rig ```` block in the Markdown files is a test, so the docs
cannot drift from the compiler. The contract each fence sets, and the
area each doc is (`doc-SPEC`), are in
[docs/internals/tests.md](../docs/internals/tests.md#doc-examples).

## Leak checking and the sanitizer

`rig run` builds in Debug mode, where the runtime records every live
allocation (address and size, no stack traces). The emitted `main`
defers `rig.finish()`, which prints
`error: rig: memory leak detected: N allocations (B bytes) never freed`
and exits 1 if anything is still allocated. A double free or a free of
memory that was never allocated panics. To see where leaked memory was
allocated, run the test again by hand with
`RIG_LEAK_TRACE=1 bin/rig run file.rig`: the runtime then allocates
through Zig's `SafeAllocator`, which prints a stack trace for each
leak.

A program that panics on purpose (a `bomb` case, one that gives its
`exit:`, and the CLI tests' panicking programs and `rig test` runs) runs with
`RIG_NO_CRASH_REPORT=1`. That only stops a crash report for its abort. On
macOS, `rig run` and `rig test` answer their program's crash themselves,
always, with or without it; a built program run directly files a report
there (the user's ReportCrash, ~/Library/Logs/DiagnosticReports, or the
system's, /Library/Logs/DiagnosticReports). On Linux the
program's core limit of exactly 1 keeps the kernel from passing it to the
`core_pattern` handler (apport). It still exits 134 with the same output.
`test/rig.rip` sets it for those cases alone and clears it for every other
program, whose crash is still reported on Linux, and on macOS when it is a
built program run directly; `test/cli/no_crash_report.sh` checks the status
and output are the same with and without it, on Linux the core limit, and on
macOS that both report folders stay empty for a panic under `rig run`
without it, while a built program's panic run directly still files a report.

The suite also builds every program it runs (`test` and `bomb` cases,
examples, doc examples with output) with `RIG_SANITIZE=1`,
which puts the sanitizing allocator under the leak checker. Each block
gets pages of its own, a free makes them inaccessible, and no address
is handed out twice, so reading or writing freed memory, or past the end
of a block, crashes at once with
`error: rig: use of freed memory at address 0x...` and a stack trace.
With `RIG_SANITIZE=1`, emit also fills each storage location it adds
(a call's evaluated arguments and the value it is called on, a statement's or header's
temporaries, a held or matched subject) with `0xAA` bytes when its scope
ends, so a view that outlives that storage reads garbage instead of a
stale value. A behavior test therefore fails on any leak, double free,
or use of freed memory, and on most reads of dead hidden storage. Run a
failing program by hand with
`RIG_SANITIZE=1 bin/rig run file.rig`. The sanitizer costs a few
system calls and two pages of address space per allocation, and an
allocation-heavy program runs several times slower, so a plain `rig
run` keeps only the leak checker. Each live
guarded block is a memory mapping, and Linux caps those per process
(`vm.max_map_count`); past about half that many live blocks (or
`RIG_SANITIZE_BLOCKS`, which tests set to reach the cap), the sanitizer
prints `rig: sanitizer: mapping limit reached; further allocations are
not guarded` once and allocates the rest normally, poisoning them when
freed. Leak checking still covers every block.

## Strict optionals

`RIG_STRICT_OPTIONALS=1 swarm test/rig.rip` runs the suite with every object's
optional held as a tagged struct, which Zig never lifts a value into
and never tests with `orelse` or `null` (docs/internals/INTERNALS.md, Emit,
"Optionals"). A program then compiles only if the compiler writes
every operation on such an optional through the runtime's optional
helpers, and prints what it prints in a plain run, so a run in this
mode that passes shows no optional site was missed. Run it after a
change to how emit or the runtime handles optionals.
`test/cli/strict_optionals.sh` runs one program both ways in every run.

## CLI tests

Each `test/cli/<name>.sh`, which the core runs (`swarm test/rig.rip cli`
alone), runs in
an empty directory with `RIG` (the compiler), `ROOT` (the checkout),
`RIG_OUT_DIR`, and `RIG_TESTS` set: the behavior and rejection tests,
as the runner writes them out (`behavior/<area>/<name>.rig` and
`reject/<area>/<name>.rig`, or `<name>/main.rig`). A program a script
needs exactly as it is lives in `test/cli/fixtures/`. A script sources
`test/cli/_lib.sh` for `fail`, `expect_eq`, `expect_has`, and
`expect_rc`, writes the programs it needs with heredocs, and passes when
it exits 0. Files starting with `_` are helpers, not tests.

A script builds its programs with `rig run|build|test ... file.rig`, a
function in `_lib.sh` that gives each root file its own output directory
under `$RIG_OUT_DIR/programs/`, and one more for each setting of the
variables that change what rig emits (`RIG_LEAK_TRACE`, `RIG_SANITIZE`,
`RIG_STRICT_OPTIONALS`, ...), whose Zig cache the harness keeps between
runs. Zig caches one build per root path and flags, and every program's
root is `__rig_main.zig` in its output directory, so programs built in
one directory, or one program built with and without such a setting,
would rebuild cold on every run. A script that reads nothing rig writes
in an output directory says so with a `# builds: shared` line: the
harness sets `RIG_BUILD_STORE` for it to the repository's build store,
so a program that any worktree has built the same is not built again. (`zig build-exe`
caches nothing, so `rig build` is always cold; prefer `rig run` when the
executable itself is not under test.) Call `"$RIG"` directly for
commands that build nothing (`check`, `emit`, usage errors) and when
the output directory is what the test is about.

A script keeps only what needs the command line: the `rig` command's
own exit status, the files and caches it writes, environment variables,
signals, pipes, the language server's stdio. What a program prints,
panics with, or is rejected with is a case of `test/rig` instead, built
in a pack. A script about rig's caches or its store runs most of its
checks against a stand-in Zig, keeping a real build or two. A sweep
checks by default the part that holds the bug it was written for, and
the whole of it with its variable set: `LANE_GRID_FULL`,
`INLINE_BUDGET_FULL`, `LSP_CHECK_FULL`, `NO_CRASH_REPORT_FULL`,
`PANIC_STATUS_FULL`, `TEXT_GO_FULL`, `UTF8_GUARD_FULL`, `UTF8_ZIG_FULL`,
`WIDE_MASKS_FULL` (`LANE_GRID_FULL=1 swarm test/rig.rip cli`). A
comparison with Go or with Zig's own library checks answers recorded
in a case, which a tool in `tools/` writes and the variable checks are
still the reference's.

## The JSON tests

`bench/json/check/compare.py` runs `std.json` over 10,511 generated and
hand-written inputs and compares each parse with Python's `json` module
(`bench/json/check/README.md` says how, and lists the groups). It runs by hand,
when `std.json` changes: with no group it takes every group, and
`--subset` a fixed, spread-out part of each. The groups `checker` and
`corpus` read third-party files that `tools/fetch-json-data.sh` fetches
into `bench/json/check/data/`. Without them those groups are skipped with a
note, and `JSON_REQUIRE_DATA=1` makes that a failure.

## The probes of past reviews

`test/rig/probes-*.rig.test` hold the probe programs written by past
reviews and audits, as cases named after their probes
(`review-arm-temps-2-m46 last arm index target view local`): a `fail`
case where the compiler rejects the probe, and a `test` or `bomb` case,
with what it prints, where it runs. Each is a probe that gives the
reference ownership checker a function whose lowered core no other test
or probe has; they give it most of the functions it decides
(`oracle.tests`, docs/internals/tests.md). The core skips their own checks, which double
its time, but its oracle job reads every probe; `swarm test/rig.rip
probes` (or `all`) checks what each prints or is rejected with. A new
review adds its probes as cases, to a probes file or to the test file
of the area it probes.

Probe batches started by hand should set `RIG_OUT_DIR=$(mktemp -d)` and
delete it afterwards, so they never write to the user cache.

`test/matrix.py` generates the programs where one expression form (a
place, a ternary, `o?`, `??`, `catch`, `if … as`, `match`, a call, a
constructor, `<x`, `+x`) stands in one context (a `print` argument, a
`?T` argument, `==`, a binding, a field store, a List push, `return`, an
element assignment, a `match` subject, a `for` source, a consuming
method's value, a test against `none` or a bare `.variant`) for each of
several types (Int, `?String`, `String`, `List`, `*T`, `^T`, an object with a `drop`,
a payload enum, and in a few cells an object holding a Cell, which must
be rejected), and holds each to one rule: `rig check` rejects it with a
`file:line:col` diagnostic, or it runs clean under the sanitizer. A
rejection by the parser, or for a name the program never binds, fails
the cell: the generator wrote a program that tests nothing. A slice of the
value, written with no sigil, stands as an argument where a `[]T` or a
`?String` goes, also while a later argument writes what it slices; and a
slice of an array, a List, a String, or a `?String` held owned, through a
read or write view, a `*T`, a box (or a write view of either), a field,
or a nested field, as an argument or
bound bare, stands while the owner is changed or replaced, or after its
last use. It also puts a
block-local binding at the tail of each kind of value block (an `if`
branch, a `match` arm, a `catch` handler, a nested `if`), with and without a `defer` that uses it, for a binding, a field
store, and a result. And it uses a view of a read `match` payload in
its arm, or returns or stores it, for each kind of type reached through
each kind of subject, runs other code on the stack before reading it,
and checks that a program that runs prints what the payload holds,
since the sanitizer cannot see a stale stack slot. It makes a view of a binding
that is a write view (a `match !e` payload of every subject, named,
guarded, nested, and of a branch of write views; `if !o as b` and
`while !o as b`; `for b in !v`, with an index and over an array; a `!T`
parameter; a `|!b|` capture; a held `b = !x`; a `defer` in the arm) of
a String, a
List, a `^String`, or an object holding a List, whole, sliced, or to a
call or `?@` method, then writes through the binding while the view
is live, or after its last use; a program that runs must print what the
view showed before the write. A read binding of a write view (`if o as
b` and `while o as b` of a local `(!T)?`) is written the same way, and
so is a match of a branch that reads a place holding a write view (bare
write views, `??` of an optional write view), through the binding or
through the place; every such program must be rejected
(`vieww.`). And it puts each header (`match`, `if … as`, `while … as`,
`for`) over a subject that reaches a place holding a write view through
a branch, through a path, `?.`, `??`, and `catch`, written bare, passed
as a read view (`?S`), and passed as a write view (`!S`), for a `!W` parameter and a
local write view, and writes through the place while a view of the binding lives; every such
program must be rejected (`hdr.`). A `while` step
reads what its condition binds, a view or an object holding one, while
the body grows what it views on each way to the step (the body's end,
`continue`, `continue $outer` from a nested `for`, `while`, or
`while … as`, also under a joined or `catch break` condition, an inner
loop, a `defer`, a `break`), and a program that runs must print how
many steps ran. And it puts a `while`, `for`, `while … as`, `match`, or
`if` in each kind of loop (`while`, `while … as`, joined, `catch break`,
`for`) that jumps once (`continue`, `continue $outer`, `break $outer`,
or `continue` in the inner construct's `else`) past a `defer` or an
owned local, and a program that runs must print the trace of passes,
steps, defers, and drops the jumps' meaning gives. Last, it changes or
reads a Cell (`set`, `replace`, `get`, a `Cell[List]`'s `push`, `pop`,
`clear`, and `c[i] = e`, and a `?@` method) of each kind of value
holding one (an object with a `drop`, the Cells in a part, a generic
type, a bare Cell) through the `*` handle it lives behind: directly,
through a `?T` parameter given the handle, and through a `?@`
method, in a statement, a loop that continues or breaks early, a
`defer`, and a loop that returns. Every such program must be accepted,
and print the state the operations give both in a debug build and
built with `--release`, where Zig's optimizer would expose a write
through a read-only pointer (`cellmut.`). A value holding a Cell made
or held anywhere but behind `*` (a local, a by-value parameter, a List
element, a temporary changed where it stands) must be rejected
(`cellmut.value.`, `celltemp.value.`). It also guards an index, a byte
read or write (of an integer or a `Simd`), or an add with each guard the compiler knows, and two
that prove nothing (`+%`, `or`), writes what the guard named between it
and the use in each way a program can (an assignment, a `!` view, a
closure, a `defer`, a branch, a `match` arm, a loop, `raw`, a shadowing
`new`, a step), and checks that `rig check --facts=proofs` lists at the
use exactly the tests its own table of the rules proves, and that the
program runs clean, or panics with the use's own message where the write
moved the index out of range, in debug and with `--release` (`proof.`;
`--deep` also nests each use). It puts a write of `i` (`bump(!i)`, a
`|!i|` closure, a nested `i += 1`) and a use of it in the slots of each
statement form (a call, a binding, an assignment and each target root, a
`return`, a `while` with a `continue` in each part, an `if`, a `match`
with guards, value forms, a `defer`), under a guard, and checks that the
use is proven exactly when the guard's facts reach its unit (no write of
`i` in it or on a path from the guard), and that each cell runs alike in
debug and with `--release` (`unit.`: each slot pair with `bump(!i)` and
`s[i]` under an `if`, and each slot with no write under each guard;
`--deep` runs every write, use, and guard). Every loop a cell
writes counts its passes and stops at a cap, and each program is
stopped past its time (`--timeout`), when its processes hold more than
its memory (`--mem`; an address-space limit would stop the sanitizer,
which reserves far more than it uses), or past 1 MB of output. `--rig`
tests another compiler.
It writes to a temporary directory
and commits nothing; `-k` picks cells by id and `-v` lists every result.
Its programs build in `rig-build-store` in the repository's git
directory (or `$RIG_BUILD_STORE`), and a passing run is recorded in
`rig-results-cache` beside it (or `$RIG_RESULTS_CACHE`), so `--delta`
runs only the programs whose emitted Zig changed. The repository is
the one `tools/gitdir` finds; from a plain copy of Rig, matrix.py stops
unless `GIT_DIR`, or both variables, are set. The suite's core runs
the reference checker over its programs (`oracle.matrix`).

`swarm test/rig.rip all` also builds and runs them, in 40 shards
(`matrix.run.N`), with `--own --delta`: the key leaves out the driver
and the runtime's files, so only a program whose own Zig changed is
built, outside the build store, its output removed once it passes.
matrix.py builds the programs that must run in packs, one `rig batch
build` of up to 400 each, and runs each from its pack: a cold shard
takes seconds, and a change that emits the same Zig adds about as
much. Before a release, matrix.py runs the whole matrix by hand with
the full key, which catches what a change to the runtime or the driver
alone broke.

To see every rejection's reason quickly, run matrix.py with `--rig` set
to a wrapper that runs only `rig check` and fails anything else, with
`-v`: all 16,239 programs in about 8 minutes, building nothing.

The build store is kept small by tools/store-trim, which the runner and
matrix.py run before they build: an entry unused for 5 days goes, and
the least recently used while the store is over
`RIG_BUILD_STORE_MAX_GB` gigabytes (default 40).

## The generated ownership tests

`test/views/` holds the generators of the 0.7.2 safety review, which
write 324,137 programs that keep a view through a name a header
binds (`match`, `if … as`, `while … as`, `for`, `matches`), each with
the verdict the header-names rule gives it (docs/CORE.md §2), in every
placement of the mark: `gen.py` (one header or a nest of two or three,
each way of reaching the owner or making a value in the header, each
part of the name, each way of keeping it, each next step), `twins.py`
(the same body as a header's name and as a `v: ?R` parameter, which
must agree), `loops.py` (loops over a part or a slice of a held view),
`maybe.py` (the temporaries of a part of a statement that runs on some
paths only, each part in each kind of statement, with a verdict from
CORE §3), and `traps.py` (hand-written traps). `filter.txt` freezes what the
review asked a base compiler (934b7f0f1): the families it rejects for
a reason the rule does not lift, which are dropped, the REF placements
it settles, and its verdicts where the judge reads them, so no run
needs that compiler.

`test/views/views.py` takes each program through `rig check`, builds
every accepted one in debug with `RIG_SANITIZE=1` and with `--release`
and runs both (once per distinct emitted Zig), runs the reference
ownership checker over every accepted one, and compares the Zig of a
family's placements, which must be the same. Its judge turns what they
say into findings, a `CLASS ID` line each: `0` a crash, `1` accepted
where the rule rejects, `2` no mark asked for, `3` a safe program
rejected, `4` to `8` the spelling rule's place, reports, and fixes, `9`
a twin's other verdict, `place` a family whose placements disagree,
`run` a run that is not clean or not the same in both modes, `out` a
family whose placements print different things, `oracle`
a function of an accepted program the reference checker rejects, and
`zig` a family whose placements emit different Zig (the docstring of
views.py has each). `test/views/known.txt` lists exactly the findings
main gives, sorted (an oracle finding with its function, rule, and
message). A run fails on a finding it does not list, naming it
`+ CLASS ID` with what was found, and on a line it lists that it
covered and no longer finds (`- CLASS ID`, to take out). It never
lists a safety finding, `0`, `1`, `1b`, `run`, or `out`: `--update` and
`--apply` refuse one, which is fixed, or the generator or the spec
changes with review.

The core runs a sample, in shards (`check-views.1`, `check-views.2`: Swarm starts
jobs in the order of their ids, and these run over a minute): every trap,
then the fewest families that show every feature (each header, depth,
source, part, keep, next step, and part of a loop or of a `maybe.py` program: 367), then those
that show the most new pairs of them, a `part.*` family always with its
`parm.*` twin, and ten families whose header and keep placements must
agree (`PINNED`): 1,462 programs, of which the traps, those ten, and the
families that show every feature, 365 accepted, are built and run, for
about 30 CPU seconds (burst, with the build store warm).
`views-full`, in `all` and not in the core, runs every program in 256
shards of about 50 CPU seconds each, 3.5 CPU hours in all, for burst
(`tools/burst-core`, which prints the full set's report). A shard
whose compilers, Zig, RIG_ settings, and test/views files are as they
were when it last passed is not run again. The review's hand programs
are cases of `test/rig/ownership-names.rig.test`. By hand:

```bash
test/views/views.py                        # the sample, one shard
ripsaw run -l rig:views -n 64 -t 60m -- test/views/views.py --set full --shard ripsaw
test/views/views.py --set full --report    # the last run's shards: + new, - gone
test/views/views.py --set full --update    # rewrite known.txt's lines they covered
test/views/views.py --apply FILE           # apply a report's +/- lines (burst's)
test/views/views.py --show ID              # one program: its text, verdict, and what it got
test/views/views.py --set full --only 'loop:*:point:*'   # only those programs
```

A fix that ends a finding takes its line out of known.txt (`--update`
after a run) in the same change; a known.txt without the line is the
fix's failing test. A new ownership rule adds its family to the
generators before its code is written, and its findings to known.txt
only as what the rule leaves to a later change, never a safety one.

## Whether a change changes emit

```bash
tools/emit-diff BASE
```

emits the examples, the benches, every std module, and Trig with a
`rig` built at `BASE` (`tools/baseline`) and with `bin/rig`, and exits 0
when every file is identical: such a change skips its timing round.
[docs/internals/tests.md](../docs/internals/tests.md#emit-diffs) has the
details.

## The reference ownership checker

`test/oracle/` is a second ownership checker, built as `bin/rig-oracle`
(`zig build oracle`) and run by the suite beside `src/ownership.zig`.
Its sets, the `test/oracle/rejections` list, the `# oracle:` lines a
test may carry, and how to run it by hand are in
[docs/internals/tests.md](../docs/internals/tests.md#the-reference-ownership-checker);
how it works is in
[INTERNALS](../docs/internals/INTERNALS.md#the-reference-ownership-checker).

## Proving a refactor changed nothing

```bash
tools/equiv.py OLD_RIG NEW_RIG [-j N] [--keep DIR] [--no-cache]
```

runs two compilers over every tracked program, every case of `test/rig`
(written out as programs by `swarm test/rig.rip tree`), and every
```` ```rig ```` block in the docs, and compares what they print for `parse`,
`normalize`, `check`, `check --facts`, and, for an accepted program,
`check --facts=sema`, `check --facts=storage`, `emit` (the root module),
and `pkg`: a hash of the whole package that `RIG_SANITIZE=1 rig emit`
writes, every module, the standard library's shims, and the runtime with
its sanitizer, so a change that shows only in another module or in
sanitized code is still seen. It lists each program whose output
differs, with the sections that differ (`--keep` saves both outputs, and
both packages for `pkg`), and exits 1 if any does. `tools/baseline SHA`
prints the path of the old compiler, built once at the base commit. A
refactor's every difference is a planned rule or a fixed bug, and its
pull request lists them.

The old compiler's results are cached in `rig-equiv-cache` in the
repository's git directory, by a hash of its binary, the section, the
program's path, and the contents of the program and of every module
beside it that a `use` could name; so a rerun against the same old
compiler runs only the new one. `--no-cache` runs both.

## The differential run of the proven checks

```bash
swarm test/rig.rip proofs        # programs with a proven test
swarm test/rig.rip proofs-all    # every program
```

runs the tests the compiler omits (docs/internals/INTERNALS.md, "Proven checks")
three ways, for each `test` and `bomb` case (but known bugs) and example
that `rig check --facts=proofs` lists a test for: in
debug, where every omitted test is still made as an assertion, with
`--release`, and with `--release` and `RIG_NO_PROOFS=1`, where emit
omits nothing. The three runs must print the same, exit the same, and
panic with the same message, and no proven check may fail. It builds
each program three times, so it runs by hand, after a change to the
proofs (`src/proofs.zig`), and neither `core` nor `all` includes it.

## Known bugs

A known bug is a case of `test/rig` written as Rig should behave, with
what goes wrong today in its first comment, and marked with the failure
it waits for, `known: "TEXT"`: the case passes while it fails with TEXT
in its failure, and fails the day it passes or fails some other way
(`known: "zig"` stops passing when `rig` starts rejecting the case
instead). Fix the bug, and the case says to take the mark off; take it
off, and the comment about the bug, in the same commit.
