# Migrating to Rig 0.7

Rig 0.7 changes some of the language's spellings and std's names on the
way to 1.0. This page takes a 0.6 program to 0.7. It grows with each
change that rejects 0.6 programs; [CHANGELOG](../CHANGELOG.md) gives
each change in full. To come from 0.5, migrate to 0.6 first
([MIGRATING-0.6](MIGRATING-0.6.md)).

Commit first. Run the script from the checkout of Rig whose `bin/rig`
you will use.

## The script, `tools/migrate-0.7.py`

```sh
python3 tools/migrate-0.7.py src/            # the diff of what would change
python3 tools/migrate-0.7.py --apply src/    # rewrite in place
```

It reads `.rig`, `.rig.tmpl`, and `.rig.test` files, and the `rig`
blocks of Markdown. It skips `docs/history` and `docs/releases` unless
a path names them. A line that ends with `# migrate: keep` is left as
it is. A second run changes nothing. `--rig PATH` names the `rig` to
run (else `$RIG`, else the checkout's `bin/rig`), and `-j N` runs N
checks at once.

It works in two parts.

**The fix loop.** The compiler knows each old spelling it has a new one
for: one table, `src/fixits.zig`, and `rig check --fixes=json` prints
each error's fix. The script checks every program under the paths (a
directory module with its `_test.rig` files, a file of a program's
directory, each case of a `.rig.test` file, each `rig` block of
Markdown), applies every fix the table marks **exact**, which keeps the
meaning, and checks again until
none is left. A `fail` or `fix` case, and a `rig reject`, `rig pending`,
or `rig fragment` block, holds old spellings on purpose and is left.

**The once-steps.** A change whose old text still checks under 0.7,
with another meaning, cannot be found by the compiler: the script
rewrites it by Rig's tokens, never in a string, a comment, or a
template's text, before any check. Such a step must run once on a file
and never again, so the script keeps a ledger, `migrate-0.7.ledger`, at
the top of the file's git repository: one line per step and file,
`STEP SHA256 PATH`, the hash of the file as the run left it. Outside
git, give its place with `--ledger PATH`; the script never guesses one,
and in a git repository takes only the top level's.
**Commit the ledger** with the migration, so that a run on any checkout
never rewrites a file twice. It is deleted at 1.0.

**Run the first migration on the whole repository**, with few branches
open. A first run on one folder makes every other file `UNSEEN`, and
each then needs `--swap FILE` on its own.

A step's first run in a repository (its ledger holds no file for it)
runs on every file. After that, a step skips a file the ledger holds at its hash, or at another
path when it has moved unchanged, and it does not run on a file that may
hold 0.7 code: one the ledger has not seen (`UNSEEN`), or one it holds
whose bytes changed, as when a 0.6 branch is merged later (`CHANGED`).
For each it prints what it would change and leaves the file, whatever
path is given. You decide file by file: `--swap FILE` runs the step on
a file still in 0.6 order and enters it, and `--mark` enters files as
they are, printing each change it did not make (`MARKED`). A `CHANGED`
file's migrated lines would swap back too: fix its merged lines by hand,
then `--mark` it. Two runs on
one repository take turns on its ledger.

| Step | 0.6 | 0.7 |
|---|---|---|
| `loops` | `for x, i in xs` | `for i, x in xs`: the index first |

The `loops` step runs only when named, `--once-steps=loops`, until 0.7
reads `for i, x`. `--once-steps=off` runs none, and `all` every one.

It prints a line for each place:

- `PATH:LINE: OLD -> NEW (RULE)`: an edit it made, by a fix or a step.
- `CHECK PATH:LINE: ...`: what a step left: an old form in a string, a
  comment, prose, a `fail` case, or a `rig reject`, `pending`, or
  `fragment` block. Look at each.
- `MANUAL PATH:LINE: ...`: a **suggestion**, which keeps the meaning
  only one way the script cannot choose. The message says how; write
  the new form by hand.
- `KEPT PATH:LINE: ...`: an exact fix on a `# migrate: keep` line.
- `ERROR PATH:LINE: ...`: an error with no fix.
- `UNSEEN` and `CHANGED PATH:LINE: ...`: a step not run on a file
  (above).
- `OUTSIDE PATH: ...`: a link to a file outside the paths given, left.

It exits 0 when every program checks and nothing is left, 1 when any
line but an edit or a `CHECK` is, 2 on a usage error, and 3 when it
fails or is stopped; the ledger then already holds every file a step
changed.

## `x =! e` is `x = e`

0.6's fixed binding is gone; a binding has one spelling, `x = e`, and a
module-level binding is a constant as before. The fix loop rewrites
each `=!` (fix-it `token.=!`, exact): `x =! e`, `x: T =! e`,
`new x =! e`, and `q, r =! f()`.

| 0.6 | 0.7 |
|---|---|
| `limit =! 3` | `limit = 3` |
| `new n: U8 =! U8(n)` | `new n: U8 = U8(n)` |
| `LIMIT =! 4` at module level (rejected in 0.6 too) | `LIMIT = 4` |

The fix keeps what a fixed local did. A local that is never reassigned
and never written through a view, whose value is known at compile
time, is a compile-time constant, as a `=!` one was: `k = 3` then
`show[k]()` or `a: [k]Int` checks, and after `os = target.os`, Zig
compiles only the branch of `if os == .linux` the target takes. One
that changes anywhere in its function is not ("`k` changes at line
12"). "cannot reassign fixed binding" no longer guards a local: it may
be reassigned and given a write view, as any local.

`x =!y`, with no space, is rejected as before, now with "Rig has no
`=!`; write `x = !y` to make a write view of `y`". Any other `=!`
(`if x =! y`, `x=! 3`), likely a mistyped `!=`, has no exact fix: "Rig
has no `=!`; a binding is `x = e`, and not equal is `!=`".
