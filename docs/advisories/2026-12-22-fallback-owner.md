# Safety advisory: `v ?? fallback` can give away an owner and still free it

**Published:** 2026-12-22. **Affects:** Rig 0.3.0 (the oldest tested) through 0.7.6. **Fixed
in:** 0.7.7. **Severity:** memory safety. An accepted program can read memory
that is no longer valid.

## What is wrong

An owning value is never copied without a mark (CORE §2): `o ?? x` of a
local optional that owns its value is rejected, and `<o ?? x` moves it or
`+o ?? x` clones it. The compiler missed that check for a name declared
**inside** the value being given: a `match` arm's binding, or a local of an
`if` branch or a block that is itself a value.

```
y = match mk()
  .b(v) => v ?? String("none")   # accepted; `v` is freed, and `y` still uses it
  .a => String("other")
```

- **Affected:** an optional that owns its value (`String?`, `List[T]?`, an
  optional object), named with no mark on the left of `??`, or before `?` in
  `v?`, where the `match`, `if`, or block it is declared in gives a value.
- **What happens:** the value is freed at the end of the arm, and the result
  still points at it. The sanitizer stops the program ("use of freed
  memory").

## Not affected

- `<v ?? x` and `+v ?? x`.
- A name that is the last line of an `if` branch, a `match` arm, or a block on
  the left of `??`, as in `(o if k else p) ?? x`: it moves out.
- A payload that copies (`Int?`), or that is not optional (`.b(v) => v`,
  which moves it).
- A name declared outside the value, which is checked as it should be.
- `v ?? x` that is only used there, as in `print(v ?? "none")`.

Rig's own code (std, examples, bench) and Trig have no instance: all of it
compiles with the fix.

## What to do

Upgrade to 0.7.7. The compiler then rejects every such program: "`v` owns a
`String?`, which can't be copied out: write `<v` to move it or `+v` to clone
it". Until then, write the mark yourself: `<v ?? x`, or `(<v)?` for `v?`.

## How it was found

By reviewing a change to `task.select`, whose arms bind an optional, with the
sanitizer on. Hundreds of generated programs then covered the payloads, the
forms, and the places. The reference ownership checker decided which of them
the narrower rule must keep accepting.

A clean sanitizer run is evidence of successful execution under the
conditions tested. It is never proof of memory safety.
