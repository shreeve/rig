# Owner's direct direction on the projection rule (2026-12-15, second message)

Typed by the owner himself in the Rig manager's session, verbatim:

---

This is excellent progress. I'm particularly pleased with the direction of the projection rule and the effort to classify every remaining `?` requirement.

I like the third expert's formulation:

> A kept read view has one `?` between it and its owner.

I would also like us to consider the more general guiding principle:

> Express read intent once along each ownership path.

Once that intent has been established, the compiler should carry it forward through subsequent compatible read-only operations wherever it can prove doing so is safe.

**Regarding the four findings:**

1. Please investigate whether the conditional-expression issue can be resolved through a general rule for preserving read-view provenance through control-flow joins, before introducing an exception specifically for `if`.

2. Iterating over a collection of existing read views should naturally preserve their read-view status. I agree with that correction.

3. I agree with isolating the unrelated type-checking change.

4. Please ensure the `Cell` issue is fully addressed, including indirect access through handles and nested projections. Safety remains non-negotiable.

**Regarding conditional expressions specifically**, consider these three cases.

```ruby
print((a if c else b).name)
```

This is a temporary read and should require no `?`.

```ruby
name = ?(a if c else b).name
```

This explicitly establishes a retained read view. The compiler must protect all possible backing sources for the necessary lifetime.

```ruby
name = (a if c else b).name
```

If both `a` and `b` are already established read views, can this work naturally without another `?`?

If the incoming results mix owners and views, require explicit intent wherever necessary.

Ideally, the same underlying rule should work consistently across:

- Field projections
- Nested projections
- Function calls
- Chained calls
- Indexing
- Slicing
- Loops
- Pattern matching
- Conditional expressions
- Generic functions

Every syntactic exception increases the amount a programmer must memorize. Please challenge every exception and determine whether a more general semantic rule can eliminate it.

**Regarding the two call spellings**, I favor accepting both when their semantics are demonstrably equivalent.

```ruby
name = ?first(rs).name
name = first(?rs).name
```

I agree with recommending the second spelling as canonical if the evidence supports it. Diagnostics should suggest one clear solution.

Please also verify that the following needs no additional mark when `rs` is already an established read view.

```ruby
name = first(rs).name
```

And that a chain such as this requires only one expression of intent.

```ruby
name = first(?departments).manager.name
```

**Please keep these guiding principles in mind throughout the review:**

- Common things should be easy.
- Rare things should be possible.
- Dangerous things should be explicit.
- Unnecessary things should cost nothing.
- Hide implementation details. Make consequences explicit.
- Every character should earn its place.
- Be strict about correctness, flexible about expression, and opinionated about style.
- Concentrate the pain, distribute the glee. The compiler should work harder so the programmer doesn't have to.

I am willing to accept considerable additional compiler engineering effort if it substantially reduces the cognitive burden on every programmer who subsequently uses the language, provided we preserve safety, predictable performance, diagnostic quality and reasonable compilation times.

Please continue the independent review, classification table, cognitive-load assessment, byte-identical code generation checks and counterexample hunting.

Ultimately, I would love to be able to teach the entire read-view model with three sentences:

**Use a value without a mark.
Write `?` to keep a read view.
Once established, a read view flows naturally through subsequent reads.**

Please determine how closely we can achieve that ideal without compromising any of our safety guarantees.
