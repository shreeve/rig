# Safety advisory: a generic function that holds an associated type which is a write view, in 0.7.11 and earlier

**Who should upgrade:** anyone whose program has a type that makes an API's associated type a write view, and generic code that uses it. The harm that we found takes all three of these; if you are in doubt, upgrade.

- An API has an associated type, `type Item`, and a type that meets the API makes it a write view,
  `!X` or `(!X)?`: here `fun make(!@) -> !X from @`.
- A generic function, `[M: Mk]`, gets such an item from an `M` and keeps it in a name. **A method with a default body in the API** does the same with its own `@`, though it has no type parameter.
- While it holds the item, it views the same `M`, or `@`, in another way, as with `?m.name()`, and uses both.

An associated type that is a plain value, or a view that only reads, `?X`, is right. So is a function that names the type itself, `m: !Z`:
there the compiler sees the `!X` and refuses.

**Published:** 2026-12-24. **Affects:** every release from 0.3.0 through 0.7.11.
0.1.0 through 0.2.9 had no associated types.
**Fixed in:** 0.7.12. **Severity:** memory safety. The compiler accepts a program, with no `raw`, that reads memory that was
freed. No task is needed.

0.7.12 also fixes [a hole in tasks that write through a view](2026-12-24-task-that-writes.md) and [one in what an `errdefer` counts for](2026-12-24-which-ways-out-fail.md).

## What is wrong

`go` gets an item from `m`, then a read view of the text in `m`. It gives the item away and reads the text:

```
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
  !x.s.append("+more text, long enough to grow the buffer, and more of it")

sub main()
  z = Z(x: X(s: String("text z, long enough for the heap ", 1)))
  go(!z, grow)
```

With `Z`, the item is a write view of `z.x`, and `r` views `z.x.s`. A write view is the only view of what it views while it lives, so
`?m.name()` must be refused. The compiler checks a generic body for each type it is used with, but it took such an item for a view
that only reads. `grow` adds to the text, the text moves to other memory, and `print(r)` reads what was freed.

With the sanitizer, 0.7.11 stops with "use of freed memory". **Without it nothing is said, in a debug build or with `--release`:** both print zero
bytes where the text began, and end with 0.

The same is accepted where the item is a `(!X)?`, where `m.name()` is given to the function beside the item, `f(<x, m.name())`, where a closure or
a task takes the item, where it comes through another generic function or an `if`, and in a method of a generic type.

A default body in the API does the same harm, with no `[M: Mk]` anywhere:

```
obj X
  s: String

api Mk
  type Item

  fun make(!@) -> Item from @
  fun name(?@) -> ?String from @

  sub both(!@, f: sub(Item))
    x = !@make()
    r = ?@name()
    f(<x)
    print(r)

obj Z: Mk
  x: X

  fun make(!@) -> !X from @
    !@x

  fun name(?@) -> ?String from @
    ?@x.s

sub grow(x: !X)
  !x.s.append("+more text, long enough to grow the buffer, and more of it")

sub main()
  z = Z(x: X(s: String("text z, long enough for the heap ", 1)))
  !z.both(grow)
```

These were refused already: a view of `m` that is older than the item, two items at once, a change of `m` while the item lives, and an item put in a
list or a field.

0.7.12 refuses all of them. The error for the program above, at `go(!z, grow)`: ``cannot use `m` while a write view of it is still in use``, with notes at `?m.name()` and
at `!m.make()`.

**Also refused, though it did no harm:** a body that looks at `m` while it holds the item, and is done with that look before it uses the item: `x = !m.make()`, `print(m.name())`, `f(<x)`. That is the rule for
every write view: with a plain `!X` it was always refused. Look first, `print(m.name())`, and then `x = !m.make()`. We made 374 safe programs beside those that must be refused, and 0.7.12 accepts them
all; none of them has this form, and there may be others that it refuses.

## What to do

Upgrade to 0.7.12 and build again. In a program it rejects, write what follows below;
[MIGRATING-0.7](../MIGRATING-0.7.md#from-0711-to-0712) has a program for it.

If you can't upgrade yet, change the generic function. Either use the item up first, and view `m` after it:

```
sub go[M: Mk](m: !M, f: sub(M.Item))
  x = !m.make()
  f(<x)
  r = ?m.name()
  print(r)
```

Or, where the old text is wanted, copy it before the item is made:

```
sub go[M: Mk](m: !M, f: sub(M.Item))
  r = String(m.name())
  f(!m.make())
  print(r)
```

Both run clean with the sanitizer in the 13 releases where we ran them: 0.3.0, 0.4.0, 0.5.0, 0.6.0, 0.7.0, and 0.7.4
through 0.7.11. To see whether a function of yours is one of these,
write it once with the type itself, `m: !Z` and `sub(!X)`, in place of `M` and `M.Item`: 0.7.11 then refuses it.

## How it was found, and what we did

We found it on 2026-12-24, in work for 0.7.12, while mending the hole in tasks: a task was one way to hold such an item, and it does harm without one. The compiler now takes an item for a write view wherever the
type it is used with makes it one, and an item of a type that is not known yet counts as a write view.
Of 56 generated programs that must be refused, 0.7.11 accepts 22, and of 396 more it accepts 200. 0.7.12 accepts none of either.
The 468 safe programs made beside them that it accepts all ran clean with the sanitizer and with `--release`, at commit fcfb41aa3. That is evidence, not proof.

## Which releases

The program does harm in every release from 0.3.0 through 0.7.11, each built from its tag
and run on Linux (x86-64), with the sanitizer and with `--release`. On macOS (arm64) we ran 0.7.10 and 0.7.11, with the same result. The published binaries
were not run. Before 0.7.0 `append` was called `add`.
