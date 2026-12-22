# Safety advisory: a temporary made in a part that runs only sometimes can read freed memory

**Published:** 2026-12-22. **Affects:** Rig 0.3.0 (the oldest tested) through 0.7.7. **Fixed
in:** 0.7.8. **Severity:** memory safety. An accepted program can read memory
that is no longer valid.

## What is wrong

A value made and used within a statement is dropped where the statement ends,
the last made first (CORE §3). Its `drop` body may read what it views, so what
it views must last until then. The compiler checked that in a statement's
plain parts, but forgot the views of a temporary made in a part that runs only
sometimes.

Below, `!mkh().keep(v)` makes an object, stores the view `v` in it, and
the object's `drop` body reads that view.

```
print(yes(k) and !mkh().keep(?mk(1).t) > 0)            # `mk(1)` is dropped before `mkh()`
print(o ?? !mkh().keep(?x.t), eat(<x))                 # `x` is moved while `mkh()` views it
print(o ?? !mkh().keep(?x.t), change(!x))              # or changed
print(!mkh().keep(?v.t) if first() as v else 0)        # `v` ends with the part, `mkh()` later
```

- **Affected parts:** the right side of `and`, `or`, and `??`; either value of a
  one-line `if`, with or without `as`; a one-line `catch` handler, whose error
  can also be what is viewed. In any statement.
- **One form with no such part:** the last value of a function or a closure,
  whose temporary keeps a view of a younger one that has nothing to drop
  (`both(!mkk().keep(?mkp("p")), 0)`).
- **Affected values:** one whose `drop` body reads a view it holds: stored
  through a method or function whose signature says `keeps`, or, where the
  part binds a name (`if ... as v`, `catch |err|`), also a call's result
  (`hold(?v.t)`). Lists, Maps, optionals, boxes, and shared handles of such a value too.
- **What happens:** the `drop` body reads a value that was moved, changed,
  or freed, or, for a viewed value with nothing to drop, one whose storage has
  ended. The sanitizer stops the program ("use of freed memory").

## Not affected

- A value whose type has no `drop` body that reads a view.
- The indented forms of `if` and `catch`, whose lines are statements of their own.
- A condition (`if a and b`, `while a and b`) and a `match` guard, where nothing
  later in the statement can move the value; a temporary viewed by an
  older one in the same condition is affected.
- A move or change in the next statement.

Rig's own code (std, examples, bench) and Trig have no instance: all of it
compiles with the fix.

## What to do

Upgrade to 0.7.8. The compiler then rejects every such program, and its error
says which value goes too soon. Bind the value to a name first, or write the part as an
indented block and bind the holder to a name in it:

```
n = if first() as v
  h = mkh()
  !h.keep(?v.t)
else
  0
```

Until then, write those forms yourself.

## How it was found

By reviewing a change to how the compiler orders temporaries, with the sanitizer on.
More than 9,000 generated programs then covered the parts, statements, and
holders, each accepted one run with the sanitizer. The reference ownership
checker rejected all but one form (the names a part binds), and was corrected
for that one.

A clean sanitizer run is evidence of successful execution under the
conditions tested. It is never proof of memory safety.
