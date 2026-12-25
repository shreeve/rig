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
The loop reaches only a program the compiler can check: one whose
modules it cannot resolve from where the script stands (a tool's
program that `use`s a folder beside it, say) is left as it was, so
run the script on each such program too.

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

Every step runs unless `--once-steps` names others: `--once-steps=off`
runs none, `all` every one, and `loops` that one.

On a repository's first run, which takes every file for 0.6's, a file
that is 0.7's already is not swapped back: `rig check` is run on the
swapped files, and one that then has an error or a loop-order warning
it did not have, in the swapped loops' own lines, is left (`for i, name
in names` with `name.len`, swapped, reads `name` as an `Int`; `for i, x in
xs` with `print(i, x)` draws rig's loop-order warning), and printed
`READS-0.7` with its `--once-steps=loops --swap FILE` for the case that
it is 0.6's after all. A loop rig cannot tell either way (a body that
uses neither name as a type, names that do not read as an index) is
swapped as before: for 0.7 code of that kind, in a repository with no
ledger, run with `--once-steps=off`, or `--mark` the files first.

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
| Loops: the index first | `for x, i in xs` | `for i, x in xs`, every two-name loop but a `zip`'s, once per file by the ledger (`loops`); `.enumerate()` that ends a `for` source and `?m.items()` in a `for` dropped (`loop.enumerate`, `loop.items`, exact); see [Loops](#loops) |
| `text.format_int` | `text.format_int(n, base: 16)` | a template with a format spec, `` `{n:x}` `` (`text.format_int`, exact), below |
| Error members renamed | `text.ParseError.overflow`, `file.Error.exists`, `net.Error.address`, `crypto.Forged.tag` | `.range`, `.already_exists`, `.invalid`, `crypto.Error.forged` (exact), below |
| Constants, not calls | `Float.nan()`, `Float.inf()`, `time.Duration.max()`, `datetime.TimeZone.utc()`, … | `Float.nan`, `Float.inf`, `time.Duration.max`, `datetime.TimeZone.utc` (`constant.call`, exact), below |
| Text is UTF-8 | `"\xff"` and `"\xc3\xa9"` as text; `!t.push(b)` of a byte, `push[T, e](v)`, `push(v, keep: k)`; `for b in s` over text's bytes | a run of byte escapes that is UTF-8 is written as its runes, `"\u{e9}"` (`utf8.escape`, exact), any other is `MANUAL`; `!t.push(33)` of an ASCII constant is `!t.append("!")` (`utf8.push`, exact), any other byte and every wider `push` `MANUAL`; `for b in s` over a `?String` or a `Static` named or written there is the index loop `for i in 0..s.len` with `b = s[i]` (`utf8.loop`, exact), any other `MANUAL`; see [Text is UTF-8](#text-is-utf-8) |
| Bounds on every generic | `fun sum[T](xs: []T) -> T` adding `T`s, a private generic with no bound | `fun sum[T: Num](...)`, the bounds its body needs (`bounds.write`, exact); a method called on a `T`, `MANUAL` (`bounds.method`), below |
| `os.exit` never returns (0.7.2) | code after `os.exit(n)` in its block; `defer os.exit(n)`; a type named `Never` | the code after it is deleted (`never.after`, exact); the other two are the writer's, below |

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

## From 0.7.9 to 0.7.10

Run `rig check`: every form in the first table is an error there, and
the error says what to write. Two changes of the second table give no
error. "Exact" is a fix `rig check --fixes=json` gives, ready to apply;
"by hand" is one the error describes.

### What 0.7.10 rejects

| 0.7.9 | 0.7.10 | The error says | Fix |
|---|---|---|---|
| `for xs` | `for _ in xs` | `` a `for` names its variable: write `for _ in xs`, or `for x in xs` to use each element `` | exact, `loop.unnamed`; a project: `tools/migrate-bare-for.py --write PATH...` |
| `for ?xs`, `for <xs`, `for !it` | `for _ in ?xs`, `for _ in <xs`, `for _ in !it` | the same | the same |
| `for nums()`, `for (0..2).reverse()` | `for _ in nums()`, `for _ in (0..2).reverse()` | `` a `for` names its variable: write `for _ in nums()` `` | the same |
| `for x in ?two().xs`, where a `?` views a part of a value the header makes and its elements copy | `for x in two().xs` | `` this `?` views a part of `two()`, which the loop's header makes and no name holds: remove the `?` `` | exact, `loop.made_part` |
| `xs.sum()`, where `add List[T]: Tk` gives `sum` | `List.sum(xs)` for the List's own, which 0.7.9 ran; `Tk.sum(xs)` for the API's | `` `xs.sum()` could be a List's own `sum` or `Tk.sum`, which `Tk` adds; write `List.sum(xs)` or `Tk.sum(xs)` `` | by hand: only you know which was meant |
| `m.len()` or `!m.take(1)`, where `add Map[K, V]: Tk` gives `len` or `take`; the same for a `Set`, `HashMap` or `HashSet` | `Tk.len(m)`, `Tk.take(!m, 1)`, as 0.7.9; or the Map's own length, `m.len` | `` `m.len()` could be a Map's own `len` or `Tk.len`, which `Tk` adds; write `m.len` or `Tk.len(m)` `` | by hand |
| `n.abs()`, where `add Int: Tk` gives `abs` | `Int.abs(n)`, as 0.7.9; or `Tk.abs(n)` | `` `n.abs()` could be an Int's own `abs` or `Tk.abs`, which `Tk` adds; write ... `` | by hand |
| `!it.sum()`, `p.hash()`, where the type's API gives `sum` or `hash` a default | `It.sum(!it)`, `P.hash(p)`, as 0.7.9; or `Tk.sum(it)`, `Tk.hash(p)` | `` `!it.sum()` could be an It's own `sum` or `Tk.sum`, which `Tk` gives; write ... `` | by hand |
| `p.size()`, where `size` is a field and the API's default gives a method `size` | `Tk.size(p)`, as 0.7.9; or the field, `p.size` | `` `p.size()` could be a P's own `size` or `Tk.size`, which `Tk` gives; write `p.size` or `Tk.size(p)` `` | by hand |
| `(!it).count()`, where `count` is a field that holds a function | `it.count()` calls the field. 0.7.9 ran the chain: for that, write the loop | `` `(!it).count`: put the sigil on the whole path, not its base `` | by hand |
| `(!it).filter(\|x\| x > 1)`, where the type has a `next` and its own `filter(!@, n: Int)`: any stage whose arguments the type's own method does not take | rename the type's method, or write the loop. 0.7.9 ran the chain's `filter` | about the argument: `` closure parameter `x` needs a type `` | by hand |
| an addition's `eq`, `order`, `hash_into`, or `print` with the signature `Eq`, `Ord`, `Hash`, or `Print` fixes | another name: `same` | `` `add List[T]: Tk` declares `eq` with the signature `Eq` fixes, and `==` would pass it by: rename it `` | by hand |
| the same as an API's default, which a type takes | the type names `Eq` on its header and writes `eq`. `==` then calls it, so what it answers can change | `` `P` takes `Named`'s default `eq`, with the signature `Eq` fixes, and `==` would pass it by: declare `eq` in `P`, and name `Eq` on its header `` | by hand |
| `sub Stack[T: Print].print(?@, out: !Printer)` on an `obj Stack[T]` | `obj Stack[T: Print]: Print` and `sub Stack[T].print(...)`. `print(s)` then calls it, so what it prints changes; or rename the method | `` name it on the header, with the method's bounds, `obj Stack[T: Print]: Print`, and declare it as `Stack[T].print`, or rename the method `` | by hand |
| `sub drop(!@)` in an object | `drop(!@)`, which then runs when the value is dropped; or another name | `` a method named `drop` that takes only self never runs by itself: a `drop` body is written `drop(!@)`, with no `sub` or `fun` `` | by hand |
| `sub drop(!@)` in a generic object, an enum, or an API | another name: `close`, and `!r.close()` at its calls | `` ... and a generic object has no `drop` body: name the method something else, such as `close` `` | by hand |
| `$plain(Tag[V])` in a generic body, where `Tag` holds no `V` in a field and `V` is not plain | `$plain(V)`, which gives the same `false`; or ask where the type is known, `$plain(Tag[String])`, and pass the `Bool` on, which gives the right answer, `true` | `` `$plain(Tag[V])` depends on more than whether `V` is plain, so the generic body that asks it has no answer for `Tag[String]`: ask it where the type is known `` | by hand |
| `$plain(Q[M])` in a generic body, where the field of `Q` is `x: M.Item`, `M` is not plain, and its `Item` is | `$plain(M.Item)`, which gives the right answer, `true` | the same, about `$plain(Q[M])` | by hand |
| `first = ?names.head()`, then `!names.clear()`, then `print(first)`, where `add List[T]: First` gives `head` with `from @`; the same for an addition to `Cell`, and for one to a number, `Slot`, `Symbol` or `Static` that gives a write view | use `first` before the change; or change the List after its last use | `` cannot change `names` while a read view of it is still in use `` | by hand: 0.7.9 read freed memory there |
| `!c.edge()` given back by a function, where `c` is its own and `add Int: Edge` gives `edge` | make the view where the value lives: `c = 7`, then `r = !c.edge()` | `` cannot return a view of `c`, which belongs to this function `` | by hand: the same |
| `r = ?mm().get(1)` of a Map made there, and any `?` of a call that gives an optional view of a value made there | `t = mm()`, then `r = ?t.get(1)` | `` a view of the temporary `mm()` outlives its statement, which drops it; bind the value to a name first: `t = mm()`, then `r = ?t.get(1)` `` | by hand: the same |
| `first(?y.s, num(!z))` with `y = ?z`; the same in a comparison, a slice, a method's self, and `print` | the text first, `s = +y.s`, then `first(?s, num(!z))`; or `num(!z)` on a line before, where it may read the change | `` cannot change `z` while a read view of it is still in use `` | by hand |
| `f(?y.i.s, num(!d.j))` with `y = ?d`, a view of the whole of `d`, though `d.j` is another part | `y = ?d.i`, then `f(?y.s, num(!d.j))`; or `n = num(!d.j)` on a line before `y = ?d` | `` cannot change `d.j` while a read view of `d` is still in use `` | by hand |
| `two[T](v, set(!z, y))` or `Mi.into(v, set(!z, y))` with `v = ?z`, in a generic body with `T: Copy + Owned`; the same in `v == set(!z, y)` on an array or object of `T`. With `T: Copy` alone 0.7.9 refused them too | a copy in place of the view, `v = +z`; or `c = +v`, then `two(c, set(!z, y))` | `` cannot change `z` while an earlier argument's read of it is still in use ``; in a comparison, `the left operand's read` | by hand |
| `e` used twice, `take(m, e)`, in `[M: Reads + Writes]`, where both declare an `Item` and `e` has a field `x: M.Item`; the same in `fun Bg[M: Mk].d(?@)` on an `obj Bg[M]` | `<e`, and a value of its own for the first call. No bound on `M.Item` can be written in these two places: with one API it stands on the type's header, `obj Bg[M: Mk, M.Item: Copy]`, or `M.Item: Clone` and `+e` | `` `M.Item` has no bound, so it does not give a copy; where the body owns `e` and is done with it, `<e` moves it ``, and what else can be written there | by hand |
| `H[X](x: !a.make())`, where `x: M.Item` is a `!String` | the section "A write view an associated type gives is not stored", below | `` `H[X]` would store a write view: its field `x` holds `M.Item`, which is `!String` here `` | by hand |
| `k: W? = none`, then `s = String("a")`, then `k = W(g: lib.G(t: 1, d: lib.D(v: ?s)))`, where `D` has a `drop` body | `s` before `k` | `` `s` is dropped before `k`, whose `drop` body could still read it through this view `` | by hand |

Only `for` over a range written there keeps its short form: `for 0..8`.

`List.sum(xs)` takes self first, with the sigil the dotted call has:
`!xs.push(4)` is `List.push(!xs, 4)`.

### What means something else, with no error

| Program | 0.7.9 | 0.7.10 | To keep what it did |
|---|---|---|---|
| `(!deck).take(2).sum()`, where `Deck` has a `next` and its own `take` | the chain's `take` | `Deck`'s own `take` | rename `Deck.take`, or write the loop |
| `x.hash()` in `fun f[X: Tk + Hash]`, where `Tk` declares `hash` | the compiler's `hash` | `Tk.hash` | rename `Tk`'s method |

The first needs a type with a `next` and a method, or a field that holds
a function, named as a chain's stage or its last word. "An iterator's own
method is called wherever it stands", below, has the search that lists
them. The second needs an API that declares a `hash` of its own:

```sh
grep -rnE --include='*.rig' '^ +fun hash\(' .
```

## From 0.7.10 to 0.7.11

Run `rig check`, and build: every form in the first table is an error. The error
about `$plain` comes from the build, not from `rig check`. The changes of the
second table give no error. Each fix is by hand.

### What 0.7.11 rejects

| 0.7.10 | 0.7.11 | The error says |
|---|---|---|
| `wait(g(1)&)`, where `fun wait[T](t: Task[T]) -> T?` and `fun g(n: Int) -> String!` ([advisory](advisories/2026-12-24-task-that-can-fail-as-t.md)). The same for a `List[Task[T]]`, a `Tasks[T]`, and a `fun(Int) -> T`. This refuses programs that worked, not only harmful ones: where the task gives an `Int!` and its error has no fields, 0.7.10 ran them right | `t: Task[T!]`, with `>t!` in a function that gives a `T!`, or `>t catch none`. It takes no task that can't fail: where one is used for both, write it twice | ``argument 1 would make `T` of `wait` a `String!`; a type parameter stands for a value, never for a value or an error: declare `Task[T!]` where `wait` declares `Task[T]` `` |
| the same with a generic function of another module, `lib.wait(g(1)&)` | a function that handles the failure, `fun safe(n: Int) -> String` with `g(n) catch String("none")`, and `lib.wait(safe(1)&)` | ``argument 1 would make `T` of `lib.wait` a `String!`; ...: handle the failure inside what you pass, so that it gives a `String` `` |
| the same with a closure, `wait(\|n\| g(n)&)` where `fun wait[T](f: ?fun(Int) -> Task[T]) -> T?` | `f: ?fun(Int) -> Task[T!]` | ``argument 1 would make `T` of `wait` a `String!`; ...: declare `?fun(Int) -> Task[T!]` where `wait` declares `?fun(Int) -> Task[T]` `` |
| the same with a `sub` that can fail, `w(say(4)&)` with `sub w[T](t: Task[T])` | `sub w(t: Task[Void!])` | ``argument 1 would make `T` of `w` a `Void!`; ..., and a `sub` gives no value; take it in a function that names what it gives, `Void!`, with no `T` `` |
| `<t.eat()` on a `Task[String!]`, with `add Task[T]: Eat` | `fun eaten[T](t: Task[T!]) -> Int`, called as `eaten(<t)`: an `add Task[T!]` is refused | ``no method `eat` on a `Task[String!]`: `Task[T]` provides `Eat` only where `T` is a value, never a value or an error; for one that can fail, write a function that takes a `Task[T!]` `` |
| `fun make(?@) -> String!` in `obj K: Mk`, where `api Mk` declares `fun make(?@) -> Item from @`. Zig stopped the build in the programs we tried | `fun make(?@) -> Item! from @` in the API | `` `K` would make `Item` of `Mk` a `String!`; an associated type stands for a value, never for a value or an error: declare `Item!` where a method of `Mk` gives `Item` `` |
| a type whose method meets `First` and not `Second`, under `api Both: First + Second`, where both declare it; also where the program calls it through `First` only | the section "A method meets every API that declares it", below | `` `X.pick` may give a view of `a`, but `Last.pick` does not: ...; add `a` to the `from` of `Last.pick` ``, or what else the two differ in |
| `api C: A + B`, where `A` declares `fun get[T](?@, o: ?T) -> Int` and `B` declares `fun get(?@, o: ?String, k: Int) -> Int`, and `obj X: C` with `A`'s | another name in one of the two, `get_at`, and both methods in `X` | `` `X.get` is to meet `A`, which declares `...`, and `B`, which declares `...`; no one method meets both: rename it in one of the two, or provide them on two types `` |
| `api C: B + A`, where `A` requires a method that `B` gives a default, and a type that provides `C` without writing it. 0.7.10 built it only where the method has a type parameter of its own or takes a `Self` | the method in the type, with the default's body; the section "One API's default does not give what another requires", below | `` `X` provides `C` but has no method `same`; declare `fun same(?@, o: ?Self) -> Bool` in `X` `` |
| a type's own `go[M: Mk]` that asks only `$plain(M.Key)`, where `Go.go`'s body in the API asks only `$plain(M.Item)`, called through `Go`. 0.7.10 gave it the answer to the API's question ([advisory](advisories/2026-12-24-two-apis-and-shared-cells.md)). This refuses some programs that worked, not only harmful ones: with an `Int` for both types the two answers are equal, and 0.7.10 ran it right | the same questions in both, `_ = $plain(M.Key)` in the API's body and `_ = $plain(M.Item)` in the type's; or the method called where the type is known, `P().go(?m)` | from the build: `` `go` asks `$plain(M.Key)`, itself or in what it calls, and a call through `Go` does not pass the answer, since `Go.go` does not ask; ... `` |
| `type Item` in `api Mb: Mk`, where `Mk` declares `type Item` | leave it out, and write `Self.Item` | `` `Mb` builds on `Mk`, which declares `type Item`: an API takes the associated types of those it builds on as they are, and declares none of them again `` |
| `type Item` in `api Mb: Iter` | another name, `type Other` | `` `Mb` builds on `Iter`, which gives `Item`: ... `` |
| a `*Cell[K]` that goes to another core, where no variant of `K` holds a value and `K` is an enum with one written `b()`, a generic enum, or an error set: `take(+ch)&` with a `ch: *Chan[*Cell[K]]`, a closure given to `par.map` that captures `?c`, or an object with such a field, erased to `^{Flip + Sends + Syncs}`. Tasks may still share such a Cell, and then run on one core (the second table); only sending it to another core is an error | a plain enum in the Cell: the variant written `b`, and `.b` where it is made; an enum without type parameters; or an `enum` with the error set's variants | `` `+ch` is given to a task: `*Chan[*Cell[K]]` holds `*Cell[K]`, a `*` handle to a Cell of more than one word, which stays with one task; a Cell of an `Int`, `Bool`, `Float`, or plain enum goes to other tasks; `K` is no such enum, since its variant `b()` is written with parentheses: declare and make it without them ``, or, at the end, `` `G[Int]` is a generic enum's, which is no such enum: declare one without type parameters `` or `` `E` is an error set, which is no such enum: declare an enum of the same variants `` |
| `(!c).compare_swap(a, b)` on a `Cell[E]`, where `E` is an error set. On one of the other two kinds Zig stopped the build | an `enum` of the same variants; or `if c.get() matches .a` then `!c.set(.b)` | `` `compare_swap` compares and stores at once, so it is a Cell of one word's (`Int`, `Bool`, `Float`, or a plain enum); this is a `Cell[E]`: change it with `set` or `swap`; `E` is an error set, which is no such enum: declare an enum of the same variants `` |
| `(!c).compare_swap(a, b)` on a `Cell[T]` in a generic body, called at a `U8` or an optional | `[T: Copy + Eq + Owned]`, and `if c.get() == a` then `(!c).set(b)`. Such a Cell stays on one thread, so nothing comes between the two unless the code between them waits | `` `put[U8]` cannot use `T = U8`: the generic body calls `compare_swap` on a `Cell[T]`, which compares and stores at once, so it is a Cell of one word's (`Int`, `Bool`, `Float`, or a plain enum): change the Cell with `set` or `swap` `` |
| `(!c).compare_swap(a, b)` on a `Cell[T?]` in a generic body, whatever `T` is, called or not | the same: `if c.get() == a` then `(!c).set(b)` | `` `compare_swap` compares and stores at once, so it is a Cell of one word's (`Int`, `Bool`, `Float`, or a plain enum); this is a `Cell[T?]`: change it with `set` or `swap` `` |
| `(!c).add(n)` or `(!c).sub(n)` on a `Cell[T]` in a generic body, called at a `U8` or a `Float` | `(!c).set(c.get() + n)`, in code that names the type. **Not for a `Cell[Float]` that tasks share**, where that loses changes: `old = c.get()`, then `while not (!c).compare_swap(old, old + n)` with `old = c.get()` as its body | `` `more[Float]` cannot use `T = Float`: the generic body calls `add` on a `Cell[T]`, which counts, so it is a `Cell[Int]`'s: change the Cell with `set`, `swap`, or `compare_swap` `` |
| `eat(save(3)&)`, where `sub eat[T](x: T)` lets `x` go out of scope on every path and `save` can fail. Where only some paths do, 0.7.11 accepts it and the error is lost there; [0.7.12 refuses it](#a-task-that-can-fail-held-by-a-name-is-settled-on-every-path-0712) | wait first and pass what it gives, `t = save(3)&` then `eat(>t catch -1)`; or throw it away in the body, `<x`, which drops it at once (`_ = <x` means the same) | `` `eat[Task[Int!]]` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail: `x` is dropped where its scope ends without being waited for, so its error would be lost: ... `` |
| the same in the `eq`, `order`, `hash_into`, or `print` of a generic type that names `Eq`, `Ord`, `Hash`, or `Print` on its header: `while !z.pop() as y` with `_ = ?y` as its body, in the `eq` of `obj Kk[T]: Eq`. The error stands where the type is made, `Kk[Task[Int!]](...)`, also where nothing compares two of them: Rig calls these four by itself, with no call written. Every other method is judged where it is called, and `next` where something iterates | `<y` in the method, which drops the task at once | `` `Kk[Task[Int!]].eq` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail: `y` is dropped where its scope ends without being waited for, so its error would be lost. Rig calls `eq` by itself, so it is checked where the type is made, used or not: throw it away with `<y` where that scope ends, or wait for the task first, and make the type of what it gives `` |

### What means something else, with no error

| Program | 0.7.10 | 0.7.11 | To keep what it did |
|---|---|---|---|
| `flip(+c)&` twice with one `c: *Cell[K]`, where no variant of `K` holds a value and `K` is an enum with one written `b()`, a generic enum, or an error set | the tasks ran on several cores, and could corrupt memory ([advisory](advisories/2026-12-24-two-apis-and-shared-cells.md)) | the tasks may still share the Cell, and run on one core | a plain enum in the Cell, with the variant written `b`: it is then shared between cores, safely |
| a call through `api A`, which declares `go[M: Mk + Mj]`, of a type whose own `go` writes `[M: Mj + Mk]`, where `Mk` and `Mj` both have a method `tell` and `go` calls `Mk.tell(m)` | ran `Mj`'s `tell` ([advisory](advisories/2026-12-24-two-apis-and-shared-cells.md)) | runs `Mk`'s, as written | nothing: what it did was wrong. Where the program came to rely on it, name the other, `Mj.tell(m)` |
| a call through `Go`, whose `go[M: Mk]` asks `$plain(M.Item)` and then `$plain(M.Key)`, of a type whose own `go` asks them in the other order, or writes the bounds on `M.Item` and `M.Key` in another order | the type's `go` got each answer for the other's, and could free a value twice | each question gets its own answer | nothing: what it did was wrong |
| `a * (0.1 if c else 2.5)` in a generic body, with `a` an `F32` of 3 | `0.30000000000000004`, worked out as a `Float` | `0.3`, as an `F32`; [the section below](#a-literal-that-branches-takes-the-type-beside-it-in-generic-code-0711) has the other forms | call the function with a `Float` |

## From 0.7.11 to 0.7.12

Run `rig check`: every form in the first two tables is an error there. The third table has
the one change that gives no error. Each fix is by hand.

### A task that can fail

All of these are about one thing: a task that can fail, a `Task[T!]` or a `Tasks[T!]`, that is dropped without a wait.
0.7.11 accepted them, and the error was lost with no message.
[A task that can fail, held by a name, is settled on every path](#a-task-that-can-fail-held-by-a-name-is-settled-on-every-path-0712)
has a program for each, and names the two things that still drop such a task with no message: an error
passed on with `!`, and a value that holds the task (a List, a Map, an array, an optional, a field, or an enum's payload), whenever that value
drops it: at its end, when it is cleared, or when something else is written in the task's place.

| 0.7.11 | 0.7.12 | The error says |
|---|---|---|
| `y = f(1)&`, then `print(>y catch -1)` in one branch of an `if`, one arm of a `match`, a loop's body before its `break`, or the right side of `and`, `or`, `??`, or `catch` | settle it on the other paths too: `else` with `<y` | ``the task `y` can fail, and some path drops it where its scope ends without waiting for it, so its error would be lost there: wait for it there too, `>y!`, or throw it away there, `<y` ``, with a note at the wait |
| a `task.select` whose `.late` arm leaves the task alone | a block for the arm: `<y`, then what it did | the same |
| `y = f(0)&` over a `y` that still holds a task | `print(>y catch -1)` or `<y` on the line before | ``the task `y` can fail, and this writes over it without waiting for it, so its error would be lost: wait for it first, `>y!`, or throw it away, `<y` `` |
| the same through a write view, `y: !Task[Int!]` | wait for it where it is held, and write the new one there | ``the task `y` views can fail, and this writes over it without waiting for it, so its error would be lost: wait for it first where it is held, since a view cannot`` |
| `return if not spawned` with `kids`, a `Tasks[T!]`, still held, though it is empty on that path | `if not spawned`, then `<kids` and `return` | ``the tasks of `kids` can fail, and this `return` drops them without waiting for them, so their errors would be lost: before the `return`, wait for them, `>kids!`, or throw them away, `<kids` `` |
| `return if n > 5` with `y` still held | `if n > 5`, then `<y` and `return` | ``the task `y` can fail, and this `return` drops it without waiting for it, so its error would be lost: before the `return`, wait for it, `>y!`, or throw it away, `<y` `` |
| `break` or `continue` out of the round that made the task | the same, before the `break` or the `continue` | the same, with `` `break` `` or `` `continue` `` |
| `k = n?` with `y` still held | ask first, `k = n?`, and start the task after it | the same, with `` `?` `` |
| `if <o as y and n > 5` | `if <o as y`, and `if n > 5` inside, with an `else` that has `<y` | ``the task `y` can fail, and it is dropped where this condition fails, without being waited for, so its error would be lost: ask it inside, where `y` can be waited for, `>y!`, or thrown away, `<y` `` |
| `adds(f(1)&, n?)` | `k = n?`, then `adds(f(1)&, k)` | ``the task `f(1)&` can fail, and it is made before `n?` leaves, which drops it without waiting for it, so its error would be lost: bind `n?` to a name first`` |
| `_ = f(1)&`, `look(?make())`, `_, n = two()` | a name, `t = f(1)&`, then `>t!` or `<t`. `<make()` throws one away without a name | ``the task `f(1)&` can fail, and it is dropped by `_ =` without being waited for, so its error would be lost: name it, `t = ...`, and wait for it, `>t!`, or throw it away, `<t` `` |
| `for _ in <l`, `if <o as _`, `match <h` with `.one(:n)`, where that leaves out the field with the task | a name in the place of `_`, and the field named, `.one(:n, :t)` | ``the task `_` takes can fail, and it is dropped at once without being waited for, so its error would be lost: name it, `t`, and wait for it, `>t!`, or throw it away, `<t` `` |
| `eat(f(1)&, 0)`, where `sub eat[T](x: T, n: Int)` lets `x` go on one of its paths | `<x` on that path, in the body; or wait before the call, and pass what it gives | `` `eat[Task[Int!]]` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail: `x` is dropped on some paths where its scope ends without being waited for, so its error would be lost there: throw it away there, `<x`, or wait for it before the call, and pass what it gives `` |

**What still drops such a task with no message:** an error passed on, `e!`, as the SPEC says; and one held inside another value (a List, a Map, an array, an optional, a field, or an enum's payload), when that value drops it.

### What else 0.7.12 rejects

| 0.7.11 | 0.7.12 | The error says |
|---|---|---|
| a task that is given a write view inside something, `opt(some(!a))&` with a `(!X)?`, and is not bound to a name at once and waited for by it: it is returned, put in a field, a list, an optional, or a `l: !Task[Int]`, taken from `x if c else y`, moved, or given to a call. Some of these did harm, others were safe and are refused too ([advisory](advisories/2026-12-25-task-that-writes.md)) | `t = opt(some(!a))&` where the value lives, then `>t`; or give the task the value itself, and take that back, and it may be held in anything; or, where it only reads, a `?a`. [Below](#a-task-that-writes-stays-where-it-is-bound-0712) | ``this task holds a write view while it runs, so it stays where it is bound: `t = opt(some(!a))&`, then `>t` `` |
| `l = rd(ident(!p))&`, with an `l: !Task[Int]` and `fun ident(a: !X) -> !X from a`, where the task only reads: safe, but refused | a read view, `l = rd(?p)&` | ``this task holds a write view while it runs, so it stays where it is bound: `t = rd(ident(!p))&`, then `>t` `` |
| the same where a generic function gives the task a value of an associated type, `M.Item`, and that type is a `!X` | the same | `` `start[Z]` breaks a rule in the generic body, where `M.Item = !X` is a write view, or holds one: this gives away a task that holds a write view of `p` while it runs, and such a task is only waited for, canceled, or thrown away where it is bound: `>t` `` |
| `!c.grow(some(!p))` on an actor, with a `(!X)?`, as a task or not. Waited for in place it was safe, and is refused too | a method that takes the value and gives it back, `fun grown(!@, x: X) -> X`, and `a = !c.grown(<a)`; where it only reads, a `?X` | ``a method an actor runs takes no write view: `some(!p)` is a `(!X)?`, which holds one`` |
| a generic body, or an API's default body, that views `m` or `@` while it holds an item that came from it, used where that item is a `!X`. Where it is done looking before it uses the item, it was safe, and is refused too ([advisory](advisories/2026-12-25-item-that-is-a-write-view.md)) | use the item up first, look before you make it, or copy what you need before. [Below](#an-associated-type-that-is-a-write-view-0712) | `` `go[Z]` breaks a rule in the generic body, where `M.Item = !X` is a write view, or holds one: cannot use `m` while a write view of it is still in use`` |
| `errdefer v = "failed"`, where what `v` viewed is gone on a way out that succeeds ([advisory](advisories/2026-12-25-which-ways-out-fail.md)) | let `v` own its text, or let the `errdefer` set a flag. [Below](#an-errdefer-counts-only-where-the-function-fails-0712) | ``cannot reassign `a` while a read view of it is still in use``, ``cannot drop `a` while a read view of it is still in use``, or ``use of `a` after move`` |
| `return 1 if ok else gone(<a)` beside such an `errdefer`, safe but refused: the move counts on both ways out | `if ok` with `return 1`, then `return gone(<a)` | ``cannot move `a` while a read view of it is still in use`` |
| `Bad.no` as the last value of a function that gives `(Bad?)!` | `return Bad.no` to fail, as it did; `x: Bad? = Bad.no`, then `x`, to give the error as the result. [Below](#a-last-value-that-is-an-error-in-a-function-that-gives-an-optional-error-0712) | ``an error value meets `Bad?!` only as the operand of `return`: write `return Bad.no`; to give it as the result, hold it first, `x: Bad? = Bad.no` `` |
| `.no` as the last value there, or `return .no` | `return Bad.no` | `` `.no` is an error, which meets `Bad?!` only as the failure, named with its set: write `return Bad.no` `` |
| `return w ?? Bad.no` there, with a `w: Bad?` | `e = w ?? Bad.no`, then `return e` | ``type mismatch: expected `Bad?!`, got `Bad` `` |
| `return e` there, with an `e: ?Bad` | `return +e` | ``type mismatch: expected `Bad?!`, got `?Bad` `` |
| a generic type or function whose type arguments nest more than 24 function types, `fun(fun(...) -> Int) -> Int` | an object that holds the inner function, and its name as the argument | `` `Q[...]` leads to instances of generic types whose type arguments nest more than 24 deep (through `H[T]`)`` |

### What means something else, with no error

| Program | 0.7.11 | 0.7.12 | To keep what it did |
|---|---|---|---|
| `return e` in a function that gives an optional error, `(E?)!`, where `e` is an `error`, or of a set in which some member has a payload, or of a union that holds one: also `num() catch \|e\| return e` ([advisory](advisories/2026-12-25-which-ways-out-fail.md), part 5) | the caller got the error as a good result | the function fails with it, and the caller's `catch` runs | hold it first, `x: E? = <e`, then `x` as the last value, or `return x` |

An error can stand in another place than before: what a method
asks by a bound of its own is told where the method is called, no more where its type is made.

## From 0.7.12 to 0.7.13

Run `rig check`: every form in the table is an error there, and the error names the line to write and where. Each fix is by hand.
The new line runs nothing and changes no order, so a program with it does what it did. Two rewrites
in the table have no such line: they bind a call to a name first, `k = g()!`, so that call runs earlier. The [SPEC](../SPEC.md#defer-and-errdefer) says where the line may stand.

How many programs need it: none of the 372 files of Trig that 0.7.12 accepts, three lines in loco, and 145 of the 89,531 older test programs of ours that 0.7.12 accepts. A program with the line
needs 0.7.13: 0.7.12 refuses it.

An error passed on with `!` leaves the function, and drops each task that is still held there. Where that task can fail, its own
error is lost, and up to 0.7.12 there was no message. Now the program says so: `errdefer <y`, alone on its line, straight after
`y` is declared, gives `y` up where an error leaves the function. One line covers every `!` after it.

| 0.7.12 | 0.7.13 | The error says |
|---|---|---|
| `t = f(1)&` and `u = f(2)&`, then `x = >t!` with `u` still held | `errdefer <u` on the line after `u = f(2)&`. `t` needs none: `>t!` waits for it | ``the task `u` can fail, and an error passed on by this `!` drops it, so its own error would be lost: write `errdefer <u` on the line after `u` is declared, line 9`` |
| several tasks held at one `!` | a line for each, straight after it is declared | `` `a` and `b` can fail, and an error passed on by this `!` drops them, so their own errors would be lost: write an `errdefer` for each, straight after it is declared`` |
| `ts = Tasks[Int!]()`, filled, then a `!` | `errdefer <ts` on the line after `ts` is declared | ``the tasks of `ts` can fail, and an error passed on by this `!` drops them, so their own errors would be lost: ...`` |
| a parameter `t: Task[Int!]`, or a name that a `for`, an `as`, or a match arm binds, then a `!` | the line first in the body or the block | the same, with ``as the first line of the function`` or ``of the block`` |
| a match arm on one line, `.one(t) => f(1)! + >t!` | the arm as a block, with `errdefer <t` first in it. A closure on one line and a ternary with `as u` become blocks too | the same, with ``write what `t`, on line 14, heads as a block, and `errdefer <t` first in it`` |
| a guard that can fail, `.one(t) if g()! > 0` | `k = g()!` before the `match`, then `.one(t) if k > 0`; the same for a `!` in the condition of an `as t`. Mind that `g` then runs, and may fail, for every subject, not only for `.one`. Where that matters, ask inside the arm's block, after `errdefer <t`; a subject whose guard is false then no longer goes on to the arms below, so write what they did for it in that block too | the same, with ``bind what may fail to a name before that, or ask for it inside the block, after the line`` |
| `pair(f(1)&, g()!)`, `pair(<t, g()!)` | `k = g()!`, then `pair(f(1)&, k)`: such a task has no name to give up | ``the task `f(1)&` can fail, and it is made before `g()!` leaves, which drops it without waiting for it, so its error would be lost: bind `g()!` to a name first`` |
| `keep(f(1)&)`, where `fun keep[T](x: T) -> Int!` has a `!` while it holds `x` | `errdefer <x` first in `keep`'s body; or wait before the call, and pass what it gives | `` `keep[Task[Int!]]` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail: an error passed on by this `!` drops `x` without waiting for it, ...`` |

```rig
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 1
  n

fun both() -> Int!
  t = f(0)&
  u = f(1)&
  errdefer <u
  x = >t!
  x + >u!

sub main()
  print(both() catch -1)
```

```output
1
```

A task held inside another value (a List, a Map, an array, an optional, a field, or an enum's payload) drops with that value, unasked,
as before.

**A task that gives a write view** has a rule of its own now, in the [SPEC](../SPEC.md#tasks-that-give-a-write-view): it is waited for or dropped where it is bound, and inside a closure
that takes it, there. No file of Trig or loco needs a change for it, and 6 of the 89,531 older test programs of ours that 0.7.12 accepts do. All six give such a task to a closure that is not known to be called once.

| 0.7.12 | 0.7.13 | The error says |
|---|---|---|
| `f = \|<t\| ...`, a closure that is not known to be called once | `w = >t` first, then `f = \|!w\| ...` | `` `t` is a task that gives a write view, and only a closure called once, as `time.within` calls its own, may take it: wait for it first, `w = >t`, and capture `!w` `` |
| `u = <t`, or `[<t]`, inside a closure called once that took `t` | `w = >t` there | `` `t` is a task that gives a write view, so it stays where it is bound: wait for it there, `w = >t`, throw it away, `<t`, or give it to `task.all` `` |
| `[o.same(<v)&]` in a generic body, where an associated type, `S.Item`, makes the task's value a write view | `t = o.same(<v)&`, then `w = >t` | `` `go[One]` breaks a rule in the generic body, where `S.Item = !Int` is a write view, or holds one: `o.same(<v)&` is a task that gives a write view, so it stays where it is bound: `t = o.same(<v)&`, then `w = >t` `` |

## From 0.7.13 to 0.7.14

Run `rig check`. One thing is newly refused, and it could do harm: a change, a move, or a drop of what a name views, before a line that moves that name to itself, `t = <t`
([advisory](advisories/2026-12-25-name-moved-to-itself.md)). The line does nothing, so delete it. Then the error stands where the view is used later, if it is. None of the files of Trig and loco needs a change, nor does any of the 89,381 older test programs of ours that 0.7.13 accepts.

| 0.7.13 | 0.7.14 | The error says |
|---|---|---|
| `t = ?s`, then `s = String("new")`, then `t = <t` and `print(t)` | without `t = <t`; and `t = ?s` again after the change, or `print(t)` before it | ``cannot reassign `s` while a read view of it is still in use`` |
| `w = !xs`, then `p = ?xs[0..]`, then `w = <w`, and both are used | without `w = <w`; and `p = ?xs[0..]` after the last use of `w` | ``cannot use `xs` while a write view of it is still in use`` |
| the same with a call that changes the value, `!xs.push(1)`, a move, `ys = <xs`, or a drop, `<xs` | the same | ``cannot change `xs` while a read view of it is still in use``, or ``cannot move``, or ``cannot drop`` |

```rig
sub main()
  xs = List([5, 6])
  p = ?xs[0..]
  print(p[0])
  !xs.push(7)
  p = ?xs[0..]
  print(p[2])
```

```output
5
7
```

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

## Loops

Two names in a `for` are a key, then its value: `for i, x in xs` binds
the index first (0.6 wrote `for x, i in xs`). Both are often `Int`, so
an old loop can still check, reading the index as the element: the
`loops` step swaps every two-name loop once, by the ledger. A loop over
a `zip`, `for x, y in xs.zip(ys)`, keeps its order, its names being its
two items, so a loop whose source holds a `zip` anywhere is left as it
is and printed MANUAL: check it by hand. The fix loop then makes the
rest of 0.7's loops, in every file whose loops the step swapped (not
one it printed UNSEEN or CHANGED):

| 0.6 | 0.7 | Fix |
|---|---|---|
| `for x, i in xs.filter(f).enumerate()` | `for i, x in xs.filter(f)` | exact (`loop.enumerate`): a `for` with two names counts any source's items |
| `xs.enumerate()` inside a chain | the loop | suggestion |
| `for e in ?m.items()` | `for e in m` | exact (`loop.items`) for a Map or a Set a name or a field holds; a suggestion for a Map with two names, or a table made where it stands |

A `for` walks a Map or a Set itself: `for k, v in m` gives each key and
value, `for e in m` each entry, and `for x in s` each member. A chain
over a Map walks its entries (`m.filter(|e| e.value > 1).count()`), and
with two names any iterator or chain counts: `for n, line in
s.lines()`.

Through 0.9, two warnings catch a loop still in the old order, swapped
by hand or merged in from a 0.6 branch: its second name, the element,
indexes the loop's own source (`for p, i in perm` with `perm[i]`;
suggestion, `loop.indexes_source`; not where the first name is an
index's and the second is not), or is named as an index is (`i`, `j`,
`idx`, `index`, `pos`, `*_i`, `*_idx`) where the first is not and the
element is an integer, or the body uses it only where any type goes,
`print(i)` or a template's slot
(`loop.index_name`: exact, swapping the names, where the swapped loop
checks too; a suggestion otherwise). A warning never fails a build; rename
a loop that is right as it is (`for k, slot in order`). Both go at 1.0.
Over a chain of a Map's entries, `items()` written or not, write one
name: `for k, v in ?m.items().take(2)` is an error, as `for k, v in
m.filter(f)` is.

## `text.format_int(n, base: b)` is a format spec

A template's slot takes a format spec after a `:`
([SPEC](../SPEC.md#format-specs)), and std.text's `format_int` is gone.
The fix loop writes each call as a template whose slot holds the number
with its base's spec (fix-it `text.format_int`, exact):

| 0.6 | 0.7 |
|---|---|
| `text.format_int(n)`, `text.format_int(n, base: 10)` | `` `{n}` `` |
| `text.format_int(n, base: 16)` | `` `{n:x}` `` |
| `text.format_int(n, base: 16, upper: true)` | `` `{n:X}` `` |
| `text.format_int(n, base: 8)`, `base: 2` | `` `{n:o}` ``, `` `{n:b}` `` |
| `text.format_int(n, base: 16).len` | `` String(`{n:x}`).len `` |
| `` `x{text.format_int(n, base: 16)}` `` | `` `x{n:x}` `` |
| `text.format_int(n) == "255"` | `` String(`{n}`) == "255" `` |

A template stands for a String as a call's argument, a binding's value,
and a `return`'s, so there the call's String is the template's; as the
whole of a slot, the spec joins the slot; anywhere else, an operand or
a branch, `String(...)` makes the String. A call in a show slot, or in
a slot with a spec of its own, is `MANUAL`. A number with a `:` in it goes in parentheses, and the
`use std.text` nothing else names is deleted in a later round. A base
other than 2, 8, 10, and 16, a base or `upper` the program gives, a
literal number (`text.format_int(255, base: 16)`, whose text belongs in
the template: write `ff`), and a call written with a sigil are
`MANUAL`. The layout `format_int` left to the caller is a spec too:
`{n:08x}` pads with zeros to 8 digits, `{n:>6}` with spaces.

## Error members renamed

Four of std's error members take the names every module shares
(`invalid`, `range`), or the name the system's own reason has, and
std.crypto's two sets are one, `crypto.Error`. Each old name is read as
its new one, so one check gives every fix (exact): in `e ==
text.ParseError.overflow`, in a `match` arm, `.exists =>`, and where
any error goes.

| 0.6 | 0.7 |
|---|---|
| `text.ParseError.overflow` | `ParseError.range` (the prelude's; see std's deferred renames) |
| `file.Error.exists` | `file.Error.already_exists` |
| `net.Error.address` | `net.Error.invalid` |
| `crypto.Forged`, `crypto.Forged.tag` | `crypto.Error`, `crypto.Error.forged` (`crypto.Forged`, then `crypto.Error.tag`) |
| `x25519.KeyError.low_order` | `crypto.Error.low_order`, with `use std.crypto` (`MANUAL`) |

std.crypto's `open` and `x25519.Secret.share` both fail with
`crypto.Error` now, so a `match` that covered every member of one old
set misses the other's: an exhaustive `match e` with `.tag =>` (fixed
to `.forged =>`) needs `.low_order =>` or `_ =>` too, and one over
`share`'s error with `.low_order =>` needs `.forged =>` or `_ =>`. The
check names the missing member; the script does not add the arm.

What a program prints for the error changes with it: `ParseError.range`,
`file.Error.already_exists`, `crypto.Error.forged`. A string or a
test's expected output that says the old name is the writer's to
change.

## Constants, not calls

A fixed value of a type is a constant, read with no call, as `Int.max`
is. Each call is rejected with the exact fix that deletes its
parentheses, and the check reads it as the constant
(`constant.call`).

| 0.6 | 0.7 |
|---|---|
| `Float.nan()`, `Float.inf()`, `F32.nan()`, `F32.inf()` | `Float.nan`, `Float.inf`, `F32.nan`, `F32.inf` |
| `time.Duration.min()`, `time.Duration.max()` | `time.Duration.min`, `time.Duration.max` |
| `datetime.Date.min()`, and `max()` of `Date`, `Time`, `DateTime`, `Timestamp` | `datetime.Date.min`, … |
| `datetime.TimeZone.utc()` | `datetime.TimeZone.utc` |

A program's own object may declare one the same way, `pub origin =
Point(x: 0, y: 0)` in its body, read `Point.origin`. A read is a call
with no arguments: each makes a new value, so `Point.origin.x = 5` is
rejected, and `p = Point.origin` then `p.x = 5` writes `p` alone.

## Text is UTF-8

A `String`, a `?String`, and a `Static` hold UTF-8, and 0.7 rejects
what would put other bytes in them, so that 0.8's UTF-8 String needs no
second migration. Bytes are a `[]U8`, a `[N]U8`, or a `List[U8]`, and
`String.from_utf8(bytes)` is the one way they become text: a new String
of a copy of them, or the error `TextError.utf8`.

| 0.6 | 0.7 | Fix |
|---|---|---|
| `"caf\xc3\xa9"` | `"caf\u{e9}"` | exact (`utf8.escape`): the run's bytes are UTF-8, written as its runes |
| `"\xff"`, `"\xe2\x82"` as text | bytes: `b: [1]U8 = "\xff"`, a `List[U8]`; inside `raw`, text may still hold them | `MANUAL` (`utf8.escape`) |
| `!t.push(34)`, `!t.push('"')` | `!t.append("\"")` | exact (`utf8.push`) for an ASCII constant |
| `!t.push(b)` of any other byte, `!t.push[U8](b)` | `!t.append(...)` of text, `!t.append_rune(r)`, or the bytes in a `List[U8]` then `String.from_utf8` | `MANUAL` (`utf8.push`) |
| `!t.push[T, e](v)`, `!t.push(v, keep: k)` | the bytes in a `List[U8]` then `String.from_utf8`, or, where the code keeps the String UTF-8 itself (an encoder of ASCII), the `push` in `raw` | `MANUAL` (`utf8.push`) |
| `for b in s`, `for k, b in s` of a `?String` or `Static` `s`, a name or a literal | `for i in 0..s.len` whose body starts `b = s[i]` (`for k in 0..s.len`, `b = s[k]`) | exact (`utf8.loop`) |
| `for b in ?t` of a String, `for b in f()` | `for c in s.chars()`, `for r in s.runes()`, or the bytes: `for i in 0..s.len` with `s[i]`, or `s` passed where a `[]U8` goes | `MANUAL` (`utf8.loop`) |
| `extern fun f() -> ?String` (C) | a C function gives bytes: `String.from_utf8` makes them text | suggestion (`utf8.extern`) |
| `$embed("x.bin")` of a file that is not UTF-8, as text (0.7.1) | `$embed` written where bytes go: the argument of a `[]U8` parameter, or `!xs.extend_from_bytes($embed("x.bin"))` into a `List[U8]` or a List of records; or the `$embed` inside `raw` | none: the error names the file and its first byte that is not UTF-8 |
| `s[a..b]` with `a` or `b` inside a rune | panics, in every build mode: "slice of text at byte N, inside a rune" | none: the check runs as the program does |

Unchanged: `s[i]` reads a byte, a `U8`, for good, and `s.len` counts
bytes. A `?String`, a `Static`, or a String (`?t`) passes where a `[]U8`
parameter goes, to a call that keeps no view of it (its result and its
write views hold none). A byte escape past `\x7f` stays where a `U8` or
a `[N]U8` goes (`ESC: U8 = "\x1b"`, `b: [2]U8 = "\xff\xfe"`), and
inside `raw`, the checker's boundary, text may hold any bytes: its
escapes, `push`, and `for b in s` are allowed there, and its slices of
text are not checked for runes (a fuzzer's or a decoder's test that
feeds bytes that are no text puts them in `raw`). Since 0.7.1 the
text must be UTF-8 again as it leaves `raw`, as Rust's `unsafe` must
leave a `str` UTF-8, and a debug build checks what it can see of it
([SPEC, Strings](../SPEC.md#strings) lists what it does not), panicking
"text leaving `raw` is not UTF-8 (byte N)" after the block's
`file.rig:line:column`; a release build does not check. Text that is
not UTF-8 stays in a `List[U8]` or a `[]U8`, or inside `raw`; a byte
search for a rune's first byte is `text.find_any` of the rune itself
(`find_any["\n\u{2028}"]`, not `"\n\xe2"`), a byte test at an offset is
`s.starts_with(p, at: i)`, and binary records go in a `List[U8]`, grown
with `resize` and written with `write[T, e](at, v)`, or appended to with
`push[T, e](v)`. A continuation byte, `0x80` to `0xbf`, alone in
`find_any`'s set, as `raw` can write one, now never matches. Text that
is not UTF-8 and leaves anyway breaks the contract, never memory safety.
Outside `raw`, every operation on such text stays memory-safe: `runes()`
reads each bad byte as U+FFFD,
`chars()` as a char of its own, and a slice whose end falls on a byte
that continues a rune panics, as in UTF-8 text, except at an end the
compiler proved a rune boundary, which a release build does not test
(a debug build panics there, saying the text holds bytes made in
`raw`). Every slice still checks its bounds. The standard
library keeps writing and walking bytes where it keeps text UTF-8, and
its I/O (`file.read`, `os.args`) gives text as it reads it until 0.8.

After migrating, run your tests. Binary data kept in a String (records
read back by offset, as Trig's prebuilt reader did) compiles as before,
but a slice of it that does not fall on a rune boundary now panics at
run time, "slice of text at byte N, inside a rune", and, since 0.7.1,
a debug build may panic as the `raw` block that wrote it ends. Hold
such data as a `[]U8` or a `List[U8]`. An embedded
file is text, checked to be UTF-8 when the program is compiled (0.7.1),
but where bytes go: binary data a program embeds is read into a
`List[U8]` or a List of records with `extend_from_bytes($embed(path))`,
or passed as `$embed(path)` where a `[]U8` parameter goes; inside
`raw`, an `$embed` is not checked.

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
floats elsewhere, becomes `biggest[T: Copy + Num]`, by hand.

A copy is found by the
ownership check, which runs after the types are clean, so its `Copy`
comes in a later round of the loop. A parameter with bounds already
gets the missing ones added in order, `[T: Copy + Num]`.

A generic type a body makes at its type parameters, by a constructor
(`Box(v: x)`) or named in an expression (`Wrap[T].mk()`), meets that
type's bounds by the body's: with `obj Box[U: Print]`, `sub boxed[T](x:
?T)` making `Box(v: x)` needs `[T: Print]` (fix-it `bounds.write`). 0.6
did not check this even in a `pub` generic, so such a body may need a
bound it did not.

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

## std's deferred renames

0.6 kept 0.5's names for some of std's methods, fields, and functions
for one more release; 0.7 renames them. Each old spelling is a fix-it,
and each exact one is checked as its new name, so one run of the
script gives every fix.

| 0.6 | 0.7 | Fix-it |
|---|---|---|
| `m.has(k)`, `s.has(x)` (Map, Set, HashMap, HashSet, shared.Map) | `m.contains(k)`, `s.contains(x)` | exact |
| `!m.take(k)` (Map, HashMap) | `!m.remove(k)`, the value as `V?` | exact |
| `!s.take(x)` (Set, HashSet), a `K?` | `!s.remove(x)`, a `Bool`: whether it held `x` | exact where the value is discarded, else a suggestion |
| `m.at(i)` | `m.entry_at(i)` | exact |
| `!xs.insert(i, x)`, `!xs.remove(i)` | `!xs.insert_at(i, x)`, `!xs.remove_at(i)` | exact |
| `!xs.keep(n)`, `!xs.fit()` (a `Cell[List[T]]`'s `keep` too) | `!xs.truncate(n)`, `!xs.shrink_to_fit()` | exact |
| `!xs.copy(src)` (a List, an array, a slice) | `!xs.copy_from(src)` | exact |
| `xs.prepend(x)` on a List | `!xs.unshift(x)` | exact |
| `!s.add(a, ...)` on a String | `!s.append(a, ...)` | exact |
| `a.max(b)`, `a.min(b)`, `x.clamp(lo, hi)` | `max(a, b)`, `min(a, b)`, `clamp(x, lo, hi)` | exact |
| `b.not()` on a `Bool` | `not b` | exact |
| `x.not()` on an integer or a mask | `x.bit_not()` | exact |
| `text.parse_int(s, base: b)`, `text.parse_float(s)` | `Int.parse(s, base: b)`, `Float.parse(s)`, with no `use` | exact |
| `text.ParseError`, `bigint.ParseError` | `ParseError`, the prelude's, named with no module | suggestion |
| `text.cut(s, sep)`, a `Cut` with `before` and `after` | `s.split_once(sep)`, two results: `if s.split_once("=") as k, v`, `k, v = s.split_once("=") ?? return` | suggestion |
| `utf8.Decoded`'s `size` | `len` | exact |
| `file.Stat`'s and `file.Entry`'s `link` | `is_link` | exact |
| `http.Response`'s `type` (its constructor's too) | `content_type` | exact |
| `doc.next(i)` (std.json) | `doc.after(i)` | exact |
| `!r.next()` (std.random) | `!r.u64()` | exact |
| `d.times(n)` (a `Duration`) | `d.mul(n)` | exact |
| `blake2s.Hasher`'s `add` and `done` | `update` and `finalize` | exact |
| `Map[K, V].new()`, `Map[K, V].new(capacity: n)`, the same of a `Set` | `Map[K, V]()`, `Map[K, V](capacity: n)`: a type call; `Map(capacity: n)` takes its type arguments from the type expected, as `Map()` does, and so does a call through an alias | exact |
| `shared.Map[K, V].new(capacity: n)` | `*shared.Map[K, V](capacity: n)`, the type call under the `*` that makes the handle | exact |
| `text.parse_bool(s)` | `Bool.parse(s)`, with no `use` | exact |
| `utf8.rune_size(s, i)` | `utf8.rune_at(s, i).len`, which is 1 for a bad byte and 0 at `s.len`, where `rune_size` gave `none` | suggestion |
| `!s.batch(on)` on a `net.Stream` or `net.Writer` | `!s.set_no_delay(not on)` | exact |
| `l.port()` where an `Int` is expected | `Int(l.port())`: the port is a `U16` | exact |
| `l.port() * 1000`, arithmetic on the port | `Int(l.port()) * 1000`: arithmetic on a `U16` is `U16` arithmetic, which panics past 65535, and no error says so | by hand |
| `bigint.from_int(n)`, `bigint.BigInt.from_int(n)` | `bigint.BigInt(n)` | exact |
| `a.to_float()`, `a.clone()`, `a.text()` of a BigInt | `Float(a)`, `+a`, `String(a)` (a BigInt prints in base 10) | exact |

`if text.cut(x, "sep") as c` whose block reads only `c.before` and
`c.after` is exact: it becomes `if x.split_once("sep") as before,
after`; any other use of `text.cut` stays a suggestion.

`split_once` panics on an empty separator, where `text.cut(s, "")` gave
`""` and `s`. A binding of its two results names both; one the body
does not use is discarded there, `_ = after`, or in a plain binding is
`_`: `_, v = s.split_once("=") ?? return`.

New in 0.7, with no old spelling: a List's `!xs.shift()` (the first
element, as `T?`), `!xs.unshift(x)`, and `!xs.retain(f)`; a String's
`!s.truncate(n)` (on a char boundary), `s.trim_prefix(p)`, and
`s.trim_suffix(x)`, which give the text unchanged where `text.strip_prefix`
and `text.strip_suffix` give `none`.

## A name a header binds is kept by a `?`

When a header reads an owned value with no `?`, the names it binds are for
use: to keep one, or a part of one, write the `?` there (`best = ?line`) or
on the header (`for line in ?text.lines()`). The header is a `for`, a
`match`, a `matches`, or an `if` or `while ... as`. Through 0.7.1 these kept a
view with no mark, and each is now an error with an exact fix:

```rig reject
sub main()
  text = String("a:b\nccc")
  best: ?String = ""
  seen: List[?String] = List()
  for line in text.lines()
    best = line
    !seen.push(line)
  if text.split_once(":") as key, _
    best = key
  print(best, seen)
```

```error
`line` is for use: the `for` that binds it reads `text` with no `?`; to keep it in `best`, write `?line`, or `for line in ?text.lines()`
```

```rig
sub main()
  text = String("a:b\nccc")
  best: ?String = ""
  seen: List[?String] = List()
  for line in ?text.lines()
    best = line
    !seen.push(line)
  if text.split_once(":") as key, _
    best = ?key
  print(best, seen)
```

```output
a ["a:b", "ccc"]
```

The fix loop writes the `?` at each keep: on code that is already 0.7's,
run `tools/migrate-0.7.py --once-steps=off --apply PATH`: the `loops` step
would turn `for i, x` back into `for x, i`, and on a first run it holds
only the files `rig check` shows are 0.7's (`READS-0.7`, above), not
every one. Where a loop keeps several, one
`?` on its header reads better; both make the same program. The header's `?`
compiles in 0.7.1 too, so a program that must build with both is marked
there. ([SPEC, Names a header binds](../SPEC.md#names-a-header-binds))

## The keeps 0.7.4 let stand bare (0.7.5)

0.7.5 asks for the same `?` in four places 0.7.4 missed: a text element a
chain's `find`, `min`, `max`, `min_by`, or `max_by` gives over an owner
(`if xs.find(f) as v` of an `xs: List[String]`, kept as `k = v`), a part
of a call's view of an owner kept in a name declared before the header
(`match pass(xs)[0]` with `v => k = v`), a `!` header's name as a branch
of a value that is a read view (`keep = if !op as v` with `v` and `else
?dp`), and a header over a name another header bound that owns what it
took (`if mko() as v0`, `while !xs.pop() as v0`, `for v0 in <xs`) or is a
write view (`if !o as v0`, `for v0 in !xs`), with `match v0` or
`v0.find(f) as w`. Each is an error with an exact fix, and the program
with the `?` emits the same Zig. Over a read view (`@xs` in a `?@` method,
`qb.xs` of a `qb: ?Box`, `pass(vw)[0]` of a `vw = ?xs`) the names are read
views and need no mark.

```rig reject
sub main()
  xs = List[String]()
  !xs.push(String("alpha"))
  k: ?String = "none"
  if xs.find(|q| q.len > 2) as v
    k = v
  print(k)
```

```error
`v` is for use: the `as` that binds it reads `xs` with no `?`; to keep it in `k`, write `?v`, or `?xs.find(|q| q.len > 2) as v`
```

```rig
sub main()
  xs = List[String]()
  !xs.push(String("alpha"))
  k: ?String = "none"
  if xs.find(|q| q.len > 2) as v
    k = ?v
  print(k)
```

```output
alpha
```

`tools/migrate-marks.sh --apply PATH` writes each `?` these errors
offer (the fix loop of `tools/migrate-0.7.py`, with `--once-steps=off`
and only the rules `view.kept` and `view.returned`); without `--apply` it
prints the diff. The marked program also builds with 0.7.4.

## Joins (0.7.6)

Two joins change. A binding whose every leaf is a read view written `?`
keeps the view, as `?(...)` over the join does, so the place it views
is loaned while the name is used:

```rig reject
sub main()
  oi: Int? = 7
  k = ?oi ?? ?0
  oi = 4
  print(k)
```

```error
cannot reassign `oi` while a read view of it is still in use
```

To copy the value out, as 0.7.5 did, drop the `?`s: `k = oi ?? 0`.

A write view bound inside a branch and given as a join that meets as a
read view is written `?`: `w = !dp` then `?w`, not `w`. The error offers
the fix (`` a view of `w` is kept here, so it is written `?w` ``), and
the marked program emits the same Zig. Neither change touched std, the
docs, examples, bench, Trig, loco, or test/views.

Newly accepted: a string literal beside values made there and no place
is text of its own, so `u = <s if c else "lit"` and `k = mk() if c else
"lit"` bind a `String`, as `u: String = <s if c else "lit"` does (and
emit the same Zig); 0.7.5 rejected them with "incompatible types".

## A loop's header temporary (0.7.6)

A loop over a part of a value its header makes walks that value in
place, and the value ends with the loop, so a view of an element is not
kept past it:

```rig reject
obj Pt
  x: Int
  y: Int

obj Path
  pts: [2]Pt

fun mk() -> Path
  Path(pts: [Pt(x: 1, y: 2), Pt(x: 3, y: 4)])

sub main()
  z = Pt(x: 0, y: 0)
  last = ?z
  for p in mk().pts
    last = ?p
  print(last.x)
```

```error
a view of the temporary `mk()` outlives the loop, which drops it at its end
```

The same holds for a view returned, stored in a field or a List,
given to a `keeps` call, or left with by `break`. Bind the value to a
name first, `path = mk()`, then `for p in ?path.pts`, or keep a copy,
`last = +p` of a `last: Pt`. 0.7.5 (and, in a generic body, 0.7.2 on)
accepted these and kept a pointer into the header's temporary. Nothing in
std, the docs, examples, bench, or Trig changes.

## A `for` names its variable, or writes `_` (0.7.10)

A `for` with no variable is a loop over a range written there, which
repeats its body: `for 0..8`, `for a..=b`, `for (0..8)`. Over anything
else it is an error now, since `for xs` read as a loop whose variable
was forgotten. Write `_`; the loop means the same:

| 0.7.9 | 0.7.10 | Fix |
|---|---|---|
| `for 0..8` | `for 0..8` | no change |
| `for xs`, `for ?xs`, `for <xs` | `for _ in xs`, `for _ in ?xs`, `for _ in <xs` | exact (`loop.unnamed`) |
| `for !it` | `for _ in !it` | exact (`loop.unnamed`) |
| `for (0..8).reverse()` | `for _ in (0..8).reverse()` | exact (`loop.unnamed`) |

`tools/migrate-bare-for.py PATH...` lists the loops to change in `.rig`,
`.rig.test`, and `.rig.tmpl` files and the `rig` blocks of `.md` files,
and `--write` changes them; a second run finds nothing. Nothing in std,
the docs, examples, or bench wrote the form.

## A `?` on a part of a value a loop's header makes (0.7.10)

A loop takes a value its header makes, so a `?` on a part of one did
nothing where the value copies. It is rejected now, as it was where the
value owns something. Remove the `?`; the loop means the same:

| 0.7.9 | 0.7.10 | Fix |
|---|---|---|
| `for x in ?mk().xs` | `for x in mk().xs` | exact (`loop.made_part`) |
| `for x in ?[a, b][0]` | `for x in [a, b][0]` | exact (`loop.made_part`) |

To keep a view of an element past the loop, bind the value to a name
first: `t = mk()`, then `for x in ?t.xs`. A `?` on a place, on a view a
call returns (`?first(?ls)`), on a method's self (`?t.rows().xs`), or on
a whole value made there that copies (`?[1, 2]`) needs no change. Nothing
in std, examples, or bench wrote the form.

## A write view an associated type gives is not stored (0.7.10)

A write view (`!T`) is a parameter, a result, or a local, and never part of a
value. That now holds for a field whose type is an associated type too, at a
type that gives write views:
`` `H[X]` would store a write view: its field `x` holds `M.Item`, which is
`!String` here ``. Every read of such a field gave one more write view of the
same value.

| 0.7.9 | 0.7.10 |
|---|---|
| `obj H[M: Mk]` with `x: M.Item`, and `h = H[X](x: !a.make())` | hold what gives the item, `m: M`, and call `!h.m.make()` where the item is used; or use it as a local, `y = !a.make()` |
| `*(!m.make())` in a generic body | the item itself |
| `[M: Mk, M.Item: Clone]`, used where the `Item` is a `!T` | pass the item on with `<`; a generic that clones is for owners and read views |

## A generic that names or makes a `Signal[T]` states `T: Copy` (0.7.8)

A Signal's value copies, so a generic with a `Signal` of its type
parameter in its signature, its fields, or its body writes the bound:
`fun mk[T: Owned](v: T) -> *Signal[T]` is `fun mk[T: Copy + Owned](v:
T) -> *Signal[T]`. It needs none where its surroundings already establish
that `T` copies: where another type in the signature or fields has the
bound (`obj Hub[T: Copy]`, so `fun f[T](h: ?Hub[T], s: ?*Signal[T])`), or
inside `if $plain(T)`. The error gives the bounds to write, and its fix
(`bounds.write`) writes them, so `tools/migrate-0.7.py` applies it where
it is exact; on a `pub` declaration it is a suggestion. `Cell[T]` asks
for no bound: a Cell may hold an owner.

A Signal of an owner was always rejected, so an instance that makes or
reads one works as before. One kind of program changes by hand: a generic
type used at an owner, `Bag[String]`, where only a method names
`Signal[T]`, or a type that holds one, and that instance never calls it.
The bound goes on the type, so `Bag[String]` is now rejected. Make that
method a function beside the type, `fun sig[T: Copy](b: ?Bag[T]) ->
(*Signal[T])?`, and the type needs no bound.

## A `print`, `eq`, `order`, or `hash_into` under a bound needs its API on the header (0.7.10)

`print(s)`, `==`, `<`, and hashing call a type's own method only where
its header names the API. A method with the very signature the API fixes,
declared under a bound on a type whose header does not name it, was
passed by without a word, and is now an error:

```rig reject
obj Stack[T]
  x: T

sub Stack[T: Print].print(?@, out: !Printer)
  !out.value(@x)

sub main()
  print(Stack(x: 1))
```

```error
name it on the header, with the method's bounds, `obj Stack[T: Print]: Print`, and declare it as `Stack[T].print`, or rename the method
```

Write what the error gives, and `print(s)` runs the method, so what the
program prints changes to what the method says. The bound is then the
whole type's: a `Stack` of a type that cannot be printed is rejected.
Where the program needs one, rename the method and call it by its name.

## A view is tracked in generic code, calls, and closures (0.7.9)

Each kind of program below could read memory that was no longer valid
([advisory](advisories/2026-12-23-generic-and-called.md)), and is now an error.

| 0.7.8 | 0.7.9 |
|---|---|
| in `go[T: Keeps](x: T)`: `s = text()`, then `!h.a.keep(?s)` with `h.a` a `T`, used at a type that holds a view | store it before the call, `!x.keep(?s)`, then `go(<x)`; or let the type own its text, `v: String` |
| `Hold[M](it: ?m.make())` returned from the function that declares `m` | declare `m` where the value is used, or give `M` an `Item` that owns |
| `Cell[?String].set(!c, ?s)` | a `Cell[String]`, and `!c.set(+s)` |
| `Map[String, W].update(!m, \|k, w\| w.v = k)`, with `v: ?String` | `v: String`, and `!m.update(\|k, w\| w.v = String(k))` |
| `f = \|!p\| !p.slot.put(?p.text)` | let the field own its text: `v: String`, and `@v = String(v)` in `put` |
| in `enum E[X]`: `sub fill(?@, slot: !Slot, v: ?String)` with `!slot.put(v)` | `sub fill(?@, slot: !Slot, v: ?String) keeps v` |

For a generic body, the error names the instance and the line:
`` `go[S]` breaks a rule in the generic body, where `T = S` can hold a
view ``. Three more ways out work where the first does not fit:

- keep the view in a field of the holder's own, `!h.ss.push(?s)`, not in
  the `T`;
- write the types out, `fun go(x: S)`. The compiler then tracks each view,
  and accepts the body where it is safe;
- use the generic at a type that holds no view. Such an instance is
  accepted as before.

Having the caller pass the view, `go(<x, ?s)`, does not help.

**Some safe programs are refused too,** where the compiler cannot see that
they are safe. Each of these ran clean on 0.7.8:

| Refused in 0.7.9 | Write |
|---|---|
| `m = Map[?String, G]()`, then `s = text()` and `!m.put(?s, <g)`, used at a `G` with a `drop` body that may read a view: "`s` is dropped before `m`" | `s` before `m` |
| the same with an object of your own that has a field of type `T` beside a `List[?String]`, and `!h.ss.push(?s)` | `s` before `h` |
| the same with an object that holds only views of its `T`, `vs: List[?T]`, and `!h.vs.push(?x)` | `x` before `h` |
| a value read through a function on a local holder: `h = Ref(r: b)`, `w = get(?h)`, `!out.push(+w.v)` | read it from the parameter, `!out.push(+b.v)`, or from the holder's field, `w = h.r` |
| a method that returns what a function in a field gives, `@f(p)`, and says only `from p` | `from @, p`, and `r = ?h.g(..)` at a call whose result is kept |

The last is refused only at a `T` that can hold a view; with its types
written out it always was.

**Some safe generic methods are refused,** in `add List[T]: Go` and in an API's
default. The check was too strict there. 0.7.10 accepts them; in 0.7.9 the
same method on the object itself is accepted.

| Refused in 0.7.9 | Write |
|---|---|
| in `add List[T]: Go`, `fun go[I: Iter](!@, u: !I)` that holds an item of `u` while it takes the next, `y = (!u).next()` and then `(!u).next()`: "cannot change `u` while a read view of it is still in use" | `[I: Iter, I.Item: Owned]`, in the API and in the method, where the items hold no view. For any items, put the body in a generic function, `fun two[I: Iter](u: !I)`, and call it, `two(!u)` |
| the same in an API's default | the same bound, in the API, where the items hold no view. For any items, put the body in a generic function, or write the method on the object itself |
| a default with a type parameter of its own, `fun go[U](?@, u: U)`, whose body keeps a view in, or holds past a change, a value of a generic type, as where it copies `Self`, `x = +@`, and lets a call keep a view in `x` | the body in a generic function that the default calls, `work(?@, <u)`; or the method on the object itself; or `Owned` among the APIs that the API builds on, `api Go: Keeps + Clone + Owned`, where the types hold no view (an addition then needs it too, `add List[T: Copy + Owned]: Go`). `Owned` on `U` helps only where the value has the type `U` |

**A default that no code calls** can still refuse a type. That is so where it
makes a `Table[Item, 10]` or `Table[Self, 10]` and the type in it has no default
value: "`GivesH.ok` instantiates `Table[H, 10]`". Make that default a generic
function, `sub table[G: Gives](g: !G)`, which is checked only where it is
called. An API object, `g: ?{Gives} = ?x`, holds all the methods of its API, so
it is refused where any of them cannot work at the type of `x`. Call the methods
on `x` itself.

**A method of an addition or a default is asked what its body needs of its
type** where it is called directly, through a bound, through an API object, and
through a function value or a closure. A call through an API object,
`g: !{Gives} = !xs`, of a method that `add List[T]: Gives` adds is an error now
where the call on the value itself, `!xs.give()`, always was. A default of an
API is asked the same of its `Self` and its associated types. The error names
the type and the line in the body. Use the generic at a type that fits, or
state the need as a bound, so that the error comes where the type is given:
`T: Num` where the body makes values from bytes, and `T: Owned` where a `T` may
hold no view. `Owned` does not cover every need: a `*Cell[Int]` is `Owned`, and
yet it cannot be frozen, since what it holds changes.

## A method has its API's bounds on an associated type (0.7.9)

A method that meets an API has the API's compile-time parameters, with the
same bounds. The compiler now asks that of an associated type's bounds too:
`` `P.go` bounds `U.Item` by `Copy`, but `Go` declares
`go[U: Source](?@, u: !U) -> Int` ``. Without it, a call through the API could
copy a value that cannot be copied
([advisory](advisories/2026-12-23-generic-and-called.md)).

| 0.7.8 | 0.7.9 |
|---|---|
| the API has `go[U: Source]`, the method `go[U: Source, U.Item: Copy]`, and the body copies an item | `U.Item: Copy` in the API, in every method that meets it, and in each generic function that calls it: `fun run[X: Go, U: Source, U.Item: Copy](x: ?X, u: !U) -> Int` |
| the same, and the body copies none | `go[U: Source]` in the method |
| the API has `go[U: Source, U.Item: Copy]`, the method `go[U: Source]` | the API's brackets in the method |

Such a program is refused also where it is safe, because each type it is used
with meets the bound. The order of the bounds does not matter, nor does the
parameter's name.

## C data needs `raw` (0.7.9)

A name `extern name: T` declares is C's variable, which Rig cannot check.
Any use of it outside a `raw` block is now an error, as a call to a C
function always was. Indent the statement under `raw`, or give safe code
the value from a function:

```rig
extern optind: I32

fun next_index() -> I32
  raw
    optind

sub main()
  print(next_index())
```

```output
1
```

Inside `raw` too, a view of C data is only a call's argument or self, where
the call keeps no view of it and gives none back: `inc(!optind)` is accepted.
A view in a name, in a value, returned, or given to a task is an error now.
Copy the value and view the copy; to change C's value, do it in `raw`, with
`optind += 1` or `swap`:

| 0.7.8 | 0.7.9 |
|---|---|
| `v = ?optind` | `v = optind` |
| `!xs.push(?optind)` | `n = optind`, then `!xs.push(?n)` |
| `fun index() -> !I32` that returns `!optind` | `sub set_index(n: I32)` that does `_ = swap(!optind, n)` in `raw` |

## What a temporary views lasts until its `drop` body runs (0.7.8)

A value made within a statement is dropped where the statement ends, and
its `drop` body may read what it views. Two places where that was not
checked now are: a part of a statement that runs only sometimes (the
right side of `and`, `or`, or `??`, a value of a one-line `if`, a one-line
`catch` handler), and the last value of a function or a closure. The
error names the value that goes too soon. Bind that value to a name
first, or write the part as an indented block and bind the holder in it:

| 0.7.7 | 0.7.8 |
|---|---|
| `print(yes(k) and !mkh().keep(?mk(1).t) > 0)` | `m = mk(1)`, then `print(yes(k) and !mkh().keep(?m.t) > 0)` |
| `print(!mkh().keep(?v.t) if first() as v else 0)` | `n = if first() as v`, with `h = mkh()` and `!h.keep(?v.t)` in it, `else` with `0`, then `print(n)` |

Only a value whose `drop` body reads a view it holds is affected. Each
such program could read memory that was no longer valid
([advisory](advisories/2026-12-22-branch-temporary.md)), but for one
kind: where a `defer` or `errdefer` changes what such a value views and
the statement leaves the function, the program was safe and is rejected
too. Bind the value to a name in a statement before. Nothing in std,
the examples, bench, or Trig used one.

## A value is dropped before what it views (0.7.8)

A scope drops its values the last declared first. A value whose `drop`
body reads a view, and a task given one, must be declared after what it
views. Two places where that was not checked now are: deferred code that
leaves a scope inside it (`break`, `continue`, `return`) or gives a name a
new value, and a value moved on some paths only. Declare what is viewed
first:

| 0.7.7 | 0.7.8 |
|---|---|
| `h = mkh()`, `s = text()`, `!h.keep(?s)`, then `hand(<h) if k > 0` | `s = text()`, `h = mkh()`, `!h.keep(?s)`, then `hand(<h) if k > 0` |
| `h = mkh()`, `defer h = mkh()`, `s = text()`, `!h.keep(?s)` | `s = text()`, `h = mkh()`, `defer h = mkh()`, `!h.keep(?s)` |
| in a `defer`'s loop: `h = mkh()`, `s = text()`, `!h.keep(?s)`, `break` | `s = text()`, `h = mkh()`, `!h.keep(?s)`, `break` |
| in a `defer`'s loop: `s = text()`, `defer print(s)`, `<s`, `break` | `s = text()`, `print(s)`, `<s`, `break` |

A value moved in one branch can also be dropped in the other: `hand(<h)`
in the `if`, `<h` in the `else`. Each such program could read memory that
was no longer valid ([advisory](advisories/2026-12-22-deferred-and-moved.md)), unless the paths
that keep the value never run; the compiler rejects those too.

## `task.select` takes named arms alone (0.7.7)

An arm that gives a function, a closure, a closure's view, or a
function's name, is rejected. Each arm is named, and a `match` on the
select's value runs the winner's body in the enclosing scope:

| 0.7.6 | 0.7.7 |
|---|---|
| `x = task.select((!a).on_recv(\|v\| f(v)), (!b).on_send(<s, \|\| 0))!` | `x = match task.select(a: !a.on_recv(), b: !b.on_send(<s))!` with the arms `.a(v) => f(v)` and `.b => 0` |

```sh
python3 tools/migrate-select.py --dry-run src/   # what it would change
python3 tools/migrate-select.py src/             # rewrite in place
```

It prints each file it changes, and `MANUAL path:line` with the reason
for a select it leaves: a closure over several lines, a copy captured in
(`|+k, v|`) that another arm names, a `catch` after the select, a select
in an expression. Of those, move each closure's body into its `match`
arm by hand; a capture goes, since the body reads the scope itself. A
failure in a body (`f(v)!`) leaves the function that holds the `match`,
where a `catch` after the old select caught it: put the `match` in a
function of its own and `catch` its call. Nothing in std, the docs,
examples, bench, Trig, or loco used the old arms.

## An owner a value gives away is marked (0.7.7)

An owner declared inside a value and named with no mark on the left of
`??` or before `?`, or given by a `raw` block's last line, now needs
`<` to move it or `+` to clone it; the error names both. 0.7.6 accepted
it and could free what the result still used
([advisory](advisories/2026-12-22-fallback-owner.md),
[advisory](advisories/2026-12-22-raw-block-value.md)). Nothing in std,
the examples, bench, or Trig changes.

## `os.exit` never returns

From 0.7.2, `os.exit` is declared `-> Never`
([SPEC §17](../SPEC.md#functions-that-never-return)), so a call of it ends
its path as `panic` does.

- **Code after it in its block** never ran, and is an error. The script
  deletes it, such as the `0` that gave a function its value
  (`os.exit(2)`, then `0`).
- **`defer os.exit(n)`** is an error, as `defer panic(...)` is: it ended
  the program in the middle of leaving a scope. Call it where the scope's
  work is done, or return the status from `fun main() -> Int`.
- **An `os.exit` whose value was used as a statement's** (`_ = os.exit(1)`,
  `ok or os.exit(1)`) stands as a statement, or as a branch's value.
- **A type, an API, or a type parameter named `Never`** takes another
  name.

## Errors: context fields, open sets, `matches`

std's error members carry the context to act on: each of `file.Error`
has `path: String`, each of `net.Error` `address: String`, and each of
`json.Error` keeps `at` and gains `line` and `column`. std's sets
are `open error`: a later version may add members and fields, so a
`match` on one ends with `_`, and its fields bind by name. std's
functions declare their sets (`file.Failure` is `file.Error |
task.Error`), and `e == E.name` is `e matches E.name`.

| 0.6 | 0.7 | fix |
|---|---|---|
| `e == file.Error.not_found` | `e matches file.Error.not_found` | exact (`error.matches`) |
| `e != .range` | `not e matches .range` | exact (`error.matches`) |
| `(o ?? b) == E.x`, an error that moves | `(+o ?? +b) matches E.x`: a `match` takes a value made there, and `==` only read them | exact (`error.matches`) |
| `e == E.x`, `E` a closed set of one member | `true` (`!=`: `false`): `matches` rejects a test that always holds | `MANUAL` (`error.matches`) |
| a statement `match e` over an open set's members, no `_` | the same with `_ => pass` last | exact (`match.open.pass`) |
| a `match` whose value is used, no `_` | add `_ => value` | `MANUAL` (`match.open`) |
| `.refused(a)` on an open member with one field | `.refused(address: a)` | exact (`pattern.open_by_name`) |
| `file.Error.not_found` with no fields, `json.Error.eof(at: 5)` | each field named, `file.Error.not_found(path: root)`, `json.Error.eof(at: 5, line: 1, column: 6)` | `MANUAL` (`error.fields` names the fields) |
| `file.Error.not_found(p)`, an open member built by position | `file.Error.not_found(path: p)` | exact (`error.open_by_name`) |
| `a = e`, `e` a `json.Error` (its `at` made it copy) | `a = <e` where nothing reads `e` after, `a = +e` where something does | `MANUAL` (`error.moves`) |

`==` on an optional error, `e: error?`, is left as it is: `matches`
takes no optional, and `e == M` also tests that `e` holds an error.

What a program prints for a std error now shows its field,
`file.Error.not_found(path: "/etc/x")`; a test's expected output that
says the bare member is the writer's to change.

## A call that could mean an API's method or its type's own name (0.7.10)

Where `add`, or an API's default, gives a type a method under a name the
type has already, a chain's word (`sum`, `count`) and a method the
compiler gives (`abs`, `hash`) included, a call by that name alone ran
the type's without a word. It is now an error that names both:

```rig reject
api Tk
  fun sum(?@) -> Int

add List[T]: Tk
  fun sum(?@) -> Int
    1000

sub main()
  xs = List([1, 2, 3])
  print(xs.sum())
```

```error
`xs.sum()` could be a List's own `sum` or `Tk.sum`, which `Tk` adds; write `List.sum(xs)` or `Tk.sum(xs)`
```

Such a call mostly ran the type's own before: `List.sum(xs)` still does,
and `Tk.sum(xs)` calls the API's. In two places it ran the API's: `len`
and `take` that an addition gives a `Map`, `Set`, `HashMap`, or
`HashSet`, and an API's default beside a field of its name. To keep
that, name the API: `Tk.take(!m, 1)`. Self comes first, with the sigil the
dotted call has: `!xs.push(4)` is `List.push(!xs, 4)`. Where the module
declares a `Map`, `Set`, or `Table` of its own, which hides Rig's, write
the call in another module, or rename the type. An addition's `eq`,
`order`, `hash_into`, or `print` with the signature `Eq`, `Ord`, `Hash`,
or `Print` fixes is an error too: rename the API's method.

So is a type that takes such a method as an API's default: `==` and
`print` never called it. Name the built-in API on the type's header and
write the method there, and `==` calls it:

```rig reject
api Named
  fun name(?@) -> Int

  fun eq(?@, other: ?Self) -> Bool
    @name() == other.name()

obj P: Named
  id: Int
  seen: Int

  fun name(?@) -> Int
    @id

sub main()
  print(P(id: 1, seen: 0) == P(id: 1, seen: 5))
```

```error
`P` takes `Named`'s default `eq`, with the signature `Eq` fixes, and `==` would pass it by: declare `eq` in `P`, and name `Eq` on its header
```

## A task that can fail, held by a name, is settled on every path (0.7.12)

A task that can fail holds an error until someone waits for it. So where a name holds such a task itself, or a set of them,
the program says what becomes of it on every path that ends the scope, leaves it by `return`, `break`, `continue`, or `x?`,
or writes over it. Two things still drop such a task with no message, and its error is lost:

- an error passed on with `!`: `x = other(a)!` while `y` is held. [0.7.13](#from-0712-to-0713) asks there too;
- a value that holds the task (a List, a Map, an array, an optional, a field, or an enum's payload), whenever that value drops it: at its end, when it is cleared, or when something else is written in the task's place. So `!l.clear()`, `l[0] = f(2)&`, `h.t = f(2)&`, `o = none`, and `_ = !l.pop()` lose the error too. Once it is taken out as a task by itself, by a name, a call, a loop, an `as`, a `match`, or `??`, it is asked about. Empty a List first: `for t in <l`, with `>t!` or `<t` in the body.

There are four ways to say it:

- wait for it: `>y!` passes the error on, and `>y catch -1` handles it;
- hand it on: `<y` to a call, a List, or a field, or `return y`;
- cancel it: `<y.cancel()` waits for its end, and gives its value or error;
- throw it away: `<y` as a statement cancels it, waits for its end, and drops what it gives.

A view of the task, `?y`, settles nothing. A task that cannot fail loses nothing, and is not asked about.

Every program below starts with these lines:

```rig fragment
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n
```

**One path does not wait.**

```rig reject
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub go(n: Int)
  y = f(1)&
  if n > 0
    print(>y catch -1)
  print("left", n)

sub main()
  go(0)
```

```error
the task `y` can fail, and some path drops it where its scope ends without waiting for it, so its error would be lost there: wait for it there too, `>y!`, or throw it away there, `<y`
```

Say what happens on the other path:

```rig
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub go(n: Int)
  y = f(1)&
  if n > 0
    print(>y catch -1)
  else
    <y
  print("left", n)

sub main()
  go(0)
```

```output
left 0
```

The compiler does not compare conditions. `if n > 0` and, later, `if n <= 0` are two questions to it: write one `if` with an `else`.

**A `select` with a time limit.** Where the time runs out, the task is still held.

```rig reject
use std.task
use std.time

error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub main()!
  y = f(1)&
  errdefer <y
  match task.select(done: ?y.on_end(), late: time.after(10))!
    .done => print(>y catch -1)
    .late => print("late")
```

```error
the task `y` can fail, and some path drops it where its scope ends without waiting for it
```

Make the arm a block, with `<y` and then `print("late")`. The line `errdefer <y` is 0.7.13's, for the `!`; leave it out in 0.7.12.

**A new task over an old one.**

```rig reject
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub main()
  y = f(1)&
  y = f(0)&
  print(>y catch -1)
```

```error
the task `y` can fail, and this writes over it without waiting for it, so its error would be lost: wait for it first, `>y!`, or throw it away, `<y`
```

**The same through a write view.** A view cannot wait, so the wait goes where the task is held.

```rig reject
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub again(y: !Task[Int!])
  y = f(0)&

sub main()
  t = f(1)&
  again(!t)
  print(>t catch -1)
```

```error
the task `y` views can fail, and this writes over it without waiting for it
```

**A way out: `return`, `break`, `continue`, `x?`.** Each leaves the scope that holds the task.

```rig reject
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub early(n: Int)
  a = f(1)&
  return if n > 5
  print(>a catch -1)

sub rounds(n: Int)
  for i in 0..n
    b = f(i)&
    break if i == 2
    print(>b catch -1)

sub skips(n: Int)
  for i in 0..n
    c = f(i)&
    continue if i == 1
    print(>c catch -1)

fun none_leaves(n: Int?) -> Int?
  d = f(1)&
  k = n?
  k + (>d catch 0)

sub main()
  early(0)
  rounds(0)
  skips(0)
  print(none_leaves(0) ?? -1)
```

```error
the task `a` can fail, and this `return` drops it without waiting for it, so its error would be lost: before the `return`, wait for it, `>a!`, or throw it away, `<a`
the task `b` can fail, and this `break` drops it without waiting for it
the task `c` can fail, and this `continue` drops it without waiting for it
the task `d` can fail, and this `?` drops it without waiting for it
```

Write `<a` on the line before the `return`, and so for `break` and `continue`:

```rig fragment
sub early(n: Int)
  a = f(1)&
  if n > 5
    <a
    return
  print(>a catch -1)

fun none_leaves(n: Int?) -> Int?
  k = n?
  d = f(1)&
  k + (>d catch 0)
```

**A set that is empty on one path.** The compiler asks about a set as it asks about a task, and it does not know that no task was added.
So `return if not spawned`, with the set still held, is refused as the `return` of `early` above is. Our line counter loco had this one place.
Throw the empty set away before the `return`:

```rig
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub go(n: Int)!
  kids = Tasks[Int!]()
  spawned = false
  for _ in 0..n
    !kids.add(f(0)&)
    spawned = true
  if not spawned
    <kids
    return
  got = (>kids)!
  print("waited for", got.len)

sub main()!
  go(0)!
  go(2)!
```

```output
waited for 2
```

**Two ways out that are easy to miss.** A later part of a condition fails, with the task taken out already. And an argument leaves, with
the task made for the one before it.

```rig reject
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub taken(n: Int)
  o: Task[Int!]? = f(1)&
  if <o as y and n > 5
    print(>y catch -1)

fun adds(t: Task[Int!], n: Int) -> Int
  n + (>t catch 0)

fun beside(n: Int?) -> Int?
  adds(f(1)&, n?)

sub main()
  taken(0)
  print(beside(0) ?? -1)
```

```error
the task `y` can fail, and it is dropped where this condition fails, without being waited for, so its error would be lost: ask it inside, where `y` can be waited for, `>y!`, or thrown away, `<y`
the task `f(1)&` can fail, and it is made before `n?` leaves, which drops it without waiting for it, so its error would be lost: bind `n?` to a name first
```

**A task with no name.**

```rig reject
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

fun make() -> Task[Int!]
  f(1)&

fun two() -> (Task[Int!], Int)
  return f(1)&, 2

fun look(t: ?Task[Int!]) -> Bool
  _ = t
  true

sub main()
  _ = make()
  _, n = two()
  print(n, look(?make()))
```

```error
the task `make()` can fail, and it is dropped by `_ =` without being waited for, so its error would be lost: name it, `t = ...`, and wait for it, `>t!`, or throw it away, `<t`
the task `_` takes can fail, and it is dropped at once without being waited for
the task `make()` can fail, and it is dropped where its statement ends without being waited for
```

Only `<` throws a task away: `<make()` for `_ = make()`. `_ = <t` means the same as `<t`.

**A task that a pattern takes and gives no name.** A loop that only looks, `for _ in l`, takes nothing and stays right.

```rig reject
error E
  bad

enum Held
  one(n: Int, t: Task[Int!])
  two(k: Int)

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub main()
  l = List[Task[Int!]]()
  !l.push(f(1)&)
  for _ in <l
    print("one")
  o: Task[Int!]? = f(1)&
  if <o as _
    print("some")
  h = Held.one(n: 2, t: f(1)&)
  match <h
    .one(:n) => print(n)
    .two(k) => print(k)
```

```error
the task `_` takes can fail, and it is dropped at once without being waited for, so its error would be lost: name it, `t`, and wait for it, `>t!`, or throw it away, `<t`
a task `.one(:n)` gives no name can fail, and it is dropped at once without being waited for
```

**In a generic body.** The call is refused, since only there is `T` a task that can fail. With an `Int` the same body is right.

```rig reject
error E
  bad

fun f(n: Int) -> Int!
  return E.bad if n > 0
  n

sub eat[T](x: T, n: Int)
  if n > 0
    <x
  print("eaten")

sub main()
  eat(7, 0)
  eat(f(1)&, 0)
```

```error
`eat[Task[Int!]]` breaks a rule in the generic body, where `T = Task[Int!]` is a task that can fail: `x` is dropped on some paths where its scope ends without being waited for
```

An error passed on, `other(a)!`, still drops a task that is held there, as in every release before. [0.7.13](#from-0712-to-0713) asks for it too.

## A task that writes stays where it is bound (0.7.12)

A task that may write to a value stays with the name it is bound to, in the function that has the value, so that nobody reads it before the task is done. 0.7.11 held a task to
that when it was given a `!X`, and missed a `(!X)?`.

```rig reject
obj X
  n: Int

fun some(a: !X) -> (!X)? from a
  a

fun opt(x: (!X)?) -> Int
  if <x as w
    w.n += 1
    return w.n
  0

fun start(a: !X) -> Task[Int] from a
  opt(some(!a))&

sub main()
  a = X(n: 1)
  t = start(!a)
  print(>t)
```

```error
this task holds a write view while it runs, so it stays where it is bound: `t = opt(some(!a))&`, then `>t`
```

The same goes for a field, a list, an optional, a move, and a call that takes the task, and for `x if c else y`. Start it where `a` lives and wait for it by its name, or give the task the value and take
it back. The second may go anywhere:

```rig
obj X
  n: Int

fun some(a: !X) -> (!X)? from a
  a

fun opt(x: (!X)?) -> Int
  if <x as w
    w.n += 1
    return w.n
  0

fun work(x: X) -> X
  new x = <x
  x.n += 1
  x

fun start(x: X) -> Task[X]
  work(<x)&

sub main()
  a = X(n: 1)
  t = opt(some(!a))&
  print(>t)
  u = start(<a)
  b = >u
  print(b.n)
```

```output
2
3
```

## An associated type that is a write view (0.7.12)

Where a type makes an API's `type Item` a `!X`, an item is the only view of what it came from while it lives. 0.7.11 took it for one that only
reads.

```rig reject
obj X
  s: String

api Mk
  type Item

  fun make(!@) -> Item from @
  fun name(?@) -> ?String from @

obj Z: Mk
  x: X

  fun make(!@) -> !X from @
    !@x

  fun name(?@) -> ?String from @
    ?@x.s

sub go[M: Mk](m: !M, f: sub(M.Item))
  x = !m.make()
  r = ?m.name()
  f(<x)
  print(r)

sub grow(x: !X)
  !x.s.append(" and more")

sub main()
  z = Z(x: X(s: String("text")))
  go(!z, grow)
```

```error
`go[Z]` breaks a rule in the generic body, where `M.Item = !X` is a write view, or holds one: cannot use `m` while a write view of it is still in use
```

Use the item up before you view `m`, `after`, or copy what you need before you make it, `before`:

```rig
obj X
  s: String

api Mk
  type Item

  fun make(!@) -> Item from @
  fun name(?@) -> ?String from @

obj Z: Mk
  x: X

  fun make(!@) -> !X from @
    !@x

  fun name(?@) -> ?String from @
    ?@x.s

sub after[M: Mk](m: !M, f: sub(M.Item))
  x = !m.make()
  f(<x)
  print(m.name())

sub before[M: Mk](m: !M, f: sub(M.Item))
  r = String(m.name())
  f(!m.make())
  print(r)

sub grow(x: !X)
  !x.s.append(" and more")

sub main()
  z = Z(x: X(s: String("text")))
  after(!z, grow)
  before(!z, grow)
```

```output
text and more
text and more
```

## An `errdefer` counts only where the function fails (0.7.12)

An `errdefer` runs only when the function fails. 0.7.11 counted what it assigns on some ways out that succeed too.

```rig reject
error Bad
  no

fun f(ok: Bool) -> Int!
  a = String("the text")
  v: ?String = "nothing yet"
  defer print(v)
  defer a = String("another text")
  v = ?a[..]
  errdefer v = "failed"
  return 1 if ok else Bad.no

sub main()
  print(f(true) catch -1)
```

```error
cannot reassign `a` while a read view of it is still in use
```

Where the function succeeds, `v` still views the text that `a` gives up. Let `v` own its text, `owns`, or let the `errdefer` set a flag, `flag`:

```rig
error Bad
  no

fun owns(ok: Bool) -> Int!
  a = String("the text")
  v = String("nothing yet")
  defer print(v)
  defer a = String("another text")
  v = String(a)
  errdefer v = String("failed")
  return 1 if ok else Bad.no

fun flag(ok: Bool) -> Int!
  a = String("the text")
  failed = false
  defer print("failed" if failed else "done")
  defer a = String("another text")
  v = ?a[..]
  print(v)
  errdefer failed = true
  return 1 if ok else Bad.no

sub main()
  print(owns(true) catch -1)
  print(owns(false) catch -1)
  print(flag(true) catch -1)
  print(flag(false) catch -1)
```

```output
the text
1
failed
-1
the text
done
1
the text
failed
-1
```

## A last value that is an error, in a function that gives an optional error (0.7.12)

A function that gives `(Bad?)!` can give a `Bad` as its result. With `Bad.no` as its last line, 0.7.11 checked it as the result, and the
program left with a failure. Every other `T!` rejects such a last line, and now this one does too.

```rig reject
error Bad
  no

fun f() -> (Bad?)!
  Bad.no

sub main()
  r = f() catch |e|
    print("failed:", e)
    return
  print("gave:", r)
```

```error
an error value meets `Bad?!` only as the operand of `return`: write `return Bad.no`; to give it as the result, hold it first, `x: Bad? = Bad.no`
```

A bare `.no`, as the last value or in `return .no`, is refused there too: name its set, `return Bad.no`. So is `return e` with an `e: ?Bad`, a view
of an error: write `return +e`.

An error deeper in what is returned is refused too, as in every other `T!`: `return w ?? Bad.no` with a `w: Bad?`. It failed either way. Give the
error a name first:

```rig
error Bad
  no
  why

fun f(w: Bad?) -> (Bad?)!
  e = w ?? Bad.no
  return e

sub show(w: Bad?)
  r = f(<w) catch |e|
    print("failed:", e)
    return
  print("gave:", r)

sub main()
  show(none)
  show(Bad.why)
```

```output
failed: Bad.no
failed: Bad.why
```

To do what 0.7.11's program did, and fail, write `return`. To give the error as the result, hold it first:

```rig
error Bad
  no

fun fails() -> (Bad?)!
  return Bad.no

fun gives() -> (Bad?)!
  x: Bad? = Bad.no
  x

sub main()
  a = fails() catch |e|
    print("failed:", e)
    none
  print(a == none)
  b = gives() catch |e|
    print("failed:", e)
    none
  print("gave:", b)
```

```output
failed: Bad.no
true
gave: Bad.no
```

## A method meets every API that declares it (0.7.11)

Where an API builds on two that each declare a method of one name, a type's
method was held against the one named first. It is now held against both, since
a call can come through either
([advisory](advisories/2026-12-24-two-apis-and-shared-cells.md)). So a program that
only calls through the first ran, safely, and is rejected:

```rig reject
api Either
  fun pick[T](?@, a: ?T, b: ?T) -> ?T from a, b

api Last
  fun pick[T](?@, a: ?T, b: ?T) -> ?T from b

api Both: Either + Last
  fun size(?@) -> Int

obj X: Both
  n: Int

  fun pick[T](?@, a: ?T, b: ?T) -> ?T from a, b
    a

  fun size(?@) -> Int
    @n

sub main()
  x = X(n: 1)
  a = String("first")
  b = String("second")
  print(Either.pick(?x, ?a, ?b))
```

```error
`X.pick` may give a view of `a`, but `Last.pick` does not
```

Write in the second API what the method does, here `from a, b` in `Last.pick`;
or make the method do only what both say. A function that needs only one of the two
asks for only that one in its bound, `[P: Either]`, and a type that provides `Either`
alone will do.

**Two APIs whose methods ask different `$plain` questions** cannot be met by one
method, since a call passes the answers its own API asks for. The build stops
at the method. Two ways out, for a `First.count` whose default asks
`$plain(I.Item)` and a `Second.count` whose default asks `$plain(I)`:

- Ask the same in both, and in the type's method. A question whose answer is not
  used is `_ = $plain(I)`: that line in `First.count` and in `X.count`, and
  `_ = $plain(I.Item)` in `Second.count`.
- Where the program calls through `First` only, name the two on the type's
  header, `obj X: First + Second`, and not an API built on them.

## One API's default does not give what another requires (0.7.11)

Where one API requires a method and another gives a default under the same
name, a type that provides both writes the method. Under an API that
builds on the two it depended on their order: `api C: B + A` took `B`'s
default for `A` too, and `api C: A + B` was an error. Both are now:

```rig reject
api A
  fun same(?@, o: ?Self) -> Bool

api B
  fun same(?@, o: ?Self) -> Bool
    false

api C: B + A
  fun size(?@) -> Int

obj X: C
  n: Int

  fun size(?@) -> Int
    @n

sub main()
  print(X(n: 1).size())
```

```error
`X` provides `C` but has no method `same`; declare `fun same(?@, o: ?Self) -> Bool` in `X`
```

Write the method in the type, with the default's body if that is what the
type meant. An API that declares a `type Item` of its own beside one it
takes from an API it builds on, or from `Iter`, is an error as well: drop
it, or give it another name.

## A literal that branches takes the type beside it in generic code (0.7.11)

Beside an `a: T`, a literal is a `T`. One chosen when the program runs,
`(1 if c else 2)`, was an `Int` or a `Float` there, whatever `T` was. It
is a `T` now, as in code written for one type. **No error marks a result
that changes:**

```rig
sub scaled[T: Copy + Num + Print](a: T, c: Bool)
  print(a * (0.1 if c else 2.5))

sub main()
  scaled(F32(3), true)
  scaled(3.0, true)
```

```output
0.3
0.30000000000000004
```

At `U8`, this printed `-3`, which no `U8` holds. It stops now, as the
same line written for a `U8` does:

```rig
sub less[T: Copy + Num + Print](a: T, c: Bool)
  print((1 if c else 2) * (1 if c else 2) - a)

sub main()
  less(U8(4), true)
```

```stderr exit=134
panic: integer overflow
  main.rig:2:3 in less
  main.rig:5:3 in main
```

| In the generic body | At | 0.7.10 | 0.7.11 |
|---|---|---|---|
| `a * (0.1 if c else 2.5)`, `a` is 3 | `F32` | `0.30000000000000004` | `0.3` |
| `(1 if c else 2) * (1 if c else 2) - a`, `a` is 4 | `U8` | `-3` | stops: "integer overflow" |
| `a * (255 +% 1)`, `a` is 300 | `U16` | `76800` | stops: "integer overflow" |
| `a + ((4 -\| 9) + 6)`, `a` is 1 | `U64` | `2` | `7` |
| `a + (9223372036854775807 +% 1)`, `a` is 1 | `I128` | `-9223372036854775807` | `9223372036854775809` |
| `a + ((5 -% 7) + 10)`, `a` is 1 | `U64` | `9` | refused: no `U64` is the constant |
| `a / ((255 +% 1) / 64)`, `a` is 200 | `U8` | `50` | refused: the divisor is 0 in `U8` |
| `a * (1 << 9 >> 8)`, `a` is 4 | `U8` | `8` | refused: `U8` is too narrow for the shift |
| `a + (3 if c else 300)` | `U8` | a number, or a stop | refused: `U8` cannot hold `300` |
| `a + (-1 if c else 2)`, `a + -(1 if c else 2)` | `U8` | a number, or a stop | refused: `U8` cannot hold `-1` |

At `Int` and `Float` no result changes: look at the functions with such
a literal that are called with another number type.

## An iterator's own method is called wherever it stands (0.7.10)

A type with a `next` may declare a method under a chain's word. A call of
it alone was the type's own, and the same call with more of a chain after
it was the chain's. Both are the type's own now:

```rig
obj Deck
  at: Int

  fun next(!@) -> Int?
    return none if @at == 5
    @at += 1
    @at

  fun take(!@, n: Int) -> List[Int]
    @at += n
    List([100, 100])

sub main()
  deck = Deck(at: 0)
  print((!deck).take(2).sum())
```

```output
200
```

It printed 3, the sum of the first two items `next` gives. A field that
holds a function (`map: *fun(Int) -> List[Int]`) is called the same way.

**Where the type's own method takes the same arguments, no error marks
this change: such a program compiles as before and gives another
result.** Where it does not, the call is an error about its arguments:
with an own `filter(!@, n: Int)`, `(!deck).filter(|x| x > 1)` says that
`x` needs a type. Only a type that has a `next` and a stage's name of its
own is concerned. These two searches list every declaration of such a
name, a method and then a field:

```sh
grep -rnE --include='*.rig' '(fun|sub) ([A-Za-z.]+(\[[^]]*\])?\.)?(map|filter|take|skip|zip|reverse)[[(]' .
grep -rnE --include='*.rig' '^ +(pub )?(map|filter|take|skip|zip|reverse): .*(fun|sub)\(' .
```

Of those, take the ones in a type with a `next`, and look at each call of
the name on a value of that type with more of a chain after it. To walk
the items by the chain's word there, rename the method, or write the
loop. In a function over `[I: Iter]` nothing changes: the name is the
chain's word, as before.
