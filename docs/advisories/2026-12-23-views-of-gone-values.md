# Safety advisory: views of values that are gone, in 0.7.9 and earlier

**Published:** 2026-12-23. **Affects:** every release from 0.3.0 through 0.7.9;
which part affects which release: the table at the end. **Fixed in:** 0.7.10.
**Severity:** memory safety. The compiler accepts a program, with no `raw`, that
reads or writes memory that was freed or is used by something else. It then
prints wrong text or numbers, or stops, or seems to run well.

**Who should look first.** Parts 1 and 2 are found in ordinary code. Part 1 is
new in 0.7.5: whoever uses 0.7.5 through 0.7.9 should upgrade. Parts 3 to 7 need
a method added to a built-in type, or generic code with associated types.

## What is wrong

In each part the compiler lost sight of what a view views, or of what a value
holds, and went on as if the answer were harmless.

### 1. An optional view of a value made in the same statement (0.7.5 through 0.7.9)

A Map's `get` gives an optional view of what the Map holds. Where the Map itself
is made in the statement, it is dropped at the statement's end, and the view
must not be used after that:

```
fun mm() -> Map[Int, String]
  m = Map[Int, String]()
  !m.put(1, String("a text that lives in the heap ", 1))
  <m

sub main()
  r = ?mm().get(1)
  t = String("something else in its place now ", 2)
  if r as x
    print(x)
  print(t)
```

In 0.7.9 `print(x)` prints the text with its beginning overwritten, with no
error. The same holds of any method that gives an optional view of its value
(`(?String)?`, `(?T)?`), and of a view of such a result, `r = ?(?m.get(1))`,
where `m` is changed while `r` is in use. The usual form, `r = ?m.get(1)` of a
value that has a name, is and was right. A result that is not optional was
always checked. 0.7.10 rejects the program: "a view of the temporary `mm()`
outlives its statement, which drops it; bind the value to a name first: `t1 =
mm()`, then `r = ?t1.get(1)`".

### 2. A value read through a view, while a later part of the same expression changes it

An expression reads its parts from left to right. A part read through a view
must stay as it is until the whole expression has used it. The compiler checked
that only for a value read directly, or a view passed on by its name:

```
obj Name
  s: String

fun num(z: !Name) -> Int
  z.s = String("changed while it was viewed, and longer than before ", 2)
  2

fun first(a: ?String, n: Int) -> String
  +a

sub main()
  z = Name(s: String("a text long enough for the heap, ", 1))
  y = ?z
  print(first(?y.s, num(!z)))
```

`y.s` is read through `y`, a view of `z`; then `num(!z)` replaces the text; then
`first` reads the old one, whose memory was freed. In the same way: the left
side of a comparison, `(?z) == next(<z)`, a slice, `y.s[num(!z)..]`, an element,
`y.k[grow(!ds)]`, a method's own value, and `print(y.s, num(!z))`. It takes a
later part that changes, moves or replaces the very value viewed. The same with
`z.s` itself is rejected, and plain data (numbers) is copied when it is read, so
it is right. 0.7.10 rejects these: "cannot change `z` while a read view of it is
still in use".

How wide this is: we generated 18,025 programs written to hit this fault, 1,750
of which were not valid programs. 0.7.9 accepts 2,132 that must be rejected.
Built with a sanitizer and run, 1,028 of them read freed memory, 462 print a
changed value, 2 stop, and 640 print the right value in that run. These are
shapes made to provoke the fault, not a rate for ordinary code. 0.7.10 rejects
all 2,132, and no other program of these that 0.7.9 accepts.

One form needs no view. An array chosen by `if` or `??` and indexed at once is
plain data, which must be copied before the index runs; the program that was
built read it after the index instead:

```
obj In
  k: [4]Int
  o: ([4]Int)?

fun change(d: !In) -> Int
  d.o = [4 of 9]
  d.k = [4 of 9]
  1

fun yes() -> Bool
  true

sub main()
  d = In(k: [4 of 7], o: [4 of 7])
  print((d.o ?? [4 of 0])[change(!d)])
  e = In(k: [4 of 7], o: [4 of 7])
  print((e.k if yes() else [4 of 0])[change(!e)])
```

In 0.7.9 this prints 9 twice, the elements after the change; 0.7.10 prints 7
twice.

Where the index frees what the array is in, that reads freed memory; where it
only changes the array, it gives the new element in place of the old one. 0.7.10
makes the copy, so the program is accepted and right.

### 3. A method added to a built-in type that gives back a view

The compiler's own methods of `List` and `Cell`, and of numbers, never give a
view of the value they are called on. It took that to hold also for a method a
program adds with `add`, when it is called with a dot. So what the method gave
back was not tracked, though its signature says `from @`:

```
api First
  type Out

  fun head(?@) -> Out from @

add List[T]: First
  fun head(?@) -> ?T from @
    ?@[0]

sub main()
  names = List[String]()
  !names.push(String("a name that lives in the heap"))
  first = ?names.head()
  !names.clear()
  other = String("another text, in its place now")
  print(first)
  print(other)
```

In 0.7.9 `print(first)` prints a part of the other text, in every build, with no
error. The same holds of a method that stores a view of its value (`keeps @`).
Affected are methods added to:

- `List`, wherever the List is.
- `Cell`, where the Cell is a field of a shared object, `*Box`, and the object
  goes while the view is in use: the first program below.
- a number, `Slot`, `Symbol` or `Static`, or another name for one, only if the
  method gives or stores a WRITE view (`!@`) and is called on a name. A function
  can then give back a view of its own local, two write views can change one
  value, and a task can write a number while the program does: the second
  program below.

The Cell, `o.c`:

```
api Whole
  fun whole(?@) -> ?Self from @

add Cell[T]: Whole
  fun whole(?@) -> ?Cell[T] from @
    ?@

obj Box
  c: Cell[Int]

sub main()
  o = *Box(c: Cell(1))
  r = ?o.c.whole()
  o = *Box(c: Cell(2))
  print(r.get())
  _ = ?o
```

The number, `c` in `bad`:

```
api Edge
  fun edge(!@) -> !Self from @

add Int: Edge
  fun edge(!@) -> !Int from @
    @

called fun bad(n: Int) -> !Int
  c = n
  !c.edge()

called fun other(n: Int) -> Int
  a: [64]Int = [64 of n]
  t = 0
  for x in ?a
    t += x
  t

sub main()
  r = bad(7)
  _ = other(3)
  print(r)
  r = 99
  print(r)
```

Not affected: additions that only give plain values and store nothing; the same
call through the API, `First.head(?names)`; additions to `String`, `Map`, `Set`,
`Table`, `Task` and types a program declares; numbers in a field or an element.
0.7.10 rejects these programs: "cannot change `names` while a read view of it is
still in use", "cannot reassign `o` while a read view of it is still in use",
"cannot return a view of `c`, which belongs to this function".

### 4. Two APIs that each declare an associated type of the same name

Where the bounds of a type parameter name two such APIs, the compiler did not
find what the field's `M.Item` stands for, and took it to hold nothing. So it
copied a value that owns memory:

```
api Reads
  type Item

  sub read(!@, x: Item)

api Writes
  type Item

  sub write(!@, x: Item)

obj Log
  text: String

  drop(!@)
    print("closing", @text)

obj Entry[M: Reads]
  x: M.Item

obj File: Reads + Writes
  n: Int

  sub read(!@, x: Log)
    _ = <x
    @n += 1

  sub write(!@, x: Int)
    @n += x

sub take[M: Reads](m: ?M, e: Entry[M])
  _ = m
  _ = <e

sub twice[M: Reads + Writes](m: ?M, e: Entry[M])
  take(m, e)                 # copies `e`, which owns a `Log`
  take(m, e)                 # and closes the same `Log` again

sub main()
  f = File(n: 0)
  e = Entry[File](x: Log(text: String("a text long enough for the heap")))
  twice(?f, <e)
```

In 0.7.9 this prints `closing` twice, the second time from freed memory. With
the one bound `M: Reads`, 0.7.9 rejects the same body. 0.7.10 rejects this one
too: "`M.Item` has no bound, so it does not give a copy; where the body owns `e`
and is done with it, `<e` moves it; no bound can be written on it where two
bounds of `M` name an associated type `Item`; a body that needs no `Writes` can
say `[M: Reads, M.Item: Copy]`".

The same mistake could leave a value unfreed, and `$plain` could answer `true`
for a type that owns or views memory.

### 5. A method with a bound that its type's header does not have

A method of a generic type may ask more of a type parameter than the type does:
`fun Bg[M: Mk].d(?@)`, where the type is `obj Bg[M]`. Where the signature of
such a method names a type whose field is an associated type, here `Q[M]`, the
compiler looked for `M.Item` among the bounds of the header, found none, and
took `Q[M]` to hold nothing:

```
api Mk
  type Item

  fun make(?@) -> Item from @

obj X: Mk
  n: Int

  fun make(?@) -> String
    String("a text that lives in the heap ", @n)

obj Q[J: Mk]
  x: J.Item

obj Bg[M]
  g: M

sub eat[T](t: T)
  _ = <t

fun Bg[M: Mk].d(?@) -> Q[M]
  a = Q[M](x: @g.make())
  eat(a)
  a

sub main()
  q = Bg(g: X(n: 1)).d()
  t = String("another text, in its place now ", 2)
  print(q.x)
  print(t)
```

In 0.7.9 `print(q.x)` prints a part of the second text: `q` holds memory that
was freed and used again for `t`. The default build then stops with "double
free"; a release build ends normally. A body could also keep a view past a
change of what it views. With the bound in the header, `obj Bg[M: Mk]`, the same
body is accepted from 0.3.0 through 0.7.8 and is as unsafe; 0.7.9 rejects that
one, and missed this one. 0.7.10 rejects this one too: "`M.Item` has no bound,
so it does not give a copy; where the body owns `a` and is done with it, `<a`
moves it; or bound it in its type's header `obj Bg[M: Mk, M.Item: Copy]`, and
take `Mk` off `M` in its methods".

### 6. A value that stores a write view

A write view has one holder, so no value may store one: a field of the type
`!String` is an error. The compiler did not see it where the field's type is an
associated type that stands for a write view:

```
api Mk
  type Item

  fun make(!@) -> Item from @

obj X: Mk
  s: String

  fun make(!@) -> !String from @
    !@s

obj H[M: Mk]
  x: M.Item

sub main()
  a = X(s: String("a text, long enough for the heap ", 1))
  h = H[X](x: !a.make())
  y = h.x
  t = ?h.x[2..20]
  !y.append(", more text that makes the buffer grow and move elsewhere, and more, and more of it")
  print(t)
```

`y = h.x` copies the write view, and then there are two: `y` makes the text grow
and move, and `t` still views where it was. The same happens with a variant of
an enum in place of the field, through a read view of `h`, from an element of an
array, and in a generic body that clones such a value or view with `M.Item:
Clone`. 0.7.10 rejects the type `H[X]` where it is made or named, and a write
view no longer meets the bound `Clone`: "`H[X]` would store a write view: its
field `x` holds `M.Item`, which is `!String` here, and a write view is never
stored inside a value". Through 0.7.8 a clone of `h` outside a generic body,
`+h`, was accepted too, and as unsafe; 0.7.9 rejects it. An associated type may
still stand for a write view that is only passed along, as in a loop.

### 7. A type that holds an imported generic type with the same number

The compiler numbers the types of each module. One check, whether a value's
`drop` body can still read a view, compared only the numbers. Where an object
holds an imported generic object that happens to have its number, the check
stopped there and found no `drop` body:

```
# lib.rig
pub obj Z0
  pub z0: Int

pub obj D
  pub v: ?String

  drop(!@)
    print("drop reads", @v)

pub obj G[T]
  pub t: T
  pub d: D
```

```
# main.rig
use lib

obj W
  g: lib.G[Int]

sub main()
  k: W? = none
  s = String("a text on the heap, long enough")
  k = W(g: lib.G(t: 1, d: lib.D(v: ?s)))
  print("set")
```

In 0.7.9 the `drop` body reads freed memory. Whether a program is affected
depends on how many types are declared before these two, so adding an unrelated
type can hide the error or bring it out: of 80 programs that differ only in
that, 0.7.9 rejects 79. 0.7.10 rejects all 80: "`s` is dropped before `k`, whose
`drop` body could still read it through this view".

## What to do

Upgrade to 0.7.10 and build again. A program it accepts needs no change. One it
rejects for these reasons was unsafe, or could not be told from one that was:
part 2 also rejects a later change of another part of the value viewed,
`f(?y.i.s, num(!d.j))` with `y = ?d`, and part 6 rejects every value that stores
a write view, also where a program used it only once and ran correctly. The
error says what to write.

## How it was found, and what we did

An audit of every place where the compiler treats something it does not know.
Each fix has tests that fail without it. The compiler now stops with an error
where it cannot find what an associated type stands for, in every build, and a
type is told apart by its module and its number.

## Which releases

Each release was built from its tag and run.

| Release | 1 | 2 | 3 | 4 | 5 | 6 | 7 |
|---|---|---|---|---|---|---|---|
| 0.3.0 | no | comparisons and elements only | yes | yes | yes | yes | none of 1,375 numberings accepted |
| 0.4.0 through 0.7.4 | no | yes | yes | yes | yes | yes | yes |
| 0.7.5 through 0.7.9 | yes | yes | yes | yes | yes | yes | yes (48 of 1,375 numberings in 0.4.0 and in 0.7.9) |
