# FAQ

Short, honest answers, including to the skeptical questions. The
reasoning behind each is in [DESIGN.md](DESIGN.md); if you
are coming from another language, start with [the welcome page](learn/00-welcome.md).

## Is everything reference-counted?

No. Numbers, strings, and objects, enums, and arrays made of them are
plain values (an object holding a `List` owns it), and views (`?T`,
`!T`) are checked at compile time and cost nothing at run time.
Counting happens only behind a shared handle `*T`, where every new
count is written (`*x`, `+x`) and a count ends where its handle's scope
does, or at a statement `<x`; a heap value with one owner is a `^T`,
which counts nothing ([cost model](DESIGN.md#cost-model)).

## Is Rig safe like Rust?

That is the goal: use after move, double free, use after free,
dangling views, and leaks in safe Rig are compiler bugs, and `raw`
blocks, `extern` calls, and the small runtime are the trust boundaries;
the one leak it does not prevent is a cycle of strong handles, as in
Rust and Swift. The guarantee is only as strong as the checker, which
is young: every feature is tested by programs run under a leak-checking
allocator, and Rig is not ready for production code.

## Why sigils? Aren't they cryptic?

Sigils are cryptic when they are arbitrary. Rig spends them only on
effects a reader should notice where they happen, each has one meaning,
and most lines have none ([why](DESIGN.md#sigils-rather-than-keywords),
[the algebra](DESIGN.md#the-sigil-algebra)).

## Why is `!` not logical negation?

Because prefix `!` makes a write view (`!v.push(x)` marks that `push`
writes `v`), and a sigil has one meaning; negation is the word `not`.
Where the C, Rust, or Zig habit would change a program's meaning, such
as `if !done`, it is a compile error that names `not`
([why](DESIGN.md#and-or-not), [operators](../SPEC.md#operators)).

## When do I write `?`?

Use a value without a mark. Write `?` to keep a read view. Once
established, a read view flows naturally through subsequent reads. So
`print(p.name)` writes none, `k = ?p.name` keeps a view of an owner `p`,
and with `p: ?Person`, or after `for p in ?people`, `k = p.name` keeps one
with no other `?`: a kept read view has one `?` between it and its owner.
Plain data is copied, and no `?`, written or not, lets a view outlive what
it views ([CORE](CORE.md) sentence 4).

## Why indentation?

It is the lightest syntax for nested blocks
([why](DESIGN.md#indentation)). If significant whitespace is a
deal-breaker, Rig is not your language.

## Why compile to Zig instead of LLVM?

Zig already provides an optimizer, cross-compilation, linking, and a C
ABI, and its semantics fit Rig's ([why](DESIGN.md#zig-as-the-target)).
A custom backend is not a goal.

## Why no garbage collector?

A collector would hide when memory is released, the effect systems
programmers most need to see ([why](DESIGN.md#no-garbage-collector)).

## Why don't cycles get collected?

Because nothing is collected: a cycle of strong `*T` handles leaks, as
`Rc` does in Rust. Break it with a weak handle: a child holds its
parent as `~T`, and a callback that refers back to its owner captures
it weakly (`|~owner|`).

## How do I share mutable state?

Put it in a `Cell` behind a shared handle: every holder can read and
replace the value, a change is marked (`!hits.set(1)`), and nobody gets
an exclusive reference that others could invalidate.

```rig
sub main()
  hits: *Cell[Int] = *Cell(value: 0)
  record = |+hits| !hits.set(hits.get() + 1)
  record()
  record()
  print(hits.get())
```

```output
2
```

## Why does `*w` give an optional?

A weak handle does not keep its value alive, so upgrading it may find
the value gone. `*w` makes a new count, as `*` always does, and gives a
`*T?`: a new handle while the value lives, `none` after. So it never
fails at run time: `if *w as h`
([totality](DESIGN.md#the-operations)).

## Why no `var` or `let`?

`x = e` binds or assigns, as in Python and Ruby; write `new x = e` to
shadow on purpose, and a module-level binding is a constant
([why](DESIGN.md#bindings)).

## Why isn't reactivity built into the language?

It doesn't need to be: shared and weak handles, `Cell`, owned closures,
`List`, and drop are what reactive libraries are made of, and a reactive
source with derived values is a page of Rig
([examples/memo_canary.rig](../examples/memo_canary.rig)). `Signal` is the
one small reactive type in the runtime
([more](DESIGN.md#substrate-not-a-reactive-framework)).

## Does Rig have traits or interfaces?

Yes, and it calls them APIs, `api Shape`: the methods a type provides.
`obj Square: Shape` names one on a type's header, `add Int: Shape`
gives one to a type declared elsewhere, a bound `[T: Shape]` makes each
call through it direct, and an API object, `?{Shape}` or `^{Shape}`,
calls through a table, as Rust's `dyn` does. Every generic names the
bounds its body needs, and `rig check` writes the ones it can
([why](DESIGN.md#per-instance-checking-bounds-and-apis),
[design/apis.md](design/apis.md)).

## Why square brackets for generics?

After a name, square brackets give compile-time arguments and
parentheses give run-time ones, so `Wrap[Int](v: 3)` names a type and
then builds a value. That is Zig's `comptime`, in the brackets Go uses
for its generics ([why](DESIGN.md#brackets-for-compile-time)).

## How do I run work at the same time?

Start a call as a task with `f(x)&` and take its result with `>t`; a
task cannot outlive its scope, and a compiler check rejects data races.
The answers to the questions about Go, Rust's async, and the rest are in
[launch/faq](launch/faq.md), and
[the concurrency journey](learn/04-concurrency.md) teaches it.

## Can I call C?

Yes: declare the function with `extern fun`, call it inside a `raw`
block, and wrap that in a safe Rig function so callers need no `raw`.
Only integers, floats, and `Bool` cross the boundary today
([SPEC §15](../SPEC.md#15-raw-code-and-ffi)).

## Why Nexus instead of another parser generator?

Each grammar rule declares the IR node it produces, so the grammar is
the single source of truth for syntax and IR
([why](DESIGN.md#nexus-and-an-s-expression-ir)).

## Why another systems language?

Rig explores a point Rust and Zig don't occupy: Rust's ownership model
with a much smaller surface, moves, clones, and writes visible at the
call site, an IR tools can read, and Zig's backend. For most production
code, Rust or Zig is the right choice; they are mature, and Rig is not.

## How is AI used in this project?

AI assistants review designs and draft code, tests, and documentation.
What keeps that honest is what keeps any contribution honest: the
grammar builds with no conflicts, the checkers accept the program, the
emitted Zig runs leak-free, every example in the docs is executed, and
a human maintainer decides what lands. Judge the artifact: the grammar,
the tests, and the code.
