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

## The changes

Each change that rejects 0.6 programs, what it rejects, and what the
script does about it.

| Change | 0.6 accepted | 0.7, by the script |
|---|---|---|
| An unused `use` | `use std.text`, where nothing in the file names `text` | the line is deleted (`use.unused`, exact) |
| `=!` | `x =! e`, 0.6's fixed binding | `x = e` (`token.=!`, exact), below |
| Hidden characters | a bidirectional control (U+202E and its kin) or a character that shows nothing (U+200B, U+00AD, U+2060, …), raw, anywhere | in double-quoted text or a template, its escape, `\u{200b}` (`hidden.text`, exact); in single-quoted text, a comment, or code, `MANUAL` |
| `math.pow` takes Floats | `math.pow(n, k)` of Ints, `n` to the power `k` truncated; `math.pow(x, y)` of `F32`s, an `F32` | `MANUAL`: `n.pow(k)`, or `math.pow(Float(n), Float(k))` (`math.pow.int`); `math.pow(Float(x), y)` (`math.pow.float`); `math.powf(x, y)` is `math.pow(x, y)` (exact); below |
| Bounds on every generic | `fun sum[T](xs: []T) -> T` adding `T`s, a private generic with no bound | `fun sum[T: Num](...)`, the bounds its body needs (`bounds.write`, exact); a method called on a `T`, `MANUAL` (`bounds.method`), below |

An unused `use` is reported only once its module has no other error,
and a fix that takes away a module's last name (`text.contains(s, x)`
made `s.contains(x)`) leaves its `use` unused: the fix loop deletes it
in a later round. A zero-width joiner or non-joiner between two visible
code points, one variation selector after one, and the tag characters
of an emoji tag sequence stay, as in emoji and Persian text. A hidden
character inside an invalid escape (`"\<U+200B>"`) is `MANUAL`, as its
escape would write a backslash. A raw line or paragraph separator
(U+2028, U+2029) in a comment, which some sources hold from text pasted
in, is `MANUAL` too: delete it, or write the comment again.

### `math.pow` takes Floats; an integer's power is `n.pow(k)`

`math.pow(base: Float, power: Float) -> Float` is a Float's power, with
C's answers, and an integer literal is a Float there:
`math.pow(2, -1)` is 0.5 (0.6 gave 0), and `math.pow(2, 10)` is
`1024.0`. An integer's exact power is its own method, with no `use`:
`n.pow(k)`, of `n`'s type, which panics on overflow and on a negative
`k`.

| 0.6 | 0.7 |
|---|---|
| `math.pow(n, k)` of Ints | `n.pow(k)`, or `math.pow(Float(n), Float(k))`: the error names both (a suggestion, `math.pow.int`) |
| `math.pow(2, 10)`, an `Int` 1024 | `2.pow(10)`; `math.pow(2, 10)` still checks, and is the Float `1024.0` |
| `n.pow(-1)`, or any constant negative power | rejected: `math.pow(Float(n), -1)` (a suggestion, `int.pow.negative`) |
| `math.pow(x, y)` of `F32`s, an `F32` | `math.pow(Float(x), y)`, a Float; `F32(math.pow(Float(x), y))` for an `F32` (a suggestion, `math.pow.float`) |
| `math.pow(n, k)` in a `[T: Num]` body | no generic power: an integer type's is `n.pow(k)`, a Float's `math.pow(x, y)`; a generic body takes the power as a parameter, or is written for the one type it serves |
| `math.powf(x, y)` | `math.pow(x, y)`, exact; an argument not visibly a Float is written `Float(x)` |
| `2 ** 3` | `2.pow(3)`, or `math.pow(x, y)` of floats (a suggestion, `token.**`) |

`math.pow` of two integer literals still checks, so the script cannot
find it: search for `pow(` with literal arguments where an `Int` was
meant.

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
12"). The one exception is a float: a float local is never a
compile-time constant, so `v =! 2.5` then `g[v]()` no longer checks;
bind a module constant instead (`V = 2.5`). "cannot reassign fixed
binding" no longer guards a local: it may be reassigned and given a
write view, as any local.

`x =!y`, with no space, is rejected as before, now with "Rig has no
`=!`; write `x = !y` to make a write view of `y`". Any other `=!`
(`if x =! y`, `x=! 3`), likely a mistyped `!=`, has no exact fix: "Rig
has no `=!`; a binding is `x = e`, and not equal is `!=`".

## Every generic states its bounds

0.6 checked a private generic's unbounded `T` at each instance, as
Zig does; 0.7 checks every generic against its bounds, as it checked
a `pub` one. A body that does with a `T` what no bound names is an
error at the parameter, naming the bounds to write, and the fix loop
writes them (fix-it `bounds.write`, exact):

| 0.6 | 0.7 |
|---|---|
| `fun same[T](a: ?T, b: ?T) -> Bool` comparing `a == b` and `a < b` | `fun same[T: Ord](a: ?T, b: ?T) -> Bool` |
| `fun pair[K, V: Eq](k: K, v: V) -> V` adding `V`s | `fun pair[K, V: Eq + Num](k: K, v: V) -> V` |
| `fun twice[T](x: ?T) -> List[T]` copying a `T` | `fun twice[T: Copy](x: ?T) -> List[T]` |
| `obj Box[T]` whose method adds `T`s | `obj Box[T: Num]` |

A body that only moves, stores, and gives back a `T` needs none. The
bound is the weakest the body needs: `==` is `Eq`, arithmetic and a
number literal beside a `T` are `Num`, and `<` is `Ord` or `Num`, as
the generic's instances decide: `Ord` where none is a float (a NaN is
neither below nor above a number, so a float has no `Ord`), `Num`
where all are numbers, followed through other generics to the types
they are made with. Where a generic orders both text and floats, or is
made where the check does not see, no one bound fits: the error names
both, `write `[T: Ord]` or `[T: Num]``, and the line is `MANUAL`.
A bound that a type in the signature implies (`obj Ring[T: Copy]`
named as `Ring[T]`) is still checked at each instance, and needs no
edit.

**A `pub` generic's fix is `MANUAL`.** Its importers, which the script
may not see, can pass what a bound added rejects, so the bound is
yours to choose; the message says which the body needs. The first
fixes of a private generic it calls can ask for one: `pub fun
biggest[T: Copy]` calling a private `bigger` that orders, used with
floats elsewhere, becomes `biggest[T: Copy + Num]`, by hand. A copy is found by the
ownership check, which runs after the types are clean, so its `Copy`
comes in a later round of the loop. A parameter with bounds already
gets the missing ones added in order, `[T: Copy + Num]`.

A method called on a `T` is called only through an API bound, so 0.6's
per-instance method call is a `MANUAL` line (`bounds.method`): `` `fun
total[T]` calls `area` on a `T`, which a generic does through a bound:
write `[T: Shape]` `` names an API that declares the method, or says to
declare one. Declare it, name it on each type the generic is used
with, `obj Square: Shape` (or `add Sq: Shape` for a type declared
elsewhere), and write the bound:

| 0.6 | 0.7 |
|---|---|
| `fun total[T](xs: []T) -> Float` calling `x.area()` | `api Shape` / `  fun area(?@) -> Float`, `obj Square: Shape`, `fun total[T: Shape](xs: []T) -> Float` |

A method of a generic type whose own type parameter needs a bound
takes it on the type, `obj Box[T: Num]`, as any of its methods would.
