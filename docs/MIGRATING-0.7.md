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
directory module, a file of a program's directory, each case of a
`.rig.test` file, each `rig` block of Markdown), applies every fix the
table marks **exact**, which keeps the meaning, and checks again until
none is left. A `fail` or `fix` case, and a `rig reject`, `rig pending`,
or `rig fragment` block, holds old spellings on purpose and is left.

**The once-steps.** A change whose old text still checks under 0.7,
with another meaning, cannot be found by the compiler: the script
rewrites it by Rig's tokens, never in a string, a comment, or a
template's text, before any check. Such a step must run once on a file
and never again, so the script keeps a ledger, `migrate-0.7.ledger`, at
the top of the file's git repository (at the path given, outside git):
one line per step and file, `STEP SHA256 PATH`, the hash of the file as
the run left it. A step skips a file the ledger holds, by its path, or
by its hash when it has moved unchanged. **Commit the ledger** with the
migration, so that a run on any checkout never rewrites a file twice. It
is deleted at 1.0.

| Step | 0.6 | 0.7 |
|---|---|---|
| `loops` | `for x, i in xs` | `for i, x in xs`: the index first |

The `loops` step runs only when named, `--once-steps=loops`, until 0.7
reads `for i, x`. `--once-steps=off` runs none, and `all` every one.

It prints a line for each place:

- `PATH:LINE: OLD -> NEW (RULE)`: an edit it made, by a fix or a step.
- `MANUAL PATH:LINE: ...`: a **suggestion**, which keeps the meaning
  only one way the script cannot choose. The message says how; write
  the new form by hand.
- `KEPT PATH:LINE: ...`: an exact fix on a `# migrate: keep` line.
- `ERROR PATH:LINE: ...`: an error with no fix.

It exits 0 when every program checks, and 1 when any of these is left.
