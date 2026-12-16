# Rig on one page

Rig's sigils show who owns a value and who may change it. [CORE](CORE.md)
states the ownership model in full; [SYNTAX](SYNTAX.md) and
[SPEC](../SPEC.md) give every form.

**The forms first guesses miss most.** Writers new to Rig guess these
wrong more than anything else:

- Use a value without a mark. Write `?` to keep a read view. Once
  established, a read view flows naturally through subsequent reads.
  `for line in text.lines()` and `size(v)` use one, `r = ?v` and
  `r = head(?v)` keep one, and with `p: ?Person`, `k = p.name` keeps one
  with no other `?`. A name a header binds over an owner is for use: keep
  it with `best = ?line`, or by `for line in ?text.lines()`; a call given
  an owner is `first(?rs).name`. `s[i]` is a byte of a `String`, copied
  out.
- A bare owner becomes a read view where the parameter reads:
  `widest(report)`. Where the parameter owns, write `<x` to move or `+x`
  to clone.
- `for i, x in xs` gives the index first, `for k, v in m` a `Map`'s
  entries in insertion order, and `for i, line in text.lines()` counts
  any walk.
- `x = x ?? return 1` would leave `x` a `T?`; `new x = x ?? return 1`
  binds the value. `??` takes one value or a jump, never a block.
- A write is marked, `!xs.push(3)`; `!x` never means not `x`, `not x` does.
- A binding is `x = e`: no `let`, `var`, `const`, or `=!`.
- `n.pow(k)` is an integer's exact power, `math.pow(x, y)` a Float's.
- An unused `use` is an error. A pattern binds a field under another
  name, `.missing(file: f)`, where a module holds the field's name.
- `rig run f.rig -- a b` passes `a b` to the program, `os.args()[1..]`.

```rig
fun widest(text: ?String) -> Int
  best = 0
  for line in text.lines()
    best = line.len if line.len > best else best
  best

sub main()
  report = String("ab\nabcd")
  for i, line in report.lines()
    print(i, line)
  at = report.index_of("c")
  new at = at ?? return
  print(widest(report), at, report[at])
```

```output
0 ab
1 abcd
4 5 99
```

Sigils are the language's mechanics; words are its libraries. Rig has
ten sigil characters, `! < + ? ^ * ~ @ &` and `>`. Each means the same
thing wherever it appears, and its position (before a value, before a
type, after a type, after an expression) says which of its uses it is.

**Taking and copying.**

| Sigil | Meaning | Example |
|---|---|---|
| `<` | `<x` moves `x`; alone on a line, drops it now | `b = <a`, `f(<a)`, `<a` |
| `+` | `+x` clones: a new owner, or another handle | `b = +a` |

**Views.**

| Sigil | Before a value | Before a type |
|---|---|---|
| `?` | `?x` makes a read view of `x`; a bare argument becomes one where its parameter is a read view | `?T`, a read view |
| `!` | `!x` makes a write view of `x`; this mark is never implied | `!T`, a write view |

**Holding.**

| Sigil | Before a value | Before a type |
|---|---|---|
| `^` | `^<x` moves `x` into a box | `^T`, an owned box |
| `*` | `*<x` moves `x` into a counted handle; `*w` upgrades a weak handle to a `*T?` | `*T`, a shared handle |
| `~` | `~h` is a weak handle of `h` | `~T`, a weak handle |
| `@` | self, in a method: `?@` reads, `!@` changes, `<@` consumes | |

**Failure and absence.**

| Sigil | After a type | After an expression |
|---|---|---|
| `?` | `T?` may be `none` | `e?` passes `none` up |
| `!` | `T!` may fail | `e!` passes a failure up |

**Concurrency.**

| Sigil | Meaning | Example |
|---|---|---|
| `&` | after a call, runs it as a task | `t = f(x)&` |
| `>` | waits for a task and takes its result | `print(>t)` |

`?` and `!` do the most work: a view made before a value, a view before a
type, absence or failure after a type, and passing it up after an
expression. `!` never means "not"; Rig writes `not`.

**An object is a value; `^` puts it on the heap and `*` shares it.** `b = a`
copies a plain object and moves an owning one; the object itself is
never on the heap or shared unless a sigil says so.

**An API names what a type can do.** `api Shape` declares methods,
each required (no body) or a default; `obj Square: Shape` provides it,
and `add Int: Shape`, in `Shape`'s module, gives it to a type declared
elsewhere. A bound, `fun total[T: Shape](xs: ?List[T])`, checks the
body against `Shape`, and its calls are direct. Built-in APIs bound
too: `[K: Hash]`, `[T: Ord + Copy]`, and `Sends` (may go to another
task) and `Syncs` (may be read by several at once).

**Braces in a type hide the value's type.** `?{Shape}` views a value of
any type that provides `api Shape`, and `!{Shape}` writes one:
`area_of(sq)` passes a `Square` as a view where `s: ?{Shape}` is the parameter,
and `s.area()` calls the hidden type's method through its table.
`^{Shape}` owns one, `*{Shape}` counts one, and `~{Shape}` holds one
weakly. The object keeps every view the value had. It goes to a task
only by a bound in its braces or its API: `^{Job + Sends}` may be
given to one, and `*{Shape + Syncs}`, a frozen value's, read by many.

**After a name, `[]` is compile time and `()` is run time.** Indexing is
the one familiar exception: `max[Float](1, 2)` passes a type, `xs[i]`
indexes a value. A function with only brackets runs at compile time:
`fun cap[n: Int] -> Int`, called `cap[8]`, is a constant.

**Reading is unmarked; writing is marked.** A bare argument becomes a
read view where its parameter is a read view: `size(v)` is `size(?v)` for
`size(xs: ?List[Int])`. Where the parameter owns its value, a bare owner
is rejected: write `<v` to move it or `+v` to pass a clone (plain data
such as an `Int` just copies). A write is always written: `grow(!v)`, or
`!v.push(3)` for a method that changes `v`, `x = !v.pop()` where its
result is used. `!` never negates: a `!` is rejected wherever reading it
as `not` would also type-check, so a write call whose `Bool` result is
used puts its `!` in parentheses, `if (!seen).add(k)`, or `if not
(!seen).add(k)` for the opposite. Any view leaves its place read-only until its last use, and a write
view of an ordinary value leaves it unusable.

**A view in a binding lasts.** `r = ?v[0]` keeps a view of `v[0]`;
while `r` is used later, `v` may not change, move, or drop. `for x in
?v` reads each element in place, and `for x in !v` lets the body change
it. The same holds for a call whose result keeps a view of its argument:
`r = head(?v)`, `xs = ?b.all()`, `vs = ?v.filter(f).collect()`, and
`!xs.push(head(?v))` are written, and so is the view a `return` makes,
`return ?@name`. Where a view is only used it needs no mark:
`print(head(v).len)`, `n = v.filter(f).count()`, `for line in s.lines()`.
A `?` written there anyway means the same. An existing read view can be
forwarded without another `?`. On plain data, `?` creates a view instead of
copying the value.

**A header's names are for use.** When a header (`for`, `match`, `matches`,
`as`) reads an owned value with no `?`, the names it binds are for use: to
keep one, or a part of one, write the `?` there (`best = ?line`) or on the
header (`for line in ?text.lines()`).

**A call keeps only what it says.** A view passed to a call ends when the
call returns, unless the function names that parameter in `keeps`:
`sub watch(!@, s: ?String) keeps s` may store `s` in `@`, so its
call is written `!b.watch(?t)`, and `t` stays read-only while `b` is used. A
body that stores a view parameter without saying so is rejected. A
result names what it views, `from a`; a method's may name one field of
self, `fun digits(!@) -> ?String from @text`, which leaves the other
fields free while the view lives.

**A name as a value.** `:width` is a symbol, of type `Symbol`: a name
compared in one step, with no declaration, whose text is `s.text`.
`.width` is an enum's variant, from a list the enum declares. A `match`
on a symbol ends with `_ =>`.

**Testing a pattern.** `s matches .ready(r)` is a `Bool`, and binds `r`
in an `if` or `while` body and after `and`; alternatives go in
parentheses, `s matches (.a, .b)`, and bind names only when each binds
the same ones. A pattern binds fields by name, `.rect(:w, h: tall)`,
and a variant with one field by position too, `.circle(r)`. In a
payload, `r?` binds an optional field's value and `none` matches its
absence, and a value tests the field, `e matches .bad_char(at: 2)`.
One `<` on the subject moves what it binds:
`if <e.state matches .ready(img?)`.

**Self.** A method declares how it takes self, `@`, and its call says
the same: `?@` reads (`a.balance()`), `!@` changes
(`!a.pay(30)`), and `<@` consumes (`<a.close()`).

**Shared state.** What handles share is a `Cell`, and it changes only by
a marked call: `!c.set(5)`, which leaves `c` read-only. Reading,
`c.get()`, is unmarked, and a read view never changes a `Cell`. A value
no one changes again is frozen, `*Frozen(x)`, and any task reads it
through its handles.

```rig
sub main()
  c: *Cell[Int] = *Cell(1)
  d = +c
  !d.set(5)
  print(c.get())
```

```output
5
```

**Moves, clones, drops.** `b = <a` moves `a`, which is unusable after,
and `f(<a)` hands it to `f`. `b = +a` is a new owner, or another handle
of a `*T`. `<a` alone on a line drops `a` now; anything not moved is
dropped where its block ends, running its `drop(!@)` body. A name
moves with no `<` only where its scope ends: `return x`, or `x` as the
function's last value.

**Optionals and failure.** `if o as x` binds `x` when `o` is not
`none`, and `o ?? d` gives `d` instead. A `T!` function fails with
`return E.name`; each call to it says `f()!`, to pass the failure up,
or `f() catch d`. `-> T!E` names the set it fails with, and
`catch |e|` then gives `e: E`, matched with no `_`; `T!` alone fails
with any error. A member may carry fields, `bad(at: Int)`, made as
`E.bad(at: 3)` and matched as `.bad(at) =>`, and `error L = A | B`
joins sets.

**Loops.** `for x in xs` and `while c` repeat and give no value; two
names are a key, then its value: `for i, x in xs`, `for k, v in m` over
a Map, and a count over an iterator, a chain, or a Set, `for n, line in
s.lines()`; a range has none. `loop`
repeats until a `break`, and is the one loop that gives one:
`r = loop` ... `break v`. No loop has an `else`, and `??` takes one
value or a jump, `o ?? return`, never a block. A search is a chain,
`xs.find(|x| x > 3) ?? 0`, or `xs.index_of(x)` and `xs.contains(x)` on a
List, an array, or a slice. `for x in xs.reverse()` and
`for i in (0..n).reverse()` walk from the end; `!xs.reverse()` reverses a
List in place.

**Closures.** `|+n, x| x + n` names how it holds each outer value: `+n`
copies or clones it, `?n` and `!n` make views of it, `<n` takes it, `~n` holds
it weakly. A capture may be one field, `|?@template, k| ...`, which
leaves the rest of the object free. `?fun(Int) -> Int` is a view of a
closure for a call; `*fun` owns one.

**Tables.** `Table[T, n]` holds `n` slots, each `T()` until written;
`s = !t.push(x)` gives the slot as a `Slot[n]`, and `t[s]` reads or
writes it with no bounds test, in any table of that `n`.

**Tasks.** A function value, `fun(Int) -> Int`, holds nothing and goes
to a task on any core. `*Frozen(x)` puts a value that never changes
again behind a handle many tasks read at once. Ctrl-C cancels a `main`
that can fail: its `defer`s and drops run, and it ends with status 130.

**Several results.** `fun divmod(a: Int, b: Int) -> (Int, Int)` gives
two, with `return a / b, a % b`, and `q, r = divmod(17, 5)` binds each
by name; `_` discards one. They never form a value: a group of values
kept past its statement is an object. One result may be a write view,
`w, added = !m.ensure_added(k, 0)`, which leaves `m` unusable while
`w` lives, while `added` keeps nothing.

**`not`** negates: `not done`. A comparison under it takes parentheses,
`not (a > b)`, or is flipped, `a <= b`. `not a and b` is `(not a) and
b`. `!` never negates. On an integer, `x.bit_not()` flips every bit
(`0.bit_not() == -1`); `not x` is rejected. `x.count_ones()`,
`x.leading_zeros()`, and `x.trailing_zeros()` count bits, `x.swap_bytes()` reverses bytes, and `x <<% n`
shifts left, dropping the bits that fall off. `a +| b` and `a -| b`
saturate, stopping at the type's limits. There is no `**`: `n.pow(k)`
is an integer's exact power, and `math.pow(x, y)` a Float's.

**Vectors.** `Simd[U8, 16]` holds 16 lanes, operated on together:
`v + 1` and `v == q` work lane by lane, a comparison gives a mask
(`Simd[Bool, 16]`), and `m.first()` (the first true lane, `Int?`), `m.bits()`, `m.any()`, or `m.all()` reduce it; `for k in m.lanes()` visits each true lane.
A vector copies like an `Int`, and `v[i]` reads a lane. `v >> 4` shifts
every lane, `t.lookup(idx)` looks each lane of `idx` up in a table `t`
of 16, 32, or 64 bytes, and `cur.lag[1](prev)` sees each lane's neighbour one lane
back, across from `prev`.

**Builtins.** `print(a, b)` prints values separated by spaces and reads them like a
read parameter (`print(w[1..3])`);
`String(a, b)` builds text the same way, and text has its methods with
no `use`: `s.trim()`, `s.contains(x)`, `for part in s.split(",")`,
`s.index_of(x)`, `s.replace(old, new)`, and a List has
`parts.join(", ")`, `!xs.sort()`, `!xs.sort_by(key)`, `!xs.sort_with(less)`, and `!xs.reverse()`;
`$size(T)`, `$align(T)`, and
`$name(T)` describe a type, and `$embed("notes.txt")` is a file's text,
read when the program is compiled and checked to be UTF-8 (its bytes,
unchecked, where a `[]U8` goes or in `extend_from_bytes`). A literal takes its place's type: a
string literal where a `String` goes is one, allocated as `String("…")`
is (`name: String = "ada"`, `User(name: "bob")`, `<o ?? ""`), and a bare
`s = "a"` is a `Static`, fixed where it is first bound.

```rig
obj Account
  cents: Int

  fun balance(?@) -> Int
    @cents

  sub pay(!@, amount: Int)
    @cents -= amount

  fun close(<@) -> Int
    @cents

  drop(!@)
    print("closed")

fun size(xs: ?List[Int]) -> Int
  xs.len

sub main()
  a = Account(cents: 100)
  !a.pay(30)
  v: List[Int] = List()
  !v.push(a.balance())
  w = +v
  print(size(v), !w.pop() ?? 0, w.len, not (a.balance() > 50))
  print(<a.close())
```

```output
1 70 0 false
closed
70
```
