# When a `?Int` is a copy and when it is a kept view (probes: scout-probes/a01-a03, run on main 236252c0a)

Rule (the teaching model): use a value without a mark and plain data is COPIED; write `?` (on the value or in the
binding's type) to KEEP a read view, and then the owner can't change while the view is in use.

    fun at(xs: ?List[Int]) -> ?Int
      ?xs[0]

| Line in main | What `x` is | Then `!xs.clear()` + 200 pushes, `print(x)` |
|---|---|---|
| `x = at(?xs)` | a copy (an Int) | accepted; prints 11, the value at the time |
| `x: ?Int = at(?xs)` | a kept view | rejected: "cannot change `xs` while a read view of it is still in use" (notes: view made here, still used here) |
| `x = ?at(?xs)` | a kept view | rejected: the same error |

If the change comes after the last use of `x`, all three are accepted. Fix for the rejected two: use `x` before the
change, or drop the `?` to take a copy. Same rule for fields (`n = ?p.age` keeps a view, `n = p.age` copies).
