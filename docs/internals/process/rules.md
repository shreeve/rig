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
  one starter, [machines.md](machines.md)), and merges (below).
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
  a new built-in type.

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
- **A slowdown kept for a larger win** needs the owner's acceptance and
  a row in [the slow-rows ledger](../slow-rows.md), to be fixed later.
- **Wording:** "5% faster", "1.3% slower", "12% fewer instructions";
  never "+5%" or "-3%" to the owner.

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
- Every brief says which machines the agent may use, that CPU-heavy
  jobs go through the machine's scheduler ([machines.md](machines.md)),
  and to bound every wait on its own job.
- Peer sessions (Trig, Nexus, and others) settle things with each other
  directly; only what needs a decision or a merge goes to the owner.

## Neighbors

- **Trig,** the TypeScript checker written in Rig, is Rig's main
  workload and its competitor is tsrs (and Bun's check). Trig owns its
  own speed plans; Rig takes its asks.
- **Nexus** generates Rig's parser. `rig.grammar`, `src/rig.zig`, and
  `src/diag.zig` are mirrored in Nexus's `grammars/rig`; Nexus's
  refresh copies Rig's main whole, with no note per change.

## Vocabulary

A sigil on a place makes a view:

- **place:** a variable, a field, or an element;
- **read view, write view:** what `?x` and `!x` make;
- **read-only:** what any view leaves its place until its last use;
- **unusable:** what a write view of an ordinary value leaves its place;
- **cell:** a `Cell`, or a value that holds one.

"Loan" is only the compiler's record. Never "borrow", "lend", or
"reference". `obj`, not "struct"; `@` is self; a char is a grapheme.

## Scope

The North Star ([AGENTS.md](../../../AGENTS.md)) and CORE are fixed
points. In scope without asking: building CORE's *(planned)* rules
(each turns its `rig pending` example into an ordinary one in the same
change), the [weak spots](../weak-spots.md), bug fixes, docs, tests,
and speed, and work listed in [ROADMAP.md](../../ROADMAP.md). Everything
in "What only the owner decides" goes to him first.
