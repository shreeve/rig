# Owner input for the 0.7.4 CORE wording (2026-12-15)

The owner pasted this into the Rig manager's session with his own words:
"Wait. I asked another AI what to tell you and he said this:"
It is his input to the projection rule's CORE wording and review.
(It says "0.7.3"; it means the rule now in 0.7.4.)

---

My biggest concern is that "Write `?` where a view begins" requires the programmer to understand where the compiler believes a view begins. That's subtly different from understanding what the programmer intends to do.

Guiding principles (from the Neo language design discussion):

> Common things should be easy.
> Dangerous things should be explicit.
> Every character should earn its place.
> Be strict about correctness, flexible about expression, and opinionated about style.
> Concentrate the pain, distribute the glee. The compiler should work harder so the programmer doesn't have to.

Rule to evaluate:

**Write `?` to keep a view. Leave it out to use one. Once a read view has been explicitly established, allow it to flow naturally through subsequent read-only operations, provided all lifetime and safety requirements are satisfied.**

Assume `name` is an owned String and `age` a plain integer.

## 1. Ordinary owners

```
print(p.name)       # Temporary read
name = ?p.name      # Retained read view
age = p.age         # Plain data copy
```

## 2. Established read views

```
sub report(p: ?Person)
  name = p.name
  age = p.age
  print(name, age)
```

Read access was established by the parameter declaration. Can `name` be inferred as a dependent read view without another `?`?

## 3. Loops: consider both

```
for p in ps
  name = ?p.name
```

```
for p in ?ps
  name = p.name
```

The first expresses local intent; the second establishes the view at the source, useful when several fields are kept. Both keep the same lifetime and safety obligations.

## 4. Calls and chains

Assume `first` returns a read view dependent on its input.

```
name = ?first(rs).name
name = first(?rs).name
name = first(rs).name
```

Investigate all three. Can the compiler see the first two express equivalent intent? If so, consider accepting both, recommending one canonical spelling in CORE and diagnostics. Should the third be accepted when `rs` is already an established read view? Extend through deeper expressions:

```
name = first(?departments).manager.name
```

How many `?` should a programmer reasonably have to write?

## 5. Classify every required `?`

- Necessary for memory safety.
- Necessary to disambiguate ownership, copying or borrowing.
- Useful for communicating programmer intent.
- Redundant because the compiler already has the information.

Challenge every requirement in the fourth category.

## 6. Non-negotiable guarantees

- No implicit ownership transfers.
- No implicit cloning of owned resources.
- No hidden allocations from view inference.
- No implicit grants of write permission.
- No extension of an underlying resource's lifetime.
- No weakening of aliasing, invalidation or escape checks.
- Plain data continues to copy naturally.
- Equivalent spellings generate equivalent machine code.

## 7. Cognitive load

For each approach, how often must a programmer inspect a declaration, work out an intermediate expression's type, or understand the compiler's borrowing model to decide where a `?` belongs? Independent reviewers should hunt counterexamples: nested calls, projections, temporaries, iterators, generics, returned views, refactoring.

**Goal: the programmer expresses intent once, and the compiler carries that intent forward wherever it can prove doing so is safe.**

Determine whether one coherent rule achieves this, explain any unavoidable exceptions, and recommend the simplest sound design before finalizing.
