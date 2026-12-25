# Cutting a release

Only the owner approves a release. A release is a merge of a tested
commit to `main`, an annotated tag on it, a GitHub release with its
notes, and Trig moved onto it. Every change ships in the current line
(`v0.7.x` today); an earlier line gets no more releases.

## 1. The release commit

On a branch (`wt new release-X.Y.Z`), one commit, `release: vX.Y.Z`,
that changes:

- **`build.zig`:** the version.
- **`README.md`:** the version it names.
- **`CHANGELOG.md`:** "## Unreleased (X.Y.Z)" becomes "## vX.Y.Z
  (DATE)", as the earlier headings are. Every form the last release accepted that this one rejects
  is listed, with its migration script.
- **`docs/releases/vX.Y.Z.md`:** the notes, one page: what the release
  brings, what it rejects that the last accepted, how to upgrade, and
  what follows. Its links are relative; step 4 makes them absolute.
- **`HANDOFF.md`:** the state, with the new tag.
- **`tools/release/proj/changed` and `gone`:** the lines written against the release
  before the last one go, and the head stays. `rule-off` is red for each line that no
  longer applies.
- **`tools/release/proj/emitted`:** the same: `proj` is red for an entry written
  against another release.

Its body says where the notes are and whether any safe program needs a
change.

## 2. The gates, on that commit

First, before any gate starts, the whole `cli` area on the Mac, on the
release commit: `TRIG=~/Data/Code/trig swarm test/rig.rip cli -q`, with
`RIG_UNIT_LAUNCHER` unset. It takes minutes, and a test that fails there
alone would cost a new commit and every gate again.

The gates of a release ([gates.md](gates.md)), every one on the
release commit itself:

- `all` on burst (`ssh burst bash -s FULL_SHA all < tools/burst-core`)
  and on the Mac (`swarm test/rig.rip all -q`, no `-w`, with
  `RIG_UNIT_LAUNCHER` unset);
- Trig's unit gate and release-check;
- Trig's full gate, and **Trig's sign-off** before the tag;
- loco's light gate and the bench guards;
- the proven checks' runs, `proofs`, which `all` leaves out;
- the projection gates, with the last release as the base.

One command runs them all, on burst, pup, and dude:

```sh
tools/release-gates start FULL_SHA BRANCH --base vX.Y.Z --pin PR   # the last release; Trig's pin PR
# ... --private --pin COMMIT: a commit that is not on GitHub yet, as when it holds an advisory; each host gets its own
#     copy. COMMIT is Trig's pin of it, in the Mac's clone of Trig (TRIG_CLONE), not on GitHub either
tools/release-gates wait FULL_SHA        # a line a gate, then the verdict; `status` prints it at once
tools/release-gates clean FULL_SHA       # after reading them: the hosts' worktrees go, the logs stay
```

The gates, and what makes each one GREEN, are `tools/release/gates`; its
three checks are the exit status, the gate's own green line, and a floor
under how much it ran. The release has passed only when the verdict is
`RELEASE GATES PASS` (exit 0): exactly one GREEN row for every gate of the
list, from its own host. One red row can be accepted, by the owner alone and in
their own words: `proj`, for named programs ([Other Zig](#other-zig)). The line before
the verdict names the inputs: the branch, the base, the pin PR and its head, and Trig's commit. The line after it
says what an independent reviewer who did not write the change still does before the
tag: Trig's sign-off, reading the judge diffs, and reading the two lists of `wrong`
([Who reviews](#who-reviews)). A gate that did not run, or died with its host, keeps
the verdict at `NOT A RELEASE PASS`, with its name. The logs are in `~/gate-logs/release/SHA10/` on each
host.

- **It starts on idle hosts only:** a live or waiting Rig or Trig suite
  or gate driver on any of the three stops it, and is printed. Other
  projects' jobs do not. While it runs, `tools/burst-core` refuses to
  start on burst.
- **A private release sends nothing to GitHub.** The gates' git reads Rig,
  and Trig when the pin is a commit, from copies on each host
  (`rig.git`, `trig.git` in the folder of the logs), where the pin is PR 0.
  GitHub is only read: the last release, Trig's commit and its tools.
  Commit the pin in a clone of Trig, on its main, with `tools/rig-pin`
  alone changed; after the tag, push that same commit as the pin PR.
- **Everything is built cold:** burst's `all` runs with `RIG_GATE_CACHE=`
  (empty), so no release rests on a build a merge gate kept. This
  commit's Rig is built once a kind: `proj` builds with the Zig cache of
  `trig-unit`'s checkout (the plain Rig), `rule-off`, `proofs`, and `all` with one
  made new for the release (the self-check Rig and `rig-oracle`), and
  each compares the files' sha256 with the other gates'. By hand,
  give it too: `ssh burst RIG_GATE_CACHE= bash -s FULL_SHA all < tools/burst-core`.
- **A dropped link to the Mac stops nothing.** Each host runs its own
  gates; the Mac only asks.
- **After a preemption or a fix to the setup,** run the same `start`
  again: it runs the gates that have no result. A RED gate runs again only
  with `--redo NAME`, once its first failure is understood.
- **Results belong to their inputs.** A later `start` with another branch,
  base, pin PR, pin head, or Trig commit is refused, and prints both. When
  only Trig's main has moved, `--trig SHA` goes on with the commit recorded.
  `--afresh` sets the old results aside and runs every gate.
- **The CPUs and the memory of burst decide how much runs at once,** but
  `all` runs at most 32 views shards, so that `rule-off`, the longest
  chain, gets its CPUs: this should save about 15 minutes, an estimate
  from the rehearsal for 0.7.10, which ran 96.
  `RIG_VIEWS_MAX` (the views shards) and `RIG_PROJ_MAX` (a projection
  run's tasks) given to `start` hold it lower, as when `/tmp`, which is
  memory there, fills: a live views shard takes about 0.3 GB of it.
- **Projection gates:** the verdict checks their mechanical bars; the
  judge diffs in `~/cpuq/worktrees/rg-proj-SHA10/out/` are read by an
  independent reviewer who did not write the change ([Who reviews](#who-reviews)).
  Any difference from the last release in the verdict or the emitted Zig
  of a program under `examples/` or `bench/` turns `proj` red, an intended
  one too: that very difference then needs the owner's approval
  ([Other Zig](#other-zig)).
- **`wrong`** (`tools/wrong-programs.py`) breaks each program of the
  commit three ways at random, and each with an associated type in every
  place in turn, and holds `rig check` against the last release's (the
  tag `--base` names), with `rule-off`'s two self-check builds. A crash,
  an internal error, a refusal without an error, or a check that does not
  end is red where the last release does better on the same program;
  `tools/wrong-programs.py show OUT ID` prints a program again, with OUT
  `~/cpuq/worktrees/rg-ruleoff-SHA10/wrong`. A wrong program that the last
  release refused and this one accepts is never red, nor one that it
  accepted and this one refuses. The log lists both, by the error, with
  one whole program for each and every id, and an independent reviewer who did
  not write the change ([Who reviews](#who-reviews)) reads them line by line: a hole
  in a rule shows there first, and so does a right program refused.
- **`rule-off`** (`tools/release/proj/ruleoff.sh`) holds the last
  release's rig against this one, both self-check builds
  (`-Dself-check=true`) with the projection off: the corpus verdicts, and
  the findings of all 256 views-full shards. It sets
  `RIG_SELF_CHECK_PROJECTION=0`, the name since 0.7.7, and
  `RIG_PROJECTION=0`, which 0.7.4 to 0.7.6 read, and stops unless
  `tools/no-projection-switch` refuses both rigs: else the rule is still
  on. `projection_emit` does not cover this row: it reads neither the
  corpus nor views-full. It also holds this rig with the projection on
  against itself with it off, over `examples/` and `bench/`. Any
  difference turns it red, and each program is printed with both verdicts.
  A views-full program that the last release's own `test/views` does not
  generate under any name (one of a new form, which that rig cannot
  parse) is new: the gate names it, and holds this rig with the
  projection off against itself with it on. The two trees decide which
  programs are new, never a rig's answer, so an old program that stops
  parsing stays red. An old program that this tree no longer generates,
  or generates with another text, is red unless
  `tools/release/proj/gone` lists it with a reason; a line there that no
  longer applies is red too. So is a corpus row whose class of error
  changed (`OWN`, what it views goes too soon, or `MARK`, any other
  error), unless `tools/release/proj/changed` lists it with both classes,
  a reason, and this release's whole answer (each error's line and
  message). A row that the last release refused with `MARK` and this one
  accepts is red too, unless a line `ID MARK OK REASON => accepted` there
  lists it, after a reviewer has run the program with the sanitizer and
  compared its output with what it should print (approved by the owner,
  2026-12-23). A views-full program whose findings changed is red too,
  unless a `views` line there lists it with both sides' classes, a
  reason, and this release's findings; one that either release accepts
  can't be listed, nor can a safety finding, a family, or a program that
  is new. No line can list a program that the last release accepts and
  this one refuses, nor a row now accepted that had an `OWN` error, alone
  or beside others.

### Who reviews

Trig's sign-off, the judge diffs, and the lists of `wrong` go to an independent reviewer
who did not write the change (approved by the owner, 2026-12-25; this page said "a
person" in 0.7.11).

- **The reviewer can be an AI,** and the release notes say so where reviewers are.
- **Author and reviewer are named rightly.** The review notes of a release name both for each
  change. They are two, and nobody's own change counts as reviewed by themselves.
- **What the reviewer expects comes first.** Wherever practical, reviewers write down what
  the change should do before they look at it, and then compare.

No reviewer stands in for the owner. Other Zig of a named program ([Other Zig](#other-zig))
and publishing need the owner's own yes, each by itself.

### Other Zig

A release may write other Zig than the last one for a program of
`examples/` or `bench/`, and rightly so. Then `tools/release/proj/emitted`
names the program, with the reason and the exact lines that differ
(approved by the owner, 2026-12-24). Six things keep that from hiding a fault:

- **Exact differences.** The last release's Zig with the lines applied must
  be this release's Zig, byte for byte. A program that is not named, one more changed
  line, and an entry that no longer fits are red. So is a list with a character that a
  terminal doesn't show as it is. A changed verdict or exit status can't be named.
- **An independent review.** `wrote WHO` and `read WHO` stand at the head of the list,
  and are two. The gate sees only that; the owner's approval covers both lines.
- **The owner's approval, in their own words.** The owner reads the list, as this
  prints it, and approves it in chat, in words that name the programs:

  ```sh
  tools/release/proj/emitted.py show tools/release/proj/emitted   # its last two lines, on signing, are out of use
  ```

  Only the owner's own words count: no session relays them, and a yes to the
  release as a whole does not cover it. They hold for those programs and that
  very list, whose SHA-256 is noted with them; a list changed afterwards needs
  new words. The gate can't know them. There each named program counts as a
  difference, the gate says `NOT APPROVED`, and the row stays red.
- **The red row hides nothing else.** The owner's words accept it only where the named
  programs are all that is red in it: its last line is `proj full RED: examples`; the
  line of the examples says `check verdict changes 0`, and as many `emit diffs
  base/head` as `named`; and the corpus has its floor of 100,000 rows. On the release
  commit the list's SHA-256 is compared once more with the one noted.
- **It expires by itself.** The list names the commit of the release it was
  written against. Held against any other, it is red.
- **It is told.** The gate prints each named program with its whole
  difference, its row in `tools/release-gates status` names them all, and so does the
  release page.

**No key.** `emitted.py` can also check a signature of the owner's, against a key in
`tools/release/owner.signers`. The owner decided against a key, with no end set
(2026-12-24): there is no such file, no list is signed, and nobody makes or asks for a key.
Where the tools still speak of a signature, that part is out of use. But the gate takes a
first key with a note alone, and it would count from the next release on. So where a commit
brings that file, or the row has a note `the owner's key`, there is no tag.

What the gate can't see is a change of the gate itself: whoever reviews a release reads
the diff of `tools/release/` since the last one.

## 3. Merge and tag

```sh
gh pr merge N --merge --match-head-commit RELEASE_SHA
git fetch -q; M=$(git rev-parse origin/main)
test "$(git rev-parse $M^{tree})" = "$(git rev-parse RELEASE_SHA^{tree})"   # main's tree is the tested tree
test -z "$(git ls-remote --tags origin vX.Y.Z)"                             # the tag is new
git show $M:build.zig | grep -qF 'const version = "X.Y.Z";'                  # the binary says X.Y.Z
git show $M:README.md | grep -qF '`vX.Y.Z` ([its summary]'                  # README names it
git tag -a vX.Y.Z "$M" -m "Rig X.Y.Z"
git push origin refs/tags/vX.Y.Z
```

Always `--merge` (a merge commit), never a squash or a rebase, so the
tested commits are the ones on main.

v0.7.4 was first tagged with `build.zig` still at 0.7.3, and its tag
was moved to the fix (#1518) the same night, with the owner's approval;
the two version checks above stop that. A tag is never moved
otherwise. A clone that fetched the old tag keeps it until
`git fetch --tags --force`.

## 4. The GitHub release

The notes, less their `# Rig X.Y.Z` title, with every relative `.md`
link rewritten to `https://github.com/shreeve/rig/blob/vX.Y.Z/PATH`
(checking each file exists), become the release body:

```sh
V=X.Y.Z; NOTES=$(mktemp)
python3 -I - "$V" > "$NOTES" <<'PY'
import os, re, sys
v = sys.argv[1]
t = open(f'docs/releases/v{v}.md').read()
t = re.sub(r'\A# Rig ' + re.escape(v) + r'\n\n', '', t)
def link(m):
    u = m[1]
    if re.match(r'(https?:|#)', u): return m[0]
    p, _, a = u.partition('#')
    if not p.endswith('.md'): return m[0]
    q = os.path.normpath(os.path.join('docs/releases', p)); assert os.path.exists(q), q
    return f'](https://github.com/shreeve/rig/blob/v{v}/{q}' + ('#' + a if a else '') + ')'
print(re.sub(r'\]\(([^)\s]+)\)', link, t), end='')
PY
gh release create "v$V" --verify-tag --title "Rig $V" --notes-file "$NOTES"
gh release view "v$V" --json body -q .body |
  grep -o "https://github.com/shreeve/rig/blob/v$V/[^)#]*" | sort -u |
  while read -r u; do git cat-file -e "v$V:${u#*blob/v$V/}" || echo "MISSING $u"; done
```

Run it from the release worktree at the tag. The last line prints
nothing when every link's file exists at the tag. The script that
published 0.7.3,
[records/2026-12/projection/release-tag.sh](../../history/records/2026-12/projection/release-tag.sh),
is history: it has 0.7.3's commits built in and lacks step 3's version
checks; use the steps on this page instead.

## 5. Trig onto the release

- **Warn first, for a breaking release.** Before merging anything that
  rejects a form the last release accepted, send Trig one line naming
  what breaks and the migration script, and wait for its answer.
- **The pin.** After the tag, a Trig PR changes only `tools/rig-pin`
  to the release commit, the one that the gates ran on (the tag names
  the merge, whose second parent it is, with the same tree), with Trig's full
  gate ([gates.md](gates.md)) and a confirming timing of the old pin
  against the new one (two builds a side). Trig merges it on pass.
  **No script merges the pin before the timing has passed:** opening the
  PR is a step of its own, and it ends there. The bar stands in writing
  before the run, and the numbers go on the PR before the merge.
  Trig's builds print the Rig commit they use.
- pup's default Rig moves to the release (`/zfs/trig-pup/rig-<sha>`).

## 6. Cleanup

- Delete the release branch on GitHub and its worktree (`wt done
  release-X.Y.Z`), and every branch that merged.
- `main` is the only branch; `git ls-remote --heads origin` shows only
  it, and `git worktree list` only the main checkout.
- Tell the owner: one text, `send-imessage "Rig: vX.Y.Z released
  (...). No action needed."` ([rules.md](rules.md)).
