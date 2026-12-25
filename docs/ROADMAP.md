# Roadmap

**Rig has been in maintenance since 2026-12-25.** A memory-safety hole still gets a fix release with an
advisory, and Trig, the TypeScript checker written in Rig, gets what it needs. New features and standard library work are not
scheduled, and neither are the versions 0.8, 0.9, and 1.0. The ideas and designs below are kept, each with its state.

Where an entry still names a version to come, it says what was planned before that day. The forms the compiler
rejects today as not supported yet are listed, with their diagnostics,
in [SPEC §19](../SPEC.md#19-reserved-and-unsupported-forms). Where the
work stands is in [HANDOFF](../HANDOFF.md), and the decided engineering
items, with their probe cases, are in
[internals/backlog](internals/backlog.md). Ideas the owner has not
decided are kept in [IDEAS](IDEAS.md) until he approves or rejects them.

## The way to 1.0

The owner's plan (approved 2026-12-09) was one release for each kind of
change, so that a program migrates once for each. The releases up to 0.7.14 are out;
0.8, 0.9, and 1.0 are not scheduled:

- **0.6, names: done** (2026-12-10). std's names have their 1.0
  spelling, and std's prelude declares methods of built-in types
  ([release notes](releases/v0.6.0.md), [MIGRATING-0.6](MIGRATING-0.6.md)).
- **0.7, syntax and errors: done** (2026-12-13)
  ([release notes](releases/v0.7.0.md), [MIGRATING-0.7](MIGRATING-0.7.md)).
- **0.7.6, the safety release: done** (owner, 2026-12-22). The
  generic-view family (g25) and the loop-temporary fix, with their
  [advisories](advisories/), and item 6; with them, the joins work that
  was gated by then ([release notes](releases/v0.7.6.md)).
- **0.7.7, the smaller release: done** (owner, 2026-12-22). The
  rule-off mode is out of every build a user runs (debt item 5 below),
  the closure arms of `task.select` are gone, three memory-safety bugs
  are fixed, and the scheduler's tests hold under load (item 4) ([release notes](releases/v0.7.7.md)).
- **0.7.8, safety and the block marks: done** (owner, 2026-12-22: what
  0.7.7 did not carry). Four memory-safety holes closed, with their
  advisories ([temporaries](advisories/2026-12-22-branch-temporary.md),
  [deferred code and moved values](advisories/2026-12-22-deferred-and-moved.md)); `?if`/`?match`/`?loop` and `+if`/`+match`/`+loop`; clearer
  error messages; a generic that names a `Signal[T]` states `T: Copy`;
  and debt item 1 ([release notes](releases/v0.7.8.md)).
- **0.7.9, safety only: done** (owner, 2026-12-22). The
  memory-safety holes found in generic code, calls, closures, and C data closed
  ([advisory](advisories/2026-12-23-generic-and-called.md),
  [release notes](releases/v0.7.9.md)).
- **0.7.10, safety, and what a call and a loop mean: done** (owner,
  2026-12-23). Nine memory-safety holes closed; the
  [advisory](advisories/2026-12-23-views-of-gone-values.md) has seven
  parts, two of which cover two holes each. A call that could mean two methods is an
  error, a type's name reaches every method Rig gives the type, a `for` names
  its variable, and a `$plain` that a generic body cannot answer is an error
  ([release notes](releases/v0.7.10.md)).
- **0.7.11, a small safety release: done** (owner, 2026-12-23). Six
  memory-safety holes closed: a type parameter never becomes a value or an error
  ([advisory](advisories/2026-12-24-task-that-can-fail-as-t.md)), a type's method is held against every API that
  declares it, a method with two bounds is called with each bound's own methods
  and answers, and tasks that share a Cell of an error set or of some enums
  run on one core
  ([advisory](advisories/2026-12-24-two-apis-and-shared-cells.md)); APIs may share a
  name; no answer depends on where a type is declared; and the two fixes that
  0.7.9's notes promised: `compare_swap` on a `Cell[T]` in a generic body, and a
  task that can fail given to a generic function as a plain `T`
  ([release notes](releases/v0.7.11.md)).
- **0.7.12, a task that can fail, and a bound on one method** (owner, 2026-12-24).
  Three memory-safety holes closed: [a task that writes to what its caller
  reads](advisories/2026-12-25-task-that-writes.md), [an associated type that is a
  write view](advisories/2026-12-25-item-that-is-a-write-view.md), and [which ways
  out of a function fail](advisories/2026-12-25-which-ways-out-fail.md). And four
  pieces: a method may bound its type's parameters by itself; a task that can fail,
  held by a name, is settled on every path, though an error passed on with `!` still drops it
  (until 0.7.13), and so does a value that holds the task (a List, a Map, an array, an
  optional, a field, or an enum's payload), whenever that value drops it: at its end, when
  it is cleared, or when something else is written in the task's place; the compiler stops where it has no answer; and
  0.7.10's fault with a method's own bound is mended ([release
  notes](releases/v0.7.12.md)). The 0.7.11 notes called it the last of the
  language work. It is not: 0.7.13 follows. The reference checker's generic
  abstentions go on beside it. The allocator's settings (item 3) and the dead
  variables (item 6) need not hold its tag. The debt items were
  named on 2026-12-17 (the seventh on 2026-12-19), each fixed or decided
  before 0.9's freeze:
  1. The checker rewrites a program while checking it (chains become
     loops), then undoes the rewrite and checks again. Each redo must
     reset several caches (`arg_types`, the closure memo, the
     fallbacks); 0.7.5 fixed the loop-chain case (#1547). Make undo
     provably restore everything, or stop rewriting during a check.
     **Done in 0.7.8** for a `+` over a join (#1639): a self-check build
     proves the undo restored the statement.
  2. Test expectations changed to match the checker: #1537 changed
     the generator's verdicts on 16 cases, citing CORE §5. Review each
     such change against CORE, and keep the reference checker's gaps
     ([ORACLE-GAPS-076](history/records/2026-12/v075-plan/ORACLE-GAPS-076.md))
     falling.
  3. The allocator's `half` change is the cost-free part of a fix:
     the two fuller versions were about 2% slower. Its tests share
     process-wide state, and its settings (4×, 8 MiB, 64 MiB) were
     measured on two machines only.
  4. Scheduler tests that fail under heavy load but pass alone: 0.7.5
     reworked two (#1548), and `cli.preempt_align` missed its timing
     under load on 12-18, and again on 12-19 (burst `core` of
     5e19c0406, kept as gate-logs/flaky/5e19c04061-3644193: "no stop
     at an unaligned stack pointer"; it passed on rerun). Make them reliable under load.
     #1619 did; one part is left. On Linux a large allocation's
     prefault (`alloc.prefault`, `madvise(MADV_POPULATE_WRITE)`) runs
     6-13 ms outside the program's section, where no signal can stop
     the task, so `cli.preempt_cover`'s map kind still woke late in
     about 1 of 20 runs on two pinned CPUs with four busy loops. Fault
     the pages in by pieces with a check between, or off the task.
  5. The rule-off mode (`RIG_PROJECTION=0`) could not build Trig, so it
     was no full comparison. **Done:** `tools/emit-equal` compares Trig
     in both modes, and since 0.7.7 only a self-check build of the
     compiler (a debug build is one by default) has the off mode, for
     that comparison. It can go
     once a written `?` that the rule makes redundant emits and counts as
     the bare place does (item 6): then the two spellings can be compared.
  6. Dead variables the generated code still has after the tmp-slots
     PR, for calls through function values and fallible views: two
     spellings of one program emit slightly different code.
  7. std.json's instructions per byte rose 0.2-1.7% since 0.6. **Decided
     2026-12-21:** the cause is one deliberate runtime change on 0.6's
     release day (#1454's inline `rig.rt`), a net win for std.json on x86;
     the owner accepted it as a trade ([slow-rows](internals/slow-rows.md)
     row 10, closed). An arm64 tuning pass for std.json follows the
     releases (the owner, 2026-12-21).
- **0.7.13, the error at `!`** (owner, 2026-12-24), before 0.8.0 starts, and the
  last of the language work. An error passed on, `e!`, drops a task that is still
  held, and the task's own error is lost. `errdefer <u` says once, beside the
  task, that it is thrown away where the function fails. `!` then asks for it, as
  `return` does. The declaration adds no work at run time, and changes no order of
  cleanup. [MIGRATING-0.7](MIGRATING-0.7.md#from-0712-to-0713) has the rewrite for
  each form (approved 2026-12-25, as are the details in the SPEC, the order in which a
  List drops its elements, and that a channel doesn't promise which waiting task gets a
  value). The 136 functions of the test suite on which the reference checker and the compiler still differ,
  and nine right programs that the reference doesn't accept, stay listed one by one in
  [test/oracle](../test/oracle/), and stay open, as do two more kinds of difference that we found
  outside the suite ([backlog](internals/backlog.md)). A task that gives a write view has
  [a rule of its own](../SPEC.md#tasks-that-give-a-write-view), and `task.all` takes one.
  That `task.all` also takes tasks that write and give no write view only accepts more
  programs. It is written and not taken in ([HANDOFF](../HANDOFF.md#what-waits)).
- **0.7.14, a small safety release** (owner, 2026-12-25). One memory-safety hole closed: after a line that
  moves a name to itself, `t = <t`, a program could read what `t` viewed once it was gone
  ([advisory](advisories/2026-12-25-name-moved-to-itself.md)). It adds nothing to the language
  ([release notes](releases/v0.7.14.md)).
- **0.8, std only: not scheduled** (owner, 2026-12-25). Purely additive language items were to wait until
  after 1.0. It was to bring std's remaining names and shapes, driven by programs
  that AI models and the ports write; Unicode 18, and zero-width
  characters escaped when text is printed nested.
- **0.9, freeze: not scheduled** (owner, 2026-12-25). No change to the language or std but fixes. Before
  it: the final review of code, algorithms, and docs; the docs as one
  book; a formatter; `--json` errors and the language server's basics;
  building with only Zig, `rig test` without Swarm, and a contributor's
  guide; a design round on how far views reach; and the Lean model
  extended to headers, temporaries, and slices.
- **1.0: not planned** (owner, 2026-12-25). No release makes the promise below. It is kept as
  the text of what 1.0 was to mean: the freeze, tagged. **A program that compiles on 1.0 compiles
  on every 1.x and means the same.** This covers the language and what
  the documentation says of the standard library. Speed, the wording of
  messages, and how the compiler works inside may change.

  There are two exceptions:

  - **A name that gains a second meaning.** Where an API gives a type a
    method, by an `add` or a default, and Rig later gives that type a
    method or a chain word of the same name, the call is an error, never
    a silent change. The error names both meanings and shows how to
    write each. Where the program's own type hides Rig's name, such as
    its own `Map`, it says to write the call in another module, or to
    rename the type.
  - **A memory-safety fix.** It may refuse programs that the hole let
    through, and safe ones it can't tell from them. The release notes
    say so and give the rewrite.

  To keep the promise, Rig holds itself to this:

  - A program's own fields, functions, types, and variables, and the
    methods its types declare themselves, win over every name Rig adds.
  - Rig reserves no new word or type name.
  - It adds no method to an API that a program's type can name, no API
    that would refuse a method a program's type already has, and no
    bound to a function.
  - It adds no variant to an enum or error set that a program can match.
  - It makes no change to a standard library type or function that SPEC
    calls a breaking change, such as giving a type a `drop` body or
    making a function keep more.

  Everything else is additions and speed.

How such a release was decided, up to 0.7.13: its decisions passed a board of three experts of different
backgrounds before the owner decided. Each reviewed alone, then answered
the other two, and the lead brought him one numbered list with defaults,
agreement, and dissent; the board advised and he decided. Each release
also reran the set of small programs AI models wrote (`v1/brief-programs.md`
in the session notes, [setup.md](internals/process/setup.md) section 6), measuring how
many build and run on the first try (16 of 30 at 0.5.1; the target is
about 90%), with programs that stress ownership added from 0.7.

Additive and speed work was to wait for 1.0, and is not scheduled either: the slow
rows ([slow-rows](internals/slow-rows.md)), the HashMap layout, an LLVM
backend, arenas, small stacks, packages, allocators, and kernels.

## Moved to later, and tracked

What a release's notes said would come, and did not; what our verification still
owes a release, where one check has no second beside it; and a limit that needs a
design of its own. An entry leaves this list only when it is done,
or when the owner drops it. Until then the known limits of each release name it.
A `pending` program is held by the doc suite: it fails there on the day it works.
Since 2026-12-25 no entry has a version. "Not scheduled" means that nobody works on it; it can still be
taken up, and one that turns out to be a memory-safety hole is mended at once.

- **A value of `T` read through a view, beside a call that changes it** (0.7.10's notes,
  for 0.7.11; then for 0.7.12). It is refused, though safe. Copy the value first,
  `v = +z`. Not scheduled.

```rig pending
fun two[T: Copy + Owned](a: T, b: T) -> T
  _ = b
  a

fun set[T: Copy + Owned](z: !T, y: T) -> T
  z = y
  y

fun go[T: Copy + Owned](a: T, y: T) -> T
  new z = a
  v = ?z
  two[T](v, set(!z, y))

sub main()
  print(go(1, 5))
```

```output
1
```

- **Why `rig check` became slower in 0.7.10** (0.7.10's notes, for 0.7.11; then for 0.7.12).
  Checking Trig takes 0.39% more instructions than with 0.7.9, and about 0.5% more time;
  the limit is 0.15% ([slow rows](internals/slow-rows.md), rows 11 to 13). Not
  scheduled.
- **`rig check` has become slower since 0.4.0** (an open regression; the owner, 2026-12-25:
  continue to investigate it; 0.7.12's notes name it). On the workload of
  [the check guard](../bench/check/README.md), the compiler of 0.7.12 takes 4.8% more time than
  0.4.0's and 3.4% more instructions, on one machine, by turns. Step by step, in time and
  instructions: 0.5.0 1.2% and 1.4%, 0.6.0 0.7% and 0.6%, 0.7.0 0.0% and 0.2%, 0.7.5 0.2%
  less of each, 0.7.10 2.5% and 1.3%, and since then 0.6% and 0.0%, where 0.3% of time
  is within the noise. 0.7.13 adds 0.10% of instructions, counted on x86-64. The step to 0.7.10 holds the entry above. By pass, inlining lost the
  most time, 11.7%, then ownership, 10.7%, resolve, 6.5%, and `other`, 6.1%. The guard could
  not see it: its baseline was from before 0.4.0's gains. The mark to measure against is
  0.4.0's compiler, beside the new one and by turns: its milliseconds of that day are no mark, since the
  same machine was 7.6% faster after a restart. [The record](history/records/2026-12/check-guard-dude/README.md)
  has every number and how to measure again. The guard's new baseline, of 2026-12-24, does not
  close this: it only holds what is there now, and loosely. It was taken while another process used a
  whole CPU, and is about 8% above what a quiet dude takes; there the baseline before it is green too,
  12 runs of 12. The restart also moved the instructions of one compiler file by 0.74%, cause not known.
  On 2026-12-25 three more runs on dude, each with 0.4.0's compiler beside df493f84b, a commit of the work on 0.7.13, found that one 3.63%, 3.62%, and 3.51%
  slower ([the record](history/records/2026-12/check-guard-dude/README.md#three-runs-of-2026-12-25)).
  The loss stays recorded and open. The owner called it worth recovering; no work on it is scheduled in
  maintenance. `refs/keep/cheaper` would win back a part ([HANDOFF](../HANDOFF.md#what-waits)). The comparison with 0.4.0 is kept: the release notes give it. No gate makes it yet. It leaves this list only when `rig check`, by turns, takes no more time and no
  more instructions than 0.4.0's, or by the owner's word.
- **The reference checker misses a change that a `break` follows** (older than 0.7.14, found 2026-12-25). In
  `for q in ?l`, where `q` is a copy of the element, it accepts a change of `l` followed by a `break`, also with a
  read of `q` between them. It accepts a change of what the elements view too, when nothing reads `q` after it. The
  compiler refuses both, and we know of none that does harm. Not scheduled.
- **The reference checker refuses a slice taken out of a Map's value, once the Map changes** (new in 0.7.14; its
  release page). After `w = (m.get(0) ?? return).r`, it refuses a change of `m` while `w` is still to be read, though
  `w` views what `r` viewed and not the Map. The compiler accepts it, and is right. A mend is written and
  not taken in, since it lets the checker accept more ([HANDOFF](../HANDOFF.md#what-waits)). Not scheduled.
- **The reference checker refuses a view of an element kept from a walk through a shared handle** (older than 0.7.14,
  found 2026-12-25). After `for q in h` or `for q in ?h`, with `w = ?q`, where `h` is a `*List[T]`, `*[N]T`, or
  `*Frozen[List[T]]` and `T` copies, it takes `w` for a view of `q`. The compiler accepts it, and is right. Not
  scheduled.
- **SPEC forbids a swap of values that hold a view, and `rig` accepts some** (found 2026-12-25). `rig` refuses it
  where the written type holds a `?T`, a `!T`, or a slice. It accepts an object with a `?String`, as an example in
  SPEC does, and most swaps in a generic body, whatever the `T`. We tested it, and found nothing unsafe
  ([0.7.14's known limits](releases/v0.7.14.md#known-limits)). Which of the two is to change is open. Not scheduled.
- **The signatures of `Map.add_made` and `HashMap.add_made`** (0.7.10's notes, for
  0.7.11; then for 0.7.12). They do not say that the Map may keep a view that `make`
  gives it. No program shows it: one reaches them only through `ensure_with`, and there the compiler
  refuses every `V` that can hold a view. Not scheduled.
- **Text viewed after `??` or `catch`, given to a generic call** (kept as
  `refs/keep/trial-rewrites`; HANDOFF named it for 0.7.12). It is refused, though the same `??` is
  right where no `T` is worked out. Not scheduled: it can land only after every program that this
  work newly refuses is explained (owner, 2026-12-24). It also lacks the test areas, a
  count of its cost, and a review.

```rig pending
fun id[T](v: T) -> T
  v

fun name() -> String?
  none

sub main()
  d = String("dee")
  print(id(name() ?? ?d))
```

```output
dee
```

- **The reference checker, on generic bodies whose associated type is a write view**
  (verification debt; the owner, 2026-12-24; 0.7.12's notes name it). Of 1,780 generated
  programs that must be refused, in which a generic body gives away a task that holds
  such an item, the reference checker of 0.7.12 refuses 24, for another
  mistake in them, is undecided on 1,420, and does not judge 336, whose types are wrong. All 1,344 that 0.7.11 wrongly accepted are
  among the 1,420. The compiler refuses all 1,780, 1,344 of them by 0.7.12's rule; on those
  the reference gives no answer at all. What is missing: the reference reads an instance as an ordinary function,
  written out at its types, and here that form does not pass the type check, so it
  abstains. [The record](history/records/2026-12/reference-items/README.md) has the
  programs and how to count again. Not scheduled. It leaves
  this list only when the reference refuses all that it can judge, today 1,444 of the
  1,780, or by the owner's word.
- **The reference checker, on a call's bound other than `Copy` and `Owned`** (verification
  debt, found 2026-12-24). Of the bounds of a call, the reference checker of 0.7.12 checks
  `Copy` and `Owned` only. The others are `Clone`, `Sends`, `Syncs`, `Eq`, `Hash`, `Ord`,
  `Print`, `Num`, `Integer`, `Signed`, and an API of the program's own. We gave it 22 wrong
  programs: each of these eleven on a function and on a method, with a type argument that
  does not provide it. The compiler refuses all 22, by their types, and a normal run does
  not ask the reference about a program whose types are wrong. Asked all the same, it
  refuses none: it accepts 10 and is undecided on 12. So only the compiler judges these
  bounds today. Goes to: not decided, and no version is promised. It leaves this list only
  when the reference refuses such calls by itself, or by the owner's word.
- **The reference checker, on a call's bound inside a generic body, where the type argument
  is the body's own parameter** (verification debt, found 2026-12-24), such as `b.cop()` in
  `fun go[U](b: ?Bag[U])`, where `cop` asks `T: Copy` and `U` has no bound. Of 123 generated
  uses of a bounded method or function, 51 are wrong. The compiler refuses all 51, by their
  types. The reference checker of 0.7.12, asked by itself, refuses 43 and is undecided on 5.
  The other 3 are such calls, used at a type that copies: it accepts the use, which is
  right, and is undecided on the body, where the mistake is. So only the compiler judges
  that mistake today. Goes to: not decided, and no version is promised. It leaves this list
  only when the reference refuses such a body by itself, or by the owner's word.
- **A task that can fail, inside another value** (a design issue; the owner, 2026-12-24;
  0.7.12's notes name it). The compiler asks what becomes of such a task's error where a
  name holds the task, or where it is taken out as a task by itself. Inside a List, an
  array, a Map, an optional, a field, or an enum's payload it does not: dropped or written
  over there, alone or with what holds it, the task loses its error with no message (SPEC,
  "Drop."). The aim: what a task still owes survives wrapping, storage, and extraction
  wherever practical. That needs a design of its own, and no version is promised.

## Language

*Kept, not scheduled.*

- **Iterator chains** ([design/iterators.md](design/iterators.md), approved 2026-10-27): `xs.map(f).filter(g).sum()`, `take`, `skip`, `enumerate`, `zip`, and the consumers `sum`, `count`, `reduce`, `collect`, `any`, `all`, `find`, `min`, `max`, each chain fused into the `for` loop it means; read chains first; built after the Swisstable Map and Set lands.
- **More compile-time values on generic types**: `Bool` and enum value parameters (`obj Ring[T, n: Int]` takes integers only).
- **Quieter follow-on errors**: one mistake about a temporary can still give two diagnostics.
- **Printing byte slices**: `print` of a `[]U8` (rejected today, since it lowers like a `?String`).
- **A labeled value loop on the right of a binding** (`x = $l: for ...`), which needs a grammar change without conflicts.
- **APIs, the rest** ([design/apis.md](design/apis.md), whose five stages are built): API objects of an API with an associated type, `^{Source[Item: Int]}`, when a program needs one; owned closures as shared objects of one method, one allocation instead of two, kept only if `bench/closures` clears the speed bar; and the Lean model's crossing obligation for objects.
- **More compile-time functions** (the first form is built, SPEC "Compile-time functions"): a call over an enclosing generic's parameter and arithmetic on one in a type (`[cap[n]]Int`, `[n * 2]Int`), by hidden compile-time arguments the checker computes per instance; then text parameters (`hash[s: Static]`), plain objects, and reading module array constants in a body.
- **Raw pointers**: pointer types and pointer access inside `raw`, designed together with what `raw` code may assume.
- **Drop bodies for enums and generic types.**
- **Arenas** (the owner, 2026-11-21; [records/2026-11/arenas](history/records/2026-11/arenas/SYNTHESIS.md); CORE sentence 9, "Arenas", pending example). **Never build any part of this, the CORE rule included, until it has been discussed in full with the owner and he has approved building it.** `a = arena.Arena[Node].new()`, `!a.add(x)` gives a `?T` from `a`, and dropping the arena frees all of it at once. `T` copies, so nothing in an arena needs a drop; slices of `T` are copied in (`!a.copy(xs)`). The line it answers: the plain binarytrees port takes 877 ms on the Mac against 408 ms for Rust's, which uses typed-arena (the record's "Corrected evidence"). In this order: the rule that lets an arena's values view one another, with reference-checker and Lean cases both ways; a measure of Trig's share of cycles in the allocator and drop glue, and of its data that dies together; then the type, its memory in an address range of its own so a free there does nothing, and a use after the arena drops crashing under the sanitizer. Std's `Arena` and Trig's `Arena[T]` (src/core/arena.rig) share a name: one is renamed, or std's stays out of the prelude. Later, each when a program needs it: values whose drop must run, an arena of several types, and an arena that tasks add to. Built for speed (the owner, 2026-11-21; [records/2026-11/binarytrees-200](history/records/2026-11/binarytrees-200/SYNTHESIS.md)), so the plain port comes near the 200 ms its fast port and Rust's sit on: `!a.add(x)` inlined in the emitted Zig, its bump window in the arena value rather than behind a thread-local; a dropped arena's chunks kept warm for the next; and `add` taking its place before its argument runs, so a tree lies parent before children, where the checker proves the argument cannot move, reassign, or drop the arena's handle. Expected 220-260 ms, then profiled; 4-byte links (an arena type whose links are offsets from the field) wait for that measure, and inferring arenas for unchanged code is not planned.
- **Tables, next** (`Table[T, n]` and `Slot[n]` are built, SPEC "Table"): a `Span` that std mints, covering a run of slots (`start`, `count`) with no test per element; then `program.files` as a table (an eager table of an owning `File`, for Trig); and, only if catching an id from another table at compile time is ever worth it, generative brands (`Table[T, B]`, `Id[B]`, a scope whose brand is fresh), which need rank-2 scopes and erased parameters. `pop`, `clear`, and `keep` (a `clear` restores every touched slot to `T()`).
- **std's I/O sets in its signatures**: `file.Error` and `net.Error` exist (`std.file`, `std.net`), but std's I/O functions and its other fallible ones (`std.io`) still fail with any error, so a caller cannot match their members, and a function that declares a set cannot pass their failures on with `!` rather than catch them ([SPEC §13](../SPEC.md#declared-sets-and-fields)). Declaring them in the signatures waits for the owner's names for the rest.
- **Per-server `http.serve` limits**: arguments to `http.serve` that set the header, body, and timeout limits for one server; the environment sets them for the whole process today ([STD, std.http](STD.md#stdhttp)).
- **Constant tables**: module constants built from constructors of plain types, for Trig's diagnostics catalog.
- **`none =>` in a `match` of a poll**: `match task.poll(...)` with `none =>` beside the arms' variants, the surface the owner approved for `task.poll(...)` (built, its value taken out with `if ... as r` today; records/2026-11/revamp-compiler/panel-select-designer.md), which needs `match` to take an optional subject (SPEC "Channels", pending example).
- **A failure's trace** (the owner, 2026-11-22, before datetime's phase 4; [design/datetime.md](design/datetime.md) 10.5): when a failure leaves `main`, print each `f()!` site it passed through, not only `error: E.name`, from Zig's error return trace. No syntax.
- **Constant arguments to std's makers** (the owner, 2026-11-22; [design/datetime.md](design/datetime.md) 10.6): a listed maker whose arguments are all constants that pass its check, `Date.new(2026, 1, 31)`, returns the plain type and takes no `!`; a bad constant is a compile error.
- **Several results**, after their first form (SPEC "Several results"):
  in registers when small, `from` per result, and a `for` that binds
  them each step.

## Speed

*Kept, not scheduled.*

- **The built-in tables, the fastest anywhere** (the owner, 2026-10-17
  and 10-27): `Map`, `Set`, `HashMap`, and `HashSet` within 5% of the
  fastest table in any language on every operation, on the Mac and pup
  (he hopes for 5-10% faster), and within 3% of their Zig prototypes in
  `bench/hash`; one insertion-ordered `Map` as the default, no other
  unordered type unless a measurement needs one. The layout with fewer
  integer operations on the hit path
  ([slow-rows](internals/slow-rows.md), row 1) starts as a Zig ceiling.
- **One task read per drop** (the owner, 2026-11-21; [records/2026-11/binarytrees-200](history/records/2026-11/binarytrees-200/SYNTHESIS.md)). **Never build it until it has been discussed in full with the owner and he has approved building it.** Every box's release reads `task()` for the drop-depth guard (runtime.zig `releaseNested`), a call never inlined under preemption; a drop reads it once at its root and passes it down, keeping the guard. Freeing is 52% of the plain binarytrees port's CPU; expected 150-250 ms off its 877.
- **A cheaper thread-local read on macOS** (the owner, 2026-11-21; same record). **Never build it until it has been discussed in full with the owner and he has approved building it.** Each read is a call to `_tlv_get_addr`, 22.5% of the plain binarytrees port's CPU, for every program that allocates or drops.
- **A check-speed round** once the language's features settle, after the compiler revamp's phase 2: `rig check` does about 12% more work on bench/check's workload than on 10-13, about 1% for each feature and no single regression (records/2026-11/revamp-compiler/ledger.md). Measured on Trig's real check (about 2 s) as well as the workload, with a budget for each pass.
- **SIMD**, beyond `Simd[T, n]` as built (SPEC "Vectors"): lane shifts, `pad:` reads and `blocks(N)`, and one load for 4- and 8-byte byte-lane reads on ARM.
- **Zig 0.18**: LLVM's loop vectorizer, which Zig 0.17 turns off
  (the Zig 0.17 workarounds in [INTERNALS](internals/INTERNALS.md)), is back; measure plain loops again,
  and move std/terminal.zig's `widen` back into std/terminal.rig.
  Its `std.fmt.float` is the fp that Rig carries in `src/fp/` ([records/2026-12/fp-floats](history/records/2026-12/fp-floats/README.md)):
  `rig.fp` becomes `std.fmt.float`, `src/fp/` goes, and `fp.shortest` moves upstream or
  into the runtime.
- **An LLVM backend** (the owner, 2026-11-04, for December 2026; not started, not scheduled): a lowered IR first, private to Rig, with a text form a Nexus grammar parses back for round-trip tests and yield points as explicit operations; then LLVM behind a flag, beside the Zig backend.
- **Checker-proved check elimination** through handles into stores (`@store.lists[Int(list.start) + k]`), which no local fact bounds; locals, Lists, field paths, `for` ranges, and flags are built ([internals/INTERNALS](internals/INTERNALS.md), "Proven checks").
- **Bounds proofs from a guard's false edge** (`return 0 if i >= s.len` before `s[i]`) and constant indexes after a length test (`xs[0]` inside `if xs.len >= 2`): measured on Trig at about 0.1% (121 constant indexes after a test, beside 437 proven; `RIG_NO_PROOFS=1` costs ts-pattern 0.5% and zod3 0.7%), so they wait for a program they pay for.

## Concurrency

*What is not built is kept, not scheduled.*

The model of [CONCURRENCY](design/concurrency.md) is built ([SPEC §18](../SPEC.md#18-tasks)): tasks (`f(x)&`, `>t`) owned by their scope, cancellation and deadlines, sets of tasks, `par`, channels, `select` and `task.poll`, actors with their idle path, deadlock detection, failure and supervision, `task.isolate`, seeded deterministic tests, and `std.net` and `std.http` on a poller per worker. What was to come next is the concurrency panel's ([concurrency/panel](history/records/2026-10/concurrency-panel/README.md)), in the owner's order (2026-11-07): preemption by signal on by default; tasks as small as the best runtimes'; a mixed-workload benchmark; then files and I/O:

- **Files and I/O**: a file layer with one `read`/`write` shape for files, sockets, and HTTP bodies; DNS; then TLS and an HTTP client.
- **Checking the runtime**: the next slices of the model's proofs ([design/concurrency](design/concurrency.md), "Proof obligations"), and model checking (TLA+, GenMC) before more hand proofs.
- **Tasks as small and as cheap as the best runtimes'** (the owner, 2026-11-04, for the release after v0.3.0; [concurrency-review](history/records/2026-11/concurrency-review/SYNTHESIS.md)), in this order:
  - measure first: the stack a parked task has live, the page tables `ru_maxrss` does not count, and bench/tasks against Tokio, Rayon, Go, and Swift, scaling over cores too;
  - the cheap fixes (built): the deadlock walk off task stacks, free stacks shared between workers and returned in runs, small-page advice on stacks, and every signal handler on the alternate stack;
  - counted loops strip-mined, with one yield check for each block of turns, for `fanout`;
  - small stacks, in this order (the panel, 2026-11-08, [records/2026-11/task-memory/](history/records/2026-11/task-memory/small-stacks.md)): preemption that switches to the worker's stack first, with the vector state off the task's stack; the cheap fixes (surplus stacks released by `madvise`, not `munmap`; no huge pages on stacks; every runtime signal handler on an alternate stack per worker; the deadlock walk off task stacks); cold paths (panic, formatting, foreign calls) on the worker's stack; a census of each `&` site's bound, from a fail-closed analysis of the final executable, as the go/no-go; then size classes chosen by it, with canaries and sanitizer guards. Segments that never move wait: recursive tasks take the large stack;
  - Rayon's fork-join at no cost behind the same `&`: the task record in its maker's frame, and an unstarted task run on its waiter's stack;
    - **one syntax:** the program writes `f()&` and `>t` as now. The runtime takes the free path when the task has not started, its maker waits for it, the wait has no deadline, and the task's frames fit. Otherwise the task runs as a fiber, as one a thief takes does;
    - **why Rig can:** tasks are owned by their scope, so a record in the maker's frame cannot outlive it, and `sched.handoff` already runs an unstarted task the moment it is awaited, on the task's own stack;
    - **to design:** a panic in a task run inline ends only that task and reaches its waiter at `>t`; recursive tasks, whose stack use no bound proves, run on stacks growing by segments;
    - **only half of Rayon's speed:** the rest is loops with no yield checks (preemption by signal) and `par` splitting its work by what is left, as `par_iter` does, so idle workers take large pieces and busy ones split no further. `par` gets that splitting in the same round;
  - connections shaped as actors in `std.net` and `std.http`, so an idle connection holds no stack.

  The memory goal is under Go's 2.9 KiB a sleeping task on the Mac. Small stacks and the fork-join each take a design round first. Small stacks meet preemption first: the signal handler needs 32 KiB free below the stack pointer (`preempt_room` in src/sched.zig), so a task on a small stack could never be stopped until a stop switches to the worker's stack at once, with the vector state off the task's stack (about 0.5 KiB of room).
- **A mixed-workload benchmark**, before any claim against Tokio or Go: open-loop load (bench/http's generator is closed-loop and understates p99), mostly plain requests with a share that compute for about 1 ms, thousands of idle connections held, cancellation and deadlines, on pup; Rig plain and with preemption by signal against Go and hyper, reporting throughput, p50 and p99, and memory.
- **Preemption by signal on every target it can run on**, with no option to choose it (the owner, 2026-11-07). Each target stops a long computation one way, which the compiler chooses: a signal on Linux x86-64 and arm64 macOS *(built, the default)*, then Linux arm64, and Windows by suspending the thread, as Go does there. Where nothing can interrupt a thread, as in WebAssembly and freestanding code, the yield checks stay. Two cases keep the checks on every target: seeded test runs, whose interleavings must not depend on time, and a program that makes local tasks, which take turns at yield checks ([records/2026-11/preempt/](history/records/2026-11/preempt/design.md)).
- **Later**: thread-sanitizer annotations for fibers, freeing a long-sleeping task's stack, and io_uring.
- **The model's planned rules** ([design/concurrency](design/concurrency.md)): cleanup shielded from a cancel within a grace deadline, so a canceled connection still writes its close frame; a panic in an actor's method, on the actor's own task, waiting for the tasks the method started; a debug build's watchdog for a canceled task still running; a debug dump of what every task waits on, for waits on several channels; and a lint over which actor types call each other.

## Kernels and freestanding code

*Kept, not scheduled.*

A kernel is the stress test for Rig's ownership model, reached in steps:

- **A freestanding target**: programs with no operating system under them, on Zig's freestanding support, with a runtime that makes no OS calls, a panic hook, and a boot entry point.
- **Containers with explicit allocators**: owning values (List, String, `*T`) built over an allocator the program chooses, not a hidden global one.
- **A teaching kernel** on one CPU in QEMU, with `raw` as the boundary for hardware access: volatile loads and stores, memory layout, interrupt calling conventions and inline assembly.
- **Global state**: rules for module-level mutable state.
- **Concurrency for kernels**: what may cross CPUs and interrupts, with atomics and locks, built on the thread-safe handles above; this is what a kernel beyond one CPU needs.

## Libraries

*What is not built is kept, not scheduled.*

- **The rest of the standard library** ([STD.md](STD.md) lists what exists): collections, strings, I/O, and allocators, written in Rig over small Zig files. Next for the Zig-backed declarations: Zig-backed types (`obj File owns`, with the kinds `copy`, `owns`, and `view`), and generic ones with declared requirement bounds, which a body-less declaration needs since the checker cannot infer them.
  Settled so far: containers of owning values give views of elements as `?v[i]` and `!v[i]`; a generic method call on a `T` is checked at each use; a `[]U8` goes to C as a pointer plus a separate length, and a NUL-terminated copy is made explicitly.
- **Packages**: depending on another person's Rig code by name and version; today `use` finds modules by path only (SPEC §14). A design round after v0.4.0.
- **std.json's writer**: std.json reads; it does not yet write.
- **The rest of std.terminal** ([design/terminal.md](design/terminal.md), "What is not built"): a reading API for a renderer (cells, styles, the cursor, and which rows changed); then OSC (titles, palette and color queries, hyperlinks, the clipboard), then mouse and focus reporting; resize and reflow; and `std.tty` (raw mode, size, PTYs) last. The order is the owner's to choose.
- **Dates, times and zones** ([design/datetime.md](design/datetime.md), the owner's, 2026-11-17, amended 2026-11-20 and 2026-11-22), in phases: `std.time`'s `Duration` and `Stopwatch` (phase 1, built); several unit keywords in one call, `add(hours: 1, minutes: 30)` (1b, built); then `std.datetime`'s `Date`, `Time`, `DateTime` and `Weekday` (2, built), `Timestamp` and `Timestamp.now()`, which replaces `time.unix_ns()` (3, built); then "total or visible", no call that panics, with a 16-byte `Duration`, applied to phases 1 to 3 (after error traces and constant arguments, under Language); then `TimeZone` and the embedded zone data (4, built), `ZonedDateTime` (5, built), and `format` and `try_format`, with the journey on dates and times (6, built). `Duration` has no operators.
- **String building** *(built)*: `parts.join(sep)`, `s.replace(old, new)` and `s.replace_first(old, new)`, and `s.ascii_upper()` and `s.ascii_lower()`, each returning a new `String` ([List](STD.md#list), [String](STD.md#methods-of-text)). Case is ASCII's until Rig has Unicode case tables.
- **A String API** for part-word appends and windowed writes.
- **Exact decimals** (`std.decimal`): a number as a big integer times a power of ten, on `std.bigint`, with rounding modes, a precision for division, and exact parsing and printing; probably a fixed 128-bit form first (about 28 digits, no allocation), as money code wants. It needs a short design round first, after `std.bigint` and the template work. Prior art the owner points to: Rip's decimal package (`packages/decimal` in the Rip repository) and em's decimal floating point (an `i64` mantissa under 10^18 times a power of ten, every result rounded once, half away from zero). Binary `Int` and `Float` stay the defaults; half-even rounding as an option; an underflow to 0 should be visible.
- **A reactive library** in userland, grown from `examples/memo_canary.rig`.

## Tooling

*Kept, not scheduled.*

- **Assertions** for `test` blocks, and running one test by name.
- **A panic's report without Zig's frames**: a debug panic prints Zig stack frames with the machine's own paths, so no doc can show a panicking program's exact stderr; a switch (or a default for `rig test`) that prints only Rig's own lines.
- **Facts for tools**: `rig check --facts=sema` prints sema's facts for the compiler's own debugging; tools need them (symbols, types, ownership operations, captures) in a versioned format.
- **A formatter** that writes the canonical style, such as one blank line between top-level declarations.
- **Machine-readable diagnostics**: `rig check --json`, with machine-applicable fixes. Many diagnostics already name the fix, such as "write `rd(?n)`"; the JSON gives each fix as an edit to apply. Later, `rig explain`.
- **A language server**: `rig lsp` gives diagnostics, semantic tokens, the outline, and folding; next, types on hover and go to definition, completion, rename, and formatting, built on the facts table.
- **The language server in Rig**: someday, rewrite `rig lsp` in Rig itself, on Rig's std.json, reaching the compiler through `extern zig` (src/lib.zig), as a long-running, leak-free real-world Rig program.
- **C-ABI-friendly `extern` types.**
- **Drop plans from the ownership checker**: which bindings are consumed on every path, so the emitter can drop their alive flags and emit a plain `defer` or none.
- **Cached `rig build`**: `rig build` runs `zig build-exe`, which reuses no cached work, so every build compiles in full; emitting a small `build.zig` per package and running `zig build --prefix`, or copying the executable out of a `zig run` cache, would reuse it as `rig run` does.

## Open questions

Language decisions not yet made. Each describes what Rig does today;
any change would be future work.

- **`T??`** as a spelling of the nested optional `(T?)?`; today `??` after a type is the fallback operator, and the error points to `(T?)?`.
- **Function values as module constants** (`handler = on_click` at module level); a module constant holds only compile-time values today.
- **An `add` method follows its API's clauses**: `p.name()`, where an `add` block gives `p`'s type the method, keeps and views what the API's declaration says (its `from @`), not a narrower `from @a` the method itself states, since an addition's methods belong to the API and every call through one is checked by the API's signature (the oracle does the same). Narrowing it would need the oracle to read the instance's method for every dispatched call.
- **An addition built on another module's API** (Rust's rule, that an API's requirements are provided separately): today a built-in or another module's type provides an API built on another module's API only where one module declares both, so `add Int: Named` in `c` beside `b`'s `add Int: Shape` is refused. A question for when a real program needs it.
- **`+s` of a `*{A}` in a result**: `first(?xs) -> *{Shape}` returning `+s` keeps `xs` read-only while the result lives, since the hidden value may hold a view; `*{Shape + Owned}` or `+ Syncs` frees it. This is CORE's rule ("both forms carry the views of what they hold"), the cost of an unnamed bound; narrowing it would be a CORE change.
