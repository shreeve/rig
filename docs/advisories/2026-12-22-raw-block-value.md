# Safety advisory: a `raw` block can give away an owner it does not own

**Published:** 2026-12-22. **Affects:** Rig 0.3.0 (the oldest tested) through
0.7.6. **Fixed in:** 0.7.7. **Severity:** memory safety. An accepted program
can read memory that is no longer valid.

## What is wrong

A `raw` block may call `extern` functions and Zig's builtins; everything else
inside it is still checked (SPEC §15). The compiler did not apply the copy
rule (CORE §2) to the value a `raw` block gives:

```
fun f() -> String
  b = mk()
  raw
    b.s                  # accepted; `b` is freed here, and its text with it
```

- **Affected:** an owning field, element, or optional's value, named with no
  mark on the last line of a `raw` block whose value is used: `b.s`, `xs[0]`,
  `o ?? x`, `o?`.
- **What happens:** the value is freed with what holds it, and the result
  still points at it. The sanitizer stops the program ("use of freed
  memory").

## Not affected

- A `raw` block that gives what a call returns, plain data, or a value marked
  `<` or `+`. This is how `raw` is meant to be used.
- A `raw` block whose value is not used.

Rig's own code (std, examples, bench) and Trig have no instance: all of it
compiles with the fix.

## What to do

Upgrade to 0.7.7. The compiler then rejects every such program: "`b.s` owns a
`String`, which can't be copied out by `return`: write `+b.s` to clone it".
Until then, write the mark yourself.

## How it was found

By an independent review of the fix for
[an owner on the left of `??`](2026-12-22-fallback-owner.md).

A clean sanitizer run is evidence of successful execution under the
conditions tested. It is never proof of memory safety.
