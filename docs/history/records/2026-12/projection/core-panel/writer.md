# CORE panel: the technical writer and teacher (0.7.4 projection)

Read: CORE.md in worktrees/rig/lead073 (236252c0a), PROJECTION-spec.md with Q0-Q14, QUESTIONS.md, DECISION.md, NOTES.md,
and the 25+ cases in worktrees/rig/projection/test/rig/projection.rig.test (the "area" below). Nothing built or run.

My test for every sentence: can a newcomer, or an AI writing Rig, read it once and say whether a kept place needs a `?`?

## The teaching rule (proposed)

> **Write `?` where a view begins. A place reached through a read view is one already.**

Why this and not the spec's "Write `?` to keep a view of an owner. A view of a view needs none.":

- "of an owner" leaves out the write view. With `w: !P`, `k = w.name` still needs `?w.name`, and `w` is no owner. A reader
  who learns the spec's line gets that case wrong.
- "A view of a view" reads as a type (`??T`?) or as `?v` of a `v: ?T`. The rule is about paths, so the line should say "reached
  through".
- "Where a view begins" gives the one question that predicts every case: **where does the path start?** If it starts at a read
  view you already have, there is nothing to write. If it starts anywhere else (an owner, a write view, a handle, a value made
  here, a name a header lends for use), the view begins on this line, so you write `?`.

The longer form, for the welcome page:

> Look at where the path starts. A `?T` parameter, `@` in a `?@` method, or a name you bound from one: no `?`.
> An owner, a write view, a handle, or something made on this line: write `?`.

## What changes in section 2's ten sentences

| Place | Change |
|---|---|
| The ownership principle (above section 1) | One sentence added; "of an owned value" left out (A below) |
| Sentence 1 (a bare place only reads) | One clause: a place reached through a read view is a read view, so a bare use copies it as one (B) |
| Sentence 4, "Write `?` to keep a view" | "An existing read view can be forwarded" extends to places reached through one (C) |
| Sentence 4, new paragraph | The rule, its steps, its starts, its non-starts, plain data, owner types; one example of each kind (D) |
| Sentence 4, the header rule (B+) | One clause is now false and goes ("as one of a field of any `p: ?P` does"); the header's `?` now covers places reached through the names it binds (E) |
| Sentences 2, 3, 5-10 | No change. Sentence 7's "a view reached through a read view that a value holds counts as that view" already matches Q2 |
| Section 5, the field bullets | One bullet added (F) |
| Section 7, closures | No change: a capture always takes its sigil (`|?p.a|`), and the area's case captures `|?k|` |

Existing examples that now carry a redundant `?` (`?@text[..2]` and `?@items[@i - 1]` in sentence 7's Reader and Cursor,
`?@name` in a `?@` method) stay: they are legal and silent, and DECISION item 2 keeps Trig's. But CORE must show the bare
form at least once (D), or readers copy the old habit.

---

## A. The ownership principle (CORE lines 47-50)

Old:

> **The ownership principle.** *Moving ownership, cloning an owned resource,
> granting write access, and creating a retained read view are explicit.
> Temporary reads may be implicit.* The first three are written `<x`, `+x`,
> and `!x`, and the fourth, a read view that is kept, `?x` (sentence 4).

New:

> **The ownership principle.** *Moving ownership, cloning an owned resource,
> granting write access, and creating a retained read view are explicit.
> A place reached through a read view is itself a read view. Temporary
> reads may be implicit.* The first three are written `<x`, `+x`, and `!x`,
> and the fourth, a read view that is kept, `?x`, written once, where the
> view begins (sentence 4).

Why not the spec's "a retained read view **of an owned value**": everything a view sees is owned by someone, so the phrase
separates nothing. `p.name` for `p: ?P` is part of an owned value too. What separates the cases is that keeping `p.name`
*creates* no view: the view was created where `p` was. The added sentence says so, in the owner's adopted words, and the
principle's verb "creating" stays exactly true.

## B. Sentence 1 (CORE line 191)

Old:

> **1. A bare name or place only reads.** It copies plain data and read
> views, and reads owners and handles in place; a write view of a value ...

New:

> **1. A bare name or place only reads.** It copies plain data and read
> views, and reads owners and handles in place. A place reached through a
> read view is a read view (sentence 4), so it is copied as one: with
> `p: ?P`, `k = p.name` gives `k` a `?String`. A write view of a value ...

(The rest of sentence 1 is unchanged.) This clause is what stops a newcomer expecting `k = p.name` to copy the `String`.
*(built: area, "a field kept in a binding")*

## C. Sentence 4, "Write `?` to keep a view" (CORE lines 373-384)

Old (one sentence of it):

> An existing read view can be forwarded without another `?`: `return v` of a
> `v: ?T`.

New:

> An existing read view can be forwarded without another `?`: `return v` of a
> `v: ?T`. So can any place reached through one: `return v.name`, `k = v[0]`
> (next paragraph).

The rest of the paragraph is unchanged; its bold lead "Write `?` to keep a view. Leave it out to use one." stays true.

## D. Sentence 4, new paragraph, placed after C and before the header rule

> **A place reached through a read view is itself a read view. Plain data is
> still copied.** The `?` was written once, where the read view began, and
> what is reached through it needs no second one. With `p: ?P`, `p.name`
> means `?p.name`: `k = p.name` keeps a view, and `return p.name` returns
> one. The two spellings make the same program, and `?p.name` may still be
> written. *(built)*
>
> A place is reached through a read view when its path starts at one and
> takes only these steps: a field (`p.name`), an element (`ps[0]`), a slice
> (`p.name[1..]`), an optional's value (`if p.o as v`), a payload a `match`
> binds, an element a `for` binds, and a call or method given the place
> (`nm(p.inn)`, `p.name.trim()`). Steps may follow one another:
> `ps[0].xs[1]`. *(built)*
>
> The path starts at a read view that already exists:
>
> - a `?T` parameter or name, or `@` in a `?@` method;
> - a name a header binds from a read view, or from a header with its `?`
>   written: after `for r in ?rs`, `k = r.name` keeps a view;
> - a field or element that holds a read view (`w.r` for a field `r: ?R`),
>   whatever holds it, with that view's limits (sentence 7);
> - a call's `?T` result, when every argument it may view is a read view
>   or is written with `?`: `first(ps).name` for `ps: ?List[P]`, or
>   `first(?rs).name`. *(built)*
>
> Anything else starts a new view, so keeping a part of it takes a `?`:
>
> - an owner: `k = ?o.name`;
> - a write view: `k = ?w.name` for `w: !P`, and `?@name` in a `!@` method;
> - a local handle: `k = ?s.name` for `s = *P(...)`;
> - a name a header binds from an owner with no `?`, which is for use (next
>   paragraph): `k = ?r.name` after `for r in rs`;
> - a call given an owner bare: write `first(?rs).name`, not
>   `first(rs).name`;
> - a value made in the statement: `k = pass(mk()).name` is rejected, as
>   `?pass(mk()).name` is, because the value is dropped when the statement
>   ends (§3). *(built)*
>
> Nothing is reached inside a `Cell`: its value comes out only through its
> own calls (sentence 9). *(needs a test)*
>
> Plain data reached through a read view is copied, as anywhere: `n = p.n`
> copies the `Int`, and `pt = p.pos` copies a plain `Point`. An owner type is
> never made by reaching: `s: String = p.name` is an error that offers the
> clone `+p.name`. *(built)*
>
> The rule only spells the `?`. A bare place gets its `?` form's verdict, its
> limits, and its code, so it limits what `p` views exactly as `?p.name`
> does, and no bare form is accepted where its `?` form is rejected. Changing
> a `?@` method to `!@`, or a `?P` parameter to `!P`, asks for a `?` at each
> place that keeps a part of it. *(built: verdicts and limits; the `?@` to
> `!@` message needs a test)*

Examples to put under it (each from an area case, renamed; none run yet with these names, so the adopting PR runs them):

````
```rig
obj P
  name: String
  n: Int

fun first_name(ps: ?List[P]) -> ?String
  k = ps[0].name
  k

sub main()
  ps = List[P]()
  !ps.push(P(name: String("Faro"), n: 7))
  r = ?ps[0]
  n = r.n
  print(first_name(?ps), r.name, n)
```

```output
Faro Faro 7
```

```rig reject
obj P
  name: String

sub main()
  p = P(name: String("Faro"))
  k = p.name
  print(k)
```

```error
`?p.name`
```

```rig reject
obj P
  name: String

fun size(p: ?P) -> Int
  s: String = p.name
  s.len
```

```error
`p.name` is reached through a read view, so it is one: write `+p.name` to clone it
```
````

The first shows three things a newcomer needs (an element's field kept, a field read through a named view, plain data
copied); the second shows the owner still needs `?`; the third shows what to write when you wanted the owner type. The error
blocks should be checked against the exact text (area cases match only `?rr.name` and `+r.name`).

## E. Sentence 4, the header rule (B+) (CORE lines 386-394)

The bold lead stays as it is. It is still true, and it is the reason B+ and the projection never disagree:

> **When a header reads an owned value with no `?`, the names it binds are for
> use: to keep one, or a part of one, write the `?` there (`best = ?line`) or
> on the header (`for line in ?text.lines()`).**

Old (the body after "Both places make the same program."):

> A header's `?` covers the views the header makes; a new view of an owned
> field takes its own (`b = ?p.name`), as one of a field of any `p: ?P`
> does. A value that is already a view, one read by `?`, held in a name, or
> found in what the header reads, gives its names as views, to forward bare.
> Plain data is copied, and needs no mark. No `?` keeps a value the header
> makes: a view of `mk().name` ends with the header that calls `mk`. *(built)*

New:

> A name a header binds for use is no read view, so nothing is reached
> through it: after `for r in rs`, keeping `r.name` takes `?r.name`, or the
> header's `?`. A header's `?` makes its names read views, and so do a value
> that is already a view, one read by `?`, held in a name, or found in what
> the header reads: their names, and every place reached through them, are
> kept bare (`for r in ?rs` then `k = r.name`; `match p.tk` with `p: ?P`
> then `.who(q) => q.name`). This holds for the names a loop binds over a
> `Map`'s entries (`for k, v in m`) as for a `List`'s. Plain data is copied,
> and needs no mark. No `?` keeps a value the header makes: a view of
> `mk().name` ends with the header that calls `mk`. *(built)*

How the two rules read together, in one sentence for the panel: **the header rule decides whether a header's names are read
views; the projection then decides what is reached through a read view.** A name for use is not a read view, so the
projection never starts there; a name bound from a read view, or under a written `?`, is one, so it does. One question
answers both: was the view begun (a `?` written, or a read view given) before this point on the path? The removed clause
("as one of a field of any `p: ?P` does") is the one sentence in today's CORE that contradicts the rule.

## F. Section 5, the field bullets (CORE lines 1901-1902)

Old:

> - `p.f` and `v[i]` read it (sentence 1);
> - `?p.f`, `!p.f`, `?v[i]`, and `!v[i]` make views of it;

New:

> - `p.f` and `v[i]` read it (sentence 1);
> - `?p.f`, `!p.f`, `?v[i]`, and `!v[i]` make views of it;
> - when `p` or `v` is a read view, `p.f` and `v[i]` are read views
>   already, as `?p.f` and `?v[i]` are (sentence 4);

---

## Claims and their tests

*(built)*, covered by the area (projection.rig.test):

- field of a `?` parameter returned; kept in a name; then the owner changes after (and while: rejected)
- element's field through `for r in ?rs`; the List cleared while it is kept: rejected
- index then field, slice of a field; `@`'s field method and element in a `?@` method
- a field given to a call, a method on a field, kept (Q9)
- an array of projected places; a generic `?Box[T]` body at `Int` and `String`
- `Map.get(...) ?? "none"` through a read view; `if ... as` and `match` payloads over a projected place
- a view held in a field starts a path (Q2), also behind an owner or a write view (Map loop case)
- plain data copied (`Int`, plain object); a task given a projected place; a clone of a projected slice
- rejected, offering `?`: from an owner, a write view, a local handle, a call given an owner bare, a loop or chain or Map loop
  over an owner bare; rejected: a made value (`pass(mkr()).name`)
- owner type expected: offers `+x` (also through a generic call, and for a method's result)

Need a test before CORE marks them built:

1. A path through a `Cell[T]` gets no projection; an object holding a Cell projects its other fields (Q5).
2. The `?@` to `!@` change: one report per keep, at the keep, offering `?x`.
3. A `*T` or `^T` part-way along a path from a read view is read through.
4. `?.` from a read view; nested matches; `return` from inside a header over a projected place.
5. A generic call that infers `T = ?String` from a projected place and is accepted (`id(p.name)`); only the rejected form is
   in the area.
6. "Same program": the corpus's zig.py (34,370 pairs) shows it, but the suite has no case. One `rig emit` equality case, debug
   and `--release`, would back CORE's "the two spellings make the same program".
7. Every example block above, under the adopted build. While the rule sits behind `RIG_PROJECTION=1`, they must be
   `rig pending` blocks, or the adopting PR turns the switch on and removes the area's `# env:` line.

## Concerns, in order

1. **"Read view" by type is not the test.** Two things have a `?T` type and are no start: a name a header binds over an owner
   with no `?`, and a `?T` result of a call given an owner bare. A newcomer (and an AI reading hover types) will expect them to
   project. CORE says so in D's list; the hover and the error should say "for use" or "given `rs` with no `?`" so the reason is
   on screen. This is why the teaching rule says "where a view begins", not "a view of a view".
2. **Q1's leftover.** `k = ?first(rs).name` is accepted today, though `first(rs).name` asks for `first(?rs).name`. CORE must
   not say "the `?` goes on the owner"; D says "a `?`", and its examples write it on the argument. The owner's list keeps it.
3. **Q4's leftover.** `r.o ?? "none"` over an owned optional field has no legal `?` form, so it keeps today's verdict. D does
   not list `??` as a step for that reason; "an optional's value" is taught by `if ... as`. Teach nothing here until it is fixed.
4. **The welcome page and SYNTAX** repeat "Write `?` to keep a view"; they need the same one-line change, or they teach the old
   habit. Not in this panel's brief.
