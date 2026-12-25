# Rig tests

A Rig test file holds many small, named cases, each a few lines of Rig
and what they must do. One file covers one area (`text.rig.test`,
`json.rig.test`, `ownership.rig.test`), and every case is checked at one
of four points on the way from Rig source to a running program:

```
Rig source ──► rig ──► Zig ──► zig ──► executable ──► output
                │        │                              │
              fail     code                     test, bomb
```

| Verb | Built? | Run? | Passes when |
|---|---|---|---|
| `code` | to Zig | no | rig emits the Zig the case gives |
| `fail` | no | no | rig rejects the case, with the errors it gives |
| `fix` | no | no | rig rejects the case with one error (or accepts it with one warning), which carries the fix-it rule the case names, and the fix gives a program that checks |
| `warn` | no | no | rig accepts the case, with the warnings it gives |
| `test` | yes | yes | the case prints the result it gives, and exits cleanly |
| `bomb` | yes | yes | the case panics with the message it gives |

Zig is trusted: it only turns the emitted code into something to run.

## A test file

```
# std.text: text as bytes, runes, units, and chars.

test "building a string from parts", "ab"
  String("a", "b")

test "a parse of empty text fails, and the caller handles it", true
  Bool.parse("") catch |e| (e matches ParseError.invalid)

test "splitting on a space", '''
  a
  b
  c
'''
  for w in "a b c".split(" ")
    print(w)

bomb "a char boundary past the end", "the index is out of bounds"
  use std.text
  text.char_boundary("ab", 9)

fail "a byte is a U8", "does not fit in `U8`"
  U8(300).is_ascii_digit()

code "a call into std.text calls the module's function", "__rig_m2_std_text.first_chars(\"ab\", 1)"
  use std.text
  text.first_chars("ab", 1)
```

- **A case** starts at a line `verb "name"` at the left margin; its
  body is the indented lines after it, up to the next line at the left
  margin.
- **A body is statements**, run as `main`'s, with no `sub main()`. Its
  declarations (`use`, `fun`, `sub`, `obj`, `enum`, `error`, `type`,
  `extern`, `inline fun`) are lifted to the top of the case's program. A
  body that declares `main` is a whole program, used as written, and so
  is one marked `whole: true`.
- **A `use` at the left margin of the file** serves every case whose
  code names a member of the module (`text.` for `use std.text`),
  outside comments, strings and the body's `file`s, and binds no name of
  its own the same, since Rig rejects a program that imports a module
  and binds its name, and one that imports a module it never names.
- **A program of several files** gives the others after its body, each
  `file "PATH"` at the body's margin with its lines two spaces in. A
  position in one of them counts from that file's first line. A file
  marked `file "PATH", hex` is the bytes its lines spell, two hex digits
  a byte, spaces between them as the case likes: an embedded file of
  records (`$embed`).
- **The item after the name is the case's result:**
  - `test`: a Rig value, `true`, `42`, `"ab"`, `none`, `[1, 2]`. The case
    passes when what it prints is what `print` of that value prints. A
    body that prints nothing itself has its last line printed.
  - `bomb`: text its panic message contains.
  - `fail`: text an error contains, `"L:C: text"` to pin its position,
    counted from the body's first line, or `/regex/` an error matches
    (`/^…$/`, the whole message, so a hint it leaves out stays out);
    several items for several errors.
  - `warn`: text a warning contains, `"L:C: text"` to pin its
    position; `rig check` must accept the case, since a warning fails no
    check.
  - `code`: Zig the emitted root module contains, compared without
    regard to spacing.
  - `fix`: its name is a rule of the fix-it table (src/fixits.zig), and
    its item is a line. `rig check --fixes=json` must report exactly one
    error, carrying that rule's fix, so no cascade follows the old
    spelling. An exact fix is resolved (the check went on as the new
    spelling, so a later line that uses the result as the new spelling's
    type draws no error) unless the case says `resolved: false`, and its
    edits, applied, make the error's line (where it moved to, when an
    edit above it adds lines) read as the item; an exact rewrite or an
    added `use` is never resolved, and its case says so. A suggestion
    makes no edit, and the item takes that line's place. Either way the
    program then checks clean, once each `use` the fix leaves unused is
    deleted (`use.unused`), as migrate-0.7's next round deletes it, and
    with `prints: "TEXT"` it also runs
    clean and prints TEXT, the meaning the old spelling had. A rule whose
    fix rides on a warning (`"severity": "warning"`) works the same, but
    the case's program checks, its exact fix is never resolved, and the
    program fixed draws no warning. test/rig/fixits.rig.test holds one
    for each rule (test/rig/fixits-uses.rig.test those whose fix adds a
    `use`, in a file with no `use` to share), and test/cli/fixits.sh
    holds the table to its cases and to test/cli/fixits.ids, every id
    ever shipped.
- **Some bytes are there on purpose:** `syntax-misc.rig.test` holds
  lone carriage returns, for the lexer's rejection of them, and
  `syntax-hidden.rig.test` and `fixits.rig.test` hold raw characters
  that show nothing (U+200B, U+202E, ...), for its rejection of those. Edit test
  files with a tool that keeps every byte (Python: `newline=''`).
- **A body is `main`'s statements,** so `X = v` in it binds a local of
  `main`, not a module constant: a case that needs a module constant,
  or a function beside `main`, is a whole program with `sub main()`.
- **`'''` opens a result of many lines**, closed by `'''` alone at the
  left margin; its lines are written two spaces in. Options go before it,
  on the header's line. A result nothing closes stops the run, as the
  cases after it would be read as its text.
- **Options follow as `key: value`:** `release: true` (also built and run
  in Zig's safe mode), `timeout: SECONDS` (default 120), `exit: N` (the
  status a `test` exits with), `errors: N` (exactly N errors, for a
  `fail`), `warnings: N` (exactly N warnings, for a `warn`), `resolved: false` (a `fix` whose exact rule the check does
  not go on as, `nil`), `prints: "TEXT"` (what a `bomb` prints before it panics,
  or what a `fix` case's program prints once fixed),
  `stderr: "TEXT"` (what a `test` writes to stderr), `seeds: K` (a
`test` or `bomb` also runs deterministically with each seed from 1 to
K, `RIG_SEED`, and gives the same result each time), `whole: true` (the
  body is a whole program, used as written), `file: "NAME.rig"` (the
  name of the case's program file, by default its name, `split_on_a_space.rig`;
  what a program prints about its own place names it), `known: "TEXT"` (a
  known bug: the case is written as Rig should behave, passes while it
  fails with TEXT in its failure, and fails the day it passes, to have
  the mark taken off, or fails some other way).

Every case that runs is held to the sanitizer: a leak or a use of freed
memory fails it, and so does a panic in a `test`. A `fail` the compiler
crashes on fails too.

## How a file runs

1. **Read.** The file is split into its cases, and each becomes a program
   of its own.
2. **`code`, `fail`, `fix`, and `warn`** cases are checked one by one: each is
   compiled alone, so one the compiler rejects affects no other.
3. **`test` and `bomb`** cases are built into **packs**: one executable
   holding the cases of several files of one family (the area's part
   before `-`: `types-misc-1` is of `types`), up to 400 cases and never
   part of a file, compiled once with one copy of the runtime (`rig
   batch build`). Cases with `release: true` are also built into packs
   of their own, up to 200 a pack, in Zig's safe mode. Where a program
   is preempted by signal (x86-64 Linux and arm64 macOS), so are the
   packs of the cases with no `seeds:` (`rig batch build --preempt`, a
   family's packs named `FAMILY~p-N`), as each would be built alone; a
   program with local tasks keeps its yield checks and runs alone. Seeded
   cases keep packs with yield checks, as `rig test` does, so a seed
   chooses among the same yields. `RIG_PACK_PREEMPT=0` builds every pack
   with yield checks; the two take about the same time.
4. **Each case runs alone**, as its own process: `rig batch run PACK N`
   starts case `N`, so a panic, a leak, or a crash ends only that case.
   On macOS a case's panic files no crash report.
5. **A case left out of a pack** (rig rejects it, or its Zig breaks the
   pack's build) runs alone, with `rig run`, and reports its own error.
   A pack Zig will not build is built again without the programs Zig's
   errors name, so only those run alone; when its errors name none, all
   its cases do.
6. **Nothing unchanged is redone.** The runner reads every file on each
   run (well under a second for all of them), and keys each pack by the
   compiler and its cases' programs: a pack whose key is unchanged is
   not built again, so editing only a case's expected result rebuilds
   nothing, and when the key matches it runs neither rig nor Zig. `rig
   batch build` keeps a key of its own, of every file it writes, how Zig
   builds them, and which Zig, and skips Zig when it matches. Changing a
   case rebuilds its pack alone. A new compiler runs rig over every pack
   again, but Zig only over the packs whose Zig it changed: a change to
   the checkers alone compiles none, and a change to the runtime every
   one.
7. **Packs are shared.** Each builds in the build store,
   `rig-build-store` in the repository's git directory (or
   `$RIG_BUILD_STORE`; empty, in the pack's own directory), under a hash
   of what Zig compiles, so a pack that any worktree has built, with the
   same Zig, is never compiled again: a new worktree's first run
   compiles only what its changes changed. The repository is the one
   `tools/gitdir` finds, whose top level is Rig's: from a plain copy
   of Rig, with no `.git` of its own, the run stops unless `GIT_DIR` or
   `RIG_BUILD_STORE` is set, rather than build in a repository that
   encloses the copy. Within a pack, a file that
   several cases' programs share (a module of the standard library, for
   one) is one file that Zig compiles once, not once a case. The runner
   removes the store's entries that no build has used for five days.

`test/rig.rip` does this with Rip's Swarm. Its setup builds the compiler
with its own checks on (`-Dself-check=true`), the reference ownership
checker, and the unit tests, in one `zig build` that compiles them at
once. When the first two are in `bin/`, the cases start: the unit
tests compile and run beside them, and the `build.unit` job waits for
that build and fails when it failed, so a run whose every case passed is
still red. A pack that needs building is a job of its
own, `build.zig.<rank>.<pack>.debug` or `.release`, which Swarm starts
before every other job but `build.unit`, the largest first: the jobs
that need no pack (the scripts of `test/cli`, the oracle, `fail` and
`code` cases) run while the packs compile, and a `test` or `bomb` case
waits only for its own pack. Each job checks one case and lands in
`done/` or, with its reason in `errors.log`, in `died/`. With Ripsaw
as the launcher, Swarm runs 4 workers per CPU (`-w N` chooses another
number). A worker mostly waits on its `ripsaw run` client, so the
workers bound only how many cases are submitted at once: Ripsaw's live
limit caps how many run, sharing the CPUs with other projects. With
another launcher, or none, each worker runs its case itself, and Swarm
runs one per CPU. Each job's time goes to `.swarm/times`. On the Mac run
`swarm test/rig.rip -q`. On burst run
`ssh burst bash -s SHA < tools/burst-core` at a pushed commit
(`RIG_SUITE_W` sets its workers). Leave the Swarm driver outside the
pool so the runner can submit individual cases.

Leave `RIG_UNIT_LAUNCHER` unset to use Ripsaw. Each case keeps its own
timeout, and its tasks run in the shared job `rig:unit` under the
case's name, `--name std-text.042r` (its file in `.swarm`, its line of
`.swarm/times`, its kept runs), so `ripsaw status` and `ripsaw history`
show which case a task is, and Ripsaw learns one memory need for
`rig:unit`. A pack's build is a job of its own, `rig:pack`, named the
same way, so Ripsaw learns its memory need apart from the cases'. A job shared under `--max-label` (`rig:build`, `rig:views`,
`rig:oracle-trig`) gets no name. Queue time does not count against its attempt limit. A build
of `rig` uses the `rig:build` label, at most two active builds at a time,
or four on a Linux host with 64 CPUs and 128 GiB (`--max-label`, the cap every compiler build on a host shares; the lowest one asked for holds), and a
30-minute attempt timeout. Zig chooses its own parallelism. Ripsaw
measures the whole process family, including CPU-wide CLI tests.
The driver needs the Ripsaw executable on PATH. It can start a cold
pool. `tools/baseline` builds under the same `rig:build` label, with
the same `--max-label`, so a baseline build shares the cap on compiler builds
instead of adding to it; on Linux each is limited to 16 GiB. Each uses a private
build directory and publishes its executable by atomic rename. The
`rig:build` cap applies on both platforms. The generated ownership tests'
shards (`views`, `views-full`) run under `rig:views`, at most `RIG_VIEWS_MAX` at a
time (default 32, about 0.3 GB of tmpfs scratch per live shard;
`RIG_VIEWS_MAX=16` drops it back if burst's disk IO pressure or RAM climbs),
since a shard blocked on disk counts as no CPU. With
`RIG_VIEWS_DIR` set, `test/views/views.py` keeps its work there instead
of `.zig-cache/rig-tests/views`, and each shard's `TMPDIR` is under it;
`tools/burst-core` sets it to a folder on burst's tmpfs `/tmp`. Builds already
inside a Ripsaw attempt share the outer job's limits.

Setting `RIG_UNIT_LAUNCHER` to a non-Ripsaw command changes two things.
The runner passes `-j1` to Zig, and any queue time counts against the
command deadline. A queued case can then report `timed out` before it
starts. The native launcher allows up to one extra hour for queueing.
An explicitly empty value opts out for local development. Avoid that
setting on shared machines.

Beside the test files, the runner reads the docs' examples, each
```` ```rig ```` block of a Markdown file a case (below), and two
directories of whole programs where they are: `examples/`, each a `test`
whose `# expect:` block is its result, and `test/torture/`, bad input
`rig run` must reject with a position and never crash on. It also runs
the scripts of `test/cli`, each in an empty directory of its own with
`RIG`, `ROOT`, `ZIG`, `RIG_OUT_DIR`, `RIG_TESTS` (the cases as files,
below), and `TIMEOUT_CMD` set, passing when it exits 0, and the
compiler's own Zig tests (`zig build test`). `RIG_OUT_DIR` lasts from
run to run, so a program a script builds unchanged is not compiled
again: `rig build` copies the executable it kept, and a script's own
Zig command runs through `zig_once` (`test/cli/_lib.sh`), which skips it
while its command, Zig, and inputs are the last run's. Every program
still runs, and is checked, every time. A run in which a job died lists
each with its reason and exits 1.

The checks come in tiers. `core`, which a run with no names checks, is
every test file, the doc examples, the examples, the torture input,
the unit tests, the reference ownership checker, the scripts of
`test/cli`, which `cli` runs alone, and the cases of
`test/rig/probes-*.rig.test`, the probes of past reviews, which
`probes` runs alone, and a sample of the generated ownership tests,
which `views` runs alone (below). The scripts add under a minute to the core warm
(none takes more than about 20 seconds) and the probes about 20
seconds; both run beside the cases. The core gates each
change; `all`, the full suite, with the matrix and `views-full`, every
generated ownership test, runs before each major or minor Rig
release, and optionally before a patch, never on a schedule. `proofs`,
the differential run of the proven checks, builds each program that has
one three times, and runs only when named: by hand after a change to the
proofs, and as a gate of its own in every release
([gates.md](process/gates.md)). The three builds must do the same. Where
they differ by design, a comment line in the test says what each does, and
each build is held to exactly that:

```text
# proofs: debug panics "MESSAGE"; release prints "TEXT"; plain panics "MESSAGE"
```

(`plain` is the release build with every check made.) Any other outcome
fails, and so does a line that leaves out a build, gives all three the
same, or stands in a program with no proven check:

```bash
swarm test/rig.rip              # core, the scripts of test/cli among it
swarm test/rig.rip cli          # the scripts of test/cli alone
swarm test/rig.rip probes       # the probes of past reviews alone
swarm test/rig.rip views        # the sample of the generated ownership tests
swarm test/rig.rip all          # core, matrix, and views-full: the full suite
swarm test/rig.rip std-text     # test/rig/std-text.rig.test alone
swarm test/rig.rip doc-SPEC     # SPEC.md's examples alone (doc: every doc's)
swarm test/rig.rip --grep RE    # every area with a case matching RE (--list: only print them; not unit, oracle, matrix, views-full, proofs)
swarm test/rig.rip tree         # only write the cases out as programs (below)
swarm test/rig.rip proofs       # by hand, and in a release (proofs-all: every program)
```

## Doc examples

Every ```` ```rig ```` block in the Markdown files at the root and in
`docs/`, `docs/learn/`, `docs/launch/`, `docs/design/`, `docs/internals/`, `examples/`, and `test/` is a
case, so the docs cannot drift from the compiler. Each doc is an area,
`doc-<name>`: its path without `.md` or a leading `docs/`, slashes made
dashes (`doc-SPEC`, `doc-CORE` for docs/CORE.md, `doc-learn-01-sigils`
for docs/learn/01-sigils.md). The words after `rig` on the
opening fence, and the block that follows, give the contract:

| Block | Case |
|---|---|
| ```` ```rig ```` and an ```` ```output ```` block | a `test`: it prints exactly the output, sanitizer-clean; a ```` ```stderr ```` block after it (or alone) is its stderr, and ```` ```stderr exit=N ```` its exit status |
| ```` ```rig ```` alone | `rig check` accepts it |
| ```` ```rig reject ```` and an ```` ```error ```` block | a `fail`: each line of the error block is in a diagnostic, `L:C: text` pinning its place in the block |
| ```` ```rig fragment ```` | it parses |
| ```` ```rig facts ```` and a ```` ```facts ```` block | `rig check --facts` prints exactly the facts |
| ```` ```rig file=m.rig ```` | module `m.rig` of the next example's program; `file=dir/m.rig` is a file of the directory module `dir`, and `file=data.txt`, of any other kind, a file the program embeds (`$embed`) |
| ```` ```rig pending ```` | a rule decided but not built (below) |

A block's program is named `main.rig`. Its `test` cases go into the
docs' packs like any file's.

A ```` ```rig pending ```` block shows a decided rule's behavior: with an
`output` block a program that prints it, with an `error` block one the
check rejects, alone one the check accepts. It passes while it fails for
want of the rule (rejected, accepted where it must be rejected, rejected
with other messages, or printing something else), fails on any other
failure (a timeout, a crash, a leak, a program that did not run), and
fails the day it works, saying to make it ```` ```rig ````. A block that
breaks these rules (an unknown word, an unclosed fence, an `output`
block after `reject`) is a case that fails, saying how. A failure names the doc and the line of the
opening fence (`SPEC.md:160`). `doc` names every doc's area.

## The pack

A pack is the `test` and `bomb` cases of a few files as one program. Given a
case's number, `PACK N` runs that case and nothing else, handing it the
arguments after the number. Planned, so that each pack is a test suite of
its own, runnable anywhere without a runner: its listing, numbered and
described from each case's first comment; choosing a case by name; and
`PACK all -j N`, which runs every case as its own process and judges it
from expectations built into the pack.

## Converting tests

`tools/to-rig-test.py OUT.rig.test "TITLE" TEST...` writes tests written
the older way, each a program of its own file (`<name>.rig`, or
`<name>/main.rig` with its other files beside it) with its expectations
in directives, into one test file. A test under a `reject/` folder
becomes a `fail` case, one with `# expect-panic:` a `bomb` case, and any
other a `test` case. Its directives become the header's result and
options, its `sub main()` goes, and the positions its `# error:` lines
pin move with its statements. A test keeps its whole program where
removing `main` would change it: top-level code other than
declarations, a line of `main` less than two spaces in, a declaration
nested in `main`, a position pinned to `main` itself, or a comparison
of stderr. A test of several files keeps its program too, its other
files following as `file` blocks.

## Other checks

The runner writes every `test`, `bomb`, and `fail` case out as a file of
its own: `behavior/<area>/<name>.rig` and `reject/<area>/<name>.rig` (or
`<name>/main.rig`), under `.zig-cache/rig-tests/tree`. The scripts of
`test/cli` read them there (`$RIG_TESTS`), `tools/equiv.py` compares two
compilers over them (`swarm test/rig.rip tree` writes them alone,
building and running nothing), `tools/generic-diff.py`
(`cli.generic_diff`) checks each generic body there against its copy
with its type parameters written as a view, `tools/order-diff.py`
(`cli.order_diff_1` to `_3`) checks a sample of them again with unused types
ahead, with their declarations reordered, and with unused functions, an
API, and an import added, which may change no verdict and no message, and
each program that lists bounds or APIs with those in other orders, which
is run too, with the sanitizer, and prints the same, the compiler's unit test of emit's unit
order reads the `emit` and `proofs` programs there, and the oracle
(`test/oracle`) reads them by those names: its `tests` set (the probes
of past reviews among them), with the examples, its `docs` set (every
doc example but fragments, each named by its doc and a hash of its text,
so an edit that only moves it keeps its name in
`test/oracle/rejections`), its `matrix` set (`test/matrix.py --oracle`),
and its `lint` check are jobs of the core.

`cli.own_bound_1` to `_5` hold the ways a method under a bound of its own
(`fun V[T: Mk].asks`) comes to ask `$plain` of what the bound names:
110 programs, each in 24 orders of its declarations, all of them in every
run. Every order must be accepted and give the same answer. Orders whose
Zig holds the same declarations are built and run once, sanitized. A new
way is a row of `GRID` or `MORE` in `test/cli/_own_bound.py`.

`cli.generic_ways` holds the ways to reach a method (a bound, an API
object, an operator, `for`, a default, an associated type, a closure,
...), each inside each other, down to a generic function that breaks an
ownership rule at the cell's type, asks of the type what it does not
give, or is safe at it. `rig check` must refuse every unsafe cell by
name, and the safe ones must build and run sanitizer-clean, so an
instance no check is asked about fails it. A new way to reach a body is
a row of `WAYS`, and a new thing a body may ask a row of `KINDS`, in
`test/cli/_generic_ways.py`.

There the body that breaks a rule is always a generic function that is
called. `cli.generic_rules` breaks each rule in the body itself: every
thing a body may ask of an instance that no bound states
(`Requirement`, src/sema.zig), in every kind of body (a type's own
method, an addition's, a default's, a closure in one, `eq`, ...),
reached every way, each beside a type that keeps the rule. `rig check`
must refuse each in that rule's own words, as one file and through an
imported module, and `cli.generic_rules_run_1` to `_8` run the safe ones
sanitized. A new requirement is a row of `RULES`, a new kind of body a
row of `HOSTS`, and a new way to reach one a row of `ROUTES`, in
`test/cli/_generic_rules.py`.

`cli.generic_items` holds the places an associated type (`M.Item`) can
stand in a signature, a field declared as one (`h: N.Item`) among
them, each declared every way a bound on `M` can be (a
function's, the type's, a method's own, ...), at items that hold a view
and items that own what they hold. A call must keep what its item views,
once, and nothing where it views nothing. A new place is a row of
`SHAPES`, and a new way to declare one a row of `FORMS`, in
`test/cli/_generic_items.py`.

`cli.two_items` holds what a body can do with a type whose field is an
associated type (`Q[M]` with `x: M.Item`) where `M`'s bounds reach two
APIs that each declare an `Item`: every answer must be the one under the
single bound that `Q` names. A new body is a row of `REFUSED`, `KEEPS`, or
`PLAIN`, and a new way to reach both APIs a row of `BOUNDS`, in
`test/cli/_two_items.py`.

`cli.same_number` holds that a program's meaning never depends on how many
types stand before its own. A type is named by its module and its number
there, so types of two modules may have one number; the test checks the
same programs with 0 to 40 unused types before those of each module
(`test/cli/_same_number.py`), and every answer must stay. A type whose
fields lead into another module, and a question a walk over types
answers, belong there: a row of `HOLDERS`, or of `KIND_VALUES`.

The rule for hints: a hint never suggests code that is rejected or that
behaves differently. A `fail` case whose errors offer a fix (code after `write`, `use`, `declare the place`, a
temporary to bind, a join's leaves, ...) has each fix applied alone and
checked (`test/hints.py`, its table of phrasings and how each is
applied): what the fix rewrote, the lines its statement runs on to, and
the error's own place draw no error they did not draw, no error names a
name the fix binds or uses a name after the fix moves it, rig does not
crash, and the error it fixes is gone. A fix that compiles runs, within
a time limit: a binding, which moves where a value is made, must end,
and where the case has a fixed twin (`test "NAME fixed"`), the fix
prints what the twin prints. A fix that draws a new error only
elsewhere is `exposed`, and passes; a wrong fix fails unless
`test/hints-allow` lists it, by case, fix, and class: `hint:`, a bad
hint to fix, or `tool:`, a right fix the table cannot place, its limit
named. A line out of that form, listed twice, for a fix no longer
wrong, or whose case is gone or no longer offers the fix (the mirror
lists each case's program in cases.tsv) fails. A fix with a placeholder
the program does not have (`v`, `T`) is a template; a fix the table cannot place, or apply in one edit,
is unplaced or none. All three are listed (`test/hints.py RIG FILE
--list`), not checked, and counted over every `fail` case and every
docs' ```rig reject block (each written beside the mirror, in
doc-reject/): the counts are a ratchet (`test/cli/hints_count.sh`,
against the record in `test/hints-allow`). One whose errors carry an exact fix
of the fix-it table has each fix applied alone, from `rig check
--fixes=json` (`checkFixesApply`): its error is gone. Where the check
went on as the new spelling, every other error stays, and none comes
while other fixes remain but a next fix of the same rule (a bound
written draws the bound a caller needs, or the copy the ownership check
finds); where it did not, the fix may uncover a real
error on its line, but none that the new spelling is unknown. A test file a tool writes names the tool
on its first line (`written by tools/NAME.py`), and a core job,
`generated.<file>`, runs the tool's `--check`, which fails when the file
is not what the tool writes.

The standard library's own test blocks run by `rig test std.NAME`,
which loads the module from the library in use, so `RIG_STD=$PWD/std`
tests the checkout's copy without a rebuild; a test of a private name
of a directory module goes in a `*_test.rig` file beside its files.
`test/cli/test_std_module.sh` holds the command to that.

## Emit diffs

`tools/emit-diff BASE` says whether the compiler in `bin/rig` writes the
same Zig as a compiler built at commit `BASE` (`origin/main`, say). It
emits each program twice, with `rig emit` into temp directories (every
module's Zig and the runtime): `examples/*.rig`, every Rig program under
`bench/`, a program that uses every std module both commits have, and
Trig (`src/` with `tools/trig/main.rig`, copied from `$TRIG`, default
`~/Data/Code/trig`, which it only reads). Trig's generated modules,
`libtrees` and `buildinfo`, are never checked in, so emit-diff makes them
in its copy with Trig's own `tools/trig/gen-libtrees` and the base
compiler: a plain export of Trig (`git archive`) compares as a built
checkout does. An emit can name its own directory (an embedded file's
path in Trig's `libtrees.zig`), so each file's text has its emit
directory replaced by `OUT` before it is compared. It prints `identical` and
exits 0, or names each file that differs with its lines added and
removed, a runtime file once for all the programs that carry it, and
the directory holding both emits, and exits 1. A change whose emit
differs only in form (names, order) can show it changes no machine code:
compare the text sections of the two release builds (`otool -t` on
macOS, `objdump -d` on Linux) before the speed guards. A change whose emit is
identical cannot change how fast these programs run, so it skips its
timing round.

A change of syntax alone leaves programs the base compiler cannot read,
so the base gets its own sources: `--base-root DIR`, a checkout of
`BASE` (`git archive BASE examples bench | tar -x -C DIR`), gives it
DIR's examples and benches, and `--base-trig DIR`, Trig before the
change, its Trig, while the compiler under test reads this checkout's
and `$TRIG`'s, migrated. Each Trig then makes its generated modules with
its own compiler. A name emit takes from a source position
(`__rig_set_N`) moves with the text before it, and is the one
difference such a change may show.

The base compiler comes from `tools/baseline SHA`, which prints the path
of a `rig` built at that commit. It builds one the first time, in a
detached worktree in a temp dir, with Nexus from
`$NEXUS` or the nearest parent directory's `nexus/bin/nexus`, and keeps
it in `rig-baseline/<full hash>/` in the repository's git directory,
where every worktree finds it: a comparison never runs a stale
`bin/rig`, and only the first one at a commit builds (about a minute).

## Timing

A change that may move speed is judged by time, not by a count:

- **Interleave, and keep the fastest.** Run the variants in turn,
  round after round, and keep the fastest of N runs of each. One
  comparison within 2% is noise. A gain of 1.5 to 2% counts only when it
  holds over at least 20 interleaved rounds, with cycles backing the
  time.
- **Layout moves a hot loop.** On Apple cores, code added elsewhere in a
  function can move its hot loop and its time by 5-7% with the same
  instructions retired. Only interleaved timing judges a change to a
  hot loop.
- **A loop across 4 KiB can be a row's whole change.** A short hot loop
  whose bytes cross a 4 KiB boundary ran 15% slower on the M5 (qsort)
  and 4.5% slower on pup's E-cores (bench/tasks' fanout, after #1408
  added runtime code elsewhere); pup's P-cores showed no cost. When a
  row moves with no change to its code, run `tools/straddle` on both
  arms' executables (Mac or Linux), naming the timed functions, before
  reading it as a regression.
- **Fewer instructions can be slower.** A position computed from loaded
  data waits for its load, where a branch the predictor learns does
  not: a vector whitespace skip that retired 12-29% fewer instructions
  ran 32-41% slower. The instruction guards (`bench/json/guard.py` and
  the others under `bench/`) count instructions only, so they pass such
  a change: a change to a hot loop is timed on both machines, arm64 on
  the Mac and x86-64 on pup.
- **Size a check by removing it.** A profile's samples in `rig.at` or an
  index count the load with its bounds test, so they overstate what the
  test costs. Remove the check and count
  (`bench/json/checks/sizing.py`).
- **macOS instruction counts need the fewest of several.** One binary's
  count from `/usr/bin/time -l` includes the kernel's work for the
  process, which grows with the machine's load, so it varies by
  several percent from run to run. Take the fewest of several runs,
  as `bench/check/guard.py` does (7), not the median, which drifts
  with the load.

The measurements behind these rules are records:
[rig-notes.md](../history/records/2026-10/json/rig-notes.md) and
[json-results.md](../history/records/2026-10/json/json-results.md).

## The generated ownership tests

`test/views/` generates the programs of the 0.7.2 safety review:
about 300,000 that keep a view through a name a header binds, each in
every placement of the mark and with the verdict the header-names rule
gives it (docs/CORE.md §2), and hand-written traps; and about 5,400
whose temporaries are made in a part of a statement that runs on some
paths only (`maybe.py`, CORE §3). `filter.txt` holds
what a base compiler settled about them, frozen, so a run needs none.
`test/views/views.py` takes each program through four steps, and its
judge turns their answers into findings, `CLASS ID` a line:

| Step | Finding |
|---|---|
| `rig check`, against the program's verdict | `0` a crash; `1` accepted where the rule rejects (`1b` where the base's loan check did); `2` no mark asked for; `3` a safe program rejected; `4` to `8` the spelling rule's error by another rule, at another line, in another number of reports, without the keep's fix, or offering a header's `?` that is not enough; `9` a `part.*` program whose verdict is not its `v: ?R` twin's; `place` a family whose placements, wanting one verdict, get two |
| each accepted program built in debug with `RIG_SANITIZE=1` and with `--release`, once per distinct emitted Zig, and run | `run`: not exit 0 in both, or not the same output; `out`: a family whose placements print different things |
| `bin/rig-oracle` over each accepted program | `oracle`: a function it rejects |
| the Zig of a family's accepted placements that want OK | `zig`: not the same, comments aside |

`test/views/known.txt` lists exactly the findings main gives, sorted,
an oracle finding with its function, rule, and message. A shard fails
on a finding it does not list (`+ CLASS ID`, with what was found) and
on a listed one it covered and no longer finds (`- CLASS ID`, to take
out). It never lists a safety finding (`0`, `1`, `1b`, `run`, `out`):
`--update` and `--apply` refuse one, which is fixed, or the generator
or the spec changes with review. The core's
`check-views.N` jobs run a sample: every trap, then the fewest families that
show every feature (each header, depth, source, part, keep, next step,
and part of a loop or of a `maybe.py` program), then those that show the most new pairs of them,
each `part.*` family with its `parm.*` twin, and ten families whose
header and keep placements must agree (`PINNED`), 1,464 programs, of
which the traps, those ten, and the families that show every feature
are built and run, about 30 CPU seconds. `views-full.N`, in `all` and not in the core, runs every
program in 256 shards, about 3.5 CPU hours, for burst: `tools/burst-core` prints the full
set's report before it deletes its folder. A shard whose compilers, Zig,
RIG_ settings, and test/views files are as they were when it last
passed is not run again. Each shard keeps its findings and what it
covered in `.zig-cache/rig-tests/views/out/`: `views.py --set full
--report` prints the last run's against known.txt, `--update` rewrites
the lines its shards covered, and `--apply FILE` applies a report's
lines (burst's output). A fix that ends a finding takes its line out of
known.txt, and a known.txt without it is the fix's failing test. A new
ownership rule adds its family to the generators before its code is
written. The review's hand programs are the cases of
`test/rig/ownership-names.rig.test`, each as main gives it.

`test/search/` holds more generators, for by hand: the suite runs none of
them. Each program says what CORE wants of it, and the judges run what the
compiler accepts. [Its README](../../test/search/README.md) has the commands,
and what each must report on a compiler with a fault in it.

## The reference ownership checker

`test/oracle/` is a second ownership checker, written from
[CORE](../CORE.md) and SPEC's ownership sections without
reading `src/ownership.zig`, and built as `bin/rig-oracle` (`zig build
oracle`; `src/lib.zig` is its view of the compiler, which `bin/rig`
never imports). It lowers each function to a small core with its
statement temporaries and evaluation order written out, then checks
moves, loans, and drops with a dataflow over the function's control
flow. Each function gets its verdict, accept or reject, or none when
the function uses a form the oracle does not model yet. The suite's
core runs it over four sets, the last only where Trig is at hand, and
checks it with a lint:

| Id | Programs |
|---|---|
| `oracle.lint` | none: `test/oracle/` uses none of the compiler's ownership classifications, and `src/` imports neither `lib.zig` nor `test/` |
| `oracle.tests` | the behavior and rejection tests, as `test/rig.rip` writes them out, and `examples` |
| `oracle.docs` | every doc example but fragments |
| `oracle.matrix` | the matrix programs (`test/matrix.py --oracle`) |
| `oracle.trig` | Trig, when `TRIG` names a checkout or `~/Data/Code/trig` exists (about 30 s); on macOS only when `TRIG` is set (it needs 8G), else the run prints `oracle.trig: not run here` and burst's runs check it |

`oracle.trig` reads Trig and never changes it: the run links Trig's
`src/` modules into a folder of its own, takes `tools/trig/main.rig` as
the program, and puts two stubs in place of the modules a Trig build
generates, `buildinfo` (`rig_commit` and `trig_commit`) and `libtrees`
(`sections` and `node_records`, each giving an empty List), whose
signatures the stubs must keep. It is held to the same lists as the
other sets, under the program name `trig`, with no coverage floor, since
Trig's own changes move its count. It also fails when the compiler stops
Trig before its ownership checks (Trig no longer checks with this Rig,
or a stub no longer matches), since the oracle would then decide
nothing. Like the other sets, it is not checked again while its inputs,
Trig's `.rig` files among them, are as they were when it last passed.

A set fails when the compiler accepts a function the oracle rejects:
that may be a soundness hole, and it can never be allowlisted. It also
fails when the oracle's own rejections change: every function the
oracle rejects is listed in `test/oracle/rejections` (`program
function`), and a set fails on one not listed (`UNLISTED`: add it) and
on a listed one the oracle decides and stops rejecting (`LOST`: the
reference checker was weakened, whatever the compiler decides). A doc
example is listed by its doc and a hash of its text
(`doc/SPEC/0f3c9a1b2d4e`), so an edit that only moves it keeps its
entry; one that changes its text renames it. So a change to the oracle that loses a rejection shows, and so
does a stricter compiler
(`test/cli/oracle_rejections.sh` checks that both fire). When the
compiler rejects a function the oracle accepts, the set fails unless
`test/oracle/differences` lists it (`STRICTER`, with the line to add):
each entry is `program function prod-rejects CLASS note`, the class
`prod-strict` (a compiler rejection the Core allows), `ref-gap` (an
oracle gap), `core-gap` (a question the Core leaves open), or the name
of a rule by which SPEC "Generic bodies" refuses an instance more
strictly than its written form: `function-value`, `keeps-call`, or
`result` (a line under one of these also fails once no body the function
reaches has a call of that rule). The list
is exact: a set also fails when a listed difference is gone
(`FIXED`), or when the oracle decides fewer functions than the set's
floor in `test/oracle/coverage`.

For a generic instance the oracle takes the simplest reference there is
(`test/oracle/instances.zig`): for each call of a generic body, and each
type made of a generic one, it writes the body again with its types
written out, has the front end read the program with these copies, and
checks each as an ordinary function, and the calls it makes in turn. A
function whose instance is refused is refused; where the call of a
generic body it runs writes that instance's types itself (a default's
`!@go(!q)` with a `Words`), that body is refused in its place, as the
compiler refuses it there. An instance it can't
write (a generic of another module, a type with no name in the source),
or whose written form the front end stops at, is undecided, never agreed
on: the run prints how many were checked and how many not, `--stats` by
reason, and `-v` at each program. So is a copy `test/oracle/generic-diff`
lists as refused for more than the instance needs.

What a value in a generic body holds, its type parameters and their
associated types, the oracle reads from the declared fields itself
(`kinds.Held`), each associated type by the API that declares it. So it
decides by itself whether a bare use copies a `T` or an `M.Item` that no
bound says copies (`Lowerer.copiesT`), and whether `+` clones an
`M.Item` that no bound says clones (`Lowerer.unboundedItem`), whatever
the compiler finds in that type.

A test may state the oracle's own verdict on one of its functions, in
a comment line the oracle checks on every run, whatever the compiler
decides (also where the compiler's semantic checks stop first):

```text
# oracle: main reject C2
```

The word after the function is `accept`, or `reject` with the rule
the oracle names (C1–C10, B1–B4, T1, an API object given to a task
without the crossing bound its form needs, T2, a task holding a write view
moved from where it is bound, and T3, a task that can fail dropped or written
over without being waited for or given up), or `unknown`, which pins an abstention
the oracle is known to make (a call through a method of a handle), so
that one turning into a verdict shows. A different verdict, or none, fails
the set. These lines are
the oracle's own tests: each of the oracle's header rules (a subject
that is a place, a made value, a part of one, a view of one, or a
branching value) has tests that state its verdict, so the change that
builds a planned rule can rely on the oracle to catch what it gets
wrong. Valid programs of a task that can fail, or that is taken out of a
List, which the oracle doesn't accept or once didn't, are kept one by one in
`test/oracle/accounted`, each with its verdict and the reason;
`test/cli/oracle_accounted.sh` fails where one decides otherwise, or gives
another reason. By hand:

```bash
bin/rig-oracle -v file.rig            # every function's two verdicts
bin/rig-oracle --explain main file.rig  # the lowered core of `main`
bin/rig-oracle --stats --list .zig-cache/rig-tests/oracle/tests.list  # why it abstains, by count
bin/rig-oracle --sema -v file.rig     # also functions the compiler's
                                      # semantic checks rejected
```

## Why

One Zig compile per file replaces one per case, and a pack is compiled
only when it changes. The 2,964 behavior and rejection tests, in the 55
files of `test/rig` and with the release runs 3,257 jobs, measured on
the Mac with 4 cores, against the bash runner it replaced, which
ran them as files of their own:

| | Wall time | CPU time |
|---|---|---|
| the bash runner, each a file, no caches | 744 s | 2,891 s |
| `swarm test/rig.rip`, every pack compiled | 73 s | 386 s |
| the same, nothing changed | 11 s | 63 s |

With the docs' examples, the examples, the torture input, the unit
tests, the oracle, and the 121 scripts of `test/cli`, the core is about
7,300 jobs and takes about two and a half minutes warm on the Mac with
other work running (the scripts about 45 seconds of it); `all`, with
the probes and the matrix, more. A script keeps only what
needs the command line and builds nothing it built before, so none takes
more than about 20 seconds. After a change to the checkers alone, no
pack compiles again; after a change to the runtime, every pack does,
once, and the 31 packs of `all` take about 250 CPU seconds, where the
167 packs of one file each took about 700.

The verdicts are the same. A case runs in a few milliseconds; a warm
run's time is the cases themselves, a few of which are deliberate
sweeps (`text find any` searches 2.4 million times in a debug build
under the sanitizer). Every case still runs alone, so isolation is
unchanged, and `code` and `fail` cases build nothing at all.

Errors and panics are tested differently because Rig makes them
different. An error is a value a `T!` function returns, and a caller
handles it with `catch`, so a `test` case checks it in the program. A
panic is a bug (an index out of bounds, an overflow, a division by zero
the compiler cannot see) that no caller can catch, so a `bomb` case
watches its process end from outside.
