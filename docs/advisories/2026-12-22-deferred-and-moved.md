# Safety advisory: a `drop` body or deferred code can read memory that is no longer valid

**Published:** 2026-12-22. **Affects:** every release tested, Rig 0.3.0 through 0.7.7. **Fixed
in:** 0.7.8. **Severity:** memory safety. An accepted program can read memory
that is no longer valid.

Tested: 0.3.0, 0.4.0, 0.6.0, and 0.7.0 through 0.7.7. 0.5 was not tested;
assume it is affected too.

## What is wrong

Leaving a scope runs its deferred code, then drops its values, the last
declared first. A `drop` body may read what its value views, so what it views
must last until then. In two places the compiler did not check that:

- in deferred code (`defer`, `errdefer`), where `break`, `continue`, or
  `return` leaves a scope inside it, or where it gives a name a new value,
  which drops the old one;
- for a value moved on some paths only. On the others its scope still drops
  it, and the compiler took it as moved.

Below, `mkh()` makes an object, `!h.keep(?s)` stores a view of `s` in it, and
the object's `drop` body reads that view. `text()` makes a `String`.

A `break` in deferred code:

```
defer
  loop
    h = mkh()
    s = text()
    !h.keep(?s)
    break                  # `s` is dropped before `h`
```

A new value in deferred code:

```
h = mkh()
defer h = mkh()            # drops the old `h`, after `s` is gone
s = text()
!h.keep(?s)
```

A value moved on some paths only:

```
h = mkh()
s = text()
!h.keep(?s)
hand(<h) if k > 0          # where `k` is 0, `s` is dropped before `h`
```

- **Affected values:** one whose `drop` body reads a view it holds, and a task
  given a view: dropping a task waits for its call, which may still read the
  view. Lists, optionals, boxes, and shared handles of such a value too.
- **Moved on some paths:** by any `if`, `match`, `catch`, or loop, in any code,
  deferred or not.
- **A `defer` inside deferred code** is affected whatever the type, where a
  `break`, `continue`, or `return` runs it: it can read a value already moved
  or dropped, or a view of one:

```
defer
  loop
    s = text()
    defer print(s)
    <s
    break                  # the inner `defer` reads `s`, already dropped
```

- **What happens:** the code reads a value that was dropped or moved. With the
  sanitizer on, a read of freed memory stops the program.
- **Where the sanitizer does not help:** the last example read an empty text in
  our runs, and the sanitizer did not report it: the program goes on with wrong
  values. The same can happen where what is viewed is plain data.

## Not affected

- A value whose type has no `drop` body that reads a view, and is no task,
  outside a `defer` in deferred code.
- A value moved on every path, or on none, outside deferred code.
- Deferred code that only calls and prints: no `break`, `continue`, or `return`
  in it, no new value for a name, and no `defer` of its own.

Rig's own code (std, examples, bench) and Trig have no instance: all of it
compiles with the fix.

## How to find it in your code

The types to look for have a `drop` body and hold a view: a `?T`, a `?String`,
or a List or optional of one. For a value of such a type, or a task:

1. look for a move, `<h`, in one branch of an `if`, `match`, or `catch`, or in a
   loop, where the value is declared before what it views;
2. look for `defer h = ...` and `errdefer h = ...`;
3. look for a `break`, `continue`, or `return` in deferred code. Here an
   affected compiler can help: move the lines to a function of their own and
   call it, `defer clean()`. It checks an exit in a function, and rejects it
   there.

## What to do

Upgrade to 0.7.8. The compiler then rejects these programs, and its error says
which value goes too soon.

Until then:

- **Declare what is viewed before the value that views it.** It is then dropped
  after:

```
s = text()                 # first
h = mkh()
!h.keep(?s)
hand(<h) if k > 0
```

- **Declare it before the `defer` too**, where the `defer` or `errdefer` gives
  the name a new value:

```
s = text()
h = mkh()
errdefer h = mkh()
!h.keep(?s)
```

- **In deferred code, do not move or drop a value that a `defer` there reads.**
  Declaring it earlier does not help. Read it first, and leave the inner
  `defer` out:

```
defer
  loop
    s = text()
    print(s)
    <s
    break
```

- **For a value moved in one branch**, you can also drop it in the other:
  `hand(<h)` in the `if`, `<h` in the `else`.

## How it was found

By reading the check of drop order, line by line, for a change planned to it.
49,560 generated programs then covered the
holders, the ways of moving one, what happens to the viewed value, and deferred
code. The fixed compiler rejects 40,635 of them and accepts 8,925. Every
accepted one was run with the sanitizer on, and none had a fault. The reference
ownership checker, which had rejected these programs all along, agrees on all
but 140, which it accepts and the compiler rejects.

A clean sanitizer run is evidence of successful execution under the
conditions tested. It is never proof of memory safety.
