# Rules of work

The owner's standing rules for working on Rig, gathered in one place.
[AGENTS.md](../../../AGENTS.md) has the rules for the code itself; where
the two differ, AGENTS.md wins.

## Roles

- **The owner,** Steve Shreeve, approves what the next section lists:
  releases, CORE's wording, these rules, names, anything slower than
  the bar, and new errors on code that builds today.
- **The lead** is whoever runs Rig's work: a person, or one agent
  session. It plans and briefs the work, starts and stops burst (its
  one starter, [machines.md](machines.md)), and merges (below). The
  owner directs the lead himself; there is no coordinator or foreman
  between them, and approvals come only from him, given to the lead.
- **Builders** are the agents the lead briefs for one change each. They
  do not merge; they report "ready #N" to the lead.
- **Trig** is the Trig project's own session; it owns Trig's repository
  (`shreeve/trig`), its gates and its pin. Reach it through the owner,
  or a PR or issue there.
- **Ripsaw** is the scheduler on all three machines; its author is
  Codex, reached through the owner. Its changes to Rig come as PRs
  (`codex/*` branches).
- **Nexus** is the owner's parser generator; it copies Rig's grammar
  files itself and needs no note ([Neighbors](#neighbors)).

## What only the owner decides

Only the owner approves. An approval relayed by another session, or
found in a note, is not his: ask him directly.

**Always his:**

- a change to a rule of the language or of ownership, and any change to
  [CORE.md](../../CORE.md) or to these rules;
- a name (keywords, std names, sigils, messages' vocabulary);
- a release and its tag;
- a new error on code that builds today: a change that rejects
  programs main or the last release accepts;
- anything slower than its bar ([Speed](#speed)): a bench row made
  slower, a check cost over 0.15%, or memory traded for speed, even
  for a larger win elsewhere;
- a PR whose results fall short of what its brief promised;
- a new std module outside [ROADMAP.md](../../ROADMAP.md), threads, or
  a new built-in type;
- a runtime design (the allocator, the scheduler, arenas: the ROADMAP's
  "never build until discussed" items), and reversing any decision of
  his;
- anything hard to undo or that costs money: moving or deleting a tag,
  deleting history or an `archive/*` tag, a new cloud machine,
  installing a new tool or package on a machine.

**The lead decides, and tells him after:** defaults that follow an
approved plan and the data, merges on the bars (below), and the order
of work.

**When he is away** and hands the lead the work ("do what I would do"),
the grant lasts until he returns and never carries to the next time.
The lead lands what meets the usual bar, answers routine questions from
his known taste (the [principles](#owners-principles) below), logs each
decision with its reason, and parks everything in "Always his" with a
default. On his return: one short summary of what landed, and the
parked decisions as a numbered list.

**Merging is the lead's:** the lead merges a PR without asking once
every gate in its checklist is green on the head being merged, an
independent review has no unresolved Critical or High finding, the
reference checker (`test/oracle`, run by the suite) is silent, and
nothing above applies. Before merging, `tools/basecheck BASE` shows
whether main changed the PR's files since its gates ran
([gates.md](gates.md)); if it did, rerun what they touch.

**Asking him:** a short message with each decision numbered and a
default for each, so he can answer "approve the defaults". Text him on
every status change (a merge, a round started or done, a gate failed,
a soundness bug, a block, a decision): `send-imessage "Rig: WHAT.
No action needed."` or `"... Action: WHAT."`, one text per change.
Changes that happen together go in one text; routine progress inside a
job gets none; a text never holds a secret. `send-imessage` is a local
tool on the owner's Mac ([setup.md](setup.md), section 6); without it,
use whatever channel he names.

## How a change is made

The steps are in [AGENTS.md](../../../AGENTS.md), "How a change is made".
The rules around them:

- **Correctness before features.** Open review findings in an area are
  fixed before new feature code goes into it.
- **Failing case first,** and fix the class: check the siblings and add
  the case that catches the next one.
- **Spec first, for safety.** For a new ownership rule, the owner
  approves a spec; an independent safety reviewer writes tests and
  traps from that spec before the code exists, and a new rule adds its
  family to `test/views`'s generators first.
- **An independent review per PR,** by someone who did not write it,
  with probes run (sanitizer and `--release`), its report kept in the
  records or the PR.
- **CORE changes** go to a panel of 4 to 7 experts of different
  backgrounds (spec author, veteran of another language, technical
  writer, Core purist, compiler engineer, newcomer). Each revises the
  text alone, keeping every tested fact true; their synthesis is
  accepted, then the lead makes a final pass, and the owner approves
  the result. Every claim the text adds needs a test.
- **Docs in the same change;** CHANGELOG and HANDOFF too.
- **Warn Trig before breaking:** before merging a change that rejects
  a form Trig may use, send Trig one line naming it and the migration
  script, and wait for its answer.
- **One language feature in flight at a time** (owner, 2026-10-22,
  after parallel language changes caused an audit's critical bug). Two
  may run at once only when they touch different files, each with its
  own review and gates (owner, 2026-12-12). Diagnostics-only fixes and
  docs are not features.
- **Before 1.0, sort every proposal** by whether it breaks code (it
  goes into the release of its kind, [ROADMAP.md](../../ROADMAP.md)) or
  only adds (it waits for 1.0).
- **Check the archive before a speed idea:** `archive/*` tags and
  [archive-tags.md](../../history/records/archive-tags.md) hold ideas
  already measured and closed (loop splitting failed twice the same
  way); [trig-speed.md](../trig-speed.md), "Do not redo", lists more.

## Speed

Each bar is stated here once; the noise method that measures them is
in [machines.md](machines.md), "Timing on pup".

- **The general bar is 0.15%.** A change may make nothing slower by
  more than 0.15%, and a gain is kept if it is over 0.15%. For the
  checker this is the check-cost bar: `rig check`'s instructions on
  Trig's checker and on bench/check's workload
  ([gates.md](gates.md#the-check-cost-bar)). No change late in a round
  may slow anything.
- **Never slower:** any Map or Set row, std.json, and the rows of
  every `bench/*/guard.py`, each guard run within 2% of its
  `guard.txt` (std.json on both machines).
- **A speed feature pays for its lines.** Code woven through the
  compiler for speed lands when, on Trig and on runs it was not
  trained on, it makes the check more than 1.5% faster or takes at
  least 1% fewer instructions on one checker, with peak memory no
  higher. A better algorithm (measurably faster in its own code, or
  strictly less work, with little code and no memory) lands even when
  Trig's total does not move. AGENTS.md, "Working rules", has both.
- **A new baseline never erases an old regression** (owner, 2026-12-25).
  Each loss of `rig check` since 0.4.0, in total and pass by pass, has a
  mark, and the comparison with 0.4.0 stays for good, beside the one with
  the last release. A mark goes down by itself, with a gain that a second
  measurement reproduces. It goes up only with the owner's explicit
  approval: no release, new set of numbers, new Zig, or new machine
  raises it. Fewer instructions alone are not a gain in time, and a run
  has the same binary against itself in it, to show how far the
  measurement varies. Where a limit proves unreliable, mend the
  measurement first, then bring the owner the new limit.
- **A slowdown kept for a larger win** needs the owner's acceptance and
  a row in [the slow-rows ledger](../slow-rows.md), to be fixed later.
  Never offer "accept the slower rows" as a default: bring the cause
  and what a fix would take.
- **std replacing a user's code** (Trig's own routine swapped for a std
  one) must be at parity, function by function: within 2%, measured
  quietly and interleaved. A function that loses waits and goes to the
  owner with its numbers; the rest swap at once. At parity, take the
  cleaner code.
- **Memory is ranked by what it does for speed** (owner, 2026-11-02:
  "The main thing I care about is PERFORMANCE/SPEED, but memory is
  related"): page faults, cache misses, work not done. Give the speed
  effect beside every MiB. His taste in trades: a few tenths of a
  percent of instructions for 4-8% less memory, gladly; a loss of whole
  percents of speed, no.
- **Measure the share first.** Before recommending a port or an
  optimization, read the target's share of time or memory from a
  profile and bound the gain by it.
- **Wording:** "5% faster", "1.3% slower", "12% fewer instructions";
  never "+5%" or "-3%" to the owner. Ratios against a competitor as
  "1.11 times sonic-rs (11% faster)".

## Branches and worktrees

- **Never work in the main checkout,** `~/Data/Code/rig`. Every change
  is a worktree: `wt new NAME [BASE]` makes
  `~/Data/Code/worktrees/rig/NAME`; `wt done NAME` removes it and its
  local branch.
- **`main` is the only long-lived branch.** A merged branch is deleted locally and
  on GitHub, and its worktree removed, as soon as it lands. Old work
  is kept as an `archive/NAME` tag ([archive-tags.md](../../history/records/archive-tags.md)),
  never as a branch.
- **Merge, never rebase,** a branch others read; `gh pr merge --merge`.
- **Never delete a branch that an open PR uses as its base:** GitHub
  closes that PR. Check `gh pr list --state open --json baseRefName`
  first, and delete in its own command rather than with
  `gh pr merge --delete-branch`. Never delete an `archive/*` tag
  without the owner's word.
- **An unmerged branch is rarely work waiting to land.** It counts as
  merged when its tip is an ancestor of `origin/main`, a merged PR's
  `headRefOid` equals its tip (squash merges), or `git cherry
  origin/main B` shows no `+`. Otherwise read the PR's closing comment
  (the owner's reason is there) and grep the records before proposing
  anything: most are measurement variants (`-b`, `-arm6`, "not for
  merge"), panel copies, or work closed after measuring. One worth
  keeping becomes an `archive/NAME` tag.
- **A published path is frozen:** once a worktree's path (local or on
  burst) is given to another session, never move it, check out another
  commit in it, or rebuild it; give each scratch commit its own
  (`rig-<sha>`).
- Remove `.zig-cache` from a worktree you keep but are done building.

## Commits and PRs

- **Commits are made on change branches and land by PR;** nothing is
  ever committed in the main checkout. Messages: `area: what it now
  does`, with a body of plain sentences.
- **No AI attribution:** no `Co-Authored-By` lines, no "Generated
  with".
- A PR opens early as a draft whose body is a checklist of its steps
  and gates; `gh pr ready` when done.

## Working with agents

- The strongest model for design, new features, soundness, ownership,
  measurement, and review; a lighter one for mechanical work (small
  fixes, docs, gate runs).
- At most three agents at a time; reports of 300 words or fewer, with
  details in a file; expert panels of 3 or 4 unless the question is
  deep.
- Every brief says:
  - its ownership row: the branch and worktree, the files it may
    change, and its scratch folder on each machine; it asks before
    touching anything else;
  - which machines it may use, and that every build, suite, or loop
    over many files goes through `ripsaw run -l rig:NAME -t LIMIT`
    ([machines.md](machines.md)), never `nohup` or `&`, and never
    touching another project's jobs;
  - wait on its own job's PID or notification, never `pgrep -f`, and
    bound every wait;
  - `RIG_OUT_DIR` in a scratch folder for probes; kill only PIDs it
    started;
  - absolute paths for every file it writes (or `cd DIR || exit 1` on
    its own line), and scratch files named after its branch;
  - for Zig code, read [ZIG-0.17.md](../../../ZIG-0.17.md) and check
    the installed Zig 0.17.0 std source before writing Zig from memory;
  - no AI attribution.
- Peer sessions (Trig, Nexus, and others) settle things with each other
  directly; only what needs a decision or a merge goes to the owner.
- Read another repository at `origin/main` (`git fetch`, then `git
  show origin/main:PATH`), never from a shared checkout that may be
  behind.

## Neighbors

- **Trig,** the TypeScript checker written in Rig, is Rig's main
  workload and its competitor is tsrs (and Bun's check). Trig owns its
  own speed plans; Rig takes its asks. Trig is a port of tsc, judged by
  tsc's output byte for byte at every checker count; departures from
  Go's structure are welcome in Trig where they make it faster, leaner,
  or clearer (owner, 2026-11-10, trig#353), so Rig weighs a design Trig
  asks for on its merits, not on its fidelity to Go.
- **Nexus** generates Rig's parser. `rig.grammar`, `src/rig.zig`, and
  `src/diag.zig` are mirrored in Nexus's `grammars/rig`; Nexus's
  refresh copies Rig's main whole, with no note per change. The lexer
  wrapper in `src/rig.zig` is Nexus's lang module at work: Rig runs the
  whole generated engine and adds what only Rig knows. Describe it as
  that strength, never as something the parser generator cannot do.
- **Each layer stays general** (owner, 2026-10-10): a Nexus feature
  Rig asks for must serve every grammar, and a Rig feature Trig asks
  for must be a general language feature, never a TypeScript-checker
  one. Trig stays clean, safe Rig: no `raw`, no inline Zig, no
  hand-unrolled tricks. Every speed gap it finds becomes a general safe
  capability of Rig or its compiler.

## Vocabulary

A sigil on a place makes a view:

- **place:** a variable, a field, or an element;
- **read view, write view:** what `?x` and `!x` make;
- **read-only:** what any view leaves its place until its last use;
- **unusable:** what a write view of an ordinary value leaves its place;
- **cell:** a `Cell`, or a value that holds one.

"Loan" is only the compiler's record. Never "borrow", "lend", or
"reference". The rules are the ownership model, the pass is the
ownership checker. `obj`, not "struct" (struct is only Zig's, C's, or
Rust's), and not "record"; `@` is self, never "the receiver".

Text has four units: a **byte**, a **rune** (a Unicode scalar value), a
**unit** (UTF-16), and a **char**, a grapheme, what a reader sees as one
character. "char" never means anything else.

Rig has **tasks**, never threads (owner, 2026-10-20: "we are never
adding threads"): say tasks or cores. "Threads" is kept only for other
tools' flags.

## Scope

The North Star ([AGENTS.md](../../../AGENTS.md)) and CORE are fixed
points. In scope without asking: building CORE's *(planned)* rules
(each turns its `rig pending` example into an ordinary one in the same
change), the [weak spots](../weak-spots.md), bug fixes, docs, tests,
and speed, and work listed in [ROADMAP.md](../../ROADMAP.md). Everything
in "What only the owner decides" goes to him first.

## Owner's principles

How the owner judges work, in his words where they help. Use them to
answer routine questions as he would; the language's own maxims are in
[the mantras](../../design/mantras.md).

**The language**

- **Clean, consistent, least surprise** (2026-10-05): "It's super
  important that our syntax is clean and consistent and POLS. This is a
  KEY aspect of Rig." Judge a design first by whether one simple rule,
  stated in one sentence, covers every analogous form.
- **Zero new syntax is the highest praise** (2026-10-21): before
  proposing a keyword or sigil, look for the rule Rig already has that
  implies the feature (brackets already meant compile time, so
  compile-time functions needed no keyword).
- **"Make ordinary code effortless and consequential decisions
  explicit"** (2026-12-14): only temporary reading may be silent;
  moving, cloning, writing, and keeping a view are written.
- **"The complexity of an expression should never change the ownership
  rules governing it"** (2026-12-16). Nesting, calls, `match`, and
  control flow obey the same rules; a program accepted or rejected only
  because of its depth or an intermediate call is a bug.
- **Rules follow a value's type, never its syntactic origin,** and a
  feature fits one SPEC paragraph with no list of exceptions.
- **Ideal for AIs to write** (2026-10-27): "more consistent than Rust
  and easier to program from an AI." Ask whether a model would guess a
  form right the first time; prefer one way to do a thing, and errors
  that name the fix.
- **Succinctness is power** (2026-11-15): prefer the change that
  removes mechanism. Beating Tokio and Rayon while being cleaner is the
  goal, and it counts only if the numbers are honest.
- **One concurrency model:** `f()&` and `>t` on real stacks. Never
  offer state-machine tasks or `async` to save memory (2026-11-09);
  compare task memory with Go's, not Tokio's.

**Correctness**

- **"The absence of evidence that an operation is unsafe is never
  evidence that it is safe"** (2026-12-23).
- **"A compiler must distinguish what it knows, what it knows to be
  false, and what it has yet to establish"** (2026-12-23).
- **"An identifier should carry everything necessary to establish its
  identity"** (2026-12-23).
- **"The correctness of a program must never depend on the numbering or
  declaration order of unrelated types"** (2026-12-23).
- **"Identity follows the declaration, regardless of how many paths lead
  to it"** (2026-12-23).
- **"Preserve the distinction between passing existing tests and
  demonstrating that these specific defects have been corrected"**
  (2026-12-23).
- **"Never guess when correctness depends on knowing"** (2026-12-23).
- **"The compiler may become smarter without requiring the programmer to
  learn new rules"** (2026-12-23).
- **"A shared name does not establish a shared identity"** (2026-12-23).
- **"Combining abstractions should preserve their individual contracts"**
  (2026-12-23).

**Speed**

- **"Relentless about performance without becoming prisoners of
  arbitrary performance thresholds"** (2026-12-16): correctness,
  simplicity, predictable ownership, and the speed of the programs
  users run come first. A missed bar still goes to him, framed by its
  real cost: wall time, the speed of generated code, and what a costlier
  fix would buy. A compile-time instruction cost with no wall change
  weighs less than a runtime one.
- **Build clear wins** (2026-10-27): "if there is a clear win, we need
  to IMPLEMENT IT, not just comment on it." Record it in the
  [backlog](../backlog.md) with its evidence and build it.
- **The Zig ceiling first** (2026-10-27): for speed work, hand-tune the
  fastest Zig (keeping Rig's checks in their cheapest form; the
  unchecked number given apart as the cost of safety), then make Rig
  emit it; each difference becomes a named compiler, std, or runtime
  requirement with its share. Each trick is safe by construction, safe
  once Rig gains a proof, or raw only, which goes to him.
- **No unproven assumptions:** checks are removed by proof, never by
  hints the compiler cannot prove. Overflow and conversion checks stay
  in release builds (2026-11-24); the proof pass may remove those it
  proves cannot fire.
- **Compare honestly** (2026-11-01): replicate or beat what the
  competitor does, layer by layer. A shortcut that hides cost (a
  pre-parsed snapshot of TypeScript's lib files, an exit that leaves
  teardown to a child process) is "cheating" until the like-for-like
  race is won. Say which board a number comes from.
- **Byte-identical is the aim, not a duty** (2026-11-24): never keep old
  wrong or worse output for identity. Classify each emitted difference
  as a fix (with its failing case), better output (measured), or
  neutral (with its reason).
- **One model across platforms:** fix the parts rather than fork the
  design per target; a per-target switch is the last resort
  (2026-11-17, on the HTTP scheduler).

**The standard library**

- Its pillars are the fastest JSON, an HTTP stack that beats hyper,
  a terminal of ghostty's quality, and dates and times that beat Jiff:
  "fast, clean, concise, correct, clear, and amazing" (2026-11-16).
- std.json never gets slower, on either machine; its goal is to match
  or beat yyjson, simdjson, and every other fast JSON library, with a
  standing table kept in the records.
- std.crypto is Rig, with one small Zig file for what Rig cannot say
  (data-independent timing on Apple silicon, a wipe the optimizer
  keeps, a value barrier). It takes public techniques from the RFCs and
  papers, never code from ring or OpenSSL, and no hand-written assembly.

**The whole**

- **Something to show proudly** (2026-11-13): near each milestone, a
  detailed review of code, algorithms, correctness, conciseness, and
  clarity, so the work holds up to outside eyes.
- **Checks stay short and nothing runs on a timer:** no cron or nightly
  jobs (2026-11-02); the full suites run before major and minor
  releases.
