# Rig Syntax

This document shows how every form of Rig is written: the layout of a
source file, names and literals, operators, types, declarations,
statements, expressions, and patterns, each with a short example. It
answers "how do I write this?". What a form means, and what the
compiler accepts, is in the [language reference](../SPEC.md); a guided
start from Rust, Zig, C, Python, or another language is
[the welcome page](learn/00-welcome.md).

Every `rig` example here is compiled and run by the test suite. A
program followed by an `output` block prints exactly that, with no
leaks; a program marked as rejected fails with the errors shown.

## Contents

1. [Source files](#1-source-files)
2. [Layout](#2-layout)
3. [Names and keywords](#3-names-and-keywords)
4. [Literals](#4-literals)
5. [Prefixes, infixes, and suffixes](#5-prefixes-infixes-and-suffixes)
6. [Operators and precedence](#6-operators-and-precedence)
7. [Types](#7-types)
8. [Declarations](#8-declarations)
9. [Bindings and assignment](#9-bindings-and-assignment)
10. [Statements and control flow](#10-statements-and-control-flow)
11. [Expressions](#11-expressions)
12. [Patterns](#12-patterns)
- [Appendix: grammar summary](#appendix-grammar-summary)

---

## 1. Source files

A source file is UTF-8 text whose name ends in `.rig`. Lines end in
`\n` or `\r\n`; a carriage return without a line feed is an error. A
byte order mark at the start of the file is skipped. A character that
shows nothing, or reorders the text around it (a bidirectional control),
is written only as an escape in text, `\u{200b}`, and nowhere else,
comments included. A zero-width joiner or non-joiner between two visible
code points, one variation selector right after a visible code point,
and tag characters in an emoji tag sequence (U+1F3F4, one to six tag
letters a-z and digits, then U+E007F) stay, so emoji and Persian or Indic text are
written as they are ([SPEC §1](../SPEC.md#1-programs)).

A file is a list of declarations: functions, types, constants,
imports, `extern` declarations, and `test` blocks
([§8](#8-declarations)). Statements live inside functions. A program
that runs declares its entry point, `sub main()`, or `fun main() -> Int`
for an exit status.

```rig
# A comment runs from `#` to the end of the line.
sub main()
  x = 1   # after code, too
  print(x)
```

```output
1
```

There are no block comments and no doc-comment syntax.

## 2. Layout

**Indentation** makes blocks. A line indented deeper than the one
before it opens a block, and coming back to an enclosing line's
indentation closes it. Anything that takes a block (a function, a
type, `if`, `while`, `for`, `match`, `defer`, `raw`, a closure) takes
the indented lines after its header, and a header ends without a `:`.
Indent with spaces: a tab in indentation is an error, and so is a
dedent to a column that matches no enclosing block.

```rig reject
sub main()
	print(1)
```

```error
tab in indentation; indent with spaces
```

**Statements** are one per line, and there is no `;`: a statement ends
at the end of its line.

**Line joining.** Inside `( )`, `[ ]`, and an API object's `{ }` a
newline is plain whitespace, so a call, an array, a parenthesized
expression, a method chain, or `?{Shape + Print}` can span lines at any
indentation. A `\` at the end of a line joins the
next line anywhere. Outside brackets, a line that starts with `.` (a
member access or a method call) and is indented deeper than the
statement above it continues that statement, and so does each such line
after it, whatever its own depth; blank and comment lines between them
do not end the chain. It applies only after a statement that is complete
and opens no block: under a line that opens one (`match`, `if`, `else`,
`for`, `while`, `fun`, `sub`, `enum`, `obj`, a closure's bar list, an arm
header), a deeper `.red` or `.variant` line is the block's first line, as
it always was. A list may end with a comma: an array, a call's
arguments, a parameter list, a list of compile-time parameters or
arguments, a closure's bar list, and a variant pattern's bindings.

```rig
fun volume(
  w: Int,
  h: Int,
  d: Int,
) -> Int
  w * h * d

sub main()
  v = volume(
    2,
    3,
    4,
  )
  more = (v +
      10)
  total = v + \
    1
  print(v, more, total, [
    1,
    2,
  ])
```

```output
24 34 25 [1, 2]
```

```rig
obj Acc
  n: Int

  fun add(?@, k: Int) -> Acc
    Acc(n: @n + k)

sub main()
  acc = Acc(n: 0)
    .add(1)
    .add(2)
  print(acc.n)
```

```output
3
```

**Closure bodies inside brackets.** A closure's body may be an indented
block wherever the closure is written ([§11](#closures)). When its bar
list ends a line inside `( )` or `[ ]`, the body below is laid out in
blocks as anywhere else, and it ends with the bracket around it on a
line of its own, at the indentation of the line that opened the
bracket: the closure is the last thing the bracket holds. A one-line
body stays on the bar list's line.

```rig
sub each(n: Int, f: *sub(Int))
  for i in 0..n
    f(i)

sub main()
  total: *Cell[Int] = *Cell(0)
  each(3, *|+total, i|
    !total.set(total.get() + i)
    print("saw", i)
  )
  each(2, *|i| print("trailing", i))
  print(total.get())
```

```output
saw 0
saw 1
saw 2
trailing 0
trailing 1
3
```

A bracket that ends the body's last line is rejected, with the layout
to write:

```rig reject
sub each(n: Int, f: *sub(Int))
  for i in 0..n
    f(i)

sub main()
  each(2, *|i|
    j = i * 2
    print(j))
```

```error
a closure body below its bar list ends with `)` on a line of its own: end this line before the `)`, and write `)` on the next line at the indentation of the line that opened it (column 3)
```

## 3. Names and keywords

**Names** are ASCII: a letter or `_`, then letters, digits, and `_`.
Types are conventionally `CamelCase` and everything else `snake_case`.
`_` alone discards: `_ = f()`, or a parameter or pattern binding that is
not used.

**Keywords.** Thirty-one words are reserved, and the list is final.
Each stands where a name could, so only the word tells them apart, and
none names a local, a parameter, or a declaration:

| Role | Reserved |
|---|---|
| declarations | `fun` `sub` `enum` `error` `type` `use` `pub` `extern` `drop` |
| control | `if` `else` `while` `loop` `for` `in` `match` `break` `continue` `return` `defer` `errdefer` `panic` |
| expressions | `and` `or` `not` `as` `catch` `true` `false` |
| held for later | `try` `yield` |

Every other keyword is contextual: a keyword in one place and a name
everywhere else (below). A form added later takes a contextual word, so
no program's names break.

Every keyword but `if` may still name a member, where it cannot be
mistaken for the keyword: an `obj` field, a method, or a payload field.
It reads as a name right after `.` (`t.type`, `t.error()`), before `:`
inside parentheses (a keyword argument or payload field,
`Token(type: 1)`), and in a member list before `:` (a field) or after
`fun` / `sub` (a method). `drop(!@)` is still a drop body, and
`drop: Bool` a field. `if` names no member: after a value it starts a
guard or a ternary (`x if c else y`).

**Module paths** name a module by its path from the program's root
directory, a name for each directory: `use geo` is `geo.rig` or the
directory `geo/`, and `use checker.binder` the directory
`checker/binder/` ([SPEC §14](../SPEC.md#14-modules)). Each name is
spelled as on disk.
Everywhere else a keyword names nothing: not a local, a parameter, a
top-level declaration, or an enum variant.

```rig
obj Token
  type: Int
  in: Bool
  drop: Bool

  fun error(?@) -> Bool
    @type < 0

sub main()
  t = Token(type: -1, in: true, drop: false)
  print(t.type, t.in, t.drop, t.error())
```

```output
-1 true false true
```

```rig reject
obj Node
  if: Int
```

```error
unexpected keyword `if`; expected a member
```

```rig reject
fun f(in: Int) -> Int
  1
```

```error
`in` is a keyword and cannot name a parameter
```

The contextual words are keywords only in one position. `raw` is a keyword
only alone on a line at a statement's start, with the block it opens
indented below it,
and `pass` only where a statement starts, alone on its line or before
a guard (`pass if c`); `test` only
at the start of a module-level declaration, before the test's name in
quotes; and `zig` only after `extern` (`extern zig "file.zig"`), or
before a string where a statement starts, the reserved inline form. So
`raw = read(path)`, `for pass in 0..3`, `test = 2`, and `zig.version`
are ordinary. `new` is a keyword at
the start of a statement (`new x = ...`), so a
method may be named `new`. `obj` is a keyword at the start of a
declaration, before the type's name (`obj Point`, `pub obj Pair[T]`),
so `obj = 5`, `obj.x` and `fun f(obj: Int)` are ordinary; `struct` is
an ordinary name too, and a declaration written `struct Point` is
rejected with the spelling to write. `api` and `add` are keywords only
at the start of a declaration at the module's margin, before the name
`api` declares or the type `add` names (`api Shape`, `pub api Shape`,
`add Int: Shape`), so `user.api`, `!set.add(x)`, and `add = 2` are
ordinary. `of` is a keyword only after a value directly inside `[ ]`,
where it separates a fill literal's count from its element
(`[n of x]`). `unique` is a keyword only after an `obj`'s name or type
parameters (`obj Random unique`), and `exact` only after an `obj`'s
name (`obj NodeRec exact`). `from` is a keyword only after a
function's result type (`-> ?Item from a`), and `static` only right
after that `from`; `keeps` only at the end of a function's header
(`sub watch(!@, s: ?String) keeps s`); a parameter or a local may be
named any of them.
`inline` and `called` are keywords only at the start of a
declaration (after any `pub`), right before its `fun` or `sub`
(`inline fun f()`, `pub called sub s()`), and `rarely` only alone on a
line, so a local, a parameter, a field, or a method may be named any of
them. `none`
is a reserved name, the absent optional, which no binding, variant, or
error may take ([SPEC](../SPEC.md#enums)). `try` and `yield` start no
form yet. Words that are keywords elsewhere but not in Rig, such as
`const`, `async`, `await`, `impl`, `trait`, `when`, `where`, and Zig's
`var` and `fn`, are ordinary names; a statement that starts with one as
another language does (`const x = 5`, `trait Shape`) is rejected with
Rig's spelling.

The built-in types `Cell`, `List`, `String`, `Signal`, `Simd`, and
`Endian` are reserved names. The built-in types `Map`, `Set`, `Table`,
`Slot`, `Order`, `Hasher`, and `Printer`, and the built-in functions `print`, `warn`,
`swap`, `max`, `min`, and `clamp`, are names a declaration may hide.

## 4. Literals

| Literal | Examples | Notes |
|---|---|---|
| integer | `42`, `1_000_000`, `0xff`, `0b1010`, `0o17` | `_` separates digits; radix prefixes are lowercase; no leading zero and no type suffix |
| float | `3.14`, `.5`, `1e10`, `2.5e-3`, `1.5E+2` | a `.` or an exponent; the digits before `.` may be left out |
| string | `"tab\t, newline\n"`, `'it''s raw'` | double quotes take Zig's escapes (`\n`, `\t`, `\\`, `\"`, `\x41`, `\u{e9}`; text is UTF-8, so `\x80` and past are bytes only where a `U8` or `[N]U8` goes); single quotes take none, and `''` is one `'`; where a `U8` is expected, a string of one byte is that byte (`'A'` is 65, `"\n"` is 10), and where a `[N]U8` is, its bytes ([SPEC](../SPEC.md#byte-literals)) |
| template | `` `n = {n}` ``, `` `{=total}` `` | text built from pieces and slots; a `"` needs no escape, and `\{`, `\}`, `` \` `` are literal; at least one slot ([SPEC](../SPEC.md#templates)) |
| bool | `true`, `false` | |
| absent optional | `none` | |
| array | `[1, 2, 3]`, `[]` | |
| fill | `[4 of 0]`, `[n of x]` | `n` copies of `x`, count first as in the type `[n]T` |
| enum variant | `.red`, `.circle(2)`, `.rect(w: 2, h: 3)` | the enum comes from context |
| symbol | `:width`, `:if`, `:content-type` | a `Symbol`, whatever the context ([below](#symbols)) |

A string holds no control character: a tab or newline in it is written
`\t` or `\n`. A literal's type comes from its context
([SPEC §2](../SPEC.md#primitive-types)).

A template is written between backticks, with each slot in
braces: `` `{name} is {age}` ``. A slot holds one expression, on the
template's line, and `{=e}` shows the expression with its value. A `:`
outside brackets starts the slot's format spec,
`[[fill]align][+][0][width][.precision][type]`: `{n:>8}`, `{x:.2}`,
`{n:x}`, `{n:08}`, `{n:+}`, and `{x:>{w}.{p}}` for a width and a
precision the program gives, checked against the value's type
([SPEC](../SPEC.md#format-specs)). A slot holds no `#` and no template;
a name may not touch a backtick, and two backticks together are
reserved.

Text over several lines opens with `"""` (escapes), `'''` (raw), or a
backtick (a template), the opener ending its line; the closer's column
is the margin every line is read past
([SPEC](../SPEC.md#text-over-several-lines)).

```rig
sub main()
  name = "ada"
  age = 36
  print(`{name} is {age}; {=age + 1}`)
  print(`say "hi" to {name} \{not a slot\}`)
```

```output
ada is 36; age + 1 = 37
say "hi" to ada {not a slot}
```

```rig
sub main()
  print(0xff, 0b101, 0o17, 1_000, .5, 1e3, 1.5E+2, 2e-3)
  print("tab\there", 'it''s raw: \n', "quote: 'x'")
  print([3 of 7], [2 of [2 of 0]])
```

```output
255 5 15 1000 0.5 1000.0 150.0 0.002
tab	here it's raw: \n quote: 'x'
[7, 7, 7] [[0, 0], [0, 0]]
```

### Symbols

A symbol is `:` touching a name, where an operand starts: `:width`
([SPEC, Symbols](../SPEC.md#symbols)). The name is an identifier, a
keyword included (`:if`, `:type`), then any run of `-` or `.`, each
followed by a letter, digit, or `_`: `:content-type`, `:utf-8`, and
`:a.b` are each one symbol. It stops at `..`, a space, or a `-` or `.`
with nothing after it. So `:a.text` is the symbol `a.text`, and a
symbol's member is read through a name or parentheses: `s.text`,
`(:a).text`.

A `:` is one of three things, and what stands before it decides which:

| A `:` that... | is | Example |
|---|---|---|
| follows a value, or ends a jump, at a `while` header's depth, the first such | the loop's step | `while i < n : i += 1`, `while x ?? break : i += 1` |
| follows a value anywhere else | a type, a keyword argument, or a field | `x: Int`, `f(a: 1)` |
| stands where an operand starts, touching a name | a symbol | `x = :a`, `f(a: :b)`, `[:a, :b]`, `:a =>` |

```rig
sub main()
  s = :start
  n = 0
  while s != :done : s = (:done if n == 2 else :middle)
    n += 1
  print(s, n, s.text, (:a).text, :a.text, [:if, :content-type])
  match s
    :done, :stop => print("stopped")
    _ => print("running")
```

```output
:done 2 done a :a.text [:if, :content-type]
stopped
```

A `:` where an operand starts that does not touch a name is rejected.

```rig reject
sub main()
  y = : width
```

```error
a prefix `:` touches its operand: a symbol is written `:width`
```

## 5. Prefixes, infixes, and suffixes

The characters `<` `>` `+` `-` `*` `?` `!` `|` are both operators and
prefixes, and `(`, `[`, and `.` both continue a value and start a new
one. Whitespace never decides which: a character's position does, and
spacing that would read as the other form is rejected.

> After a value (a name, a literal, `)`, `]`, or a `?` or `!` suffix), a
> character continues that value: it is an infix operator, a suffix, a
> call, an index, or member access. Anywhere else it starts an operand,
> as a prefix.

| Source | Reads as |
|---|---|
| `a < b`, `a<b` | comparison |
| `x = <y`, `f(<y)` | a move |
| `a > b`, `a>b` | comparison |
| `x = >t`, `f(>t)` | a wait for the task `t` ([SPEC §18](../SPEC.md#18-tasks)) |
| `a - 1`, `a-1` | subtraction |
| `f(-x)`, `-x` | negation |
| `f(x)`, `f (x)`, `a[i]`, `a.b` | a call, an index or compile-time arguments ([§11](#compile-time-arguments)), member access |
| `(x)`, `[1, 2]`, `.red` | grouping, an array literal, an enum literal |
| `x: Int`, `x = :a` | a type, and a symbol ([§4](#symbols)) |
| `T?`, `T!`, `f()!`, `x?` | suffixes: optional, fallible, propagate a failure or `none` |
| `a \| b`, `\|x\| x + 1` | bitwise or, and a closure's bar list |
| `f(x)&`, `a & b`, `f()&b` | a task, and bitwise and |

A prefix sigil says how a value is held, and a suffix `?` or `!` is
control flow: Rig has no `!` for "not" (that is `not`), so `!v.pop()`
makes a write view of `v` ([the welcome page](learn/00-welcome.md#the-central-idea)).

So a sigil touches what it marks, and spacing shows how a line reads:

- An infix operator has the same spacing on both sides, `a < b` or
  `a<b`, never `a <b` or `a< b`. This holds for every operator between
  two values: arithmetic, comparisons, `??`, `..`, the bitwise
  operators, and `=` and the compound assignments.
- A prefix sigil (`<` `>` `+` `-` `*` `^` `?` `!` `~`) touches its operand, in
  an expression and in a type: `-b`, `<x`, `*T`, `^T`, `[]?T`.
- A postfix `?` or `!` touches what it follows: `f()!`, `x?`, `T?`.
- A postfix `&` touches the `)` of a call, with nothing touching it on
  the right: `f(x)&` makes the call a task
  ([SPEC §18](../SPEC.md#18-tasks)). With an operand touching it, `f()&b`,
  it is bitwise and.
- A call's parenthesis and an index's bracket touch what they follow:
  `f(x)`, `xs[0]`, never `f (x)` or `xs [0]`.
- A member `.` touches both sides, `w.get()`; inside brackets a chain
  may go on at the start of the next line. An enum literal's `.`
  touches its name, `.red`, and a range with one bound touches it,
  `xs[a..]`, `xs[..b]`.

Spacing that breaks one of these is rejected, with the text to write,
so `a <b` (a comparison, or a forgotten comma before a move?) and
`a <- b`, which Rig does not have, never pass for something else.

```rig
fun twice(n: Int) -> Int
  n * 2

sub main()
  a = 5
  b = 3
  print(a - b, a-b, twice(-b), twice(a) - b)
```

```output
2 2 -6 7
```

```rig reject
sub main()
  a = 5
  b = 3
  print(a -b)
```

```error
`a -b`: an operator has the same spacing on both sides; write `a - b` to subtract, or `a, -b` to negate `b` as a value of its own
```

```rig reject
sub main()
  a = 1
  b = 2
  print(a <- b)
```

```error
a prefix `-` touches its operand: write `-b`
```

Tokens split by the longest match, as in C and Zig, so `a == b` is not
`a = = b`. `=!`, 0.6's fixed binding, is still one token, so `x =! e`
is rejected rather than read as `x = !e`; write `x = !y` for a write
view. A sigil after the `]` of an array or slice type starts its
element type: in `[2]?Int`, each element is a read view.

Postfixes bind tighter than prefixes: `-a.len` is `-(a.len)`, and
`+n.first()` clones what `first` returns. There are two exceptions: a
self sigil, below, and the wait sigil. `>` takes a name alone, and a `!` or
`?` after it applies to what the task gives: `>t!` is `(>t)!`. Anything
else after it is written on the parenthesized wait, `(>t).len`, so it
never reads as the task's own, and `>f(x)` is rejected: a call is made a
task and bound first, `t = f(x)&`. Where `=` and `>` touch they are the
match arm's `=>`, so a wait is spaced `x = >t`.

### Self sigils

`?`, `!`, or `<` directly before a *place* (a name, then any `.field`
or `[index]` steps) that a method call follows applies to the place,
the value the method is called on, its self. Postfixes after the call
apply to its result. In a chain, it reaches the self of the first method call
(`!a.b().c(x)` is `(!a).b().c(x)`). `!` makes a write view of any value
([CORE](CORE.md) sentence 4), so it also reaches a self no
name holds, and the fields and elements after it: the value a call
that is no method call makes (`!mk().pop()`), a literal
(`![a, b][0].bump()`), or a parenthesized expression (`!(+s).bump()`).
A call of a call's value is walked through to the first call:
`!a.b(x)(y).g()` is `(!a).b(x)(y).g()`. A function called through a
module or a type reads as a method of a value, so `!lib.mk().bump()`
reaches `lib`: the checker says so, and the call in parentheses,
`!(lib.mk()).bump()`, makes a view of the value it makes.

| Long form | Short form | Meaning |
|---|---|---|
| `(!v).push(x)` | `!v.push(x)` | make a write view of `v`, then push |
| `(!@items).push(k)` | `!@items.push(k)` | a field of `@` in a `!@` method |
| `(!c).set(5)` | `!c.set(5)` | a shared `Cell` changes only by a marked call; the mark leaves `c` read-only |
| `(!grid[r]).bump()` | `!grid[r].bump()` | an element, changed in place |
| `(!v).put[2](x)` | `!v.put[2](x)` | a method with compile-time arguments |
| `(!mk()).pop()` | `!mk().pop()` | make a write view of the value `mk()` makes, a temporary |
| `(!mk().items).push(k)` | `!mk().items.push(k)` | a field of that temporary |
| `(!(+s)).bump()` | `!(+s).bump()` | a parenthesized self |
| `((!v).pop())?` | `!v.pop()?` | the suffix applies to the result |
| `x = (!v).pop() ?? 0` | `x = !v.pop() ?? 0` | a value used, in a binding, an argument, an `as` header, or a result |
| `if (!s).insert(k)` | none | a `Bool` value used keeps its parentheses |
| `(<conn).close()` | `<conn.close()` | move `conn` into `close` |
| `(?p).dist(q)` | `?p.dist(q)` | make a read view of `p`; the same as `p.dist(q)` |
| `(!m).ensure(k, 0) += 1` | `!m.ensure(k, 0) += 1` | the target of an assignment: the self sigil reaches `m`, and the write view the call returns is assigned through |

Only `?`, `!`, and `<` reach self, since they are the modes a
method declares (`?@`, `!@`, `<@`). Every other prefix, and
`?`, `!`, or `<` with no method call after the place, applies to the
whole expression: `*Point.origin()` shares the new `Point`, `-a.len`
negates the length, `!x.v` makes a write view of the field, `<p.f` takes the optional
field, and `?xs[0]` makes a read view of the element. A `?` or `<` before a value a call
makes applies to the whole expression too: `?f(x).g()` makes a read view of what `g`
returns, since a made self is read or taken without a sigil. With
parentheses around the call, `?(p.m())` and `!(p.m())` make a view of its
result. The long form is valid everywhere. `!` never negates: a `!`
is rejected wherever reading it as `not` would also type-check. So the
long form is required for a write call whose `Bool` value is used, `if
(!set).insert(k)`, `ok = (!set).insert(k)`, or `not (!set).insert(k)`
for its opposite. The result is judged with self's type arguments
applied where the call knows them: `!flags.remove(0)` on a
`List[Bool]` is a `Bool`, while in a generic body a `T` stays short.
Every other write call is short wherever its value goes, `x = !v.pop()`, `while
!it.next() as x`, `t = !@new_node(k)` ([SPEC §3](../SPEC.md#objects) has
the checks), a `for` source among them: `for x in !b.drain()` is
`for x in (!b).drain()`. An assignment's target keeps the long form
whatever the call gives, `(!a).at_mut(i).n = 1`.

```rig
obj Stack
  items: List[Int]

  sub push(!@, k: Int)
    !@items.push(k)

  fun pop(!@) -> Int?
    !@items.pop()

  fun total(<@) -> Int
    sum = 0
    for k in ?@items
      sum += k
    sum

sub main()
  s = Stack(items: List())
  !s.push(1)
  !s.push(2)
  !s.items.push(3)
  print(!s.pop() ?? 0)
  print(<s.total())
```

```output
3
3
```

## 6. Operators and precedence

From lowest to highest precedence:

| Operators | Notes |
|---|---|
| `a if c else b` | ternary, right-nested; `e catch return v` and `a ?? return v` take a jump here, and the whole expression before it, and `e catch \|err\|` takes a block below |
| `or` | |
| `and` | |
| `not` | |
| `==` `!=` `<` `>` `<=` `>=` | not chainable |
| `??` `catch` | optional and error fallback, read left to right, as Zig's `orelse` and `catch`: `f() catch none ?? -1` is `(f() catch none) ?? -1`; a handler that compares, joins, or chooses is parenthesized, `f() catch (a if c else b)`; a chain of `??` gives what `a ?? (b ?? c)` does |
| `..` `..=` | a range, `a..b` up to and not including `b`, `a..=b` through `b`: a `for` source, a match pattern, or a slice's index, where a side may be open (`xs[a..]`, `xs[..=b]`); in a slice pattern, the rest (`[first, ..rest]`) |
| `\|` | bitwise or |
| `^` | bitwise xor |
| `&` | bitwise and |
| `<<` `<<%` `>>` | shifts; `<<%` drops the bits it shifts out |
| `+` `-` `+%` `-%` `+\|` `-\|` | `+%` and `-%` wrap; `+\|` and `-\|` saturate, stopping at the type's limits |
| `*` `/` `%` `*%` | `*%` wraps |
| `-x` and the sigils | prefix |
| `f(x)` `a[i]` `a.b` `e!` `e?` | postfix: call, index, member, propagate |

`not` binds looser than a comparison, so a comparison under it is
written in parentheses, `not (a == b)`, never `not a == b`, which
could read as `(not a) == b` ([SPEC §5](../SPEC.md#operators)). `not a
and b` is `(not a) and b`. `as` binds tighter than `and`, in a condition that
binds ([§10](#conditions-that-bind)). There is no `&&`, `||`, `**`,
`++`, or `--`, and prefix `!` makes a write view, never "not". A power
is the method `n.pow(k)` of an integer, or `math.pow(x, y)` of floats. The bitwise
complement of an integer is the method `x.not()`, and the counts of its bits
are the methods `x.leading_zeros()`, `x.trailing_zeros()`, and `x.count_ones()`;
`x.swap_bytes()` reverses its bytes. What each
operator does, and which types it takes, is in
[SPEC §5](../SPEC.md#operators).

## 7. Types

| Form | Written | Meaning |
|---|---|---|
| a named type | `Int`, `Point`, `geo.Point` | a built-in, local, or imported type |
| a generic instance | `List[Int]`, `Pair[Int, ?String]`, `Ring[Int, 4]`, `lib.Wrap[Int]` | [SPEC §3](../SPEC.md#generic-types) |
| optional | `T?` | a `T` or `none` |
| fallible | `T!` | a `T` or an error; a return type only |
| read view | `?T` | [SPEC §7](../SPEC.md#views) |
| write view | `!T` | a parameter's, self's, a result's, or a binding's type ([SPEC §2](../SPEC.md#composite-and-handle-types)) |
| box | `^T` | [SPEC §10](../SPEC.md#boxes-t) |
| shared handle | `*T` | [SPEC §9](../SPEC.md#9-shared-and-weak-handles) |
| weak handle | `~T` | |
| array | `[4]Int`, `[LIMIT * 2]U8`, `[n]T` | a length known at compile time |
| slice | `[]T` | a read-only view |
| writable slice | `![]T` | a write view: where `!T` stands |
| function | `fun(Int, Int) -> Int`, `sub(?String)`, `sub(Int)!` | [SPEC §11](../SPEC.md#function-types) |
| owned closure | `*fun(Int) -> Int`, `*sub()` | |
| weak closure | `~fun(Int) -> Int` | |
| callable view | `?fun(Int) -> Int`, `?sub(Int)` | a parameter's, a local's, or a result's type |
| API object | `?{Shape}`, `!{Shape}`, `^{Shape + Owned + Print}`, `*{Shape}`, `~{Shape}`, `*{Shape + Syncs}` | a value of some type that provides `Shape`, behind a view, a box, a counted handle, or a weak one ([SPEC](../SPEC.md#api-objects)) |
| vector | `Simd[U8, 16]`, `Simd[Bool, 64]`, `Simd[F32, n]` | lanes operated on together ([SPEC §2](../SPEC.md#vectors)) |
| table, slot | `Table[Type, 1024]`, `Slot[1024]` | `n` slots from the start, and a number below `n` that names one ([SPEC §10](../SPEC.md#table)) |

The primitive types are `Int` (the same as `I64`), `I8` `I16` `I32`
`I128`, `U8` `U16` `U32` `U64` `U128`, `Float` (the same as `F64`),
`F32`, `Bool`, `?String`, `Static`, and `Void`; [SPEC §2](../SPEC.md#2-types) lists
what each holds. `error` holds an error of any set
([SPEC §13](../SPEC.md#any-error)). `String`, owned text, is a built-in type
([SPEC §10](../SPEC.md#string)).

**How the sigils combine.** The holding sigils `^`, `*` and `~` bind to
the type after them, tighter than the suffixes: `^Node?` is an optional
box, `*User?` an optional shared handle and `~User?` an optional weak
handle, while a box or handle of an optional is written `^(Node?)`,
`*(User?)`. A value is held one way on the heap, so `^^T`, `^*T`, `*^T`,
`^~T`, `**T`, and `*~T` are rejected. A box may hold a read view, written
`^?T`. A view sigil applies to the whole
type after it, suffixes included: `?User?` and `!User?` view an
optional, and `?*User?` views an optional handle. Prefixes compose right
to left: `?*Node` is a read view of a shared handle, and
`*Cell[List[*sub()]]` a shared cell holding a list of owned closures.
The element of a slice or array takes the suffixes (`[]Int?` is a slice
of optionals), and a function type takes none, so an optional slice,
array, or function type is written in parentheses: `([]Int)?`,
`(*sub())?`. So is an optional of an optional, `(User?)?`, since `??`
is an operator. Suffixes read left to right: `S?!` is an `S?` that may
fail, and `(?S)?` an optional read view of an `S`.

```rig
obj User
  name: ?String

fun named(u: ?*User?) -> Bool
  u != none

sub main()
  a: *User? = none
  b: *User? = *User(name: "ada")
  print(named(?a), named(?b))
```

```output
false true
```

```rig reject
obj User
  name: ?String

sub main()
  c: *(User?) = none
```

```error
`none` needs an optional type; `*(User?)` is not optional (write `*(User?)?`)
```

**Array lengths.** An array's length is an integer, a constant
(`[LIMIT]T`, `[lib.N]T`), a compile-time parameter (`[n]T`), or
arithmetic on integers and constants with `+`, `-`, `*`, `/`, `%`, and
parentheses (`[LIMIT * 2 + 1]U8`). `[2][3]Int` is two arrays of three.
In a binding's annotation a length may be `_`, the length of the value
given: `items: [_]Item = [.(weight: 1, value: 1), .(weight: 3, value:
4)]` is a `[2]Item` ([SPEC "Arrays"](../SPEC.md#arrays)).

**Function types** write the result after `->`, as the declaration they
describe does: `fun area(w: Int, h: Int) -> Int` has the type
`fun(Int, Int) -> Int`. A suffix belongs to the result, so
`fun(Int) -> Int!` returns an `Int!`, and a fallible `sub` type ends in
`!`: `sub(Int)!`.

## 8. Declarations

A declaration lives at module level; there are no nested functions or
types. `pub` before a declaration exports it to importing modules
([SPEC §14](../SPEC.md#14-modules)). By convention, which the test suite
checks of Rig's own code, one blank line separates top-level
declarations, though one-line ones (`use`, constants, `extern`,
`type`) may stand together.

### Functions

```rig
fun area(w: Int, h: Int) -> Int
  w * h

fun sign(n: Int) -> Int
  return 1 if n > 0 else -1 if n < 0 else 0

sub report(label: ?String, n: Int)
  print(label, n)

sub main()
  report("area", area(3, 4))
  report("sign", sign(-7))
```

```output
area 12
sign -1
```

- `fun name(params) -> R` returns an `R`, and `sub name(params)`
  returns nothing. The first word says which.
- A `sub` that may fail ends its header with `!`:
  `sub save(p: Page)!`. A `fun` that may fail returns `T!`.
- A parameter is `name: Type`, and may have a default:
  `by: Int = 10`, which makes it an option, given by name, so the
  required parameters come before the options (a callback, which a
  closure written last fills, may follow them). A parameter the body
  ignores may be named `_`, and has no default. A
  closure the body calls at most once is written `f: once ?fun() -> T`
  ([SPEC](../SPEC.md#closures-called-once)).
- A function always writes its parameter list, even when empty, as
  its calls (`f()`) and its type (`sub()`) do: `sub main()`,
  `fun answer() -> Int`. A module-level `fun` with compile-time
  parameters and no parameter list is a compile-time function, which
  runs when Rig checks the program: `fun cap[n: Int] -> Int`, called
  `cap[8]` ([SPEC](../SPEC.md#compile-time-functions)).
- The body's last expression is its value; `return e` leaves early.
- Several results are a list of types in parentheses, `-> (Int, Int)`,
  given by `return a, b` and bound by name, `q, r = divmod(17, 5)`
  ([SPEC §3](../SPEC.md#several-results)). The list may fail or be absent
  as a whole: `-> (A, B)!`, `-> (A, B)?`.
- A result that holds a view may say which parameters it views, after
  its type: `-> ?Item from a`, `-> ?String from a, b`, `-> ?T from
  @`, a path of self, `-> ?String from @text`, or `-> ?String from
  static` for only what lives for the whole program ([CORE sentence
  7](CORE.md#2-the-core-in-ten-sentences)).
- A function that keeps a view parameter names it last on its header:
  `sub watch(!@, s: ?String) keeps s`, `fun bind(!@, s: ?String)
  -> ?String from s keeps s`, `sub save(p: !Page, s: ?String)!
  keeps s` ([CORE sentence 7](CORE.md#2-the-core-in-ten-sentences)).
- Compile-time parameters go in brackets after the name:
  `fun larger[T: Num](a: T, b: T) -> T`, `sub show[n: Int]()`
  ([Generics](#generics-and-compile-time-parameters)).
- A marker before `fun` or `sub` says how calls compile, and changes no
  meaning: `inline fun number(s: ?String, i: Int) -> Num` inlines the
  function at every call, and `called fun document[dense: Bool](...)`
  keeps every call a call ([SPEC §3](../SPEC.md#function-markers)). A
  function takes one marker, and a method takes one as any function
  does (`inline fun Point.norm(?@) -> Int`).
- `rarely`, alone as the first line of a function's body, a branch of
  `if` or `match`, a `catch` handler, or a loop's body, says the block
  rarely runs, so the code around it is laid out for the case that does
  not: a function so marked is cold and stays out of line (`fun
  utf8_text(s: ?String, i: Int) -> Int` with `rarely` as its body's
  first line), and any other block so marked is unlikely and stays
  near ([SPEC](../SPEC.md#rarely)).

A definition without its parameter list is rejected, with the header
to write:

```rig reject
sub main
  print(1)
```

```error
write `sub main()`: a function's parameter list is always written, even when empty
```

### Objects

An `obj` lists its fields, then its methods and at most one `drop`
body. A field is `name: Type`, with an optional default value
(`y: Int = 0`). `pub name = value`, with no type, is a constant of
the object's type, read through it with no call (`pub zero =
Point(x: 0)`, then `Point.zero`). Its header may name, after a colon, the built-in APIs
it gives a meaning of its own, `obj Version: Ord`, `enum Suit: Ord`,
`obj Name: Eq + Hash` ([SPEC, Bounds](../SPEC.md#bounds)), and the APIs of
the program's own it provides, `obj Square: Shape + Print` ([SPEC,
APIs](../SPEC.md#apis)).

```rig
obj Point
  x: Int
  y: Int = 0

  fun origin() -> Self
    Point(x: 0)

  fun length2(?@) -> Int
    @x * @x + @y * @y

  fun plus(?@, other: ?Point) -> Point
    Point(x: @x + other.x, y: @y + other.y)

  sub shift(!@, dx: Int)
    @x += dx

sub main()
  p = Point.origin()
  q = Point(x: 3, y: 4)
  r = p.plus(?q)
  !r.shift(10)
  print(r, q.length2())
```

```output
Point(x: 13, y: 4) 25
```

A method that takes self, `@`, as its first parameter is an instance
method; one without is an associated function, called through the type
(`Point.origin()`). `Self` names the enclosing type.

Inside a method, `@` is self, the value the method was called on, and
`@name` is self's member `name`, the name touching the `@`: `@x` is the
field `x`, and `@norm()` calls the method `norm`. Read `@x` as "my x":
`@hits += 1` is "my hits go up by one", and `!out.push(@)` is "push me
onto `out`". A name with no `@` is a local or parameter, never a
member. At the call, the value before the `.` (`p` in `p.m()`) is
what self is inside the method.

| Takes self as | Called as |
|---|---|
| `?@` | `p.m()`, or `?p.m()` |
| `!@` | `!p.m()` |
| `<@` | `<p.m()`, or on a temporary |
| (none) | `Point.origin()` |

Only self takes its sigil before it, and no type; other parameters
put the sigil on the type (`other: ?Point`). A drop body is written
like a method that takes self as `!@`, with no name: `drop(!@)`. `pub` before a
field or method exports it: `pub x: Int`, `pub fun sum(?@) -> Int`.
`pub ?x: Int` (or `pub ?x: Int = 0`) exports a field to read only: the
read sigil before the name says other modules get a read view, and
only the declaring module writes it ([SPEC §14](../SPEC.md#14-modules)).
It is not an optional type, which is written after the type:
`pub x: Int?`.

A method may be declared outside the body, at module level in the
type's module, written as it is called: `fun Point.length(?@) ->
Int`, `sub Point.shift(!@, dx: Int)`, `pub fun Point.origin() ->
Self`. After a name, `[]` is compile time: a generic type's method
repeats the type's parameters as its declaration names them, then
gives its own, `fun Wrap[T].map[U](?@, f: fun(T) -> U) -> Wrap[U]`;
a bound there is the method's, `fun Wrap[T: Print].show(?@)`
([SPEC, APIs](../SPEC.md#apis)).
It is the same member written in the body ([SPEC
§3](../SPEC.md#methods-outside-the-body)); a `drop` body stays in the
body.

```rig
obj Point
  x: Int
  y: Int

fun Point.length2(?@) -> Int
  @x * @x + @y * @y

sub Point.shift(!@, dx: Int)
  @x += dx

sub main()
  p = Point(x: 3, y: 4)
  !p.shift(1)
  print(p.length2())
```

```output
32
```

`unique` after the name (or the type parameters) declares a unique
object, whose values move instead of copying
([SPEC](../SPEC.md#kinds-of-value)):

```rig
obj Ticket unique
  id: Int

sub main()
  t = Ticket(id: 7)
  u = <t
  print(u.id)
```

```output
7
```

`exact` after the name declares an object held as declared: its fields
in declaration order with no padding between them, so its bytes are
its fields' bytes, as a file of records lays them out
([SPEC](../SPEC.md#objects)). Padding is written as a field:

```rig
obj Entry exact
  key: U32
  tag: U8
  _pad: [3]U8 = [3 of 0]

sub main()
  print($size(Entry), Entry(key: 1, tag: 2).tag)
```

```output
8 2
```

### Enums

An `enum` lists variants, then methods. A variant is a name, a name
with an integer value (`ok = 200`), or a name with payload fields
(`circle(radius: Int)`).

```rig
enum Status
  ok = 200
  missing = 404

enum Shape
  circle(radius: Int)
  rect(w: Int, h: Int)
  point

  fun area(?@) -> Int
    match @
      .circle(r) => 3 * r * r
      .rect(:w, :h) => w * h
      .point => 0

sub main()
  s: Shape = .rect(w: 2, h: 5)
  c = Shape.circle(2)
  st: Status = .missing
  print(s.area(), c.area(), s, st == .missing)
```

```output
10 12 .rect(w: 2, h: 5) true
```

A variant is written `.name` where its enum is known from context, or
`Type.name`. A payload variant is built with its fields named,
`.rect(w: 2, h: 5)`, and one with a single field also takes it by
position: `.circle(2)` is `.circle(radius: 2)`.

### Error sets

`error Name` lists the error values a fallible function may fail with.
A function fails with one by naming its set, `return NetError.timeout`,
and each error belongs to its set: another set's `timeout` is a
different error.

```rig
error NetError
  timeout
  refused

sub main()
  e: NetError = .timeout
  print(e, e matches NetError.timeout)
```

```output
NetError.timeout true
```

### Type aliases

`type Name = T` gives a type a second name.

```rig
type UserId = Int

obj Point
  x: Int

type P = Point

sub main()
  id: UserId = 5
  p = P(x: id)
  print(p.x + 1)
```

```output
6
```

### APIs

`api Name` declares at the top of a module the methods a type provides,
each a method that takes self first, without a body when it is
required and with one when it is a default; `api Name: A + B` builds on
other APIs. `add Type: Name` gives an API to a type its header cannot
name, with the methods in its body, and `add Wrap[T: Bound]: Name` to a
generic type under a bound; a value parameter is named as a type
parameter is, `add Slot[n]: Name` ([SPEC, APIs](../SPEC.md#apis)). `type
Item` in an API declares an associated type, which a bounded body reads
`S.Item` and bounds as an entry of its own: `[S: Source, S.Item: Ord]`.

```rig
api Shape
  fun area(?@) -> Float

api Named: Shape
  fun id(?@) -> Int

obj Tile: Named
  n: Int

  fun area(?@) -> Float
    1.0

  fun id(?@) -> Int
    @n

add Int: Shape
  fun area(?@) -> Float
    Float(@)

fun count[T: Shape](xs: ?List[T]) -> Int
  xs.len

sub main()
  tiles = List([Tile(n: 7)])
  print(count(?tiles), tiles[0].id())
```

```output
1 7
```

### Generics and compile-time parameters

After a name, square brackets give compile-time arguments and
parentheses give run-time ones. Indexing is the one familiar exception.
In a bracket list after a declared
name, a bare name is a type parameter, `Name: Ord` or `Name: Hash +
Print` one with bounds, and `name: Type` a compile-time value. A type
parameter starts with a capital letter and a value with a lowercase
one ([SPEC, Bounds](../SPEC.md#bounds)). There is no `<T>` and no
`comptime` keyword.

| | Declared | Used |
|---|---|---|
| generic type | `obj Pair[T, U]`, `enum Option[T]` | `Pair[Int, ?String]`, `Pair(first: 1, second: "x")`, `Option[Int].some(7)` |
| generic function | `fun pick[T](a: T, b: T, first: Bool) -> T` | `pick(3, 7, true)`, `pick[Float](1, 2, false)` |
| with bounds | `fun larger[T: Num](a: T, b: T) -> T`, `obj Index[K: Hash + Print]` | `larger(3, 7)`, `larger[Float](1, 2)` |
| generic method | `fun map[U](?@, f: fun(T) -> U) -> Wrap[U]` | `b.map(label)` |
| compile-time value | `fun check[mode: Mode](n: Int)` | `check[.strict](5)` |
| both | `sub rep[T: Print, n: Int](x: T)` | `rep[?String, 3]("hi")` |
| a length | `fun sum[n: Int](xs: [n]Int)` | `sum([1, 2, 3])`, `sum[3](xs)` |
| a type with a value | `obj Ring[T, n: Int]` | `Ring[Int, 4]`, `Ring(items: [4 of 0])` |
| compile-time function | `fun cap[n: Int] -> Int` | `cap[8]`, `[cap[8]]Int`, `Ring[Int, cap[2]]` |

Every generic states its bounds: what its body does with a `T`, its
bounds name, and one that only moves, stores, and gives back a `T`
needs none (`pick`). A missing bound is an error with the bounds to
write ([SPEC, Bounds](../SPEC.md#bounds)).

A method's own parameters sit beside its type's: inside `Wrap[T]`,
`fun map[U]` has both `T` and `U`. A call gives every compile-time
argument in brackets, or none and lets them be inferred
([SPEC §3](../SPEC.md#generic-functions)). A function with no run-time
parameters writes `()` after its brackets, in its declaration as in a
call: `sub show[n: Int]()` is called `show[3]()`. A `fun` without them
is a compile-time function: no parentheses, nothing when the program
runs. `fun cap[n: Int] -> Int` is called `cap[3]`, and its value is a
constant ([SPEC](../SPEC.md#compile-time-functions)).

```rig
obj Wrap[T: Copy]
  v: T

  fun map[U](?@, f: fun(T) -> U) -> Wrap[U]
    Wrap(v: f(@v))

fun larger[T: Num](a: T, b: T) -> T
  a if a > b else b

sub rep[T: Print, n: Int](x: T)
  for i in 0..n
    print(i, x)

fun label(n: Int) -> ?String
  "big" if n > 9 else "small"

sub main()
  b = Wrap(v: 12)
  print(b.map(label).v, larger(3, 7), larger[Float](1, 2))
  rep[?String, 2]("hi")
```

```output
big 7 2.0
0 hi
1 hi
```

### Constants

A binding at module level is a constant: `LIMIT = 10`,
`names = ["low", "high"]`, `pub unit: U8 = 10`, a table of plain-data
objects, `ITEMS: [_]Item = [.(weight: 1, value: 1), .(weight: 3, value: 4)]`.
It is written with `=`
([SPEC §3](../SPEC.md#constants)), and may name any constant
of its module, before or after it.

### Tests

`test "name"` (or `test 'name'`) declares a block that `rig test` runs when it is in the file or directory module `rig test` is given, not in a module that one imports.

It takes one argument, its name. It fails when its last line, or a
`return`, gives a `Bool` that is `false`; when a `!` passes an error out
of it; or when it panics. Otherwise it passes
([SPEC §3](../SPEC.md#tests)).

### Imports and extern

`use name` imports the module `name.rig` or the directory `name/`,
whose `pub` declarations are then named `name.decl` and `name.Type`
([SPEC §14](../SPEC.md#14-modules)). A dotted path names a directory and
binds its last name: `use checker.binder` imports `checker/binder/` as
`binder`. `use std.name` imports a module of the standard library
([STD.md](STD.md)), named `name` here, and `as` names a module
otherwise: `use geo as g`, `use std.os as o`. A `use` applies to the
file it is in, so each file of a directory module uses the modules it
names, and a `use` its file never names is an error. `extern fun name(params) -> R`,
`extern sub name(params)`, and `extern name: T` declare C functions and
data ([SPEC §15](../SPEC.md#15-raw-code-and-ffi)). In the standard library,
`extern zig "file.zig"` holds an indented list of `fun` and `sub`
declarations without bodies, and constants `name: T`, which that Zig
file implements ([SPEC §15](../SPEC.md#zig-backed-declarations)).

## 9. Bindings and assignment

| Form | Meaning |
|---|---|
| `x = e` | declare `x`, or assign the visible `x` (through it, when `x` holds a write view) |
| `x: T = e` | declare with a type |
| `new x = e`, `new x: T = e` | declare a new `x` shadowing the visible one; `e` may read the old |
| `x = <y` | move `y` into `x` |
| `x += e`, and `-=` `*=` `/=` `%=` `+%=` `-%=` `*%=` `+\|=` `-\|=` `&=` `\|=` `^=` `<<=` `<<%=` `>>=` | compound assignment |
| `p.f = e`, `xs[i] = e` | assign a field or an element |
| `_ = e` | evaluate `e` and discard it |
| `q, r = f()` | bind each of a call's several results, left to right, as `x = e` binds; `_` discards one |
| `new q, r = f()` | declare new names for them |

There is no `let`, `var`, or `const`. The first `x = e` in a scope
declares `x`, and later ones assign it. At module level every binding
is a constant.

```rig
sub main()
  x = 1
  x = x + 1
  limit = 10
  new x = "now a string"
  total = 0
  total += limit
  print(x, total)
```

```output
now a string 10
```

A local may not reuse a visible name without `new`, and every local
must be read; [SPEC §4](../SPEC.md#4-bindings-and-assignment) has the
rules.

## 10. Statements and control flow

A statement is one of:

- an expression: a call, a propagation (`f()!`), a `catch`, or a block
  form (`if`, `while`, `for`, `match`);
- a binding or assignment ([§9](#9-bindings-and-assignment));
- a drop, `<x`: a move to nowhere, which drops what it takes now
  (`<x`, `<s.f`); where a value is used (a `fun`'s last line, the last
  line of a closure that gives a value, a branch whose value is used),
  `<x` moves the value there;
- `pass`, which does nothing;
- `return`, `return e`, `break`, `break e`, `break $label`,
  `break $label e`, `continue`, `continue $label`;
- `panic(a, b, ...)`, which ends the program; it may also stand as a
  branch's value: in a ternary, a `match` arm, after `??`, or as a
  `catch` handler ([SPEC §17](../SPEC.md#panic));
- `defer` or `errdefer` with a statement or block (a one-line
  statement may not declare a name), and `errdefer <u`, which runs
  nothing ([below](#defer-and-errdefer));
- a `raw` block ([SPEC §15](../SPEC.md#15-raw-code-and-ffi));
- a labeled loop, `match`, or `raw` block, `$name: stmt`, or a label
  alone on a line over the block it names, `$name:`.

### if

`if cond` takes an indented block, `else if` chains, and `else` ends
the chain. Where its value is used, `if` is an expression, and the
one-line form is `a if c else b` (Python's order, not C's `c ? a : b`).
Its condition binds names as a block's does, and they are seen by the
value before `if` only: `v.id if r as v else 0`,
`r * r if s matches .circle(r) else 0`.

```rig
sub main()
  x = 5
  if x > 10
    print("big")
  else if x > 3
    print("medium")
  else
    print("small")
  print("odd" if x % 2 == 1 else "even")
```

```output
medium
odd
```

### Guards

A simple statement (a call, a binding or assignment, a drop, `return`,
`break`, or `continue`) may end with `if cond`, and then runs only when
`cond` holds, like Ruby's statement modifier.

```rig
fun first_over(limit: Int) -> Int
  i = 0
  loop
    i += 1
    return i if i > limit

sub main()
  x = 5
  print("big") if x > 3
  x += 1 if x < 10
  print(first_over(3), x)
```

```output
big
4 6
```

A guard ends a statement and covers all of it: in
`n = parse(s) catch |e| f(e) if ready`, the guard covers the whole
binding, `catch` included, not the handler alone. Inside an expression,
write the ternary.

```rig
error E
  bad

fun parse(s: ?String) -> Int!
  return E.bad if s == "x"
  s.len

sub main()
  n = 5
  n = parse("x") catch |e| (-1 if e matches E.bad else -2) if false
  print(n)
  n = parse("x") catch |e| (-1 if e matches E.bad else -2) if true
  print(n)
```

```output
5
-1
```

A guard takes no block: `return if c` is always a guard, and a deeper
line after it is rejected. A function's value is its last expression, so
an `if` there needs no `return`; inside a loop, put `return` in each
branch.

```rig reject
fun sign(x: Int) -> ?String
  return if x > 0
    "positive"
  else
    "zero"
```

```error
a guard `if` ends its statement and takes no block; put `return` in each branch, or leave it out where the `if` is the function's last expression
```

```rig
fun sign(x: Int) -> ?String
  if x > 0
    "positive"
  else if x < 0
    "negative"
  else
    "zero"

sub show(x: Int)
  return if x < 0
  print(sign(x))

sub main()
  show(3)
  show(-2)
  show(0)
```

```output
positive
zero
```

### while

```rig
sub main()
  i = 0
  while i < 5 : i += 1
    continue if i == 1
    break if i == 4
    print(i)
  n = 3
  while n > 0
    n -= 1
  loop
    n += 1
    break if n == 2
  print("done", n)
```

```output
0
2
3
done 2
```

`while cond : step` runs `step`, an assignment or a call, after each
iteration. `while e as x` loops while the optional `e` has a value
([Conditions that bind](#conditions-that-bind)). `loop` repeats its
block until a `break` or another jump leaves it; `while true` is
written `loop`. No loop has an `else`: to act when nothing matched,
test first, `if not xs.any(f)`, or take a chain's result,
`xs.find(f) ?? d`.

### for

`for x in source` walks a range `a..b` or `a..=b`, an array, a slice, a `?String`
(its bytes), a `List`, or an iterator, a value whose type has
`next(!@) -> T?` (`for x in !it` is `while !it.next() as x`).
Two names are a key, then its value: `for i, x in xs` binds the index
first, `for k, v in m` each key and value of a Map, and over an
iterator, a chain, or a Set the first counts the items from 0
(`for n, line in s.lines()`); a range has none, and a `zip`'s two
names are its two items. `for e in m` binds each entry, `e.key` and
`e.value`, and `for x in s` each member of a Set. A sigil on the
source says how the loop holds it.

`for 0..8` repeats its body 8 times; any other loop names its variable,
or writes `_`: `for _ in xs` runs the body once per item and binds
nothing, and `for _ in !it` advances an existing iterator to its end.
`for xs` is an error. There is no implicit `it`; `it` is an ordinary
name.

```rig
sub main()
  total = 0
  for i in 0..5
    total += i
  for 0..2
    total += 100
  for i in 1..=3
    total += i
  for i, c in ["a", "b"]
    print(i, c)
  print(total)
  xs = [1, 2, 3]
  for x in !xs
    x *= 10
  print(xs)
```

```output
0 a
1 b
216
[10, 20, 30]
```

| Loop | Element |
|---|---|
| `for x in xs`, `for x in ?xs` | each element read in place: a copy of plain data, a view of anything else, kept by `?x` or by the header's `?` ([SPEC](../SPEC.md#names-a-header-binds)); also of a List or array a shared handle holds (`h: *List[T]`) |
| `for x in !xs` | a write view of each element |
| `for x in <v` | each element of a List, owned; `v` is consumed |
| `for x in !it`, `for x in mk()` | each value an iterator gives, advancing `it` where it stands, or a value made here |

A source made there (`for x in mk()`) is taken; [SPEC §6](../SPEC.md#for)
has the rules.

### Labels, break, and continue

`$name:` before a loop labels it, and `break $name` or `continue $name`
names it from an inner loop. A `match` or `raw` statement may be
labeled too, and `break $name` leaves it. A label alone on a line
names the indented block under it, which `break $name` leaves (no
`continue` names a block). No other statement takes a label, and none
takes two. A jump after `??` or `catch` names a label
the same way, `v = next() ?? continue $outer`, also in a `while`
header: `while more() ?? break $outer : i += 1`.

A label's `$` touches its name, and so does the `:` that declares it;
a jump names it with no `:`. `$size(T)`, with the `(` touching the
name, asks the compiler about a type ([§11](#calls)) instead, after a
jump too, so `break $outer (x)` leaves `outer` with the value `(x)`;
the value stands apart from the label.

```rig
sub main()
  $outer: for i in 0..3
    for j in 0..3
      continue $outer if j > i
      break $outer if i == 2
      print(i, j)
```

```output
0 0
1 0
1 1
```

```rig
sub main()
  xs = [4, 8, 15]
  $scan:
    for x in xs
      if x > 10
        print("big", x)
        break $scan
    print("none big")
  print("done")
```

```output
big 15
done
```

### Loops as values

`loop` is the one loop that gives a value: `r = loop` ... `break v`,
and every `break` that leaves it carries one. Labeled, `r = $found:
loop`, it is left from an inner `for` by `break $found v`. A `for` or `while` gives
none, and a `break` in one carries none: a search is a chain
(`xs.find(f) ?? d`), `xs.index_of(x)` on a List, or a function that
returns from its loop.

```rig
fun index_of(xs: ?[4]Int, target: Int) -> Int
  for i, x in xs
    return i if x == target
  -1

sub main()
  xs = [3, 1, 4, 1]
  print(index_of(?xs, 4), index_of(?xs, 9))
  ys = List[Int]([3, 1, 4, 1])
  print(ys.index_of(1) ?? -1, ys.find(|y| y > 3) ?? -1)
  n = 27
  steps = 0
  last = loop
    break steps if n == 1
    n = n / 2 if n % 2 == 0 else 3 * n + 1
    steps += 1
  print(last)
```

```output
2 -1
1 4
111
```

### match

`match subject` takes an indented list of arms. An arm is
`pattern => body`, where the body is a statement on the arm's line or
an indented block below it; every arm takes its `=>`. A
pattern may list alternatives (`0, 1 =>`), which bind the same names or
none (`.failed(code: c), .timed_out(c) =>`), and end with a guard
(`k if k < 0 =>`); [§12](#12-patterns) lists the patterns. A test of
one pattern is `x matches P`, a `Bool`. The first
arm that matches runs, and there is no fallthrough.

```rig
fun kind(n: Int) -> ?String
  match n
    0, 1 => "unit"
    k if k < 0 => "negative"
    2..10 => "small"
    _ => "large"

sub main()
  print(kind(1), kind(-4), kind(7), kind(99))
  match 7
    1 => print("one")
    other =>
      print("got", other)
```

```output
unit negative small large
got 7
```

Every value the subject can have needs an arm, so an arm with nothing
to do is written `_ => pass`. `pass` is a statement that does nothing,
for a match arm, loop body, branch, or function body with no work; it
has no value, so an arm or branch whose value is used cannot be `pass`.

```rig
enum Light
  red
  amber
  green

sub stop(l: Light)
  match l
    .red => print("stop")
    _ => pass

sub later()
  pass

sub main()
  stop(.red)
  stop(.green)
  later()
```

```output
stop
```

The subject takes a sigil the way a `for` source does: `match e` and
`match ?e` read the payloads, `match !e` binds write views of them,
and `match <e` consumes `e` ([SPEC §6](../SPEC.md#match)). A payload kept
past its use is written `?v`, or `match ?e`
([SPEC §7](../SPEC.md#names-a-header-binds)).

### defer and errdefer

`defer` takes a statement or a block, and runs it when the enclosing
block exits, in reverse order. `errdefer` runs only when the function
fails, so it goes only in a function that can fail.

```rig
sub main()
  defer print("cleanup 1")
  defer
    print("cleanup 2")
  print("body")
```

```output
body
cleanup 2
cleanup 1
```

`errdefer <u`, alone on the line after `u` is declared, says that `u` is
given up where an error leaves the function. A task that can fail needs it
before a `!` that would drop it
([SPEC §6](../SPEC.md#defer-and-errdefer)).

```rig
fun half(n: Int) -> Int!
  n / 2

fun both(a: Int, b: Int) -> Int!
  t = half(a)&
  u = half(b)&
  errdefer <u
  x = >t!
  x + >u!

sub main()
  print(both(2, 6) catch -1)
```

```output
4
```

### Conditions that bind

An `if` or `while` condition binds the value inside an optional with
`as`, and joins bindings and `Bool` conditions with `and`
([SPEC §12](../SPEC.md#12-optionals)):

| Form | Binds |
|---|---|
| `if a as x` | the value inside `a`; `else` runs for `none` |
| `if ?a as x`, `if !a as x` | a read or write view of the value inside `a` |
| `if <p.f as x` | the value taken out of a field, which is left `none` |
| `while a as x` | each value `a` produces |
| `while !q.pop() as x` | what a call that makes a write view of its self returns |
| `if a as x and x > 0 and b as y` | in order, each part only when the ones before it held |
| `if a as _` | nothing: a test for a value |
| `if f() as a, b`, `while f() as a, b` | each of the several results inside the optional a call gives, `-> (A, B)?` |
| `v.id if a as v else 0` | a ternary's condition binds as an `if`'s does, for the value before `if` only |

`as` stands nowhere else: not under `or` or `not`, and not in a
guard's condition.

## 11. Expressions

### Calls

Every call has parentheses, wherever it stands, and they touch the
callee: `f(x)`, never `f (x)`. A name alone never runs code:
`greet` is the function, a value, and `greet()` calls it.

```rig
fun add(a: Int, b: Int) -> Int
  a + b

sub main()
  print(add(1, 2))
  print(add(1, 2), add(3, 4))
  print((1 + 2) * 3)
  total = add(1, 2)
  if add(total, 1) > 3
    print(total)
```

```output
3
3 7
9
3
```

```rig reject
fun twice(n: Int) -> Int
  n * 2

sub main()
  x = twice 5
  print(x)
```

```error
unexpected `5`
```

Arguments go by position, in parameter order, or by keyword,
`name: value`, in any order. Positional arguments come first. A
parameter with a default is an option: it may be left out, and it is
given by keyword, never by position
([SPEC "Functions"](../SPEC.md#functions)).

```rig
fun scaled(n: Int, by: Int = 10) -> Int
  n * by

sub main()
  print(scaled(3, by: 2), scaled(by: 4, n: 5), scaled(3))
```

```output
6 20 30
```

```rig reject
fun scaled(n: Int, by: Int = 10) -> Int
  n * by

sub main()
  print(scaled(3, 2))
```

```error
`by` has a default, so it is an option, given by name: `by: 2`
```

`..name: T` among a function's parameters is a group: `T`'s fields
become the function's name-only options, and the body reads them as
`name.field`. `..v` among a call's arguments is a spread: it gives a
stored value's fields to the group of its type, a field named beside it
winning, before it or after it. `name:` alone, followed by `,` or `)` on
its line, is `name: name` ([SPEC "Functions"](../SPEC.md#functions)).
`..` then reads by where it stands: a range or an open slice in brackets,
`xs[..b]`; a group in a parameter list; a spread in a call's parentheses.

```rig
obj Net
  timeout: Int = 30
  retries: Int = 3

sub fetch(url: ?String, ..net: Net)
  print(url, net.timeout, net.retries)

sub main()
  saved = Net(retries: 5)
  timeout = 1
  fetch("a", retries: 9)
  fetch("b", ..saved, timeout:)
```

```output
a 30 9
b 1 5
```

A closure whose body is an assignment (`|!total, n| total += n`) is the
last argument of a call. A method is called on a value, `p.m(args)`,
with a self sigil when it writes or consumes self
([§5](#self-sigils)); an associated function through its type,
`Point.origin()`; and a builtin with `$`: `$size(Int)`.

A call with `&` touching its `)` runs as a task, concurrently with what
follows, and gives a `Task[T]` at once: `t = sq(4)&`, then
`>t` for the result ([SPEC §18](../SPEC.md#18-tasks)).

### Function values

A function's name, or a method named through its type, is a value of a
function type. A method's first parameter is then what it takes as self.
A function with options, inline or in a group, is not a value, since a
call through one gives every argument by position: a closure that calls
it is.

```rig
fun twice(n: Int) -> Int
  n * 2

fun apply(f: fun(Int) -> Int, x: Int) -> Int
  f(x)

obj Counter
  n: Int

  sub bump(!@)
    @n += 1

sub main()
  g = twice
  print(apply(g, 5), apply(twice, 1))
  c = Counter(n: 0)
  bump = Counter.bump
  bump(!c)
  bump(!c)
  print(c.n)
```

```output
10 2
2
```

### Constructors

An object is built by calling its name with its fields named,
`Point(x: 1, y: 2)`, leaving out fields that have defaults. An object
with exactly one field also takes it by position: `Meters(3.5)`, and
the built-ins `^x`, `*Cell(0)`, and `*Signal(0)`. A payload variant
is built the same way, `.rect(w: 2, h: 5)` or `Shape.circle(2)`, and a
generic type's arguments may be given in brackets:
`Pair[Int, Float](first: 1, second: 2.5)`, `List[Int]()`,
`Option[Int].some(7)`. A `List` is built empty, `List()` or
`List(capacity: 16)`. A `String` is built from any values, each written
as `print` writes it: `String("n=", n)`, or `String()` for an empty one.
An object of plain data is updated from a stored value with a spread,
`Point(x: 9, ..p)`: a copy of `p` with `x` set ([SPEC
"Objects"](../SPEC.md#objects)).

Where an object type is expected, `.(fields)` builds it, as `.rect(w:
2, h: 5)` builds a variant: `p: Point = .(x: 1, y: 2)`,
`area(.(w: 2, h: 5))`, `items: [2]Item = [.(weight: 1, value: 1),
.(weight: 3, value: 4)]`, `.(3.5)` where a `Meters` goes. Its arguments
are those of the named call, `name:` and `..p` among them; with no
expected type it is rejected: write `Point(...)`, or annotate the
binding. `items: [_]Item = [...]` keeps such rows on the stack, and
`List[Item]([...])` on the heap.

### Members, indexes, and slices

| Form | Meaning |
|---|---|
| `p.x`, `p.m()` | a field (a field read never runs code), a method call |
| `xs[i]` | an element, bounds-checked |
| `s[a..b]` | a slice of a `?String`, itself a `?String` |
| `?xs[a..b]`, `!xs[a..b]` | a read or write slice of an array or List |
| `?t[a..b]` | a view of part of a String: a `?String` viewing it |
| `f(xs[a..b])` | `f(?xs[a..b])` where `f` takes a `[]T` or a `?String`: a slice argument is a view as its name is |
| `xs[a..=b]`, `xs[..=b]` | a slice through `xs[b]` |
| `xs[a..]`, `xs[..b]`, `xs[..]` | a slice with an open side |
| `?a` where a `[]T` is expected | `?a[..]`; `!a` where a `![]T` is |
| `?t` where a `?String` is expected | `?t[..]` of a String |
| `xs.len`, `s.len`, `v.len` | a length, a field |
| `e.text`, `Color.from_text(word)` | a plain enum value's name, a `Static`; the variant of that name, or `none` ([SPEC](../SPEC.md#enums)) |
| `mod.name`, `mod.Type.name` | a module's declaration or a type's member |

A view of a place is never the base of a path: `(!p).x`, `(?xs)[0]`,
and `(<(!p)).x` are rejected, and written `p.x` where the path is read
or assigned, and `!p.x` or `?xs[0]` where it is viewed
([SPEC](../SPEC.md#views)). A
method's self, `(!s).insert(k)`, a value that branches,
`(!a if c else !b).x`, and a view of a slice, `(?t[..])[0]`, are not
this rule's.

### Compile-time arguments

`x[...]` after `x` indexes, unless `x` names a generic type or a
function: then the brackets hold compile-time arguments. When `x` is a
compile-time function, the brackets are its call, with no parentheses
after them: `cap[3]`, `lib.cap[3]`, also in a type, `[cap[3]]Int`,
`[cap[3] * 2]Int`, `Ring[Int, cap[3]]`. What the name
denotes decides, whether it is named directly, through a module
(`lib.scaled[3]`), through a type (`Scale.unit[6]()`), or as a method
(`s.times[5]()`), including a built-in method: `bytes.read[U32, .little](at)`
names the type it reads, and a vector's `cur.lag[1](prev)` how many
lanes back it reaches ([SPEC](../SPEC.md#vectors)). A bracket list of two
or more is never an index, and empty brackets are rejected.

A type argument in an expression is written as a type that is also an
expression: a name, `mod.Type`, `*T`, `~T`, `?T`, `!T`, `T?`, an
instance, or `*T?` (an optional handle, as in a type). What a task
gives may also fail, as in a type: `Tasks[Int!]()`, `Tasks[Int!L]()`,
`Task[T!m.E]`. A slice, array,
or function type, and a handle to an optional (`*(T?)`), have no such
spelling: name them with a `type` alias, or write the type where the
value goes.

```rig
obj Wrap[T]
  v: T

type Row = [3]Int

fun double(n: Int) -> Int
  n * 2

sub show[n: Int]()
  print(n)

sub main()
  xs = [10, 20, 30]
  ops = [double, double]
  v = List[Int]()
  !v.push(xs[2])
  show[2]()
  a = Wrap[Row](v: [1, 2, 3])
  b: Wrap[[3]Int] = Wrap(v: [4, 5, 6])
  print(xs[1], ops[0](4), v[0], a.v[2], b.v)
```

```output
2
20 8 30 3 [4, 5, 6]
```

```rig reject
obj Pair[T, U]
  a: T
  b: U

fun plain(n: Int) -> Int
  n

sub main()
  n = 5
  print(n[Int, Int])
  p = Pair[Int](a: 1, b: 2)
  print(plain[3](4))
```

```error
an index is one value with no trailing comma; a list in brackets gives compile-time arguments
generic type `Pair` expects 2 type arguments, got 1
`plain` takes no compile-time arguments
```

```rig reject
sub main()
  v = List[[]Int]()
```

```error
a slice or array type has no expression spelling
```

```rig
obj Node
  value: Int

type Held = *(Node?)

sub main()
  a = *Cell[*Node?](none)
  b = *Cell[Held](*none)
  print(!a.swap(none) == none)
  old = !b.swap(*none)
  <old
```

```output
true
```

```rig reject
obj Node
  value: Int

sub main()
  b = *Cell[*(Node?)](*none)
```

```error
a handle to an optional has no expression spelling
```

### Ownership sigils

Each ownership effect is a prefix sigil on the value it acts on, and
the same sigil means the same thing in every position:

| Position | Read | Write | Move | Clone | Weak |
|---|---|---|---|---|---|
| expression | `?x` | `!x` | `<x` | `+x` | `~x` |
| type | `?T` | `!T` | | | `~T` |
| self | `?@` | `!@` | `<@` | | |
| method call | `p.m()` | `!p.m()` | `<p.m()` | | |
| `for` source | `for x in v` | `for x in !v` | `for x in <v` | | |
| `match` subject | `match e` | `match !e` | `match <e` | | |
| closure capture | `\|?x\|` | `\|!x\|` | `\|<x\|` | `\|+x\|` | `\|~x\|` |
| assignment | | | `a = <b` | | |
| statement (drop now) | | | `<x` | | |

`*x` moves a value into a new shared handle (`*<x` for a named owning
value, `*Point(x: 1)` for a new one), and `^x` into a new box (`^<x`,
`^Point(x: 1)`). `*w` of a weak handle upgrades it, a new `*T?` that is
`none` once the value is gone; `*<w` upgrades and takes `w`, and `*w?`
is `*(w?)`, so a gone value is propagated with `(*w)?`. Between two values `^` is the bit-wise exclusive or,
and a prefix `^` touches its operand. `<x` alone on a line drops `x`
now; where a value is expected, it moves it there. A sigil may reach
into a place: `+p.a` clones the handle in a field, `<p.f` takes an optional
field, and `?xs[0]` makes a view of an element. A value is used without
a mark, `?` is written to keep a read view, and once established a read
view flows through the reads after it: with `p: ?Person`, `k = p.name`
keeps a view with no other `?` ([CORE](CORE.md) sentence 4).
[SPEC §7](../SPEC.md#7-ownership) says what each does.

`?` and `+` also go before a block that gives a value (`if`, `match`,
`loop`, or a labeled `loop`), touching its keyword, and mean the same
sigil on each value the block may give: `k = ?match n` is `k = match n`
with `?` on each arm's value, and `k = +loop` clones what each `break`
gives. `<` and `!` go on each value instead. A labeled `loop` takes the
sigil only after `=` or `return` (`k = ?$out: loop`), so one that is a
function's last value is written `return ?$out: loop`:

```rig
sub main()
  a = String("ay")
  b = String("bee")
  n = 1
  k = ?match n
    1 => a
    _ => b
  c = +if n > 1
    a
  else
    b
  print(k, c)
```

```output
ay bee
```

### Closures

A closure is a bar list and a body, with no keyword. The bar list holds
the **captures**, each with a sigil, then the **parameters**, bare
names with optional types:

| Entry | Meaning |
|---|---|
| `+x` | capture a copy of plain data, or a clone of a handle |
| `<x` | move `x` in |
| `?x`, `!x` | make a read or write view of `x` |
| `~x` | hold a shared handle weakly |
| `?p.a`, `!@cache` | any of these, of one field of `p` or of self |
| `a`, `a: Int` | a parameter |
| `\|\|` | an empty list |

A name with a sigil is a capture and a bare name a parameter. Captures
come before parameters, and a parameter may not reuse a local's name,
so the spelling alone decides what an entry is:

```rig reject
sub main()
  n = 10
  add = |n| n + 1
  print(add(1))
```

```error
closure parameter `n` has the name of the local `n`; to capture the local, give it a sigil (`|+n|` copies or clones it, `|<n|` moves it, `|?n|` or `|!n|` makes a view of it, `|~n|` holds it weakly), or name the parameter differently
```

The body is an expression or an assignment on the same line
(`|!total, n| total += n`), or an indented block. `*` before the bar
list makes an owned closure: `*|+count, step| ...`.

```rig
sub main()
  n = 10
  cell: *Cell[Int] = *Cell(0)
  add_n = |+n, a: Int| a + n
  bump = |+cell| !cell.set(cell.get() + 1)
  hello = || print("hello")
  hello()
  bump()
  bump()
  print(add_n(5), cell.get())
  clamp = |x: Int|
    return 100 if x > 100
    x
  print(clamp(700), clamp(7))
```

```output
hello
15 2
100 7
```

A parameter's type, and the result's, may come from context;
[SPEC §11](../SPEC.md#11-closures) has the rules.

### Optionals and errors

| Form | Meaning |
|---|---|
| `a ?? b` | the value in `a`, or `b` when `a` is `none` |
| `a ?? return v`, `a ?? break`, `a ?? continue $outer` | the value in `a`, or leave |
| `a?` | the value in `a`, or return `none` from the function |
| `f()!` | the value of `f()`, or propagate its failure |
| `f() catch v` | the value of `f()`, or `v` when it fails |
| `f() catch return -1`, `f() catch break` | the value, or leave |
| `f() catch \|err\| handler` | the handler names the error; it may be a block |
| `a == none` | a test for absence |

The suffix names the kind of early exit: `?` for `none`, `!` for a
failure, so a line shows which one it can take. Note the direction:
`?x` (prefix) makes a view, and `x?` (suffix) unwraps.

### Blocks as values

`if`, `match`, and a loop that breaks with a value are expressions
where their value is used: as a binding's value, a function's last
expression, or a `return` value. A `raw` block may yield a value too.

## 12. Patterns

| Pattern | Matches |
|---|---|
| `.name` | an enum variant, or an error value |
| `E.name`, `m.E.name` | a member of error set `E` (of module `m`); a variant of an enum is written `.name` |
| `.name(:f, :g)` | a payload variant, binding the fields it names under their own names, in any order; the rest are not bound |
| `.name(f: a)` | a payload variant, binding field `f` as `a` |
| `.name(a)` | a variant with one field, binding it as `a` |
| `42`, `-1`, `true` | a literal |
| `"GET"`, `'GET'` | text with the same bytes; against a `U8`, a byte (`'A'`, `"\n"`), which may bound a range (`'0'..='9'`) |
| `NAME`, `m.NAME` | a module constant's value: an integer, a `Bool`, or an enum value |
| `:name` | a symbol |
| `lo..hi` | an integer from `lo` up to, not including, `hi` |
| `lo..=hi` | an integer from `lo` through `hi` |
| `_` | everything else |
| any other name | everything else, bound to the name |
| `[]`, `[a, b]` | a slice, an array, or a List of that many elements, binding each to its name (`_` binds none) |
| `[first, ..rest]`, `[..init, last]`, `[a, .., z]` | one of at least the elements it names: `..rest` binds the elements between as a slice, `..` binds none; one rest, anywhere |
| `p, q` | any of the alternatives, which bind the same names, each of one type, or none |
| `.name(r?)`, `.name(:f?)`, `.name(f: r?)` | a payload variant whose optional field holds a value, bound to `r` or `f` (`_?` binds none) |
| `.name(none)`, `.name(f: none)` | a payload variant whose optional field holds none |
| `.name(f: 2)`, `.name(f: .red)`, `.name(f: :red)`, `.name(f: 0..3)`, `.name(f: K)`, `.name(2)` | a payload variant whose field holds that value, or one in the range: a literal, an enum value, a symbol (after the field's name), or a module constant's name (`.circle(K)`) the field's type takes |
| `p if cond` | what `p` matches, when the guard `cond` holds |

A pattern is one of these, never a float or a byte string. A constant of
another kind, or whose value the target sets, is compared in a guard:
`x if x == lib.LIMIT =>`. A pattern binds a variant's fields by name,
any of them, `.rect(:w, h: tall)`, and only a variant with one field by
position, `.circle(r)`; inside its parentheses `:w` names a field, never
a symbol. A pattern that binds and tests nothing is the bare variant:
`.rect`, never `.rect(_, _)`. A field's value is tested in place of
its name, `.bad_char(at: 2)`, `.bad_char(at: K)`; such an arm, like a
guarded one, covers none of its variant. A slice pattern's elements are names or
`_`, tested in a guard (`[x, ..rest] if x > 0 =>`); `[..]` is `_`,
`[..rest]` is `rest`, and `.._` is `..` ([SPEC, Slice
patterns](../SPEC.md#slice-patterns)).

`x matches P` tests a value against one pattern, or against
alternatives in parentheses after a space, `x matches (.a, .b)`, with
no guard: a `Bool`, whose names are bound in an `if` or `while` body and
after `and` (`if s matches .circle(r) and r > 10`, [SPEC
§12](../SPEC.md#testing-a-pattern-matches)). A match arm lists its
alternatives without parentheses, and ends its pattern, and its guard
if it has one, with `=>`, whether its body follows on the line or below
it: `.a, .b =>`, `k if k < 0 =>`.

---

## Appendix: grammar summary

A condensed view of [rig.grammar](../rig.grammar), the grammar the parser
is generated from. `[x]` is optional, `x*` repeats, `x, ...` is a
comma-separated list (which may end with a comma), `tail-closure` is a
closure whose body assigns, and `INDENT` / `DEDENT` are the block
structure. The checker narrows a few forms the grammar accepts: a `fun`
needs `->`, a `drop` body takes `!@`, a label goes only on a loop, `match`, or `raw`
block, and a method outside the body names a type of its module. The grammar also parses a definition without its parameter list,
so that the rejection can show the header with it.

```text
program   = decl*
decl      = ["pub"] (fun | sub | obj | enum | errors | typedef | test | constant | api)
          | use | extern | add
use       = "use" name ("." name)* ["as" name]
fun       = "fun" [owner "."] name [tparams] params "->" rtype [from] [keeps] block
rtype     = type | "(" type, type, ... ")" ["!" | "?"]   # several results
from      = "from" (name, ... | "static")
keeps     = "keeps" name, ...
sub       = "sub" [owner "."] name [tparams] params ["!"] [keeps] block
owner     = name ["[" name, ... "]"] | name "." name   # the last parses only to be rejected
tparams   = "[" (name | name ":" type), ... "]"    # a type, or a compile-time value
params    = "(" [param, ...] ")"
param     = name [":" type ["=" expr]] | ("?" | "!" | "<") "@"
obj       = "obj" name [tparams] ["unique"] [":" apis] INDENT member* DEDENT
          | "obj" name "exact" [":" apis] INDENT member* DEDENT
apis      = name ("+" name)*                       # APIs, built-in or the program's own
api       = "api" name [":" apis] [INDENT (fun | sub | zfun)* DEDENT]   # at the module's margin
add       = "add" type ":" apis [INDENT (fun | sub)* DEDENT]            # at the module's margin
enum      = "enum" name [tparams] INDENT member* DEDENT
member    = ["pub"] (field | fun | sub) | "pub" "?" field | variant | "drop" params block
field     = name ":" type ["=" expr]
variant   = name | name "=" expr | name params
errors    = "error" name INDENT name* DEDENT
typedef   = "type" name "=" type
constant  = name [":" type] "=" tail
test      = "test" string block
extern    = "extern" "fun" name params ["->" type [from]] [keeps]
          | "extern" "sub" name params [keeps]
          | "extern" name ":" type
          | "extern" "zig" string INDENT (["pub"] zdecl)* DEDENT
zdecl     = "fun" name [tparams] params ["->" type [from]] [keeps]
          | "sub" name [tparams] params ["!"] [keeps]
          | name ":" type

type      = ("?" | "!") type | ptype | tsuffix
ptype     = ("^" | "*" | "~")* ("[" [dim] "]" type
          | "fun" "(" [type, ...] ")" "->" type | "sub" "(" [type, ...] ")" ["!"])
tsuffix   = tsuffix ("?" | "!") | ("^" | "*" | "~")* tatom
tatom     = tname | "error" | tname "[" targ, ... "]" | "(" type ")"
          | "{" oapi ("+" oapi)* "}"
oapi      = tname | tname "[" targ, ... "]"
tname     = name | name "." name
targ      = type | ["-"] integer | "(" integer ")" | cexp
dim       = ["-"] integer | "(" integer ")" | name | "(" name ")" | name "." name | cexp
                                                    # `_`, in a binding's annotation: the value's length
cexp      = cunit (("+" | "-" | "*" | "/" | "%") cunit)+ | "(" cexp ")"
cunit     = integer | name | name "." name | "(" cexp ")"

block     = INDENT stmt* DEDENT
stmt      = decl | "@" name stmt | simple ["if" value]
simple    = tail | assign
          | name ":" type "=" tail
          | "new" name [":" type] "=" tail | "-" name | "pass"
          | "rarely"                                # alone, a block's first line
          | "return" [tail] | "return" value "," value, ...
          | ["new"] postfix "," postfix, ... "=" tail   # names or `_`
          | "break" ["@" name] [tail] | "continue" ["@" name]
          | ("defer" | "errdefer") (simple | block) | "raw" block
assign    = postfix ("=" | "+=" | "-=" | "*=" | "/=" | "%=" | "+%=" | "-%="
                     | "*%=" | "+|=" | "-|=" | "&=" | "|=" | "^=" | "<<=" | "<<%="
                     | ">>=") tail
tail      = expr | ["*"] bars assign                # a closure whose body assigns

expr      = value | if | while | for | match | closure
          | logic "catch" "|" name "|" block
if        = "if" value block ["else" (block | if)]
while     = "while" value [":" step] block ["else" block]
step      = assign | ["?" | "!" | "<"] postfix
for       = "for" name ["," name] "in" value block ["else" block]
          | "for" value block ["else" block]            # `for _ in value`
match     = "match" value INDENT arm* DEDENT
arm       = pattern, ... ["if" value] "=>" (simple | block)
pattern   = patom [(".." | "..=") patom]
patom     = name | ["-"] integer | "true" | "false"
          | "." name ["(" [(pbind | name ":" pbind | ":" name ["?"]), ...] ")"]
          | [name "."] name "." name | ":" name           # `:` touches the name
          | "[" [(name | ".." [name]), ...] "]"          # a slice pattern: one `..` at most
pbind     = name | name "?"                             # `none` tests an optional field
closure   = ["*"] bars (expr | block)
bars      = "|" (name [":" type] | ("+" | "<" | "~" | "?" | "!") name), ... "|" | "||"

value     = logic "if" logic "else" value
          | logic "catch" ["|" name "|"] (value | jump)
          | logic "??" jump | logic
jump      = "return" [value] | "break" ["@" name] [value] | "continue" ["@" name]
logic     = logic "or" conj | conj
conj      = conj "and" neg | neg
neg       = "not" neg | infix "as" name ("," name)* | infix "matches" mpat | infix
mpat      = pattern | "(" pattern "," pattern, ... ")"  # `matches` after a value
infix     = unary (op unary)*                       # the table in section 6
unary     = ("-" | "<" | "+" | "?" | "!" | "*" | "~" | "^") unary | postfix
postfix   = postfix ("." name | "[" expr "]" | "[" [expr] ".." [expr] "]" | "[" [expr] "..=" expr "]"
          | "[" expr, expr, ... "]" | "(" args ")" ["&"] | "!" | "?") | atom
                                                    # `&` touching `)`: a task
args      = [(name ":" expr | expr), ...] | (name ":" expr | expr), ..., tail-closure
atom      = name | integer | float | string | "true" | "false" | "." name
          | "." "(" args ")"                        # the expected object type's constructor
          | ":" name                                # a symbol; `:` touches the name
          | "@" name "(" args ")" | "panic" "(" args ")"
          | "[" [expr, ...] "]" | "[" expr "of" expr "]" | "(" expr ")"
```

The grammar reads `!v.push(x)` as `!` applied to `v.push(x)`, like any
prefix; the compiler then moves a `?`, `!`, or `<` before a place and a
method call onto the place, giving the tree of `(!v).push(x)`
([§5](#self-sigils)). A `x[...]` with one expression in it is an
index or compile-time arguments by what `x` names
([§11](#compile-time-arguments)).
