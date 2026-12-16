# 0.7.3 experiment: implicit read-view projection, the spec (lead, 2026-12-14)

This is the experiment's spec. The reviewer writes tests from it, and the builder writes code from it. Adopting the rule changes
CORE's principle, so the owner decides on the results (v1-plan.md, "0.7.3: implicit read-view projection"). Until he does,
the rule lives behind the flag `-Dprojection=true` (or a `RIG_PROJECTION=1` environment switch, whichever the builder
finds simpler), and main's behaviour does not change.

## The rule

> **A place reached through a read view is itself a read view. Plain data is still copied.**

A *read view* here is any value of a read view type that already exists. That covers a `?T` parameter or name, `@` in a `?@`
method, a name a header binds over a view subject (B+), a `?T` result of a call, and an element or payload found in one.

A place is *reached through* a read view `v` when its path starts at `v` and takes only these steps: a field `.f`, an index
`[i]`, a slice `[a..b]`, an optional's value (`?.`, `??` with a view fallback, `if ... as`, `match`), a payload a `match`
binds, or an element a `for` binds. For such a place `x`, `x` means exactly `?x`: the same verdict from every check, the same
loans, the same emitted Zig in debug and `--release`.

So, for `p: ?P` with `name: String`:

```rig
fun nm(p: ?P) -> ?String
  p.name            # legal under the rule (today: `?p.name`)
sub f(ps: ?List[P])
  b = ps[0].name    # a view, as `?ps[0].name`
  for q in ps
    k = q.name      # a view
```

## What does not change

1. **From an owner,** keeping a view still takes a `?` (`b = ?o.name` with `o: P`), and so does a part of a name a header
   binds over an owner read with no `?` (B+). The path must start at an existing read view. A local owner is not one, and
   neither is a value made in the expression.
2. **From a write view** (`w: !P`, `@` in a `!@` method, `match !e` payloads, `for x in !xs`), a kept read view is new and still
   takes a `?`. Every `!` is still written.
3. **Plain data** (CORE §1: what copies, such as `Int`, a plain object, or a read view itself) is copied, as today. `n = p.n` copies
   the Int, and `pt = p.pos` copies a plain `Point`. `?` on it still makes a view, as today.
4. **`?` stays legal** everywhere it is legal now, and silent. Writing it changes nothing.
5. **The loan check is unchanged.** The rule is spelling only: it decides that a place *is* a view, and the loan check then limits
   it exactly as it limits `?x`. No invalid program becomes valid, and in particular no `?`-less form rescues a temporary.
   `k = mkp().name` and `k = pass(mk()).name` are judged as their `?` forms are, which today means rejected wherever the made
   value dies first.
6. **Owner types are never made implicitly.** `s: String = p.name`, `-> String` returning `p.name`, a `String` field set from
   `p.name`, and `List[String]` pushes of `p.name` are errors, as they are for `?p.name` today. Cloning stays written
   (`+p.name`). The error offers `+p.name`. It does not offer a `?`.
7. **Handles and cells.** A `*T` or `^T` on the path is read through, as `?h.f` reads it today, and the rule applies wherever `?`
   on that place is legal today. A path through a `Cell` gets no projection: a cell's value is reached only by its own calls,
   so the rule never reaches inside one.

## Inference: the view type follows from the place

- `x = p.name` binds `x: ?String`, as `x = ?p.name` does.
- `[p.name]` is a `List[?String]`, as `[?p.name]` is.
- `id(p.name)` for `fun id[T](x: T) -> T` infers `T = ?String`, as with `?p.name`.
- Closures and tasks capture `p.name` as they capture `?p.name`.
- **Generics.** In `fun get[T](b: ?Box[T]) -> ?T` with body `b.value`, the place is a view at every `T`, since a view of an
  `Int` is a `?Int`. A body that binds `x = b.value` binds `x: ?T`. Where `T` is plain, a `?T` copies out as today (CORE: "a
  view of a value that copies is copied out where that value is expected"). One body, one verdict for every `T`.
- An expected type decides nothing new. Where a `?T` is expected, the place passes as it is. Where a plain `T` is expected, a view
  of plain data copies out, as today. Where an owner type is expected, it is an error, as item 6 says.

## Errors

- A body that compiled with a `?@` method and now has `!@` (or a `?P` parameter that becomes `!P`) loses the projection. Each keep
  then reports that a read view kept from a write view takes a `?`, at the keep, offering `?x`. One report per keep, as in B+.
- No message may say "implicit view" or name an internal walk.

## The tests the review must cover (v1-plan's 7 questions; the reviewer adds more)

1. Every shape of B+'s corpus over a view subject. The expected verdict changes from MARK to OK only where the path starts at an
   existing read view and every step is one of the steps above.
2. Inference: the items above, at `Int`, `String`, `List[String]`, a plain object, and an object holding a `String`.
3. Nested places: fields of fields, an index then a field, slices of a field, optional fields (`?.`, `??`, `if as`), nested
   matches, results of calls returning `?T`, `return`, handles and cells on the path.
4. Same Zig: for every accepted pair of `x` and `?x`, `rig emit` is the same, debug and `--release`.
5. Temporaries: for every made-value shape in B+'s `temp`/`tfld`/... families and traps h6_*, the bare form gets the `?` form's
   verdict: rejected if that one is.
6. Soundness: every accepted program runs clean under RIG_SANITIZE=1 and `--release`, and prints what its views showed. The
   oracle agrees, or the disagreement is a finding.
7. Cost: `rig check` time on Trig (light gate) and on the core suite against main, within 0.15%. The error texts for item 6 above
   and for the `?@` to `!@` change, read and judged clear.

## Open, for the owner with the results

- CORE's principle wording, if adopted. The proposal: "Moving ownership, cloning an owned resource, granting write access, and
  creating a retained read view of an owned value are explicit. A place reached through a read view is itself a read view.
  Temporary reads may be implicit." The teaching rule then reads: "Write `?` to keep a view of an owner. A view of a view needs
  none."
- Whether Trig and the docs drop their now-redundant `?`s (a migration step), or keep them (legal and silent).

## Clarifications (lead, 2026-12-14, answering [the review's questions](PROJECTION-questions.md)). They narrow the experiment; none adds a rule.

- **Q0 first.** The freed-memory hole through a `?T` result of a made value (in 0.7.1 and 0.7.2) is fixed before any projection
  code (builder `uaf-result`). The projection is judged on top of that fix.
- **Q1: a call's result is an existing read view only when every argument its result may view is a read view or is written with `?`.**
  `k = first(rs).name` with `rs` an owner stays MARK, offering `first(?rs).name`; so do `pass(rr).name` and `for x in first(rs).xs`.
  The corpus's reading is right. `k = ?first(rs).name`, accepted today, is today's rule and stays; it goes on the owner's list
  as an inconsistency the experiment shows.
- **Q2: yes.** A read view found part-way along a path (a field or element whose type is a read view: `w.r`, `vs[0]`) starts a
  path, with that view's loans (B+ clarification 5, CORE sentence 7), whatever holds it, a write view included.
- **Q3: no.** A local handle (`s = *mki()`, `*w as h`) is not a read view; nothing projects from it. "Read through" applies only to a
  handle part-way along a path that already started at a read view.
- **Q4: no new forms.** Where `?x` is not legal today, bare `x` keeps today's verdict (REF): `r.o ?? "none"` and `r.oi?.name` stay
  as they are. On the owner's list.
- **Q5:** "a Cell" means a `Cell[T]` value itself. The other fields of an object holding one project, as `?s.name` is legal
  today. Nothing reaches inside the Cell.
- **Q6: match today's verdict (REF) for the experiment.** Today is stricter than CORE sentence 7 for a copied view field. That is a
  false rejection, not a hole, and goes on the part 2 list.
- **Q7: "copies out as today" means today's verdicts.** An `Int` result copies out at the call, and a `?Pt` result stays a view.
  `T = ?String` is REF.
- **Q8:** `[p.name]` is an array, `[1]?String`, as `[?p.name]` is. The spec's "List" was wrong.
- **Q9: yes.** A projected place given to a call, as receiver or argument, is read as `?x`, so `k = nm(r.inn)` and
  `k = r.name.trim()` keep bare.
- **Q9/Q14: order.** The missing-marks follow-up (part 2 item 1, an owner decision since it adds errors) lands first if approved,
  and the projection is judged on top of it. If not, its 208 owner and write-view rows are listed as known class 2.
- **Q10:** the message also offers the header's `?` where that `?` alone is enough. The keep's fix comes first.
- **Q11: item 6 stands.** For an owner type, the message offers `+x` only. This changes the message, not the verdict.
- **Q12:** `+rr.name[1..]` from an owner still takes `?`, as today. On the owner's list.
- **Q13:** a `?T` value taken for an owner or a temporary is a false rejection today, and goes on the part 2 list. Under the rule,
  bare forms get the `?` form's verdict, wrong or not, so these pairs stay dropped until it is fixed.
