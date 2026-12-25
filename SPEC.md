# The Rig Language Reference

This is the reference for Rig as the compiler implements it: what
each form means, and the rules `rig check` enforces. How each form is
written (layout, names, literals, operators and their precedence, and
the grammar) is in [SYNTAX.md](docs/SYNTAX.md), and a guided start from
another language is [the welcome page](docs/learn/00-welcome.md). For the reasons behind
the rules, see [docs/DESIGN.md](docs/DESIGN.md); for what is not built
yet, see [docs/ROADMAP.md](docs/ROADMAP.md).

**The Core.** [docs/CORE.md](docs/CORE.md) states the whole ownership
model in ten sentences, and every ownership rule here follows from one
of them. Each ownership subsection opens with the one it follows: *Core
4* is sentence 4 of [CORE §2](docs/CORE.md#2-the-core-in-ten-sentences),
and *Core §3* is CORE's section 3. Where CORE marks a rule *planned*,
this reference states today's rule.

**Places and views.** `?x` makes a **read view** of the **place** `x`
(a variable, a field, or an element), and `!x` a **write view**. Any
view leaves its place **read-only** until its last use, and a write
view of an ordinary value leaves it **unusable**; a **cell** is not
ordinary. [CORE](docs/CORE.md) explains these words.

Every example is run by the test suite (`swarm test/rig.rip doc`): a
program followed by an `output` block must print exactly that output
with no leaks, and a program marked as rejected must fail with the
errors shown.

## Contents

1. [Programs](#1-programs)
2. [Types](#2-types)
3. [Declarations](#3-declarations)
4. [Bindings and assignment](#4-bindings-and-assignment)
5. [Expressions](#5-expressions)
6. [Control flow](#6-control-flow)
7. [Ownership](#7-ownership)
8. [Drop and drop glue](#8-drop-and-drop-glue)
9. [Shared and weak handles](#9-shared-and-weak-handles)
10. [Cell, List, Box, String, and Signal](#10-cell-list-box-string-and-signal)
11. [Closures](#11-closures)
12. [Optionals](#12-optionals)
13. [Errors](#13-errors)
14. [Modules](#14-modules)
15. [Raw code and FFI](#15-raw-code-and-ffi)
16. [Compile-time parameters](#16-compile-time-parameters)
17. [Printing and stopping](#17-printing-and-stopping)
18. [Tasks](#18-tasks)
19. [Reserved and unsupported forms](#19-reserved-and-unsupported-forms)

The standard library, imported with `use std.NAME`, is described in
[docs/STD.md](docs/STD.md).

---

## 1. Programs

A Rig program is a file of declarations: functions (`fun`, `sub`),
types (`obj`, `enum`, `error`, `type`), constants (`name = value`),
imports (`use`), `extern` declarations, and `test` blocks, written as
[SYNTAX.md](docs/SYNTAX.md) shows. Statements live inside functions. A
program that runs declares its entry point as `sub main()`, with no
parameters, or as `fun main() -> Int`, whose value is the process's exit
status, from 0 to 255 (another value panics). Either may fail: `main`
may propagate an error with `!`, and `sub main()!` or `fun main() -> Int!`
may also return one; a failure that leaves `main` prints
`error: Set.name`, and in a debug build the place of each site it
passed, and ends the program with status 1
([§13](#13-errors), "A failure's trace"). Everything `main` owns is dropped, its output
flushed, and the leak check run before the program exits, unless it
panics ([§17](#17-printing-and-stopping)) or ends by `os.exit(code)`,
a function that [never returns](#functions-that-never-return),
which ends it at once from anywhere, running none of them
([std.os](docs/STD.md#stdos)). Only the
program calls `main`: Rig code cannot call it or use it as a value. The
program's arguments and environment are read through
[`std.os`](docs/STD.md#stdos).

A source file, and a directory module's files together, hold less than
2 GiB: positions in a source are 32 bits, and the upper half of their
range is the compiler's. A token in it, such as a string literal, a
name, or a comment, may be of any length up to that.

**Keywords.** Thirty-one words are reserved, and name no local,
parameter, or declaration: `and` `as` `break` `catch` `continue` `defer`
`drop` `else` `enum` `errdefer` `error` `extern` `false` `for` `fun` `if`
`in` `loop` `match` `not` `or` `panic` `pub` `return` `sub` `true` `try`
`type` `use` `while` `yield`, where `try` and `yield` start no form yet.
The list is final: a form added later takes a contextual word. A
contextual word is a keyword only in its one place and a name
everywhere else: `new`, `obj`, `api`, `add`, `inline`, `called`,
`rarely`, `raw`, `pass`, `test`, `zig`, `of`, `matches`, `unique`,
`exact`, `from`, `static`, `keeps`, and `once`
([SYNTAX §3](docs/SYNTAX.md#3-names-and-keywords) gives each one's
place). A reserved word may still name a member where it cannot be
mistaken for the keyword, after `.` or before `:` (`t.type`,
`Token(type: 1)`).

```rig
sub main()
  raw = "a,b"
  for pass in 0..2
    print(pass, raw)
```

```output
0 a,b
1 a,b
```

A source holds no character that hides what it says. A bidirectional
control (U+202A to U+202E, U+2066 to U+2069, U+200E, U+200F, and
U+061C), which can make code read otherwise than it runs, is an error
anywhere, comments included, and so is every other character that
shows nothing: a format character (but the Prepended_Concatenation_Marks,
such as U+0600, which show), a control past ASCII, a line or paragraph
separator, or one Unicode calls default-ignorable, such as U+200B,
U+00AD, U+2060, and a byte order mark past the file's start. Text
writes one as an escape, `\u{200b}`, which is the fix
`rig check --fixes=json` gives. Three kinds join the code points around
them and are written as they are where they do, so an emoji sequence
(`"👨‍👩‍👧"`, `"❤️"`, a flag) and Persian or Indic text stay as written:
a zero-width joiner (U+200D) or non-joiner (U+200C) between two visible
code points (a variation selector may end the first); one variation
selector (U+FE00 to U+FE0F, U+E0100 to U+E01EF, and Mongolian's U+180B
to U+180D and U+180F) right after a visible code point; and tag
characters only in an emoji tag sequence: U+1F3F4, a subdivision code
of one to six tag letters and digits (U+E0061 to U+E007A, U+E0030 to
U+E0039), and the cancel tag, U+E007F. Anywhere
else each is a hidden character. A space past ASCII, such as U+00A0,
shows, and text may hold it raw.

```rig reject
sub main()
  print("a​b")
```

```error
hidden character U+200B in text; write it as an escape, `\u{200b}`
```

```rig
fun main() -> Int
  print("nothing to do")
  0
```

```output
nothing to do
```

`rig check` checks a program, `rig run` checks, builds, and runs it,
and `rig --help` lists the other commands (see also
[Running a program](docs/learn/00-welcome.md#running-a-program)). `rig check` and `rig test` also
accept a directory module as the root. The root's imports are its
sibling modules, found in the directory's real parent, with symlinks
resolved, whatever the path is spelled. Given a file of a directory
module, `rig check` checks the module. A file is part of its
directory's module unless the directory is a program's: one of its
`.rig` files declares `sub main`, or `use`s a module found in the
directory and not beside it. A file alone in its directory is part of a
module only when a `use` names a module beside the directory and not
in it.

`rig run` builds in Zig's debug mode with a leak-checking allocator: a program
that leaks memory reports it and exits with an error. Built with
`RIG_SANITIZE=1`, it also crashes at any use of freed memory. `--release` builds
in Zig's safe mode. Both modes keep every check: integer overflow,
out-of-bounds indexing and slicing, a shift by too much, and a numeric
conversion whose value does not fit panic, for the lanes of a vector
as for a scalar, and a panic exits with status 134 ([§17](#panic)). No
build mode turns a check off. A program leaves them only where its
source says so: `+%`, `-%`, and `*%` wrap, and a `raw` block reaches
Zig's builtins and extern functions ([§15](#15-raw-code-and-ffi)). A test the compiler
proves already passed (a guard or an earlier check made it on every
path, and nothing it tested changed since) is not repeated.

`rig build` writes a native executable, and its options change how it
is built, never what it does: `--strip` leaves out debug information,
which Zig spends most of a large release build writing, so a failure's
trace and a debug build's panic show no places; `--release --pgo`
optimizes by a profile gathered as a workload, written after `--`,
runs the program (Linux and the Mac); `--release --bolt` lays the
executable out again by where a workload runs it (Linux); and
`--units=N` compiles the program as `N` units, each on its own core,
whose Zig compiles run under the command `RIG_UNIT_LAUNCHER` names
when it is set. `rig --help` lists every option and environment
variable.

---

## 2. Types

### Primitive types

| Type | Meaning | Zig |
|---|---|---|
| `Int` | 64-bit signed integer, the same type as `I64`; the type of integer literals by default | `i64` |
| `Float` | 64-bit float, the same type as `F64`; the type of float literals by default | `f64` |
| `I8` `I16` `I32` `I64` `I128` | signed integers | `i8` ... `i128` |
| `U8` `U16` `U32` `U64` `U128` | unsigned integers | `u8` ... `u128` |
| `F32` `F64` | floats | `f32`, `f64` |
| `Bool` | `true` or `false` | `bool` |
| `String` | owned, growable text: UTF-8 bytes on the heap ([§10](#string)) | `rig.String` |
| `?String` | a read view of text: UTF-8 bytes that it does not own ([strings](#strings)) | `[]const u8` |
| `Static` | text that lives for the whole program: a string literal, or text derived only from literals; plain data that limits no place ([Static](#static)) | `[]const u8` |
| `Symbol` | a name the program writes, `:width`; plain data, 4 bytes ([Symbols](#symbols)) | an `enum(u32)` |
| `Void` | no value (what a `sub` returns) | `void` |
| `error` | an error of any set, owning ([§13](#any-error)) | `anyerror` |

Every named type is an owner, and a view is never a name: it is written
`?T` or `!T`, or is a slice `[]T`, so the read view of text is `?String`.

`Int` is `I64` and `Float` is `F64`: one type under two names. Every
other numeric type is distinct, and there are no implicit conversions.
A length read as an `Int` is below 2^62; a longer one panics (no target
holds one).
A literal takes the numeric type its context expects, and must fit it
(a float literal, its range; an integer literal given a float type,
exactly). A float literal is the value of its type nearest it, ties to
the even one, however many digits it has. Constant arithmetic is checked at compile time. Arithmetic on
literals given a float type is computed in that type, so it rounds like
run-time arithmetic and must not overflow it: `x: F32 = 1e38 * 10.0` is
rejected.

A number type's `.min` and `.max` are its least and greatest values,
constants of that type, named through the type or an alias of it
(`type Byte = U8`, `Byte.max`, or another module's `lib.Byte.max`): `U8.max` is `255`, `Int.min` is
`-9223372036854775808`, and `U128.max` is `2^128 - 1`. A float's `.max`
is its greatest finite value and its `.min` the most negative one
(`-F64.max`), as in Rust. Constant arithmetic on them is checked, so
`U8.max + 1` is rejected.

```rig
sub main()
  print(U8.max, I8.min, Int.max, U128.max, Float.min < 0.0)
```

```output
255 -128 9223372036854775807 340282366920938463463374607431768211455 true
```

```rig
sub main()
  small: U8 = 200
  sum = small + 55          # 55 is a U8 here
  big = 9223372036854775807
  print(sum, big, $size(Int), 0.1 + 0.2)
```

```output
255 9223372036854775807 8 0.30000000000000004
```

```rig reject
sub main()
  a: U8 = 250
  b = a + 10
```

```error
`260` does not fit in `U8`
```

```rig reject
sub main()
  a: I32 = 1
  b: I64 = 2
  print(a + b)
```

```error
operands have different types `I32` and `Int`
```

#### Byte literals

A string literal is a byte where a `U8` is expected, and the bytes of an
array where a `[N]U8` is, as an integer literal takes the type its
context gives it: `c: U8 = 'A'` is 65, `"\n"` is 10, and
`HOME: [3]U8 = "\x1b[H"` is `[27, 91, 72]`. A `U8` is expected by a
typed binding, a field, an argument, a result, an element, the other
side of an operator (`c == 'A'`, `c - '0'`), and a `match` on a `U8`,
whose patterns and range bounds may be bytes (`'0'..='9'`). The quotes
decide only the escapes, as for any string: `"\x1b"` is one byte, and
`'\n'` the two bytes `\` and `n`. A literal whose bytes do not fit its
type is an error. With no type expected, a string literal is text, as
`x = 3` is an `Int`. Text is UTF-8, so a byte escape past `\x7f` is a
byte only here, where a `U8` or a `[N]U8` goes (`b: [2]U8 =
"\xff\xfe"`); in text it is an error, and a run of them that is UTF-8
is written as its runes: `"\xc3\xa9"` is `"\u{e9}"` ([Strings](#strings)).

```rig
ESC: U8 = "\x1b"
HOME: [3]U8 = "\x1b[H"

fun act(c: U8) -> ?String
  match c
    ESC => "escape"
    'H', 'f' => "cursor"
    '0'..='9' => "digit"
    _ => "other"

sub main()
  a: U8 = 'A'
  print(a, a == 'A', a - '0', HOME, HOME.len)
  print(act(HOME[0]), act('H'), act('7'), act('x'))
```

```output
65 true 17 [27, 91, 72] 3
escape cursor digit other
```

```rig reject
sub main()
  c: U8 = '\n'
  print(c)
```

```error
`'\n'` is raw, the two bytes `\` and `n`; for a newline write `"\n"`
```

### Numeric conversions

A numeric type's name converts a number to that type: `I32(x)`,
`U8(x)`, `Float(n)`, `Int(f)`. An integer type's name also converts a
plain enum value to its integer value ([§3](#enums)). A conversion is checked. An integer that
does not fit the target type panics when the program runs, and so does
a float whose integer part does not fit, or a NaN; a float becomes an
integer by truncating toward zero, and `F32(x)` rounds (to an infinity when `x` is
too large). A constant integer converted to an integer type is
converted at compile time, so it must fit. (Inside `raw`, Zig's
unchecked cast builtins are also available,
[§15](#15-raw-code-and-ffi).)

```rig
fun average(total: Int, count: Int) -> Float
  Float(total) / Float(count)

sub main()
  big = 300
  print(U8(big - 100), Int(-7.9), average(7, 2), I32(U8(255)) + 1)
```

```output
200 -7 3.5 256
```

```rig reject
sub main()
  b = U8(256)
```

```error
integer value `256` does not fit in `U8`
```

A conversion to a float type rounds to the nearest value the type
holds, for a constant as it does at run time: `F32(16777217)` is
`16777216.0`. A constant assigned to a float type without a conversion
must be exact, so `a: F32 = 16777217` is rejected; write the
conversion to accept the rounding.

```rig
sub main()
  n = 16777217
  print(F32(16777217), F32(n))
```

```output
16777216.0 16777216.0
```

```rig reject
sub main()
  a: F32 = 16777217
```

```error
integer value `16777217` does not fit exactly in `F32`
```

A number type's name also has functions, which name how they convert.
`I32.wrap(x)`, for any integer type, converts an integer by keeping its
low bits: the value modulo 2^(the target's bit count), read in the target's
signedness, and it never panics. A narrower target keeps the low bits; a
wider one gets the value, sign-extended when the source is signed. It
takes an integer, not a float: convert a `Float` with `Int(x)` first.
`Float.from_bits(u)` is the float whose IEEE 754 bits are the unsigned
integer `u`, a `U64` (a `U32` for `F32`), and `f.bits()` reads those
bits from a float, as the unsigned integer of its size. They convert the
representation, where `U64(f)` converts the value.
A number's own value has methods too: `x.abs()` is `x` without its
sign, of a signed integer type or a float (a float's `-0.0` gives `0.0`;
an integer type's minimum panics), and a float's `f.floor()`,
`f.ceil()`, and `f.trunc()` are the whole numbers below it, above it,
and toward zero, each of self's type. `n.pow(k)` is integer `n` to the
power `k`, an integer of any type, exact and of `n`'s type: it panics
on overflow as `*` does, and on a negative `k`, which has no integer
answer. A power of constants is checked at compile time, as constant
`*` is: a constant negative `k` is rejected, and so is a power of a
constant `n` that does not fit (`2.pow(64)`). A fraction is a Float's,
`math.pow(x, y)` of std.math, which takes Floats; Rig has no `**`.
`Float.nan` and `Float.inf` (also `F32.nan`, `F32.inf`) are the
NaN and the positive infinity; `-Float.inf` is the negative one.
`f.fraction()` and `f.exponent()` are what C, Python, and Go call
`frexp`: `f` is `f.fraction()` times 2 to the power `f.exponent()`, the
fraction in [0.5, 1) in magnitude and of `f`'s type, the exponent an
`Int`. A zero gives `(±0, 0)` and an infinity or a NaN gives itself and
exponent 0, as Go's `Frexp` does; a subnormal is normalized.

```rig
sub main()
  big = 5000000000
  print(I32.wrap(big), U8.wrap(-1), U64.wrap(I32(-1)), I8.wrap(U8(200)))
  x = 1.5
  b = x.bits()
  print(b, Float.from_bits(b), Float.from_bits(0x8000000000000000))
  y: F32 = 1.5
  print(y.bits(), F32.from_bits(0x3FC00000))
  print(x.fraction(), x.exponent(), Float.inf, -F32.inf, Float.nan != Float.nan)
  print((-7).abs(), (-x).abs(), (-2.5).floor(), x.ceil(), (-2.5).trunc())
  print(2.pow(10), (-3).pow(3), U8(2).pow(7))
```

```output
705032704 255 18446744073709551615 -56
4609434218613702656 1.5 -0.0
1069547520 1.5
0.75 1 inf -inf true
7 1.5 -3.0 2.0 -2.0
1024 -27 128
```

```rig reject
sub main()
  print(I32.wrap(2.5))
```

```error
`I32.wrap(x)` takes an integer; convert a Float with `Int(x)` first
```

```rig reject
sub main()
  n = 5
  print(n.bits())
```

```error
type `Int` has no method `bits`
```

### Strings

A `?String` has a length `s.len` and can be indexed (`s[0]`, or
`s.get(i)`, a `U8?` that is `none` past the end), a byte, a `U8`. A
`for` walks no text: its chars are `s.chars()` and its runes
`s.runes()`, and its bytes are walked by index, `for i in 0..s.len`, or
where a `[]U8` goes. `s.is_empty()` is `s.len == 0`; it works
the same on a List, an array, a slice, and a `Cell[List[T]]`, and a
type's own `is_empty` method wins on that type.

A string literal, in either quotes, ends on its line, but for text over
several lines ([below](#text-over-several-lines)). A String may also be
made of several literals, `String(a, b, c)`, one String of their bytes
in order.

```rig
sub main()
  usage = String(
    "usage: tool [flags] FILE\n",
    "  -v  say more\n",
  )
  print(usage.len)
```

```output
40
```

```rig
sub main()
  s = ""
  v: List[Int] = List()
  !v.push(1)
  print(s.is_empty(), "ab".is_empty(), v.is_empty())
```

```output
true false false
```

`?String` values compare with `==` and
`!=` by content, and `<`, `<=`, `>`, `>=` order them by their bytes
([§5](#operators)).

A `?String` is a read view of bytes it does not own. A `Static`'s last as
long as the program ([Static](#static)); one taken from a `String`
(`?t[..]`) keeps the String read-only while it is used ([§10](#string)).

**Text is UTF-8.** What would put other bytes in a `String`, a
`?String`, or a `Static` is rejected: a byte escape past `\x7f` in text
([byte literals](#byte-literals)), `push` of bytes on a String
(`push(b)`, `push[T, e](v)`, `push(v, keep: k)`), a `for` over text,
and `$embed(path)` of a file that is not UTF-8, as text
([§5](#5-expressions)). Bytes are a `[]U8`, a `[N]U8`, or a `List[U8]`, and
`String.from_utf8(bytes)` is the one way they become text: a new String
of a copy of them, or the error `TextError.utf8` when they are not
UTF-8. Text passes where bytes go: any expression that gives a
`?String`, a `Static`, or a String to read (a place, a slice, a call's
result, `?a if c else ?b`, `a ?? b`), and a template
([Templates](#templates)), is the `[]U8` argument of a call that keeps
no view of it in its result or through a write view it is passed. It is
not copied: the call reads the text's own bytes. A method may keep the
bytes in its self, as `!xs.push(?t.trim())` of a `List[[]U8]` does:
text passes there too, and stays read-only while the List is used, so a
temporary, which its statement drops, is rejected ([§7](#temporaries)). The branches of
one argument are all text or all bytes. Lengths and indexes count bytes, and
`s[i]` reads one, a `U8`. A slice of text ends on rune boundaries:
`s[a..b]` panics, in every build mode, when `a` or `b` falls inside a
rune ("slice of text at byte N, inside a rune"). Inside `raw`, the
checker's boundary, code may write text's bytes: its escapes, `push`,
and a `for` over text are allowed there, and its slices are not checked
for runes. It must leave every String UTF-8, as Rust's `unsafe` must
leave a `str` UTF-8: text in the middle of a `raw` block may hold any
bytes, but what leaves the block is text. A debug build checks what it
can see of that and panics, "text leaving `raw` is not UTF-8 (byte 1)"
after the block's `file.rig:line:column`; a release build checks
nothing. The check rejects and changes no program whose text is UTF-8
as it leaves, reads no place the block may have moved, dropped, or
viewed, and evaluates nothing again. It sees, of the outermost `raw`
block:

- the block's value, and a value a `return` or a labeled `break` gives
  from inside it, when that is text or an optional or fallible of it;
- as control runs off the block's end, each `String` or `String?`
  declared before the block that the block writes by name, a local or a
  field of one (`!t.push(b)`, `@out = ...`): what the block wrote, which
  is what it added, what follows the shortest it cut the text to
  (`truncate`, `clear`), or all of it once assigned;
- the same of text reached through a `!T` parameter, `self` included,
  as a `return`, `break`, or `continue` leaves too, since the caller
  keeps it.

The check costs what the block wrote, not what the text holds, so a
`raw` block that adds a byte may run once for each byte of a long text.
That is so of text it writes where it is, and of a String it takes from
a local or a field of one and gives back by name: `u = <t` (or
`<t ?? String()`), then `return <u`, `t = <u`, or `u` as the block's
value. A String it gets or
gives any other way, from a call (`u = add(<t, b)`, `return add(<t, b)`)
or a branch (`u = <t if c else String()`), is read whole as it leaves,
and so is one whose text an assignment replaced by a new one.
A function called from inside `raw` is checked at the exits of its own
`raw` block: one that adds only `C3`, for the next call to finish the
rune, panics.

It does not see, and the contract holds there all the same:

- an element, `!xs[i].push(b)`, or a field reached through an index, a
  handle, or a view held in a local;
- a write through a name of its own, `w = !t`, through a write view the
  block gives to a call or a closure (`put(!t)`, `swap(!t, s)`), or of a
  closure's capture by a `raw` block inside the closure;
- text of a `!T` parameter the block also names alone, `print(out)`
  (`print(out[..])` does not);
- what the block adds after a call it makes, or a write view it gives,
  shortens the text;
- an object or a List the block assigns, moves, or fills whole
  (`p = Part(t: <t)`, `!xs.push(<t)`), or a place it moves or drops;
- text whose type is a type parameter there, `@v = <x` of a `T`;
- a `?String` place it assigns, text it passes to a call, and text that
  stays inside it;
- the middle of a view longer than 4 KB, a `?String` or a `Static`,
  which is read in its first and last 2 KB;
- a local's text as a `return`, `break`, or `continue` leaves, and all
  text as a failure (`!`, `?`, or an error returned) or a panic does;
- what a block adds to text that was already not UTF-8.

Text that is not UTF-8 and leaves anyway breaks the contract, never
memory safety: `runes()` reads each bad byte as U+FFFD, `chars()` as a
char of its own, and a slice whose end falls on a byte that continues a
rune panics, except at an end the compiler proved a rune boundary, which
a release build does not test (a debug build panics there, saying the
text holds bytes made in `raw`). Every slice still checks its bounds.
Text that is not UTF-8 stays in a `List[U8]` or a `[]U8`, or inside
`raw`. The standard library's I/O gives text as it reads it, unchecked,
until 0.8.

Text is measured in four units, each with one name: a **byte**, what
`s.len` counts; a **rune**, one code point; a **unit**, one UTF-16 code
unit; and a **char**, what a reader sees as one character. The four
words, a table of one char at 1, 2, 3, 8, and 18 bytes, and each unit's
module are in [TEXT](docs/design/text.md#four-units-four-words).

A `String` holds UTF-8: a byte from 0 to 127 is
ASCII and a whole rune on its own; every other rune takes 2 to 4 bytes,
each from 128 to 255, none of them a rune by itself. `s.len` counts
bytes:

```rig
sub main()
  s = "\u{e9}"
  print(s.len, s[0], s[1])
  print("e\u{301}".len, "\u{1f44b}\u{1f3fd}".len)
  print("\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}".len)
```

```output
2 195 169
3 8
18
```

There is one view of text, `?String`. The read view of a `String` is its
bytes: `?t`, a loop or pattern binding of a `String` element, and a
generic `?T` at `T = String` are all `?String` values, and a read view of
a `?String` is that `?String` (`?s`). `+s` of a `?String` copies its
bytes into a new `String`. A `?String` is a view, so nothing makes a
write view of a `?String` place, `swap` of one included: assign
to the place to point it at other text, or hold a `String` to change text
in place. No parameter is a `!?String`, whether written so or given by
the type a closure is checked against (`|k, v|` where `update`'s
`?sub(?K, !V)` goes, at `V = ?String`); a closure leaves such a
parameter out, or names it `_`.

#### Static

A `Static` is a `?String` known to view only bytes that live for the
whole program. It is plain data: it copies, it limits no place, and it
has the same bytes and operations as a `?String` (`len`, indexing,
slicing, `for`, `==` and `<`). Where a `Static` comes from is one list;
nothing else has the type:

- a string literal (`"hello"`, so a constant made of literals too);
- `$embed(path)`, a file's bytes, read when the program is compiled
  ([Builtins](#builtins));
- a name, field, element, or call whose declared type is `Static` or
  holds one (`os.env`, `os.args`, [std.os](docs/STD.md));
- a slice `k[a..b]` of a `Static`, which views the same bytes;
- a branch (`a if c else b`, `if`, `match`), a `??`, or a list literal
  whose every value is a `Static`.

A `?String` that may view a `String` (a parameter, `?t[..]`, the result of
a function or method over `?String` values such as `"  a  ".trim()`) is not one, and
nothing turns a `?String` into a `Static`. A `Static` is read as a
`?String` where the text is only read: an argument or a field of type
`?String`, a returned or bound `?String`, a `Static?` as a `(?String)?`, a
`[]Static` as a `[]?String` (so a read view of an array or a List of `Static` is one), and in a branch, a `??`, or a list literal
that mixes the two (their type is `?String`). A generic `T` that a
`Static` and a `?String` both bind is the `?String` (unless a place that
holds it exactly, such as a `Cell[T]`, gives the type). `$name(Static)`
is `"Static"`, but a type parameter bound to a `Static` is named
`"?String"`, since both are one Zig type. It never converts
where the text can be written: a place of type `Static` holds only a
`Static`, a `?String` is not written into one, and a binding that holds a
literal is a `Static` (`s = "a"`): a local's type is fixed where it is
first bound, so a `?String` is assigned to it only when it is declared
`s: ?String = "a"`, and a `String` only when it is declared
`s: String = "a"` ([String](#string)).

Because a `Static` limits no place, it goes where no view is tracked:
in a `Cell`, a `Signal`, an owned closure, and in an object field or a
generic `T` kept there. A `?String` there is rejected by its type, with
a hint that points to a `?String` parameter for text that is only read.

```rig
obj Tag
  name: Static
  n: Int

fun later(who: Static) -> *sub()
  *|+who| print(who)

sub keep(c: !Cell[Static], s: Static)
  !c.set(s)

sub main()
  c = *Cell("idle")
  keep(!c, "busy")
  tag: *Cell[Tag] = *Cell(Tag(name: "a", n: 1))
  !tag.set(Tag(name: "b", n: 2))
  f = later("hi")
  f()
  print(c.get(), tag.get().name, "x" if tag.get().n > 1 else "y")
```

```output
hi
busy b x
```

```rig reject
sub keep(c: !Cell[Static], s: Static)
  !c.set(s)

sub main()
  t = String("abc")
  c = *Cell("a")
  keep(!c, ?t[..])
```

```error
type mismatch: expected `Static`, got `?String`
```

#### Templates

A template builds text from pieces: `` `n = {n}, {=total}` ``
is fixed text with **slots** between braces. A slot takes exactly what
an argument of `print` takes ([§17](#17-printing-and-stopping)); each is
evaluated once, left to right, before any byte is written, and its
value is written as `print` writes it, with no separators: a template
writes what is typed. The show form `{=e}` writes the expression as
typed, its outer spaces trimmed, then ` = `, then the value as it prints
inside another value, so text is quoted and `none` is visible. Inside
backticks a `"` needs no escape, and a literal brace or backtick is
`\{`, `\}`, or `` \` ``; the other escapes are a `"…"` string's, which
is to take these three too *(planned)*.

Where a template stands decides what it becomes:

- an argument of `print`, `warn`, or `panic`: its pieces, written
  straight to the output, with nothing allocated;
- an argument of `String(...)` or `!t.append(...)`: its pieces, as that
  call's arguments;
- where a `?String` is expected, or a `[]U8` argument of a call that
  keeps no view of it: a temporary of its statement
  ([§7](#temporaries)), built in 256 bytes of the caller's stack and
  then on the heap, and freed when the statement ends, so a view of it
  cannot outlive the statement. A template in a branch of such an
  argument (`` "x" if c else `{n}` ``) passes only as fixed text, below; one
  with any other slot is rejected there: bind its String to a name;
- where a `String` is expected (a binding, a field, an array's element
  or one pushed into a List, a return, an owning parameter): a new String, one allocation of its
  length.

Anywhere else, such as an operand of `==` or the object of `.len`, a
template is rejected.

A template whose every slot is an Int, a Bool, or a `Static` known when
the program is compiled (not an embedded file's bytes, `$embed`) is
**fixed text**, a `Static` built then: it
may stand where a `Static` goes, where a `?String` or a `[]U8` goes it needs no
temporary, and a module's constant may be one. A slot of any other
kind, a Float, an enum, or a show slot `{=e}` among them, is written
as the program runs, even when its value is a constant, so a template
holding one is not fixed text.

```rig
obj User
  name: String
  age: Int

fun label(u: ?User) -> String
  `{u.name} ({u.age})`

sub main()
  first = "ada"
  n = 3
  print(`{first} has {n} tasks`, "!")
  u = User(name: `{first} lovelace`, age: 36)
  print(label(?u), String(`  {u.age}  `).trim().len)
  t = String("[")
  !t.append(`{n}, {n * 2}`, "]")
  print(t, `{=first} {=n * 2}`)
  o: Int? = none
  print(`{=o} "quoted" \{braces\}`)
```

```output
ada has 3 tasks !
ada lovelace (36) 2
[3, 6] first = "ada" n * 2 = 6
o = none "quoted" {braces}
```

A template that reads the binding it assigns would copy all of its text
on every step of a loop, so it is rejected; `!s.append(...)` appends in
place. A view of a temporary template may not outlive its statement.

```rig reject
sub main()
  s = `{1 + 1}`
  for i in 0..3
    s = `{s}{i}`
  print(s)
```

```error
this template reads `s`, the binding it assigns, so it copies all of `s` each time; append in place with `!s.append(...)`
```

A template has a slot: fixed text is written `"…"`. A slot holds an
expression, and a `:` at its top level starts its format spec (below):
an empty slot `{}`, a slot of only a literal (`{0}`), a `#`, and a
template in a slot are each rejected, as are a name touching a backtick
and two backticks together, which are kept for later forms.

```rig reject
sub main()
  print(`no slots here`)
```

```error
a template has a slot; fixed text is written in double quotes, `"…"`
```

#### Format specs

A slot's **format spec** follows a `:` at its top level, `{x:>8}`, and
says how its value is laid out:
`[[fill]align][+][0][width][.precision][type]`.

- **width**: the least number of characters written; a value that
  takes fewer is padded. It counts characters, Rig's `char` (grapheme
  clusters), not bytes or terminal columns.
- **align**: `<` left, `>` right, `^` center (an odd one over goes
  right), padding with the **fill** written before it, one character
  (a grapheme: `é`, `👍🏽`), a space unless written (`{s:*^9}`). A
  brace is no fill, as a spec takes no escapes. A number goes right and anything
  else left when no align is written. An align takes a width.
- **`+`**: a sign on a number that is not negative too.
- **`0`**: a number padded with zeros after its sign, to the width
  that follows it (`{n:08}`), with no align.
- **precision**: a Float's digits after its point, `{x:.2}`, rounded to
  the nearest from its exact value, ties to even.
- **type**: an integer's base, `x` (16), `X` (16, upper case), `o`
  (8), `b` (2), with a `-` before a negative one's digits, `-ff`; or a
  Float's exponent form, `e`, `1.5e3`.

A width or a precision may be an `Int` the program gives, an expression
in braces: `{x:>{w}.{p}}`. A width or a precision is at most 1048576,
and one the program gives past it, or negative, panics; a width of 0
pads nothing and is rejected. A NaN is `nan`, with
no sign, and a NaN or an infinity padded by `0` takes spaces.

The spec is checked against the slot's type when the program is
compiled: a fill, an align, and a width pad any value; `+` and `0` are
a number's; a precision and `e` a Float's; a base an integer's.
Anything else is an error that names the specs there are. A spec
works in a show slot too, after its expression, `{=x:.2}`. A value
whose type is a type parameter, in a generic body, or an optional
number (`Int?`) takes only what any value takes: a fill, an align, and
a width. A slot with
a spec is written as the program runs, so a template holding one is
not fixed text.

```rig
sub main()
  n = 42
  x = 3.14159
  name = "ada"
  print(`[{n:6}] [{n:<6}] [{n:^6}] [{n:*>6}] [{n:+}] [{n:06}]`)
  print(`[{x:.2}] [{x:8.3}] [{x:+.1}] [{x:e}] [{x:.2e}]`)
  b = 255
  print(`{b:x} {b:X} {b:o} {b:b} 0x{b:04x} {-b:x}`)
  print(`[{name:8}] [{name:>8}] [{name:-^9}] {=x:.1}`)
  w = 5
  p = 1
  jp = "日本"
  print(`[{x:>{w}.{p}}] [{jp:>4}]`)
```

```output
[    42] [42    ] [  42  ] [****42] [+42] [000042]
[3.14] [   3.142] [+3.1] [3.14159e0] [3.14e0]
ff FF 377 11111111 0x00ff -ff
[ada     ] [     ada] [---ada---] x = 3.1
[  3.1] [  日本]
```

```rig reject
sub main()
  s = "ada"
  print(`{s:.2}`)
```

```error
`{s:.2}`: a `Static` takes a fill, an align, and a width, which counts its characters (`{s:<10}`); a sign, `0`, a precision, and a type are a number's
```

#### Text over several lines

`"""` (with escapes) and `'''` (raw) open fixed text over several lines
when the opener ends its line, and a backtick that ends its line opens a
template over several lines. The text starts on the next line and runs to
the same three quotes, or the closing backtick. The closer's column is
the **margin**: each line's spaces up to it are layout, and the spaces
past it are text, the first line's too. A line with text less indented
than a closer that stands alone on its line is rejected. When the closer
follows text on its last line, the margin is the shallowest line's
indentation. The line break after the opener, and the one before a
closer alone on its line, are not text; a line of only spaces is empty,
the spaces ending a line are dropped (`\x20` keeps one), a CRLF is a line
feed, and a tab in the margin is rejected. So moving the whole text
deeper or shallower never changes it. A slot stays on one line, and code
goes on after the closer. `"""` and `'''` text is a `Static`.
Mid-line, `'''abc'''` is the raw string `'abc'`, as always, and
`"""abc"""` is rejected.

```rig
sub main()
  usage = """
    usage: tool [flags] FILE
      -v  say more
    """
  path = '''
    C:\new
    '''
  name = "tool"
  print(usage)
  print(`
    {name}: {usage.len} bytes
      in {path}
    `)
```

```output
usage: tool [flags] FILE
  -v  say more
tool: 39 bytes
  in C:\new
```

```rig reject
sub main()
  s = """
    a
   b
    """
  print(s)
```

```error
this line is less indented than the text's closer, whose column is the margin
```

### Arrays

`[N]T` is a fixed-size array. Its length is known at compile time: an
integer, a constant (`[LIMIT]T`, `[lib.N]T`), a compile-time integer
parameter (`[n]T` in `fun zeros[n: Int]() -> [n]Int`,
[§16](#16-compile-time-parameters)), a compile-time function's value
(`[cap[4]]T` or `[(cap[4])]T`, [§16](#compile-time-functions)), or arithmetic on
integers and constants with `+`, `-`, `*`, `/`, `%`, and parentheses
(`[LIMIT * 2 + 1]U8`). The arithmetic is checked as constant
arithmetic is, in its constants' type: with `W: U8 = 200`, `[W * 2]T`
overflows `U8`. A length runs from 0 to 4294967295, and one
given by a compile-time parameter is checked at each instance.
Arithmetic on a compile-time parameter (`[n + 1]T`) is rejected, as in
a compile-time argument. The length is a value, however it is written:
with `LIMIT = 4`, `[LIMIT]Int`, `[2 + 2]Int`, and `[4]Int` are one
type.

An array literal `[a, b, c]` takes its element type from its elements
(or from an annotation). `[n of x]` is an array of `n` copies of `x`,
where `n` is any compile-time integer, a compile-time parameter
included; it has the array type expected where it goes, or `[n]T` for
`x`'s type `T`. An array whose length is a compile-time parameter is
built with it. `xs.len` is an array's length, and `xs[i]` reads or
writes an element, with an index of any integer type; an index outside the half-open range `0..xs.len`
panics, and a constant one is rejected where the length is known.
`xs.get(i)` reads one as a `T?`, `none` when `i` is out of range, as a
List's does.
A `Map`, a `HashMap`, a `Set`, and a `HashSet` take no index: `xs[i]` is a
place, and `m[k]` cannot be one without panicking on an absent key or giving
an optional, and an assignment would hide an insertion and an allocation. They
are read with `get` and `contains`, written with `put`, `add`, and `edit`, and
changed in place with `ensure`; the error names the one that fits the form
written.
An array holds any value, as a List does, and drops its elements with
itself; `for x in <a` hands them over one at a time. `[n of x]`
copies `x` into every slot, so it needs a value that copies. An array
of arrays is `[2][3]T`:
two rows of three.

```rig
LIMIT = 4

fun zeros[n: Int]() -> [n]Int
  [n of 0]

sub main()
  xs = [10, 20, 30]
  xs[0] = 5
  ys: [2]U8 = [1, 2]
  grid: [2][3]Int = [[1, 2, 3], [4, 5, 6]]
  print(xs, xs.len, xs[2], ys, grid[1][2])
  a: [LIMIT]Int = [LIMIT of 7]
  b: [4]Int = a
  c = zeros[LIMIT * 2]()
  d = [3 of [2 of 0]]
  e: [0]Int = []
  print(b, c.len, d, e)
  print(xs.get(1), xs.get(3), "hi".get(0))
```

```output
[5, 20, 30] 3 30 [1, 2] 6
[7, 7, 7, 7] 8 [[0, 0], [0, 0], [0, 0]] []
20 none 104
```

```rig reject
fun grow[n: Int](xs: [n + 1]Int) -> Int
  1

fun zeros[n: Int]() -> [n]Int
  [0, 0]

sub main()
  k = [1, 2, 3].len
  a: [k]Int = [1, 2, 3]
  b = [-1 of 0]
  c = [2 of List[Int]()]
```

```error
an array length `n + 1` does arithmetic on a compile-time parameter
an array of compile-time length `n` is built with `[n of x]`
an array length must be known at compile time; `k` is not
array length -1 is out of range
`[n of x]` copies its element into every slot, and a `List[Int]` owns a resource
```

**`[_]T` takes its length from the value.** In a binding's annotation,
local or module-level, a length written `_` is the length of the value
the binding is given: an array literal's count, `[n of x]`'s `n`, or
the length of any other array. `items: [_]Item = [.(weight: 1, value:
1), .(weight: 3, value: 4)]` is an `[2]Item`, and each element takes
`Item` as its type, as under `[2]Item`. `[_][_]Int` takes both lengths,
the inner from the first row. Anywhere else (a parameter, a field, a
result, a type argument) no value gives the length, and `[_]T` is
rejected; a parameter takes a slice, `[]T`, instead.

```rig
PRIMES: [_]Int = [2, 3, 5, 7]

sub main()
  a: [_]Int = [10, 20, 30]
  grid: [_][_]Int = [[1, 2], [3, 4], [5, 6]]
  zeros: [_]Int = [4 of 0]
  print(PRIMES.len, a.len, grid.len, grid[0].len, zeros)
```

```output
4 3 3 2 [0, 0, 0, 0]
```

```rig reject
fun sum(xs: [_]Int) -> Int
  0

sub main()
  xs = List([1, 2])
  a: [_]Int = xs
  print(sum([1]), a)
```

```error
`[_]Int` takes its length from the value given it, and a parameter has none: take a slice, `[]Int`, or name the length
`[_]Int` takes its length from an array, and a `List[Int]` is not one
```

A value takes at most 8 MiB (8388608 bytes, a `[1048576]Int`): an
array, an object or an enum, and each instance of a generic type or
function, for the arrays it makes and, for a type, for itself. A
`Cell` or `Signal` holds its value inline, so it counts at the size of
what it holds, and a read view that holds a copy of its value (of a
number, a vector, or a slice) counts at the size of that value. A type nests at most 1000 levels by value, an object, an
enum, an optional, an array, or a vector holding another each a level,
and each instance of a generic type too; a part held in a box or a
`List` is on the heap and adds none. The values a function keeps on its stack take at most 13 MiB together:
the bindings it declares and its by-value parameters, each once, every
array literal and fill whose value no binding takes directly, and every
call of a function or method (twice when a binding takes its result,
since a debug build holds it in a temporary first). The frames of the
small functions inlined into it count too, and a call that would take
the frame over the limit is not inlined; a call of a function marked
`inline` ([Function markers](#function-markers)) is, with the values it
keeps at the instance the call makes, and the frame over the limit is an
error. This holds for every frame the program has: every function,
method, closure (whose captures count where it is made), test, `drop`
body, and `main`, and each instance of a generic one; a `defer` body, a
match arm, or a loop is part of the frame around it. A small method of
a generic type is inlined or not for all its instances, as its largest
frame at any of them allows. The limit keeps large
data on the heap: the error names the largest locals; keep large data
in a box (`^T`) or a `List`, which holds its elements on the heap.
`^[n of x]` fills the box's memory itself, never making the array on the
stack first, and a fill that declares or reassigns a local array is made
in the local. A value or function too large is reported once; a type or function
holding a value too large is not reported again.

A build may hold each value a function's code makes or copies (an
argument passed by value, a copy of a place, the value of an `if`, `??`,
or `catch`, a constructor's) in a temporary of its own, so a function's
code may take more stack than the values it keeps. Its *reach*, the
values it keeps and every value its code makes or copies (a `defer` or
`errdefer` body once for each exit it covers, a self taken by value
at each call, and a function inlined into it, small or marked `inline`,
at each call and at each copy of a `defer` body that calls it), times 4
is at most 512 MiB, and a function, closure, or `drop` body whose reach
times 4 is 1 MiB or more is never inlined, so no two such frames merge
into one; a function marked `inline` is inlined still, and its caller's
reach holds it, so the caller is the frame kept out of line. The factor
4 is measured, not proven: the frames each form takes are checked
against it, and a form the compiler does not yet model could take more.

A program runs on a stack of 65 MiB, as each task does: the 64 MiB
every task is promised and 1 MiB more, the room that lets `main`, while
it has used no more than that 1 MiB, run an idle actor's method or a
task it waits for on its own stack
([docs/internals/scheduler.md](docs/internals/scheduler.md)). Below it
is a guard of 64 GiB of address space, or 1 GiB where 64 GiB cannot
be reserved. A program that runs out of stack, through deep recursion or
a frame no larger than the guard, stops with a stack-overflow error
(`error: rig: stack overflow`) before writing beyond the stack, in every build mode. A program that
cannot reserve its stack and the guard stops before it runs, with `rig:
cannot reserve the program's stack and the guard below it` and exit
status 1 ([INTERNALS](docs/internals/INTERNALS.md#the-programs-stack) describes the
mechanism). A SIGSEGV, SIGBUS, SIGILL, or SIGFPE that another process
sends, or the program sends itself, ends the program by that signal, as
its default action does.

A call in tail position is an ordinary call. Rig does not promise to
reuse its frame, so a recursion as deep as its input can run out of
stack, and whether it does can differ between a debug build and an
optimized one. A `for`, `while`, or `loop` takes no more stack as it
repeats.

```rig reject
obj Grid
  cells: [1024][1024]Int
  more: [8]Int

sub main()
  big = [2000000 of 0]
  print(big.len)
```

```error
`Grid` takes 8388672 bytes; a value takes at most 8388608 (8 MiB)
`[2000000]Int` takes 16000000 bytes
```

A frame is counted once its module has no other error:

```rig reject
fun sums(k: Int) -> Int
  a = [800000 of k]
  b = [800000 of k]
  c = [800000 of k]
  a[0] + b[0] + c[0]

sub main()
  print(sums(1))
```

```error
`sums` keeps 19200008 bytes of values on its stack; a function keeps at most 13631488 (13 MiB)
```

### Slices

`xs[a..b]` is the part of `xs` from index `a` up to, not including,
`b`. Of a `?String` it is a `?String`. Of an array or a `List` it is
written `?xs[a..b]`, or with no `?` as an argument, as `?xs` itself
is: a `[]T`, a read view of part of the elements
([§7](#views)), so `xs` is read-only: it cannot be
written, moved, or dropped while the slice is in use, and the slice
cannot outlive it. A `[]T` has `.len` and `get(i)`, is indexed and
iterated like an array, and is sliced again with `s[a..b]`, which views the same
elements. The bounds must satisfy `0 <= a <= b <= len`; constant bounds
are checked at compile time, others when the slice is taken, which
panics when they do not. `xs[a..=b]` ends with `xs[b]`, so `b` is at
most `len - 1`. A side may be left open: `xs[a..]` runs to the
end, `xs[..b]` and `xs[..=b]` start at 0, and `xs[..]` is the whole. Only a slice
leaves a side open; a `for` range or a range pattern needs both ends.

```rig
fun total(xs: []Int) -> Int
  n = 0
  for x in xs
    n += x
  n

sub main()
  s = "hello, world"
  print(s[0..5], s[7..s.len])
  a = [1, 2, 3, 4]
  mid = ?a[1..3]
  print(mid, mid.len, mid[0], total(mid), total(?a[0..4]))
  print(s[7..], s[..5], a[2..], total(?a[..]))
  print(s[0..=4], ?a[1..=2], ?a[..=0])
```

```output
hello world
[2, 3] 2 2 5 10
world hello [3, 4] 10
hello [2, 3] [1]
```

```rig reject
sub main()
  for i in 0..
    print(i)
```

```error
a range needs an end; only a slice leaves a side open
```

A viewed array parameter (`xs: ?[N]T`) points at the caller's array,
so a function may return a slice of it (`?xs[1..3]`) or a view of an
element, as it may of a `[]T` parameter; the result views the
caller's array. An array parameter taken by value (`xs: [N]T`) is the
function's own, so a view of it cannot be returned.

Where a `[]T` is expected, `?a` of an array or a List means `?a[..]`,
and where a `![]T` is expected, `!a` means `!a[..]`, also through a box
or a read view ([§7](#views) has every view). As an argument the `?`
may go unwritten (`total(a)` is `total(?a)`), and a slice is viewed the
way its name is (`total(a[1..])` is `total(?a[1..])`), as one is whose
bytes or elements are only read where it stands (`a[1..].len`,
`for x in a[1..]`); one that is kept, in
a binding or a field, is written with its sigil. A slice argument
whose parameter takes no read view is rejected: `!a[1..]` makes a write
view where a `![]T` goes, and a parameter that owns its value takes a
copy (`String(?t[1..])`). A temporary array, a literal,
a fill, or a call's result, passed as a `[]T` argument is viewed as a
temporary of its statement: it lives until the statement ends, so a
call that returns a view of it is rejected where the view outlives the
statement; bind it to a name and pass `?a`.

```rig
fun total(xs: []Int) -> Int
  n = 0
  for x in xs
    n += x
  n

sub zero(s: ![]Int)
  !s.fill(0)

sub main()
  a = [1, 2, 3]
  print(total(?a), total([4, 5]), total([3 of 2]))
  !a[..2].copy_from([7, 8])
  print(a)
  zero(!a)
  print(a)
```

```output
6 9 6
[7, 8, 3]
[0, 0, 0]
```

```rig
fun total(xs: []Int) -> Int
  n = 0
  for x in xs
    n += x
  n

fun size(s: ?String) -> Int
  s.len

sub main()
  a = [1, 2, 3, 4]
  t = String("hello")
  print(total(a[1..3]), total(?a[1..3]), size(t[1..]))
```

```output
5 5 4
```

```rig reject
sub zero(s: ![]Int)
  !s.fill(0)

sub main()
  a = [1, 2, 3]
  zero(a[1..])
  print(a)
```

```error
`zero` writes the elements of `a[1..]`, and a slice is a read view unless it is written `!`; write `zero(!a[1..])`
```

```rig reject
fun total(xs: []Int) -> Int
  xs.len

fun id(xs: []Int) -> []Int
  xs

sub main()
  a = [1, 2, 3]
  print(total(a))
  s: []Int = a
  print(s)
```

```error
a view of `a` is kept here, so it is written `?a`
```

```rig reject
fun id(xs: []Int) -> []Int
  xs

sub main()
  r = id([1, 2])
  print(r)
```

```error
a view of the temporary `[1, 2]` outlives its statement
```

`!xs[a..b]` is a **writable slice**, of type `![]T`: a write view of
the elements, taken of an array or a `List` that could be given a
write view (`!xs`), or of another `![]T`. A `?String` and a `[]T` are
read-only, and so is what a module constant, a loop or pattern binding,
or a parameter other than a `!T` one holds. A `![]T` is a write view
like any other ([§7](#write-views)): while it is in use, what it
views is unusable, so two write slices of one array in use at once,
or a `push` to a List while a slice of it is in use, are rejected;
it cannot be copied or cloned (`<s` moves it), a call passes it on, and
it is returned only when it views from a `!` parameter. Its elements
are assigned (`s[i] = v`, `s[i] += 1`), given write views (`!s[i]`), and
written in a loop (`for x in !s`); `!s[a..b]` reslices it, and
`?s[a..b]` takes a read slice, which keeps `s` from being written while
it lives (a bare `s[a..b]`, which would make a view of `s` unseen, is
rejected). A `![]T` is accepted wherever a `[]T` is expected; as an
argument it is then passed as a read view, like `?s[..]`, so
`sum2(w, w)` with two `[]T` parameters reads `w` twice, and `w` is
read-only while a view returned from it lives. Nothing makes a write
view of a `[]T`: `!t` of one is rejected. A slice views any element
type, owning ones included.

```rig
fun total(xs: []Int) -> Int
  n = 0
  for x in xs
    n += x
  n

sub scale(s: ![]Int, k: Int)
  for x in !s
    x *= k

fun rest(s: ![]Int) -> ![]Int
  !s[1..]

sub main()
  a = [1, 2, 3, 4]
  scale(!a[2..], 10)
  w = !a[..]
  w[0] = 7
  r = rest(!w[..])
  r[0] += 1
  print(total(w))
  print(a)
```

```output
80
[7, 3, 30, 40]
```

```rig reject
sub main()
  a = [1, 2, 3, 4]
  x = !a[..2]
  y = !a[2..]
  x[0] = y[0]
```

```error
cannot change `a` while a write view of it is still in use
```

Three methods write the elements of a `![]T`, an array, or a List,
called on `!xs` (or on a `![]T` binding):
`!dst.copy_from(src)` copies a `[]T` of the same length into them, and
panics in every build mode when the lengths differ; `!s.fill(v)` sets
every element to `v`; `!s.swap(i, j)` exchanges two elements of any
type, with both indexes checked. `copy` and `fill` duplicate values, as
`[n of x]` does, so their elements are values that copy
([§2](#kinds-of-value)): plain data or read views, each copy of a view
limiting what the view limits. `copy`'s self and argument never overlap:
the write view of self excludes a read of the same value.

```rig
sub main()
  a = [1, 2, 3, 4, 5, 6]
  b = [9, 8, 7]
  !a[..3].copy_from(?b[..])
  !a[3..].fill(0)
  !a.swap(0, 5)
  t: List[String] = List()
  !t.push(String("x"))
  !t.push(String("y"))
  !t.swap(0, 1)
  print(a, t)
```

```output
[0, 8, 7, 0, 0, 9] ["y", "x"]
```

One method reads them: `xs.sum()` adds the elements of a `[]T`, an
array, or a List of numbers in order, each as `+` adds, so an `Int` sum
that overflows panics as `+` does. It starts from `0`, or from
`xs.sum(start: n)`, and gives a value of the elements' type, `0` (or
`n`) when there are none.

```rig
sub main()
  a = [1, 2, 3]
  xs = List[Float]()
  !xs.push(1.5)
  !xs.push(2.25)
  print(a.sum(), a.sum(start: 10), xs.sum(), ?a[1..].sum())
```

```output
6 16 3.75 5
```

One asks for them: `xs.prefetch(i)` tells the processor that element
`i` of a `[]T`, an array, or a List, or byte `i` of text (a `String`,
a `?String`, or a `Static`), will be read soon, so its cache line is on
the way before the read that needs it. It reads `xs` for the call
and nothing a program can see changes: `i` is any integer, and one out
of range, negative or at `xs.len` or past it, does nothing, and never
panics. It is one prefetch instruction for a read (`prfm` on ARM,
`prefetcht0` on x86), with no range test, and nothing on a target that
has none.

```rig
sub main()
  xs = List[Int]()
  for i in 0..8
    !xs.push(i * i)
  t = 0
  for i in 0..xs.len
    xs.prefetch(i + 4)
    t += xs[i]
  print(t)
```

```output
140
```

Another folds them: `xs.reduce(start, f)` passes the running value,
`start` first, and each element in order, as a `?T`, to `f`, which
gives the next; it gives the last, or `start` when there are none. A
`start` of type `A` takes an `f` of type `?fun(A, ?T) -> A`: a closure
written there, or a function's name. The running value moves through
each call, so it may own what it holds, and an `f` that can fail makes
`reduce` fallible, ending at the first failure ([std](docs/STD.md#reduce)).

```rig
sub main()
  a = [3, 9, 4]
  print(a.reduce(0, |best, x| x if x > best else best), a.reduce(String(), |s, x| String(s, x)))
```

```output
9 394
```

A recursive function passes on write slices of its own write slice:

```rig
sub quicksort(s: ![]Int)
  if s.len < 2
    return
  last = s.len - 1
  pivot = s[last]
  i = 0
  j = 0
  while j < last : j += 1
    if s[j] < pivot
      !s.swap(i, j)
      i += 1
  !s.swap(i, last)
  quicksort(!s[..i])
  quicksort(!s[i + 1..])

sub main()
  a = [5, 3, 9, 1, 7]
  quicksort(!a[..])
  print(a)
```

```output
[1, 3, 5, 7, 9]
```

```rig reject
sub main()
  a = [1, 2, 3, 4]
  !a[..2].copy_from(?a[2..])
```

```error
cannot change `a` while a read view of it is still in use
```

```rig reject
sub main()
  v: List[Int] = List()
  !v.push(1)
  w = !v[..]
  !v.push(2)
  w[0] = 5
```

```error
cannot use `v` while a write view of it is still in use
```

```rig reject
sub main()
  s = "text"
  t = !s[1..]
  t[0] = 65
```

```error
cannot make a write view of a slice of a `?String`; a `?String` is read-only
```

### Bytes

Bytes hold fixed-size numbers. `bytes.read[T, e](at)` is the integer
or float `T` stored in the `$size(T)` bytes from offset `at`, in byte
order `e`, and `!bytes.write[T, e](at, v)` stores `v` there. `T` is any
integer or float type, a vector of them ([Vectors](#reading-bytes-into-a-vector)),
or a type parameter every instance gives one of the first;
`e` is a compile-time value of the built-in enum
`Endian`, `.little` or `.big` (a literal, `Endian.big`, a constant, or
a compile-time parameter; there is no native order). A one-byte `T`
(`U8`, `I8`) has no byte order and takes no `e`: `read[U8](at)`,
`write[U8](at, v)`. `read` works on a
`[]U8`, an `![]U8`, a `[N]U8`, a `List[U8]`, and a `?String`; `write` on
the writable ones, written `!bytes` (or an `![]U8` binding). Every byte
must be in range, `0 <= at` and `at + $size(T) <= len`: a constant
offset into an array is checked at compile time, and any other when the
program runs, which panics in every build mode when it is not. A float
is read and written by its bits, so a NaN's payload survives. `Endian`
is a built-in name, like `List`, and is reserved. `!xs.push[T, e](v)`
of a `List[U8]` appends the bytes `write[T, e]` would store, after the
last, with the same `T` and `e`; a String appends an integer's, in
`raw` ([String](#string)).

```rig
sub main()
  page: [4096]U8 = [4096 of 0]
  !page.write[U32, .little](0, 0x52494721)
  !page.write[U16, .big](4, 4088)
  print(page[0], page[1], page[4], page[5])
  print(page.read[U32, .little](0), page.read[U16, .big](4), page.read[U16, .little](4))
  body = !page[8..]
  !body.write[F64, .big](0, 2.5)
  print(page.read[F64, .big](8))
```

```output
33 71 15 248
1380534049 4088 63503
2.5
```

```rig reject
sub main()
  b: [8]U8 = [8 of 0]
  print(b.read[U32, .little](6))
  print(b.read[U16, .native](0))
```

```error
`read` of a `U32` at `6` runs past the end of an array of length 8: it needs 4 bytes
no variant `native` on enum `Endian`
```

### Vectors

`Simd[T, n]` is a vector: `n` lanes of one number type or `Bool` `T`,
held and operated on together, as the target's vector registers hold
them. `n` is a power of two from 2 to 64, a constant or a compile-time
integer parameter (`fun f[n: Int](v: Simd[U8, n])`), which each
instance checks. A vector is plain data, one value like an `Int`
([Core §1](docs/CORE.md#1-four-kinds-of-value)): a bare use copies it,
and a field, an element, an optional, a `Cell`, or a closure holds a
copy. A **mask** is `Simd[Bool, n]`, what a lane-wise comparison gives.
`Simd` is a built-in name, like `List`, and is reserved; a program
names the vectors it uses with an alias, `type Block = Simd[U8, 64]`.

A vector is made from one value for every lane, `Simd[T, n].splat(x)`,
from an array of its lanes, `Simd[T, n](a)` with `a` a `[n]T`, or from
bytes ([below](#reading-bytes-into-a-vector)). It prints as the array of
its lanes.

**Operators work lane by lane.** `+`, `-`, `*`, their wrapping forms
`+%`, `-%`, `*%`, their saturating forms `+|`, `-|`, `&`, `|`, `^`, and
`-v` give a vector of the same type, and `==`, `!=`, `<`, `<=`, `>`, and
`>=` give a mask. Each lane follows the scalar rule for its type: `+`,
`-`, `*`, and `-v` panic when any lane overflows, the wrapping forms wrap, and the saturating forms stop at the lane
type's limits; the integer operators take integer lanes, `&`, `|`, and
`^` also a mask's, the orderings number lanes, and `-v` signed or float
lanes. A scalar of the lane type, or a literal that fits it, stands for
every lane, on either side: `v < 0x20`, `v == quote`, `1 + v`. The
shifts `v << c`, `v <<% c`, and `v >> c` move every integer lane by one
amount `c`, an integer, below the lane's bit count, with the scalar rules: a
constant `c` at or over it is rejected and a run-time one
panics, `<<` panics where a lane loses bits (or its sign) under the same rule,
`<<%` drops them, and `>>` is arithmetic on signed lanes. The compound forms
(`v += 1`, `m |= v == q`, `v >>= 4`) assign the result. `/` and `%`
take no vector. A vector's lanes are computed only when the program
runs, even from constants: where a constant scalar that overflows is
rejected (`x: I8 = -128` then `x * -1`), a lane that overflows panics
when the program runs (`Simd[I8, 4].splat(-128) * -1`). Both stop the
program before it uses a wrong value. Precedence is unchanged, so masks are combined in
parentheses: `(v == 0x22) | (v == 0x5C)`.

**Masks.** `m.bits()` is a `U64` whose bit `i` is lane `i`, the higher
bits 0, for every lane count, so `m.bits().count_ones()` counts the true
lanes. `m.first()` is the index of the first true lane, an `Int?`: `none`
when no lane is true. It is the way to find a lane after a test, and the
one to write: `if hits.first() as k` tests and locates in one step, where
`hits.any()` then `hits.bits()` reduces the mask twice. On a 16-lane mask
it is a single crossing from the vector to a register on ARM.
`m.lanes()` gives each true lane in turn, lowest first, as an `Int`:
`for k in m.lanes()` walks them, `break` stops the walk, and the
iterator it gives (a `Lanes`, an iterator as [`for`](#for) walks one) holds only the
lanes not yet given, so a second loop over it resumes. The compiler picks
how the lanes are held for the target, so each lane is a count of
trailing zeros and a clear of the lowest bit in one register: on x86
`pmovmskb`, on ARM the nibble mask of 16 lanes (`shrn`) and the bytes of
8, where `bits()` would gather one bit a lane. It is the way to visit
every match of a comparison. `m.any()` and
`m.all()` reduce a mask to a `Bool`, `m.bit_not()` flips every lane (as
`v.bit_not()` flips every bit of an integer vector), and `m.select(a, b)`
is the vector whose lane `i` is `a`'s where `m`'s is true and `b`'s
where it is false; `a` and `b` are vectors with as many lanes, or
scalars standing for every lane. A mask is not a `Bool`, so a condition,
`and`, `or`, `not`, and a ternary reject it, with the form that reduces
it or combines it.

**Tables and neighbours.** `t.lookup(idx)` looks bytes up in a table:
`t` is a `Simd[U8, 16]`, `Simd[U8, 32]`, or `Simd[U8, 64]`, `idx` a
`Simd[U8, n]` of any lane count, and lane `i` of the result, a
`Simd[U8, n]`, is `t[idx[i]]`, or 0 where `idx[i]` is past the table.
It lowers to the target's table instruction (`tbl` on ARM, `pshufb` on
x86, `i8x16.swizzle` on WASM), 16 indexes at a time, and to a loop where
there is none. `cur.lag[k](prev)` is the vector whose lanes are those of
`prev` then `cur`, `k` lanes back from the end: lane `i` is `cur[i - k]`
for `i >= k` and `prev[n - k + i]` below, so each lane sees the lane `k`
before it in a stream of vectors. `k` is a constant from 1 to `n - 1`,
checked when the program is checked, and `prev` is of `cur`'s type,
whose lanes may be any. A module constant may hold a vector made of
constants: `Simd[T, n](array)` or `Simd[T, n].splat(x)`.

```rig
type Block = Simd[U8, 16]

HEX = Block([0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66])

sub main()
  v = Block([0xC3, 0xA9, 0x41, 0xE2, 0x82, 0xAC, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xF0])
  high = HEX.lookup(v >> 4)
  low = HEX.lookup(v & 0x0F)
  print(high[0], low[0], HEX.lookup(Block.splat(16))[0])
  before = v.lag[1](Block.splat(0x20))
  print(before[0], before[1], (v -| 0xBF)[1], (v +| 0x40)[0])
  print(((v.lag[1](Block.splat(0)) >= 0xC0) & (v < 0xC0)).bits())
```

```output
99 51 0
32 195 0 255
18
```

```rig reject
sub main()
  v = Simd[U8, 16].splat(1)
  print(v.lag[16](v), v >> 8, Simd[U16, 16].splat(1).lookup(v))
```

```error
`lag` of a `Simd[U8, 16]` takes 1 to 15 lanes; got `16`
shift amount `8` is out of range for `U8` (0..7)
`lookup` looks up bytes in a table of 16, 32, or 64 of them
```

**Lanes are values, not places**, as an `Int`'s bits are. `v[i]` reads
lane `i`, its index checked as an element's is (a constant one when the
program is checked). `v.with(i, x)` is a copy of `v` whose lane `i` is
`x`, and `v.array()` the lanes as a `[n]T`, which a `for` walks. A lane
is never assigned, viewed, or taken: `v[i] = x` is written
`v = v.with(i, x)`.

```rig
type Block = Simd[U8, 16]

QUOTE: U8 = 0x22
BACKSLASH: U8 = 0x5C

# The index of the first `"` or `\` from `at` on, or `s.len`: 16 bytes
# at a time, then the bytes after the last whole block.
fun find_quote(s: ?String, at: Int) -> Int
  i = at
  while i + 16 <= s.len : i += 16
    v = s.read[Block](i)
    hits = (v == QUOTE) | (v == BACKSLASH)
    if hits.first() as k
      return i + k
  while i < s.len : i += 1
    return i if s[i] == QUOTE or s[i] == BACKSLASH
  s.len

sub main()
  s = "say \"hi\" \\ there, then plain text"
  print(find_quote(s, 0), find_quote(s, 5), find_quote(s, 8), find_quote(s, 10))
  v = Simd[I32, 4]([1, -2, 3, -4])
  m = v < 0
  print(v * 2, v +% 1, m, m.bits(), m.select(-v, v))
  print(v[1], v.with(0, 9), (v == 3).any(), (v != 0).all())
  for k in (s.read[Block](0) == QUOTE).lanes()
    print("quote at", k)
```

```output
4 7 9 33
[2, -4, 6, -8] [2, -1, 4, -3] [false, true, false, true] 10 [1, 2, 3, 4]
-2 [9, -2, 3, -4] true true
quote at 4
quote at 7
```

```rig reject
sub main()
  v = Simd[U8, 16].splat(0x20)
  if v == 0x20
    print("blank")
  v[0] = 0x41
  print(v + 300)
```

```error
`v == 0x20` is a mask, `Simd[Bool, 16]`, not a `Bool`: write `(v == 0x20).any()` or `(v == 0x20).all()`
a lane of `v` is a value, not a place, so it is not assigned: write `v = v.with(0, x)`
integer value `300` does not fit in `U8` (0..255)
```

#### Reading bytes into a vector

`read` and `write` ([Bytes](#bytes)) take a vector of number lanes:
`bytes.read[Simd[T, n], e](at)` is the `n` values of type `T` held one
after another from `at`, lane `i` at `at + i * $size(T)`, each in byte
order `e`, and `!bytes.write[Simd[T, n], e](at, v)` stores them. As a
one-byte `T` does, a vector of one-byte lanes takes no byte order:
`s.read[Simd[U8, 64]](at)`. A read or write is checked once, for every
byte it touches, and loads or stores the vector whole: the program
reads no byte past `at + n * $size(T)`.

**A vector is one value.** It has no `==` of its own beyond its lanes',
so an object, enum, array, or optional that holds one has none, and a
generic `T` that is one cannot be compared. Its size and alignment are
the target's, so `$size` and `$align` take no type that holds one
inline (a `List` of vectors holds them on the heap, and has a size). A
generic body applies to a vector `T` only what it applies to plain data:
it copies, moves, prints, and stores one, but arithmetic and comparisons
on a `T` take a number.

```rig reject
obj Lexer
  ahead: Simd[U8, 16]

sub main()
  a = Lexer(ahead: Simd[U8, 16].splat(0))
  print(a == a, $size(Lexer))
```

```error
`==` is not defined for `Lexer`: field `ahead` is a `Simd[U8, 16]`, whose `==` compares lane by lane
`$size` takes no type that holds a vector
```

### Composite and handle types

| Type | Meaning | Section |
|---|---|---|
| `[]T` | slice: a read-only view of elements | [§2](#slices) |
| `![]T` | writable slice: a write view of elements | [§2](#slices) |
| `T?` | optional: a `T` or `none` | [§12](#12-optionals) |
| `T!` | fallible: a `T` or an error; only where a call's result is named: a return type, a function type's, or a task's, `Task[T!]` | [§13](#13-errors) |
| `?T` | read view of a `T` (parameters, returns, locals, fields) | [§7](#7-ownership) |
| `!T` | write view of a `T` (parameters, self, returns, locals) | [§7](#write-views) |
| `^T` | box: one `T` alone on the heap, with one owner | [§10](#boxes-t) |
| `*T` | shared handle: reference-counted, single-threaded | [§9](#9-shared-and-weak-handles) |
| `~T` | weak handle to a shared value | [§9](#9-shared-and-weak-handles) |
| `fun(A, B) -> R`, `sub(A)` | function and closure types | [§11](#11-closures) |
| `*fun(A) -> R`, `*sub(A)` | owned closure (a shared handle) | [§11](#11-closures) |
| `?fun(A) -> R`, `?sub(A)` | callable view: a closure, function, or owned closure passed to a call as a view | [§11](#callable-views) |
| `Cell[T]`, `List[T]`, `^T`, `Signal[T]` | built-in generic types | [§10](#10-cell-list-box-string-and-signal) |
| `Task[T]` | a call running as a task, `f(x)&`, and the `T` it gives | [§18](#18-tasks) |
| `Tasks[T]` | a set of tasks of one type, waited for together | [§18](#sets-of-tasks) |
| `Actor[T]` | a `T` that runs its methods one at a time, behind shared handles, `*Actor[T]` | [§18](#actors) |
| `String` | owned, growable text | [§10](#string) |
| `Endian` | built-in enum: the byte order of `read` and `write` | [§2](#bytes) |
| `target.Arch` | std.target's enum: the target's processor architecture, `target.arch` | [§3](#the-target) |
| `target.Os` | std.target's enum: the operating system the program is compiled for, `target.os` | [§3](#the-target) |
| `target.Feature` | std.target's enum: a CPU feature, which `target.has_feature(f)` tests | [§3](#the-target) |
| `Simd[T, n]` | vector: `n` lanes of a number or `Bool`, operated on together; `Simd[Bool, n]` is a mask | [§2](#vectors) |
| `Name`, `Name[T]`, `mod.Name` | user types, generic instances, imported types | [§3](#3-declarations), [§14](#14-modules) |

How the sigils of a type combine (`*User?` is an optional handle,
`?User?` a view of an optional) is in
[SYNTAX §7](docs/SYNTAX.md#7-types). A handle holds a value, never a
`?T`, `!T`, or slice: `*(?User)` is rejected.

Two kinds of type stand only in some places (Core §5 and sentence 9):

- A write view, `!T` or `![]T` (also as `(!T)?` and `(!T)!`), is only a
  parameter's, self's, a result's, or a local or header binding's
  type. It is never a field's, an element's, a type argument, or what
  an optional, a read view, or a handle holds
  ([Write views](#write-views)).
- A type that holds a `Cell` by value (a `Cell[T]`, or an object or enum
  a field of which holds one) is a field's type, or stands behind `*`,
  `~`, or a read view. It is never a local's, a parameter's, or a
  result's type by value, a type argument, an element, or an optional
  ([Cell](#cell)).

### Kinds of value

> **Core §1:** An object's or enum's kind follows from its parts.

Every type is one of four kinds, which decide what a bare name does
where its value is taken ([§7](#reading)):

| Kind | Types | A bare name where the value is taken |
|---|---|---|
| **plain** | numbers, `Bool`, plain enums, vectors (`Simd[T, n]`), and optionals, arrays, objects, and enums of them | copies it |
| **owning** | `List`, `^T`, `String`, `Signal`, `error`, and any type that holds an owner or a handle, or declares a `drop` body | moves it only as `return x`, or the last value of the function or block that declares it; anywhere else it is rejected: `<x` moves it, `+x` makes a new owner |
| **handle** | `*T`, `~T`, and owned closures | the same: `<h` moves it, `+h` adds a count |
| **view** | `?T`, `!T`, `[]T`, `![]T`, `?String`, `?fun(...)`, and any type that holds one | copies a read view; a write view is rejected: `<w` moves it |

An object, enum, optional, or array is owning if any part is owning or a
handle; otherwise a view if any part is a view; otherwise plain. No
part is a write view ([Write views](#write-views)). Copying a read view copies the view, not
what it views, and every copy limits the same place. Owning values and
handles have **drop glue** ([§8](#8-drop-and-drop-glue)): code the
compiler generates to release them.

**Plain data**, in this reference, is a value of the plain kind: it
copies, owns nothing, and views nothing, as a type that provides both
`Copy` and `Owned` does. It is a number, a `Bool`, a plain enum, a
`Static`, a `Symbol`, a vector, or an optional, array, object, or enum
of them. A `?String` is a view, not plain data, and so is any optional,
array, object, or enum that holds one ([CORE §1](docs/CORE.md#1-four-kinds-of-value)):
it copies freely too, but each copy keeps the text it views read-only
([strings](#strings)).

A **unique** value owns nothing to release but must not be copied: a
object declared `unique` (`obj Random unique`, a generator whose
copy would repeat its numbers), or any object, enum, array, or generic
instance that holds one inline. It moves like an owning value, has no
clone (`+x`) and no `==`, and nothing copies it out of a place; it has
no drop glue, so a discarded one is simply dropped. A loop that reads
an array or slice of them binds a view of each element (`?E`), never a
copy. A value that holds a `Cell` is never copied either, since a copy
would fork the state it shares: it lives only behind a shared handle,
which is what is copied, moved, or cloned ([Cell](#cell)).

```rig reject
obj Seed unique
  n: Int

sub main()
  a = Seed(n: 1)
  b = a
  print(b.n)
```

```error
`a` is a unique `Seed`, which can't be copied by `=`: write `<a` to move it or `?a` to view it
```

---

## 3. Declarations

### Functions

`fun` declares a function that returns a value, and `sub` one that
does not ([SYNTAX §8](docs/SYNTAX.md#functions)). A `fun` always has a
return type: a `fun` without `->`, or returning `Void`, is rejected in
favor of a `sub`. A `sub` marked `!`, `sub save(n: Int)!`, may fail,
and its type is `sub(Int)!` ([§13](#13-errors)); its `return` takes no
value or an error, `return E.bad`, never a call that gives nothing
(`return save(1)!`), which stands on its own line. A function's value is
its last expression, or the value of a `return`. A call always has its
parentheses, `greet()`: the name alone is the function as a value.

Parameters are immutable; assigning a `!T` parameter writes through to
the value it views ([§4](#view-places)). A parameter the body ignores
may be named `_`, any number of times. A parameter may have a default
value: a literal or a module constant (`LIMIT`, `lib.LIMIT`, `U8.max`),
which means the same value at every call, in any module.

**A parameter with a default is an option, and an option is given by
name.** The required parameters come first and are given by position (or
by keyword), and the options after them by keyword, in any order
([SYNTAX §11](docs/SYNTAX.md#calls)). Each parameter gets exactly one
argument, and every parameter without a default needs one; arity,
keyword names, and argument types are checked. Arguments are evaluated
in the order written. No parameter is exempt, the first included, and a
method's self is never an option.

```rig
fun connect(host: ?String, port: Int, timeout: Int = 30, retry: Bool = true) -> Int
  port + timeout

sub main()
  print(connect("db", 5432))
  print(connect("db", 5432, timeout: 5))
  print(connect("db", 5432, retry: false, timeout: 1))
```

```output
5462
5437
5433
```

An option given by position is refused, with the fix: a parameter with
a default is an option, passed by name, and one without is passed by
position, so to pass it by position, remove its default. A function
with options is not a value, since a call through a value gives every
argument by position: write a closure that calls it. For the same reason
an API's method has no option, nor does a method that meets one. `_` has no
default, since an option is given by name and `_` has none, and a
required parameter follows an option only when it takes a function,
which a closure written last fills (below); any other could be given
only by name.

```rig reject
fun area(width: Int = 80, height: Int = 24) -> Int
  width * height

fun scaled(n: Int, by: Int = 10, _: Bool = false) -> Int
  n * by

fun mid(a: Int, b: Int = 2, c: Int) -> Int
  a + b + c

sub main()
  print(area(24), scaled(3, 2), mid(1, c: 3))
  f = area
```

```error
`width` has a default, so it is an option, given by name: `width: 24`; to pass it by position, remove its default
`by` has a default, so it is an option, given by name: `by: 2`
`_` cannot have a default: an option is given by name, and `_` has none
`c` has no default but follows the option `b`, so it could only be given by name: move it before `b`, or give it a default
`area` has options, given by name, so it is not a value: write a closure that calls it
```

A unit's keyword, `ms: 500`, gives a function's one `Duration`
parameter, an option as well as a required one ([Durations](#durations)).

```rig reject
fun scaled(n: Int, by: Int = 10) -> Int
  n * by

sub main()
  print(scaled(n: 3, 2))
  print(scaled(3, n: 4))
```

```error
positional arguments must come before keyword arguments
parameter `n` of `scaled` is given twice
```

A closure written as a call's last argument may follow the keyword
arguments. There, or where its position would give an option, it fills
the parameter whose type is a function (`?fun`, `?sub`, `fun`, or `sub`)
that no other argument fills, the last of them when several are open, so
a closure, inline or a block below its bar list, comes last and the
call's options come before it. Arguments are still evaluated in the
order written.

```rig
sub repeat(times: Int = 1, f: ?sub(Int))
  for i in 0..times
    f(i)

sub each(n: Int, step: Int = 1, f: ?sub(Int))
  i = 0
  while i < n
    f(i)
    i += step

sub main()
  repeat(|i| print("once", i))
  repeat(times: 2, |i| print("inline", i))
  repeat(times: 2, |i|
    print("block", i)
  )
  each(3, |i| print("each", i))
```

```output
once 0
inline 0
inline 1
block 0
block 1
each 0
each 1
each 2
```

**A group**, `..net: Net` among the parameters, makes an object's fields
the function's name-only options ([docs/design/options.md](docs/design/options.md),
section 2). The body sees one value, `net`, of type `Net`, and reads its
fields as `net.timeout`, never by their names alone; a call gives the
fields exactly as it gives inline options. A field without a default is
a required argument, given by name; a field's default is filled at the
call. A function may have inline options and several groups, after its
required parameters and before a parameter a closure written last fills.
A group's type is an object, with no `drop` body and not `unique`, whose
fields may own and view, share no name with the function's parameters or
its other groups' fields, and are `pub` where the function is; a function
takes at most 64 parameters with its groups' fields. Each field is checked
as the parameter it is, and the body reads the group as an object
parameter: `<net.name` moves a field out, and `from net` and `keeps net`
name those of its fields that could hold the view. A unit's keyword never
fills a group's field, and a closure written last never does.

```rig
obj Net
  timeout: Int = 30
  retries: Int = 3

obj CopyArgs
  src: Static
  dst: Static

sub fetch(url: ?String, ..net: Net)
  print(url, net.timeout, net.retries)

sub copy(..a: CopyArgs)
  print(a.src, "->", a.dst)

sub main()
  fetch("a")
  fetch("b", retries: 5, timeout: 2)
  copy(dst: "y", src: "x")
```

```output
a 30 3
b 2 5
x -> y
```

**A spread**, `..v` among a call's arguments, gives the fields of a stored
value to the group of exactly its type: a field named beside it, before
it or after it, wins, and the spread gives the rest. Its operand is a
name, self, or a field path (`..cfg.net`, `..@`), read where it is written, field by field, and one
spread fills a group. It gives each field as the keyword argument written
out would: `..<v` moves the fields that move ([Kinds of value](#kinds-of-value)), `..+v` clones
them, and the rest are copied, so a bare `..v` gives only fields that
copy. `name:` before `,` or `)` on its line is `name: name`, for a local
or a parameter only.

```rig
obj Net
  timeout: Int = 30
  retries: Int = 3

sub fetch(url: ?String, ..net: Net)
  print(url, net.timeout, net.retries)

sub main()
  saved = Net(retries: 5)
  fetch("a", ..saved)
  fetch("b", timeout: 1, ..saved)
  retries = 7
  fetch("c", retries:)
```

```output
a 30 5
b 1 5
c 30 7
```

```rig reject
obj Net
  timeout: Int = 30

obj Retry
  timeout: Int = 30

sub fetch(url: ?String, ..net: Net)
  print(url, net.timeout)

sub main()
  r = Retry()
  fetch("a", ..r)
  fetch("b", ms: 500)
```

```error
`..r` is a `Retry`, but group `net` of `fetch` is a `Net`: a spread passes a value of the group's own type
`fetch` has no parameter `ms`
```

A function name is a value of its function type, so it can be passed
where a `fun(...)` or `sub(...)` is expected ([§11](#function-types)),
unless the function has options, inline or in a group.

Declarations are only allowed at module level; there are no nested
functions (use a closure). Two module-level declarations may not share a
name.

### Several results

A function may give several results at once, written as a list of types
after `->`: `-> (Int, Int)`, two or more. Each result is a type one
result may have, a view included, and the list may fail or be absent as
a whole: `-> (A, B)!`, `-> (A, B)?`. `return a, b` gives them, and a
call's results are bound by name, each where it stands:

```rig
fun divmod(a: Int, b: Int) -> (Int, Int)
  return a / b, a % b

fun again(a: Int, b: Int) -> (Int, Int)
  return divmod(a, b)

sub main()
  q, r = divmod(17, 5)
  print(q, r)
  _, r = divmod(9, 4)
  new q, r = again(1, 1)
  a, b = divmod(8, 3)
  print(q, r, a, b)
```

```output
3 2
1 0 2 2
```

The results never form a value: a call that gives several stands only
where each result is bound at once (`q, r = f()`, `if f() as q, r`, and
`while f() as q, r`), or where the function returns them whole
(`return f()`, to a function that gives the same results), or where
they are all discarded, as one result is: a call alone on its line
discards results that own nothing, and `_ = f()` discards any. Anywhere
else, as an argument, an operand, or a single binding, it is rejected,
and so is `(Int, Int)` as the type of a value: a group of values that
lives past its statement is an object.

```rig reject
fun divmod(a: Int, b: Int) -> (Int, Int)
  return a / b, a % b

sub main()
  p = divmod(17, 5)
```

```error
`divmod` gives 2 results; bind each: `a, b = divmod(17, 5)`
```

```rig reject
fun divmod(a: Int, b: Int) -> (Int, Int)
  return a / b, a % b

sub main()
  print(divmod(17, 5))
```

```error
a call that gives several results stands only where each result is bound
```

```rig reject
sub main()
  xs: List[(Int, Int)] = List()
```

```error
`(Int, Int)` is a function's results, not a type a value can have: name an object for a stored pair
```

**Binding.** `q, r = f()` binds the results left to right, each name by
the rule `x = e` has (§4): it declares the name, or assigns the visible
one, writing through a `!T` local given a value and re-pointing it
given a write view; an assigned name drops its old value. `new q, r =
f()` declares new names. `_`
discards a result, which is dropped at the statement's end, after the
bindings, the last first. Every result is bound or discarded: the names match the
results in number. Each target is a name or `_`, each named once; a
field or element is assigned on its own line. The parentheses of a
result type are not written on the left.

```rig reject
fun divmod(a: Int, b: Int) -> (Int, Int)
  return a / b, a % b

sub main()
  q, r, s = divmod(17, 5)
```

```error
`divmod` gives 2 results, but 3 names are bound
```

```rig reject
fun divmod(a: Int, b: Int) -> (Int, Int)
  return a / b, a % b

sub main()
  xs = [0, 0]
  i = 0
  i, xs[i] = divmod(1, 2)
  print(xs)
```

```error
each result is bound to a name, and `xs[i]` reads `i`, which this statement binds
```

```rig reject
fun divmod(a: Int, b: Int) -> (Int, Int)
  return a / b, a % b

sub main()
  (q, r) = divmod(17, 5)
```

```error
write `q, r = divmod(17, 5)`; parentheses aren't needed on the left
```

Rig has no parallel assignment: the right side is one call. Two places
are exchanged with `swap` (§7, "Replace and swap").

```rig reject
sub main()
  a = 1
  b = 2
  a, b = b, a
  print(a, b)
```

```error
Rig has no parallel assignment: write `swap(!a, !b)` to exchange two places
```

**Failing and absent results.** `q, r = f()!` and `q, r = f()?` pass
the failure or the `none` on before anything is bound, and so does a
fallback that jumps: `q, r = f() ?? return`, `q, r = f() catch break`.
A fallback that is a value is not taken. `if f() as q, r` and `while
f() as q, r` bind the results inside an optional to new names over the
body, as `as` binds one value. `_` discards a result that owns nothing,
plain data or a view (`if cut(s, 61) as key, _`); a result whose type
names a type parameter that is not `Copy` may own a value, and is
named. A result that owns a
value is named: a header's temporaries end before its body runs, and a
result discarded there would be dropped after them; one the body does
not need is discarded there with `_ = <name`. A `while` step cannot read
the names its condition binds this way, which live only in the body.

```rig
fun cut(s: ?String, sep: U8) -> (?String, ?String)? from s
  i = 0
  while i < s.len
    return s[..i], s[i + 1..] if s[i] == sep
    i += 1
  none

fun pair(s: ?String) -> (?String, ?String)? from s
  k, v = cut(s, 61)?
  return v, k

sub main()
  if cut("key=value", 61) as key, value
    print(key, value)
  if pair("a=b") as v, k
    print(v, k)
  if cut("x=y", 61) as _, value
    print(value)
  k, v = cut("none here", 61) ?? return
  print(k, v)
```

```output
key value
b a
y
```

```rig reject
obj Pairs
  ks: List[String]
  i: Int

  fun next(!@) -> (Int, String)?
    return none if @i >= @ks.len
    @i += 1
    return @i, +@ks[@i - 1]

sub main()
  p = Pairs(ks: List(), i: 0)
  while (!p).next() as n, _
    print(n)
```

```error
`as` binds a result that owns its value to a name, and this one is a `String`: name it, and where the body does not use it, discard it there with `_ = <name`
```

**Giving them.** `return a, b` gives each part as `return x` gives `x`,
left to right: a bare owner moves out, and so does a bare write view
given as a write view, which a later part may not use again; one read
as a value that copies is a copy. What a part views is judged by its
own result's type: a view must be of what was passed to the function
as a view. A bare last line `a, b` is no statement: results are
given with `return`. A part that fails after an earlier one was made
drops the earlier one on the way out.

```rig reject
fun f(a: Int) -> (Int, Int)
  a, a
```

```error
results are written `return a, a`
```

**Views.** Each result counts as the views its own type could hold of
what was passed to the call as a view (§7, "How long a view lasts"), so
a `Bool` beside a view counts as none. One result may be a write view,
which keeps what it views unusable as a `!T` result does, beside
results that hold no view of what it views: a function that gives two
write views, or a write view and another result that could view the
same parameter, is rejected where it is declared. While a result may
hold a write view, every view passed to the call lasts to the
statement's end, as for a `!T` result, and an `if … as` part's to its end, as a header is its own
statement: the first version decides this per call, not per argument,
though the write view carries only the arguments its signature names. A
target is bound only while no result still waiting for its own target
views it, nor a result `_` discards whose drop runs a `drop` body,
which drops at the statement's end; a discarded result whose drop runs
none reads none of its views (§7), and keeps nothing limited.

```rig
obj Counter
  n: Int
  m: Int

  fun bump(!@, k: Int) -> (!Int, Bool)
    @n += k
    return !@m, @n > 3

sub main()
  c = Counter(n: 0, m: 0)
  w, big = !c.bump(5)
  w += 10
  print(big, c.m)
```

```output
true 10
```

```rig reject
obj M
  a: Int

  fun two(!@) -> (!Int, ?Int)
    return !@a, ?@a
```

```error
`two` gives a write view and another result, `?Int`, that could both view `@`
```

```rig reject
fun two(s: ?String) -> (String, ?String)
  return String(s), s

sub main()
  s = String("ab")
  s, v = two(?s)
  print(v)
```

```error
cannot bind `s` while `v` views it
```

A function type takes several results as a function does: `?fun(Int) ->
(Int, Int)`. Named results, a `for` that binds several results a step,
and several results nested in a type argument are not Rig's.

A call may return at most one write view, even when the views would
refer to different arguments.

```rig reject
fun both(a: !Int, b: !Int) -> (!Int, !Int)
  return a, b

sub main()
  x = 1
  y = 2
  p, q = both(!x, !y)
  p += 10
  q += 20
  print(x, y)
```

```error
at most one of a function's results is a write view
```

### Function markers

A function may be marked, before its `fun` or `sub`, with one of two
words that say how its calls compile and never change what the program
means:

- `inline fun` inlines the function at every call: its body is compiled
  into each caller, whatever its size. A call means what it means
  without the marker: its arguments are evaluated in order, a check on
  them panics when the program runs (never when it compiles), and an
  owned argument is moved in and dropped as in a call.
- `called fun` keeps every call of the function a real call: it is
  never inlined, and stays as hot as any function. Each instance of one
  with compile-time parameters is a function of its own, so two
  specialized copies of a large function stay apart, each called.

How often code runs is said where the code is: a function whose body
starts with `rarely` ([Rarely](#rarely)) is rarely called, so the code
that calls it is laid out for the case that does not: the function
stays out of line, as `called` keeps it, and is also cold.

Without a marker the compiler decides which small functions to inline
([INTERNALS](docs/internals/INTERNALS.md), "Inlining"), and LLVM may
inline larger ones. A function whose every path ends in a `panic` is
taken as `rarely`: the branch to a panic, and to the runtime's own
failure reports, is laid out as the path that is not taken. A function other than `main`
that gives no value and cannot fail, and whose every path ends in a
`panic`, in a call of such a function, or in a `loop` no `break`
leaves, with no `return` and no `!` or `?` that passes a failure or a
`none` on, is compiled as one that never returns, so what follows a call
of it is known never to run. Neither rule changes what a program means.
`rig build --release` warns about a function whose frame, as the
executable reserves it, passes a page though its own values fit in one,
and names the functions it calls to mark `called`; a `rarely` function,
which is cold, is not named:

```text
main.rig:10:12: warning: `step` reserves 4864 bytes of stack, more than a page (4096 bytes), though its own values take 16: what is inlined into it holds the rest, and every call pays for the whole frame; to keep the function it calls out of line, mark it `called`: `report`
```

A marker applies to every
instance of a function with compile-time parameters, and a method
takes one as any function does, in its type's body or outside it.

```rig
inline fun limit(x: Int, lo: Int, hi: Int) -> Int
  lo if x < lo else hi if x > hi else x

fun report(n: Int) -> Int
  rarely
  print("out of range:", n)
  0

called fun scan[strict: Bool](xs: ?List[Int]) -> Int
  total = 0
  for x in xs
    if x > 99
      total += report(x) if strict else limit(x, 0, 99)
    else
      total += limit(x, 0, 99)
  total

sub main()
  xs = List[Int]()
  !xs.push(5)
  !xs.push(-3)
  !xs.push(120)
  print(scan[true](xs), scan[false](xs))
```

```output
out of range: 120
5 104
```

An `inline` function has no address, so it is only called: naming it
as a value is an error, and a closure that calls it is a value. One
that calls itself, directly or through other `inline` functions, cannot
be inlined into itself, and is an error; a cycle through a function
that is not `inline` is a call there, and so is a call in a closure,
which is a function of its own. A function's frame counts the `inline`
functions inlined in it, each at the instance its call makes, however
the call names the function (through a module, a type, or an alias of
either), and one over the limit ([§2](#arrays)) is an error. A call
whose values the check cannot count is an error too, never counted as
none. Calls of `inline` functions nest at most 256 deep, each inlined
into the one around it; a deeper chain is an error.

```rig reject
inline fun count(n: Int) -> Int
  0 if n == 0 else 1 + count(n - 1)

inline fun next(n: Int) -> Int
  n + 1

sub main()
  f = next
  print(count(3), f(1))
```

```error
`next` is `inline`, inlined at every call, so it can only be called, not used as a value
```

A function takes one marker: `inline` and `called` contradict each
other (`inline called fun`). A `called` function, and one whose body
starts with `rarely`, is a function value as any other. The
program's `main`, which the program calls once, takes none, and neither
does an `extern zig` function, whose body is Zig's.

```rig reject
inline called fun f() -> Int
  1

sub main()
  print(f())
```

```error
a function takes one marker
```

### Rarely

A block whose first line is `rarely` rarely runs: the body of a
function or `sub`, a branch of `if` or `else`, a `match` arm, a `catch`
handler, or a loop's body. The code around it is laid out for the case
that does not run it, and nothing else changes: `rarely` asks for a
speed, as a marker does, and never changes what the program means. A
function whose body starts with `rarely` is rarely called, so it stays
out of line and is cold: Zig's cold hint moves it away from its
callers' code. Any other block that starts with `rarely` is unlikely:
Zig's unlikely hint keeps the block near and lays out the code around
it for the path that skips it.
`rarely` is a word only alone on its line; anywhere else it is a name.

```rig
error Parse
  bad

fun parse(s: ?String) -> Int!
  return Parse.bad if s.len == 0
  s.len

fun warn(what: ?String) -> Int
  rarely
  print("warning:", what)
  -1

sub main()
  total = 0
  for w in ["ab", "", "cde"]
    n = parse(w) catch |_|
      rarely
      warn("empty")
    if n > 100
      rarely
      print("long")
    total += n
  print(total)
```

```output
warning: empty
4
```

`rarely` starts the block it marks, and marks only the blocks above: a
closure, a `defer`, and a `test` take none.

```rig reject
fun f(n: Int) -> Int
  m = n + 1
  rarely
  m

sub main()
  print(f(1))
```

```error
`rarely` is the first line of the block it marks
```

### Objects

**An object is a value; `^` puts it on the heap and `*` shares it.** An object lives
where it is declared and has no identity of its own
([Core §1](docs/CORE.md#1-four-kinds-of-value)).

An `obj` lists its fields, then its methods. It is constructed by
naming its fields, `Point(x: 1, y: 2)`, and an object with exactly one
field also takes it by position: `Meters(3.5)` is
`Meters(value: 3.5)`, as `^x`, `*Cell(0)`, and `*Signal(0)` are
([SYNTAX §11](docs/SYNTAX.md#constructors)). A field may have a default
value, and a constructor may omit that field. Like a parameter default,
it is a literal (a number, a string, `true` / `false`, `none`, or
`.variant`) or a module constant, of this module or an imported one
(`LIMIT`, `lib.LIMIT`, `U8.max`); a field's may also be an empty or
literal constructor: `List()`, `List[T]()`, `String()`, `String("…")`
(which a string literal where a `String` goes is, `name: String = "ada"`,
[String](#string)), `Cell(0)`, `[n of x]` with
a literal or constant `x`, or `T()` of an object whose every field has a
default (`Bag()`, `lib.Bag()`, `Stack[Int]()`). Each value the
constructor makes gets a fresh default, so no two share a `List`, and a
`String` default is made for each value that leaves it out, in each slot
of a table too. A parameter's default, and so a group's field's, is
never a `String`, which each call would make before the arguments after
it: a parameter that reads text takes a `?String`, which a literal views. An object with a `Cell` field lives
only behind a shared handle, so it is made under `*`
([§10](#cell)).

```rig
RETRIES = 3

obj Config
  retries: Int = RETRIES
  name: ?String = "anon"
  tags: List[?String] = List()
  verbose: Bool

obj Stats
  hits: Cell[Int] = Cell(0)

sub main()
  c = Config(verbose: true)
  d = Config(retries: 5, verbose: false)
  !c.tags.push("x")
  s = *Stats()
  !s.hits.set(2)
  print(c.retries, c.name, d.retries, c.tags.len, d.tags.len, s.hits.get())
```

```output
3 anon 5 1 0 2
```

**`.(fields)` builds the object its place expects.** Where an object
type `T` is expected, `.(args)` is `T(args)`: `T` is the expected type
with any `?` or `!` taken off, so a `T?` or a `T!` builds a `T`. It
takes exactly the arguments `T(...)` takes, by the same rules and with
the same messages: fields by name with defaults left out, the one field
of a one-field object by position (`.(3.5)` where a `Meters` goes),
`name:`, and `..p`. It is resolved where a variant's `.red` and
`.rect(w: 2, h: 5)` are ([Enums](#enums)): a typed binding, an argument,
a result, a field, an element of a typed array (`[_]Item` included) or
of a List made with `List([...])`, an assignment to a typed place, and
beside `==`. The type comes only from there, never from the fields
named or from a spread. A generic function's `T` gives it as it gives
`.red` one: once fixed, by an explicit `[Pos]`, by an argument before
or after it (`two(.(x: 1), Pos(x: 2))`), or by the type the call's
result goes to (`p: Pos = same(.(x: 1))`); a `T` nothing fixes gives
none. A generic instance is built as it is expected: `.(a: 1, b: 2.5)`
where a `Pair[Int, Float]` goes.

```rig
obj Item
  weight: Int
  value: Int

obj Meters
  value: Float

obj Tagged
  pos: Item
  tag: Meters

fun total(items: []Item) -> Int
  t = 0
  for i in items
    t += i.value
  t

sub main()
  items: [3]Item = [.(weight: 1, value: 1), .(weight: 3, value: 4), .(weight: 4, value: 5)]
  more = List[Item]([.(weight: 5, value: 7)])
  !more.push(.(weight: 2, value: 3))
  t: Tagged = .(pos: .(weight: 1, value: 2), tag: .(3.5))
  print(total(?items[..]), total(?more[..]), t.tag.value)
```

```output
10 10 3.5
```

With no expected type, `.(...)` is rejected as `.red` is, and where the
type expected is no object (an `Int`, an enum, a built-in such as `List`
or `Map`) it is rejected too; a box or a shared handle of an object is
made with its sigil, `^.(...)` or `*.(...)`. A `List[T]` is no array, so
`items: List[Item] = [.(weight: 1, value: 1)]` is a type mismatch, whose
message names both forms that hold the rows: `items: [_]Item = [...]` on
the stack, and `List[Item]([...])` on the heap (see [List](#list)).

```rig reject
obj Item
  weight: Int
  value: Int

sub main()
  x = .(weight: 1, value: 1)
  print(x.weight)
```

```error
`.(...)` needs a known object type; write `Type(...)` or annotate the binding
```

**Object update** copies a stored value with the fields named set:
`Point(x: 3, ..p)` ([docs/design/options.md](docs/design/options.md),
"Object update"). The spread is a name, self, or a field path of exactly the type
made, read where it is written; a field named beside it, before or after,
wins; one spread updates a value; and every argument beside it is given
by name. It gives each field as a spread in a call does: `..<p` moves
the fields that move and copies the rest, `..+p` clones them, and a bare
`..p` gives only fields that copy. A type with a `drop` body is not
updated, since an update would take its fields apart or duplicate a value
that has no clone ([CORE](docs/CORE.md) sentence 2), and neither is a
`unique` type. It is allowed only where the type could be constructed. `name:` alone, before `,` or
`)` on its line, is `name: name`, for a local or a parameter.

```rig
obj Point
  x: Int
  y: Int
  z: Int = 0

sub main()
  p = Point(x: 1, y: 2, z: 3)
  q = Point(x: 9, ..p)
  y = 8
  r = Point(..p, y:)
  print(q.x, q.y, q.z, r.x, r.y, r.z)
```

```output
9 2 3 1 8 3
```

```rig
obj Doc
  name: String
  pages: Int

sub main()
  d = Doc(name: String("a"), pages: 1)
  e = Doc(pages: d.name.len + 1, ..<d)
  f = Doc(pages: 9, ..+e)
  print(e.name, e.pages, f.name, d.pages)
```

```output
a 2 a 1
```

```rig reject
obj Doc
  name: String
  pages: Int

sub main()
  d = Doc(name: String("a"), pages: 1)
  e = Doc(pages: 2, ..d)
  print(e.pages)
```

```error
`..d` gives `name`, a `String`, which owns: write `..<d` to move it, or `..+d` to clone it
```

**An `exact` object is held as declared.** `obj Name exact` holds its
fields in declaration order, each at a multiple of its alignment with
nothing between them, so its bytes are its fields' bytes one after
another, as a file of records lays them out; any other object's fields
go where Zig places them. Each field is an integer, a float, a `Bool`,
a plain enum, an `exact` object, or a fixed array of them, and padding
is written as a field (`_pad: [3]U8`): a declaration that needs hidden
padding is rejected, naming the field and the bytes. A `Bool` is one
byte, a plain enum whose variants declare values four, and any other
plain enum the fewest of 1, 2, or 4 bytes that number its variants. In
everything else an `exact` object is an ordinary object.
`extend_from_bytes` makes only `exact` objects from bytes
([List](#list)). `exact` is a word only after an `obj` header's name;
anywhere else it is a name.

```rig
obj Header exact
  magic: U32
  version: U16
  flags: U8
  _pad: U8 = 0

sub main()
  h = Header(magic: 0x52494721, version: 1, flags: 3)
  print($size(Header), h.version)
```

```output
8 1
```

```rig reject
obj Header exact
  magic: U32
  flags: U8
  version: U16
```

```error
`exact` object `Header` has 1 byte of padding before field `version`: it starts at byte 5, and a `U16` starts at a multiple of 2; write the padding as a field before it, `_pad: [1]U8`, or order the fields so that none needs it
```

A method whose first parameter is `@` is an instance method;
without one it is an associated function, called through the type
(`Point.origin()`). `Self` names the enclosing type. How a method takes
self says how it uses the value, and the call site says the same thing:

| Takes self as | Meaning | Call |
|---|---|---|
| `?@` | reads the value | `p.m()`, or `?p.m()`: the read view may be left implicit |
| `!@` | modifies the value | `!p.m()` |
| `<@` | consumes the value | `<p.m()`, or on a temporary; `p.m()` takes a copy of a value that copies |

Self is written with its sigil and no type; `@: Self` is rejected. In
a method's body `@` is self, the value the method was called on, and `@name` is self's member `name`, the name
touching the `@` (`@n`, `@bump()`); `@.n` is rejected. A method that
takes no self, or a function, has no `@`, and nothing else is named
`@`.

A member `pub name = value` declares a **constant of the type**, read
through the type with no call, as `Int.max` is: `Point.origin`, or
`time.Duration.max` in std. Its value is always of the object's own
type, and may name the type's other constants and the module's. A read
is exactly a call with no arguments of a function that makes the value:
each read makes a new value (a new `String` in a field each time),
which is a temporary, dropped where a call's result is, and not a
place, so `Point.origin.x = 5` is rejected as a write to a call's
result is. Bind it first: `p = Point.origin`. A constant whose value
reads itself, directly or through other constants, is an error.
Called (`Point.origin()`), it is rejected with the exact fix that
deletes the parentheses; read through a value (`p.origin`), it is
rejected. Only `pub` declares one: without it, `count = 0` is a field
missing its type, `count: Int = 0`. A generic object declares none.

```rig
obj Point
  x: Int
  y: Int
  pub origin = Point(x: 0, y: 0)

sub main()
  print(Point.origin.x, Point.origin.y)
```

```output
0 0
```

A write view and a move are always written ([§7](#views)), so
calling a `!@` method as `p.m()` is an error, also on a binding that
already holds a write view (a `!T` parameter, `@` in a `!@`
method, a local `w = !p`), which passes it on visibly: `!w.m()`,
`!@m()`. A held read view is passed on bare.

```rig reject
obj Counter
  n: Int

  sub bump(!@)
    @n += 1

  sub twice(!@)
    !@bump()
    @bump()

sub main()
  c = Counter(n: 0)
  !c.twice()
```

```error
write `!@bump()`: the call writes `@`
```

A `?`, `!`, or `<` before a place and a method call marks self:
`!v.push(x)` is `(!v).push(x)` ([SYNTAX §5](docs/SYNTAX.md#self-sigils)).
Writing `?` is optional, since a read self is viewed without it. The
short form is checked against the method: `!` before a method that
does not take `!@` is rejected, `<` before one that does not take
`<@`, `?` before one that takes `!@` or `<@`, and any of them before a
function with no self (`Point.origin()`).

`!` never negates, and one principle says where it cannot stand: **a
`!` is rejected wherever reading it as `not` would also type-check.**
That is `!done` where a `Bool` is read ([Operators](#operators)), `!`
before a method that only reads and returns a `Bool` (`if
!q.is_empty()`), and a write call whose value is used and is a `Bool`
(or a `Bool` that may fail, `Bool!`), wherever the value goes (a
condition, an `as` header, an operand, a binding, an argument, a
return value, a function's or a closure's last line, a `match`
subject, `??`): `if !seen.insert(k)` would read as "if not inserted".
Such a call is written in the long form, `(!set).insert(k)` for what
it returns, or `not (!set).insert(k)` for its opposite. Its result is
judged with self's type arguments applied where the call knows them:
`!flags.remove_at(0)` on a `List[Bool]` returns a `Bool`, and is written
`(!flags).remove_at(0)`, while inside a generic body, where a `List[T]`'s
`T` is a parameter, `!xs.remove_at(0)` returns a `T`, and is short. Any
other write call is written short wherever its value goes, `x =
!v.pop()`, `while !it.next() as x`, `t = !@new_node(k)`. A `for`
source is no exception: `for x in !b.drain()` is `for x in
(!b).drain()` ([for](#for)). A `Bool` call whose value is discarded is
short too, since a discarded `not` means nothing: a statement
`!set.insert(k)`, alone or under `!`, `?`, or `catch`, and `_ =
!set.insert(k)`, since `_ =` discards. The long form `(!v).pop()` is
valid everywhere.

```rig
obj Tally
  seen: List[Int]

  fun insert(!@, k: Int) -> Bool
    for x in ?@seen
      return false if x == k
    !@seen.push(k)
    true

  fun total(<@) -> Int
    sum = 0
    for x in ?@seen
      sum += x
    sum

sub main()
  t = Tally(seen: List())
  !t.seen.push(1)
  added = (!t).insert(2)
  print(added, (!t).insert(2))
  !t.insert(3)
  print(<t.total())
```

```output
true false
6
```

```rig reject
obj Queue
  items: List[Int]

  fun is_empty(?@) -> Bool
    @items.len == 0

sub main()
  q = Queue(items: List())
  if !q.is_empty()
    print("items")
```

```error
`is_empty` does not write `self`; for negation use `not`
```

```rig reject
obj Stack
  items: List[Int]

  fun top(?@) -> Int?
    @items.get(0)

sub main()
  s = Stack(items: List())
  print(<s.top() ?? 0)
```

```error
`top` does not consume `self`; remove the `<`
```

```rig reject
obj Tally
  seen: List[Int]

  fun insert(!@, k: Int) -> Bool
    !@seen.push(k)
    true

sub main()
  t = Tally(seen: List())
  if !t.insert(1)
    print("added")
```

```error
`!` makes a write view of `t` and never negates: write `(!t).insert(1)` for what `insert` returns, or `not (!t).insert(1)` for its opposite
```

```rig
sub main()
  v: List[Int] = List()
  !v.push(1)
  x = !v.pop() ?? 0
  y = !v.pop() ?? 0
  print(x, y)
```

```output
1 0
```

```rig
obj Set
  items: List[Int]

  fun insert(!@, k: Int) -> Bool
    for x in ?@items
      return false if x == k
    !@items.push(k)
    true

sub main()
  set = Set(items: List())
  if (!set).insert(1)
    print("new")
  if not (!set).insert(1)
    print("seen")
  print((!set).insert(2))
```

```output
new
seen
true
```

```rig
obj Counter
  n: Int

  sub bump(!@)
    @n += 1

  sub bump_twice(!@)
    !@bump()
    !@bump()

sub add_three(c: !Counter)
  !c.bump()
  !c.bump_twice()

sub main()
  c = Counter(n: 0)
  add_three(!c)
  !c.bump()
  print(c.n)
```

```output
4
```

Inside a `!@` method, `@field = v` and
`@ = v` write through to the caller's value. The sigil shorthand
`?@` / `!@` is only for `@`; other parameters put the sigil on
the type (`other: ?Point`).

A method named through its type, `Type.method`, is a function value
whose first parameter is what the method takes as self:
`Counter.bump` has type `sub(!Counter)`. Named through a value, `c.bump`
must be called, since a value would have to capture its self
unseen; write a closure instead. Methods of generic types cannot be
named as values.

```rig
obj Counter
  n: Int

  sub bump(!@)
    @n += 1

  fun get(?@) -> Int
    @n

sub twice(f: sub(!Counter), c: !Counter)
  f(!c)
  f(!c)

sub main()
  c = Counter(n: 0)
  twice(Counter.bump, !c)
  get = Counter.get
  print(get(?c))
```

```output
2
```

### Methods outside the body

A method may also be declared outside its type's body, in any file of
the type's module ([§14](#directory-modules)): `fun T.m(...)` or `sub
T.m(...)`, written as it is called. It is the member it names, the same
declaration written as `T`'s last member: `pub` exports it, `Self` is
`T`, and `?@`, `!@`, and `<@` mean what they mean in the body. A generic
type's method names the type's parameters exactly as its declaration
does (`Wrap[T]` for `obj Wrap[T]`, `Ring[T, n]` for `obj Ring[T, n:
Int]`), and any of its own follow its name. It may bound them by any
API, `fun Wrap[T: Copy].out(?@) -> T`, for a method that exists only
where they provide what it needs ([APIs](#apis)). A `drop` body stays in
the body, since it decides the type's kind.

```rig
obj Point
  x: Int
  y: Int

obj Wrap[T: Copy]
  v: T

fun Point.origin() -> Self
  Point(x: 0, y: 0)

sub Point.shift(!@, dx: Int)
  @x += dx

fun Wrap[T].map[U](?@, f: fun(T) -> U) -> Wrap[U]
  Wrap(v: f(@v))

fun double(n: Int) -> Int
  2 * n

sub main()
  p = Point.origin()
  !p.shift(3)
  print(p.x, Wrap(v: 4).map(double).v)
```

```output
3 8
```

A method is declared in the module that declares its type: an `obj`
or `enum` of this module, named as declared, not through an alias, a
built-in type, or another module's type. A built-in type or another
module's gains methods through an API, which `add` gives it
([APIs](#apis)).

```rig reject
obj Point
  x: Int

type P = Point

fun P.norm(?@) -> Int
  @x

fun List.first2(?@) -> Int
  0

sub main()
  print(Point(x: 1).x)
```

```error
`P` is an alias of `Point`; declare the method as `fun Point.norm`
`List` is a built-in type; a method is declared on a type of this module
```

### Enums

An `enum` lists variants, which may carry an explicit integer value or
payload fields, and may have methods ([SYNTAX §8](docs/SYNTAX.md#enums)). A
variant is named `.name` where the enum type is known, or `Type.name`.
A payload variant is constructed with its fields named, like an object,
and a variant with exactly one field also takes it by position:
`.circle(2)` is `.circle(radius: 2)`. A pattern binds the fields in
order (`.circle(r) =>`). Enums have no constructor call (`Shape(...)`
is an error), and compare with `==` ([§5](#operators)). Where an object
is expected, `.(fields)` builds it the same way ([Objects](#objects)). A plain enum's variants may take
explicit values (`ok = 200`): constant integers from 0 to 4294967295,
no two the same, where a variant without one takes the value after the
previous variant's (the first, 0). Payload and generic enums take no
values.

No variant is named `none`, in any enum: `.none` would read as `none`,
the absent value of an optional ([§12](#12-optionals)), and in a `K?`
could be taken for it. `some` is an ordinary name, since an optional
has no `.some`, and so is a name Zig reserves (`.fn`, `.null`).

```rig reject
enum Reply
  yes
  none
```

```error
a variant cannot be named `none`: `none` is the absent value of an optional, and `.none` would read as it; choose another name
```

An integer type's name converts a plain enum value to its value, as it
converts a number ([§2](#numeric-conversions)): `Int(st)`, `U16(d)`.
The conversion is checked: a variant named through its type
(`Status.missing`) must fit the target at compile time, and any other
value that does not fit panics when the program runs. A payload enum
has no integer values, nor does a built-in enum (`Endian`, and
std.target's `Arch`, `Os`, and `Feature`, whose variants are Zig's), and
no enum converts to a float directly.

```rig
enum Status
  ok = 200
  missing = 404

enum Dir
  north
  east

sub main()
  st: Status = .missing
  print(Int(st), U16(Status.ok), U8(Dir.east))
```

```output
404 200 1
```

```rig reject
enum Shape
  dot
  circle(r: Int)

sub main()
  s: Shape = .dot
  print(Int(s))
```

```error
`Int(x)` takes a plain enum's value; `Shape` has variants with payloads, which have no integer value
```

`<`, `<=`, `>`, and `>=` order two values of one plain enum by those
values: `a < b` is `Int(a) < Int(b)`, so explicit values order the
variants whatever order they are declared in, and without them the
order is the declaration's. A `.variant` on either side takes its type
from the other, as beside `==`. A plain enum meets a generic body's
ordering, so `max` and `!xs.sort()` take one
([Generic bodies](#generic-bodies)). Two different enums, an enum and a
number, an enum with a payload variant, a built-in enum (`Endian`, and
std.target's `Arch`, `Os`, and `Feature`), and an error set have no
order.

```rig
enum Target
  es2015 = 2015
  es5 = 5
  es2020 = 2020

sub main()
  t: Target = .es2015
  print(t >= .es2015, .es2020 < t, Target.es5 < t)
  print(max(Target.es2020, Target.es5))
```

```output
true false true
.es2020
```

```rig reject
enum Shape
  dot
  circle(r: Int)

sub main()
  s: Shape = .dot
  print(s < .dot)
```

```error
operator `<` orders a plain enum's values; `Shape` has variants with payloads, which have no integer value
```

```rig reject
enum Color
  red

enum Size
  small

sub main()
  print(Color.red < Size.small)
```

```error
operator `<` operands have different types `Color` and `Size`
```

`Status.from_int(n)` is the other way: the variant of a plain enum
whose value is the integer `n`, of any integer type, or `none` when no
variant has it. `from_int` is built into every plain enum, so an enum
cannot declare a variant or method of that name. `$variants(T)` is every
variant of a plain enum, in declaration order, as a constant `[N]T`; it
can be a module constant, and it asks about a type as `$size(T)` does.
A payload enum has neither, and nor does a built-in enum.

```rig
enum Status
  ok = 200
  missing = 404

all = $variants(Status)

sub main()
  print(Status.from_int(404), Status.from_int(500), Status.from_int(U16(200)))
  for s in all
    print(s, Int(s))
  print($variants(Status).len)
```

```output
.missing none .ok
.ok 200
.missing 404
2
```

```rig reject
enum Status
  ok = 200

  fun from_int(n: Int) -> Int
    n
```

```error
`from_int` is built into every plain enum
```

```rig reject
enum Shape
  dot
  circle(r: Int)

sub main()
  print($variants(Shape))
```

```error
`$variants(T)` takes a plain enum; `Shape` has variants with payloads
```

A plain enum's values have names. `e.text` is the name of `e`'s
variant, a `Static` (`dark_red`), and `Color.from_text(word)` is the
variant named `word`, or `none`. `word` is any text a parameter
`?String` takes: a `Static`, a String, or a view or slice of one. The
name must match whole and byte for byte, so a prefix, another case, or
an integer value's digits find nothing. Neither allocates:
`from_text` hashes `word` once and looks it up in a table of the
enum's names, which the compiler builds for each enum the program
calls it on. The built-in enums, `Endian` and std.target's `Arch`, `Os`,
and `Feature`, have both too.

`.text` is a member, not a method: `e.text`, not `e.text()`. It is
read as it is, never written or viewed: the name belongs to the enum's
type, not to `e`, so `?e.text` is rejected, and `e.text` is passed
where a `?String` is expected. A plain enum cannot declare a variant or method named
`from_text`, nor a method named `text`; a variant named `text` is
`Kind.text`, which clashes with neither. A payload enum has neither:
`from_text` could not build a payload. (A name for a payload variant,
`s.text`, may be added later.)

```rig
enum Color
  red
  dark_red

enum Status
  ok = 200
  missing = 404

fun code(word: ?String) -> Int
  s = Status.from_text(word) ?? return 0
  match s
    .ok => 1
    .missing => 2

sub main()
  c: Color = .dark_red
  print(c.text, Color.red.text.len)
  print(Color.from_text("red"), Color.from_text("Red"), Color.from_text("dark"))
  print(code("missing"), code("404"))
  for v in $variants(Color)
    print(Color.from_text(v.text) == v)
```

```output
dark_red 3
.red none none
2 0
true
true
```

```rig reject
enum Shape
  dot
  circle(r: Int)

enum Color
  red

  fun text(?@) -> Static
    "red"

sub main()
  s: Shape = .dot
  print(s.text, Shape.from_text("dot"))
```

```error
`text` is built into every plain enum: `e.text` is the name of `e`'s variant; give the method another name
`.text` is the name of a plain enum's variant; `Shape` has variants with payloads
`from_text` gives a plain enum's variant by its name; `Shape` has variants with payloads, which a name cannot build
```

### Symbols

A symbol is `:` and a name, written where an operand starts: `:width`,
`:if`, `:content-type` ([SYNTAX, Symbols](docs/SYNTAX.md#symbols)). Its
type is the builtin `Symbol` wherever it stands but one: unlike
`.width`, it is not inferred from context, and `.width` where a `Symbol`
is expected is rejected. Inside a variant pattern's parentheses, `:w`
names the field `w` it binds ([match](#match)), never a symbol. The values of `Symbol` are exactly the symbol literals the
whole program writes, in every module, std included, so every symbol
has a name that lives for the whole program.

A symbol is plain data, one value like a plain enum's: a bare use
copies it, it limits no place, and it goes in a List, an optional, a
box, or a shared handle as any plain value does. Its operations are
these, and no others:

- `a == b` and `a != b`: the same name. A symbol has no order, so `<`
  and its kin are rejected.
- `s.text`: its name, a `Static` (`width`), read-only, as a plain
  enum's `.text` is.
- `Symbol.from_text(word)`: the program's symbol spelled `word`, or
  `none`, where `word` is any text a `?String` parameter takes. It
  allocates nothing: it hashes `word` once and looks it up in a table
  of every literal, which the compiler builds.
- `print(:width)` prints `:width`, as an enum prints `.dot`.
- `s.hash()`, and a symbol as a key of a `Map` or `Set`
  ([Map and Set](docs/STD.md#map-and-set)).
- `match s`, with arms such as `:a =>` and `:a, :b =>`, guards, and a
  required `_ =>`. The values belong to the whole program, so no set of
  arms covers them; two arms for one symbol are rejected.

No number becomes a symbol and no symbol becomes a number: `U32(s)` is
rejected, and `Symbol` has no function but `from_text`. The compiler
numbers the symbols when it builds the program, and the numbers differ
between programs; a symbol is stored or sent as its `.text`.

`from_text` answers "is this name written somewhere in the program?",
never "is this name allowed?". Its answer changes when another module,
or std, writes a new literal, so a word read from input is checked by a
`match` whose `_ =>` arm rejects it. When the set of names is closed
and a missing case should be an error, use a plain enum: `.widht` is
an error where a `Dim` is expected, but `:widht` is just another symbol.

```rig
fun area(shape: Symbol, w: Int, h: Int) -> Int
  match shape
    :rect => w * h
    :triangle => w * h / 2
    _ => 0

sub main()
  print(area(:rect, 3, 4), area(:triangle, 3, 4), :rect)
  print(Symbol.from_text("rect") == :rect, Symbol.from_text("hexagon"))
  s = :content-type
  print(s.text, s.text.len, [:if, :utf-8, :a.b])
```

```output
12 6 :rect
true none
content-type 12 [:if, :utf-8, :a.b]
```

```rig

fun command(word: ?String) -> Symbol
  s = Symbol.from_text(word) ?? :unknown
  match s
    :add, :remove => s
    _ => :unknown

sub main()
  shape = :rect
  print(command("add"), command("rect"), command("drop"), shape)
  seen = Map[Symbol, Int]()
  for w in ["add", "remove", "add"]
    c = command(w)
    !seen.put(c, (seen.get(c) ?? 0) + 1)
  print(seen.get(:add) ?? 0, seen.get(:remove) ?? 0, seen.len)
```

```output
:add :unknown :unknown :rect
2 1 2
```

```rig reject
sub main()
  s: Symbol = .width
  t = :a
  print(s, t < :b, U32(t))
  match t
    :a => print(1)
```

```error
`.width` is an enum variant, and a `Symbol` is expected; a symbol is written `:width`
operator `<` is not defined for `Symbol`: a symbol has no order
`U32(x)` converts a number; `x` has type `Symbol`
`match` on a `Symbol` is not exhaustive without `_ =>`
```

### Error sets

`error Name` declares a set of error values, which are used like the
variants of a plain enum ([§13](#13-errors)). Each error belongs to its
set: `A.timeout` and `B.timeout` of two sets, or of two modules, are
different errors. The type `error` holds an error of any set
([Any error](#any-error)). `error L = A | B` names a union of sets,
which lists no members of its own, and a function may declare the set
or union it fails with, `-> T!E` ([Declared sets and fields](#declared-sets-and-fields)),
or take it as a type parameter, `-> T!E` with `E` its own ([Generic sets](#generic-sets)).
As with a variant, no error is named `none`.

```rig
error NetworkError
  timeout
  refused

sub main()
  e: NetworkError = .timeout
  match e
    .timeout => print("timed out")
    .refused => print("refused")
```

```output
timed out
```

### Generic types

`obj Name[T, ...]` declares a generic object and `enum Name[T, ...]`
a generic enum; `error Name[T]` is rejected, and so is an object declared
with `type`, which only names an [alias](#type-aliases). Their
parameters are type parameters and compile-time integers
([§16](#16-compile-time-parameters)): `obj Ring[T, n: Int]`. A value
parameter is named in the type's fields and methods, as an array length
(`items: [n]T`) or as a value in a method's body.
An instance names its compile-time arguments in brackets, in a type
(`Pair[Int, ?String]`, `Ring[Int, LIMIT * 2]`) or in an expression:
`Wrap[Int](value: 3)`, `List[Int]()`, `Option[Int].some(7)`,
`Pair[Int, ?String].make(1, "x")`, `Ring[Int, 4].new(0)`. A value
argument is a compile-time integer, as an array length is, that the
parameter's type holds; the same value names the same type, so
`Ring[Int, 2 + 2]` is `Ring[Int, 4]`. Without them, a constructor takes them
from the expected type when there is one, and otherwise infers them
from the values that fill it: a constructor's fields
(`Pair(first: 1, second: "x")` is a `Pair[Int, ?String]`, and
`Ring(items: [1, 2, 3])` a `Ring[Int, 3]`), a payload
variant's fields (`Option.some(7)`), or an associated function's
arguments (`Pair.make(1, 2)`), as a generic function's call infers its
own ([generic functions](#generic-functions)). A parameter nothing
fills, as in `List()`, needs its type named (`List[Int]()`) or given
where the value goes (`v: List[Int] = List()`). A generic type may hold
`List[T]`, `Cell[T]`, `Signal[T]`, or `[N]T`; their element rules apply
to each instance, and so does the range of an array length a value
parameter gives. Its body follows the rules of
[generic bodies](#generic-bodies).

```rig
obj Pair[T: Copy, U: Copy]
  first: T
  second: U

  fun make(a: T, b: U) -> Pair[T, U]
    Pair(first: a, second: b)

  fun left(?@) -> T
    @first

enum Option[T]
  some(value: T)
  nothing

sub main()
  p = Pair(first: 42, second: "answer")
  o: Option[Int] = .some(p.left())
  match o
    .some(v) => print(v, p.second)
    .nothing => print("none")
  q = Option.some(2.5)
  v = List[Int]()
  !v.push(3)
  r = Pair[Int, ?String].make(1, "x")
  n = Option[Int].nothing
  log = *Cell[List[*Pair[Int, ?String]]](value: List())
  print(q, v[0], r.second, n, log.len)
```

```output
42 answer
.some(value: 2.5) 3 x .nothing 0
```

A value parameter sizes a field's array and reads as a value in a
method; an instance's value argument may be arithmetic on constants,
and a constructor infers it from an array field:

```rig
LIMIT = 2

obj Ring[T: Copy, n: Int]
  items: [n]T
  head: Int = 0

  sub put(!@, x: T)
    @items[@head % n] = x
    @head += 1

  fun cap(?@) -> Int
    n

sub main()
  r = Ring(items: [3 of 0])
  !r.put(7)
  s: Ring[Int, LIMIT * 2] = Ring[Int, 2 + 2](items: [1, 2, 3, 4])
  print(r.items, r.cap(), s.cap())
```

```output
[7, 0, 0] 3 4
```

```rig reject
obj Flag[on: Bool]
  first: Int

sub main()
  v = List[Int, Int]()
```

```error
a compile-time value parameter of a type is an integer; `on` has the type `Bool`
generic type `List` expects 1 type argument, got 2
```

### Generic functions

A type parameter among a function's compile-time parameters
([§16](#16-compile-time-parameters)) makes it generic:
`fun larger[T: Ord](a: T, b: T) -> T`. A `sub`, a method, and an associated
function take them too, and a method's own sit after its type's: a
method `fun map[U](?@, u: U)` of `Wrap[T]` has both.

A call gives every compile-time argument in brackets
(`larger[Float](1, 2)`), or none. With none, they are inferred in this
order:

1. **From the arguments.** Each parameter's type is matched against
   its argument's type (`T`, `?T`, `!T`, `*T`, `~T`, `T?`, `[]T`,
   `[N]T`, `Wrap[T]`, `fun(T) -> U`, `?fun(T) -> U`), and a method's
   self gives its type's parameters. A box or a handle given where a
   view goes is matched by the value its view sees: `first(?b)` of a
   `^List[P]` for `first[T](xs: ?List[T])` is `first[P]`, and `f(?h)`
   of a `*Frozen[Square]` for `f[T: Shape](s: ?T)` is `f[Square]`, since
   no handle provides an API of the program's own (a `?T` of any other
   `T` binds the box or handle itself). Every argument must agree, and
   an argument whose type does not have its parameter's shape is a type
   mismatch. An argument that is not a literal keeps the type it gives,
   even where the result is expected to have another.
2. **From closure literals**, matched after the other arguments: a
   closure's parameters take the types the other arguments give its
   parameter's function type, and the type its body returns binds what
   only the result mentions, so `map(?names[..], |s| s.len)` of
   `fun map[T, U](xs: []T, f: ?fun(?T) -> U) -> List[U]` is
   `map[?String, Int]`.
3. **From the expected result.** A parameter that only literals give a
   type takes one from the type expected of the call's result, where
   there is one (a typed binding, parameter, field, or assigned place,
   a `return` from a function or from a closure whose result type is
   given, and the last expression of either), by matching the declared
   result against it the same way. A result lifted into an expected
   `T?` or `T!` is matched against the `T`, a propagated or caught `T!`
   against its value, and the left of `??` against an optional of the
   expected type. So `z: U8 = max(1, 2)` is `max[U8]`.
4. **Through nested calls.** A generic call that is an argument of
   another, and whose result is a type parameter only literals gave a
   type (directly, or propagated with `!` or `?`), takes the type that
   call gives it: `max(max(1, 2), small)` with `small: U8` is
   `max[U8]` twice. One whose result is an optional that nothing but
   `none` gave a type (`nothing()`, `id(none)`) binds like `none`, so
   `z: Int? = id(nothing())` is `id[Int?]`. A nested call with a result
   of another shape (`Wrap.make(1)`, `Opt.some(1)`) keeps the type its
   own arguments give it; naming the outer call's type arguments
   (`Wrap[Wrap[U8]].make(...)`, `id[Opt[U8]](...)`) passes the expected
   type on.
5. **From literals.** Only then does a literal take its default type,
   and among literals alone a float literal gives `Float`:
   `max(3, 2.5)` is `max[Float]`.

An integer compile-time value that a parameter's or the result's type
holds, as an array length (`[n]T`) or a generic type's value argument
(`Ring[T, n]`), is inferred the same way: `sum([1, 2, 3])` of
`fun sum[n: Int](xs: [n]Int)` is `sum[3]`, and `a: [3]Int = zeros()`
of `fun zeros[n: Int]() -> [n]Int` is `zeros[3]`. It takes exactly the
length the argument's type has; arguments that give it different ones
conflict, and the value must fit the parameter's type. Any other
compile-time value is never inferred, so a function that takes one is
always called with brackets, and so is one with a type parameter that
none of these determine (one used only in the result where no type is
expected, or given only `none` or a `.variant`).

A generic function can only be called: it is not a value, and a closure
is never generic. Another module's generic function is called as a
local one is ([§14](#14-modules)).

```rig
obj Res
  n: Int

  drop(!@)
    print("drop", @n)

obj Wrap[T]
  v: T

  fun with[U](?@, u: U) -> U
    u

fun larger[T: Num](a: T, b: T) -> T
  a if a > b else b

fun sum[n: Int](xs: [n]Int) -> Int
  total = 0
  for x in xs
    total += x
  total

fun zeros[n: Int]() -> [n]Int
  [n of 0]

fun pick[T](a: T, b: T, first: Bool) -> T
  if first
    return <a
  <b

sub main()
  small: U8 = 200
  z: U8 = larger(1, 2)
  print(larger(3, 7), larger(small, 9), larger(3, 2.5), larger[Float](1, 2), z)
  print(Wrap(v: 1).with("s"), Wrap(v: 1).with[Bool](true))
  r = pick(Res(n: 1), Res(n: 2), true)
  print("kept", r.n)
  a: [3]Int = zeros()
  print(sum([1, 2, 3]), sum(a), a)
```

```output
7 200 3.0 2.0 2
s true
drop 2
kept 1
6 0 [0, 0, 0]
drop 1
```

```rig
fun larger[T: Num](a: T, b: T) -> T
  a if a > b else b

fun empty[T]() -> List[T]
  List()

fun id[T](a: T) -> T
  a

fun nothing[T]() -> T?
  none

fun half[T: Num](x: T) -> T
  x / 2

sub main()
  small: U8 = 200
  v: List[Int] = empty()
  !v.push(3)
  o: Int? = id(nothing())
  print(v.len, larger(larger(1, 2), small), o)
  f: Float = half(7)
  print(half(7), f, larger(half(7), 2.5))
```

```output
1 200 none
3 3.5 3.5
```

```rig reject
fun larger[T](a: T, b: T) -> T
  a if a > b else b

fun make[T](n: Int) -> Int
  n

fun both[n: Int](a: [n]Int, b: [n]Int) -> Int
  n

sub main()
  n: I32 = 1
  print(larger(n, 2.5), make(3))
  z: U8 = larger(n, 2)
  f = larger
  print(both([1, 2], [1, 2, 3]))
```

```error
conflicting types for `T` in the call to `larger`: `I32` (argument 1) and `Float` (argument 2)
cannot infer `T` for `make` from its arguments or the type expected of its result
type mismatch: expected `U8`, got `I32`; `larger` takes `T = I32` from argument 1
`larger` takes compile-time parameters, so it can only be called, not used as a value
conflicting values for `n` in the call to `both`: `2` (argument 1) and `3` (argument 2)
```

### Generic bodies

A generic type's methods and a generic function's body are checked
once, with each type parameter standing for any type, against its
bounds alone ([Bounds](#bounds)): what the body does with a `T` that
only some types support (arithmetic, ordering, `==`, hashing, printing,
a copy of a `T`, a method call) its bounds must name, and the error that
they do not is at the parameter, with the bounds to write. What no API
names (a literal beside a `T`, a whole-number division beside one, a
shift's width, an array length) is recorded, a viewed operand (`?T`,
`!T`) as the `T` it reaches, and every instance the program makes,
spelled or inferred, directly or through other generic bodies, in any
module, is checked against it. A method makes the instances its
signature and body name where the program reaches the method, by a
call, an API's table, or `drop`: `Wrap[T?]` named in a method of
`Wrap[T]` is made for `Wrap[Int]` only where that method is reached on
one. On a `T`, `==` compares whatever `==` compares outside a generic
body, and ordering compares what `<` compares outside one. A failure is
reported at the call or type that makes the instance, with a note at
the body line that needs the operation, in the module that declares the
body. A body cannot read a field of a `T` or call `T` itself.

A generic body keeps every ownership rule at every instance. Some rules
depend on the type argument: whether it can hold a view, whether its
`drop` body reads one, and whether it owns memory that a view reaches.
An instance that breaks such a rule is refused at the call or type that
makes it, with a note at the body line. `T: Owned` rules out every type
argument that can hold a view.

A body calls a method on a `T`, or on a view of one (`?T`, `!T`), only
through an API its bounds name ([APIs](#apis)): `x.m(args)` reads self,
`!x.m(args)` writes it, and `<x.m(args)` consumes it, as the sigil says
at any call, and the API's declaration gives the method's arguments and
result. A method no bound names is rejected at the type parameter, with
the API that declares it, or the advice to declare one; which API a `T`
is bound by, every instance's type then provides, so that fix is the
writer's. For a few calls, the body does not track the views they give
a `T` it holds by value (in a local, a parameter it owns, or self's
storage), so these are refused more strictly than the same code with
its types written out:

- a function value, or a function that `keeps` a view, given a write
  view of such a `T` beside a view of memory the body owns or may
  write;
- a function value's or an API method's result, held as a `T` or an
  associated type (`M.Item`), from a call given such a view.

An instance where the type argument, or that result, can hold the view
is refused at the call or type that makes it, with a note at the body
line. A bound API's method that `keeps` a view is refused in the body
itself, unless `T: Owned`. The function value's type at the instance
decides, so a `Map[?String, Int]`'s `update` passes, since an `Int`
holds no view. A view passed to the body stays tracked as any view
parameter is: through a write view, `!T`, the function's own `keeps`
says what may be stored.

```rig reject
sub main()
  m = Map[String, (?String)?]()
  !m.put(String("a"), none)
  !m.update(|k, v| v = k)
```

```error
`Map[String, (?String)?]` cannot use `V = (?String)?`: the generic body passes a `?sub(?String, !(?String)?)` a view beside a write view of a `V` it holds, whose views it does not track, and a `(?String)?` can hold the view; use a `V` that owns what it holds
```

```rig
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

obj Circle: Shape
  r: Float

  fun area(?@) -> Float
    3.0 * @r * @r

fun total[T: Shape](xs: []T) -> Float
  t = 0.0
  for x in xs
    t += x.area()
  t

sub main()
  print(total([Square(side: 2.0), Square(side: 3.0)]), total([Circle(r: 1.0)]))
```

```output
13.0 3.0
```

```rig reject
obj Counter
  n: Int

  sub bump(!@)
    @n += 1

fun touch[T](x: !T)
  !x.bump()

sub main()
  c = Counter(n: 0)
  touch(!c)
```

```error
`fun touch[T]` calls `bump` on a `T`, which a generic does through a bound: declare an API with `bump`, and bound `T` by it
```

A literal becomes a `T` only as an operand beside one (`x * 3`), and
must fit every instance's `T`; a binding annotated `T` takes a `T`,
not a literal (`y: T = 7` is a mismatch). Beside a `T`, a division of
whole-number literals divides integers, so `x * (3 / 2)` is `x * 1`, the
body needs `T: Integer`, and an instance whose `T` is a float is
rejected rather than given `1.5`.

```rig reject
fun scale[T: Num](x: T) -> T
  x * (3 / 2)

sub main()
  print(scale(2), scale(2.0))
```

```error
`fun scale[T: Num]` does arithmetic on `T`s: write `[T: Integer]`
```

The body is ownership-checked for a `T` that may own a resource, and
again for each instance that might break a rule in it.
A `T` that owns a resource moves where the body
moves it, and is dropped where the body lets it go. Where the body
copies a `T`, every instance must be plain data or a read view; the same holds where it
takes (moves, drops, or returns) an element of a loop that does not
consume its collection (`for x in ?v`), or unwraps a `T` out of a
viewed optional with `as`, since the collection or the owner still
holds the value. A type argument may be a read view, of an owner too
(`same(?v)` is `same[?List[Int]]`): the result holds the view `?v`
made, so `v` stays read-only while the result is used. It cannot be a write view,
which is never stored in a value ([Write views](#write-views)), and a
body that stores its `T` in a Cell, a Signal, an owned closure, or a
channel, or that makes a channel of `T` or an actor whose value holds
a `T` (even one it puts nothing in), cannot be instantiated with a
view, since those hold no view; a body checked by its bounds needs
`T: Owned` for each ([Bounds](#bounds)); write `?T`
in the signature to take a view that is only read. In an instance a `T`
may hold a view, unless its bounds give `Owned`, so the check of a body
against its signature counts a parameter whose views reach a value of a
type that holds such a type parameter (an element of `xs: []T`, `f(s)` with `f` returning a `T`, a
`T` taken by value, a `match` payload of type `T` that views its
subject) as returned wherever the body returns such a value, or a value
that holds one (`P[T]`), and as stored in what a parameter leads to
wherever the body stores one there: `fun pick[T](f: ?fun(?String) -> T,
a: ?String, b: ?String) -> T from b` cannot return `f(a)`, and `sub
run[T](f: ?*sub(!T, ?String), k: !T, s: ?String)` that calls `f(!k, s)`
says `keeps s`. With `T: Owned` neither counts: `sub move[T:
Owned](dst: !List[T], src: !List[T])` that pushes onto `dst` what it
pops from `src` keeps nothing, as the same body over `String` does.

```rig
fun same[T](x: T) -> T
  x

sub main()
  v: List[Int] = List()
  !v.push(1)
  b = ^?v
  r = same(?v)
  print(b.len, r.len)
```

```output
1 1
```

The box and the result keep `v` read-only for as long as they are used:

```rig reject
fun same[T](x: T) -> T
  x

sub main()
  v: List[Int] = List()
  b = ^?v
  r = same(?v)
  !v.push(1)
  print(b.len, r.len)
```

```error
cannot change `v` while a read view of it is still in use
```

`$plain(T)` is `true` where `T` is plain data ([CORE §1](docs/CORE.md#1-four-kinds-of-value)): it copies,
owns nothing, and views nothing, as a type that provides both `Copy`
and `Owned` does. Each instance answers it when the program compiles,
so a generic body that tests it is two bodies. Where `T` is a type
parameter or an associated type, and `$plain(T)` is an operand of a
condition's `and` chain, the instances where `T` is plain compile the
body as written. In them, what runs only once the test has held (the
operands after it and the code the condition guards) is checked with
`T` as it is elsewhere, and also known to copy and to hold no view.
What that code needs of an instance is checked at those instances
alone. Every other instance compiles the body without that code, as if
the test were `false`.

```rig
obj Slots[K]
  es: List[K] = List()

  sub fill(!@, n: Int)
    if $plain(K) and @es.len > 0
      k = @es[0]
      while @es.len < n
        !@es.push(k)

sub main()
  a = Slots[Int]()
  !a.es.push(7)
  !a.fill(4)
  b = Slots[String]()
  !b.es.push(String("x"))
  !b.fill(4)
  print(a.es.len, b.es.len, $plain(Int), $plain(?String))
```

```output
4 1 true false
```

The `else` of such a test runs where `T` is not plain, and is checked
all the same: a copy there needs `T: Copy`, which `String` does not
give:

```rig reject
fun dup[T: Copy](x: T) -> Int
  if $plain(T)
    return 1
  else
    y = x
    return 2

sub main()
  print(dup(3), dup(String("s")))
```

```error
`dup[String]` cannot use `T = String`: `String` cannot be copied
```

A generic body works out `$plain` of a type it makes from whether its
own parameters are plain. Where that does not settle the answer, the
program is rejected at the call that needs it, never answered with a
guess. So it is with a type that has a parameter and no field that
holds it: `Tag[String]` below is plain data, though a `String` is not.

```rig reject
obj Tag[T]
  n: Int

fun ask[T](x: T) -> Bool
  _ = <x
  $plain(Tag[T])

sub main()
  print($plain(Tag[String]), ask(3))
  print(ask(String("s")))
```

```error
`$plain(Tag[T])` depends on more than whether `T` is plain, so the generic body that asks it has no answer for `Tag[String]`: ask it where the type is known
```

A body that gives such a type to a generic that asks is rejected the
same way. Ask `$plain(T)` where that is what the code needs, or ask
where the type is written out, as `main` does with
`$plain(Tag[String])`, and pass the answer on as a `Bool`.

**Known limit.** A call through an API does not pass on what a method
asks of a type parameter of its own. Say a type's `fun go[I](...)` asks
`$plain(I)`, itself or in what it calls, and the `go` that the API
declares does not. `rig check` accepts a call of it through the API, and
`rig build`, `rig run`, and `rig test` stop with an error that names the
method. The same happens where the API's default asks `$plain(I)` and
the type's own `go` does not.

In the first case, ask `$plain(I)` in a generic function that calls
`go`, not in `go`; a method that the type itself declares can also be
called by its name, `x.go(...)`. In the second, ask in the type's own
`go` too: `_ = $plain(I)` is enough.

A declaration that makes a shared or weak
handle of a parameter (`*T`, `~T`) cannot be instantiated with a
function type, since `*fun(Int) -> Int` is an owned closure, not a
handle of a function: an owned closure is held as a `T`, with
`T = *fun(Int) -> Int`.

```rig
obj Track
  title: ?String

  drop(!@)
    print("free", @title)

obj Shelf[T]
  items: List[T]

  sub add(!@, x: T)
    !@items.push(<x)

  fun take(!@) -> T?
    !@items.pop()

fun pick[T](a: T, b: T, first: Bool) -> T
  if first
    return <a
  <b

sub main()
  t = pick(Track(title: "a"), Track(title: "b"), false)
  print("picked", t.title)
  s = Shelf[*Track](items: List())
  !s.add(*Track(title: "intro"))
  !s.add(*Track(title: "outro"))
  if !s.take() as last
    print("took", last.title)
  print("left", s.items.len, pick(1, 2, true))
```

```output
free a
picked b
took outro
free outro
left 1 1
free intro
free b
```

A body that calls itself, or builds its own type, with its type
parameters nested deeper each time (`nest[Wrap[T]]` inside `nest[T]`,
or a method of `Wrap[T]` that reaches itself on a `Wrap[T?]`) would
need ever deeper instances, and is rejected rather than expanded
forever: at an instance, or, for a `pub` generic and the methods of a
`pub` type, whose instances other modules make, where it is declared. A chain of distinct generics, each instantiating the next
with its type arguments nested one deeper, is rejected too once an
instance's type arguments nest more than 24 deep.

```rig reject
obj Point
  x: Int

fun bigger[T: Ord](a: T, b: T) -> T
  a if a > b else b

fun larger[T: Ord](a: ?T, b: !T) -> Bool
  a > b

sub main()
  n = 3
  m = 4
  print(larger(?n, !m), bigger(true, false))
  p = bigger(Point(x: 1), Point(x: 2))
  q = Point(x: 3)
  print(p.x, larger(?p, !q))
```

```error
`bigger[Point]` cannot use `T = Point`: `Point` cannot be ordered; name `Ord` on its header: `obj Point: Ord`
`larger[Point]` cannot use `T = Point`: `Point` cannot be ordered; name `Ord` on its header: `obj Point: Ord`
```

```rig reject
obj Res
  n: Int

  drop(!@)
    print("drop", @n)

obj Pair[A, B]
  first: A
  second: B

fun twice[T: Copy](x: T) -> Pair[T, T]
  Pair(first: x, second: x)

sub main()
  p = twice(Res(n: 1))
  print(p.first.n)
```

```error
`twice[Res]` cannot use `T = Res`: `Res` cannot be copied
```

### Bounds

A bound names, in the brackets, what a body does with a type parameter:
`[T: Ord]`, and several joined with `+`, `[K: Hash + Print]`. A bound is
a built-in API ([docs/design/apis.md](docs/design/apis.md)) or an API of
the program's own ([APIs](#apis)), and the
name after the colon tells `[T: Ord]`, a type parameter with a bound,
from `[n: Int]`, a compile-time value. A type parameter starts with a
capital letter and a value parameter with a lowercase one.

| API | Means |
|---|---|
| `Copy` | a bare use copies: plain data and read views |
| `Clone` | `+x` makes a new owner; implied by `Copy` |
| `Owned` | holds no view: no part is a view (a `Static` is fine) |
| `Sends` | may go to another task ([§18](#18-tasks)) |
| `Syncs` | may be read by several tasks at once |
| `Eq` | `==` and `!=` |
| `Hash` | `.hash()`; implies `Eq` |
| `Ord` | `<`, `<=`, `>`, `>=`; implies `Eq` |
| `Print` | `print` and text building |
| `Num`, `Integer`, `Signed` | arithmetic and `<`, `<=`, `>`, `>=` (IEEE 754's for a float); `%`, bits, and shifts; negation. `Integer` and `Signed` imply `Num` |

The first five are facts of a type's parts, which no type declares.
`Copy` and `Owned` are independent properties. Neither implies the
other.

A `Cell[T]` can hold a non-copyable owner. Naming `Cell[T]` requires no
bound. Reading its value with `get()` requires `T: Copy`. Replacing its
value with `swap()` transfers ownership of the previous value to the
caller.

A `Signal[T]` requires `T: Copy` because reading its value and notifying
subscribers copy it.

Wherever `Signal[T]` appears, the compiler must be able to establish
that `T` is `Copy`. If this is not already established by the
surrounding context, the generic declaration must state the bound
explicitly.

The requirement is already satisfied when:

- Another type in the signature or fields supplies the bound through
  implied bounds.
- The enclosing compile-time condition establishes `$plain(T)`.
- The declaration extends `Signal[T]` itself, whose valid instances
  already satisfy the requirement.

Storing a value in either a `Cell` or a `Signal` requires `T: Owned`.

| Operation | Required bounds |
|---|---|
| Name `Cell[T]` | None |
| Read with `Cell.get()` | `Copy` |
| Store with `Cell.swap()` | `Owned` |
| Name `Signal[T]` | `Copy` |
| Store a value in `Signal[T]` | `Copy + Owned` |

The number APIs belong to the built-in numbers alone. Numbers, `Bool`,
text (`String`, `?String`, `Static`), and plain enums provide `Eq`,
`Hash`, `Ord`, and `Print`, but a float provides neither `Hash` nor
`Ord`: `==` calls `0.0` and `-0.0` equal, and a NaN is equal to
nothing and neither below nor above a number. A float still compares
with `<` and orders by `total_order` ([Floats in order](#floats-in-order)),
and `Num` gives the comparisons in a generic body. An
optional, an array, and a slice provide what their elements provide,
and order element by element, a shorter prefix first. A `List`
provides `Print`, and `Clone` where its elements do; a `Map`, a `Set`,
a `HashMap`, a `HashSet`, a Cell, a Signal, a handle, and a task provide only the facts, and
`Print` where `print` takes them. An
object or an enum provides `Eq`, `Hash`, and `Print` by its fields, and
`Ord` only where its header names it: `obj Version: Ord` orders by the
fields in declared order, and `enum Suit: Ord` by its variants, then a
payload's fields, each of which must be ordered. A type's header names
`Eq`, `Hash`, `Ord`, or `Print`, the APIs whose meaning a type may give.

A body may do with a bounded `T` what its bounds name and no more: copy
a `T: Copy`, clone a `T: Clone` (`+x` of a `T`, a `?T`, or a `T?`, as
each instance clones it), compare a `T: Ord` or a `T: Num`, hash a `T: Hash`, and
call no method on it, and keep it where no view is tracked (store it in
a Cell, a Signal, an owned closure, or a channel, or make a channel of
`T` or an actor whose value holds one) only with `T: Owned`: `pub fun
mk[T: Owned]() -> *Chan[T]`. Whether a literal fits a `T` is still checked at each instance.
A bounded `T` passed to another generic provides only what its bounds
name, and one without `Sends` or `Syncs` does not cross to another
task. A `T` (every type parameter is checked by its bounds) that a generic it calls prints, through any number of
calls, a method's included, or that a generic type it names at `T`
prints in a method, states `Print`: `pub sub show[T: Print](x: ?T)`
passing `x` to a private `helper(x)` that prints it. A comparison reads its operands where they are and drops none: a
`T` made for one, `key(a) < key(b)`, is a temporary that may own, so
`==`, `!=`, `<`, `<=`, `>`, and `>=` of made `T`s need `Copy`, else a
binding of each (`ka = key(a)`, then `ka < kb`). Each instance must provide every bound, checked at the call or
type that makes it, with the fix in the error.

```rig
fun keep[T: Clone](x: ?T) -> T
  +x

sub main()
  s = String("ab")
  t = keep(?s)
  print(t, keep(?t), keep(?3))
```

```output
ab ab 3
```

**Implied bounds.** A bound a signature's types already require counts
as stated: a type parameter named as an argument of a generic type in a
function's signature, or in a generic type's fields, has the built-in
bounds of the parameter it fills. `K` in `Map[K, V]` is `K: Hash`
without saying it, whether or not it has bounds of its own, and so is
`K` in `Index[K]` when a field of `Index` names `Map[K, Int]`. An API of
the program's own is never implied: its witness is a compile-time
parameter of the declaration, so the declaration writes it. An implied
bound holds at each instance, as a written one does. A type that a
method's signature names implies bounds for the method's own parameters,
and none for its type's: the type or the method writes those.

Naming `Signal[T]` does not itself imply `T: Copy`. A generic type
explicitly declared with that bound, such as `obj Hub[T: Copy]`,
supplies the implied bound normally.

**Generics state their bounds.** Every generic, `pub` or not, names by
bounds everything its body does with each type parameter, so a reader
of its signature knows what an instance needs: a function's and a
type's parameters do, in every method of the type, and so do a
method's own and an addition's (`add lib.Wrap[T: Shape]: Shape`). One
that only moves, stores, and gives back a `T` needs none. The error is
at the parameter, one for each parameter, naming all the body does and
the bounds to write: `` `fun same[T]` compares `T`s with `==` and
orders `T`s: write `[T: Ord]` ``. Its fix (`bounds.write`) writes them
in the brackets, and `rig check --fixes=json` gives it, exact; where
the body compares with `<` and the module makes an instance at a float,
the bound written is `Num`, which a float provides, and else `Ord`. A
method called on a `T` names an API, which the writer chooses
(`bounds.method`, a suggestion). The check goes on as though the bounds
were written, so a module that imports the generic is checked against
them too. A copy of a `T` is named in the same error, so one run gives
the whole bound. What no API names (a literal's
fit, a table's default, freezing) is checked at each instance.

```rig
pub fun count[K, V](m: ?Map[K, V], k: ?K) -> Int
  m.len + (1 if m.contains(k) else 0)

pub fun shown[K: Print, V](m: ?Map[K, V], k: ?K) -> Bool
  print(k)
  m.contains(k)

fun sum[T: Num](a: T, b: T) -> T
  a + b

fun keep[T](x: T) -> List[T]
  out: List[T] = List()
  !out.push(<x)
  out

sub main()
  m: Map[Int, Int] = Map()
  !m.put(1, 2)
  print(count(?m, ?1), shown(?m, ?3), sum(1, 2), keep(4).len)
```

```output
3
2 false 3 1
```

```rig reject
fun total[T](xs: ?List[T]) -> T
  s = xs[0]
  for x in ?xs[1..]
    s = s + x
  s

sub main()
  l: List[Int] = List()
  !l.push(1)
  print(total(?l))
```

```error
`fun total[T]` copies a `T` and adds `T`s: write `[T: Copy + Num]`
```

```rig
obj Version: Ord
  major: Int
  minor: Int

fun larger[T: Ord](a: T, b: T) -> T
  a if a > b else b

sub main()
  v = larger(Version(major: 1, minor: 2), Version(major: 1, minor: 10))
  print(v.minor, larger(String("ab"), String("b")), larger(false, true))
```

```output
10 b true
```

```rig reject
obj Point
  x: Int
  y: Int

fun larger[T: Ord](a: T, b: T) -> T
  a if a > b else b

fun add[T: Ord](a: T, b: T) -> T
  a + b

sub main()
  print(larger(Point(x: 1, y: 2), Point(x: 2, y: 1)).x, add(1, 2))
```

```error
`fun add[T: Ord]` adds `T`s: write `[T: Ord + Num]`
```

```rig reject
obj Point
  x: Int
  y: Int

fun larger[T: Ord](a: T, b: T) -> T
  a if a > b else b

sub main()
  print(larger(Point(x: 1, y: 2), Point(x: 2, y: 1)).x)
```

```error
`larger[Point]` cannot use `T = Point`: `Point` cannot be ordered; name `Ord` on its header: `obj Point: Ord`
```

### Own meanings

A type gives `==`, hashing, ordering, or printing a meaning of its own
by naming the API on its header and writing its method, with the
signature the API fixes:

| Header names | The type writes |
|---|---|
| `Eq` | `fun eq(?@, other: ?Self) -> Bool` |
| `Hash` | `sub hash_into(?@, h: !Hasher)` |
| `Ord` | `fun order(?@, other: ?Self) -> Order` |
| `Print` | `sub print(?@, out: !Printer)` |

`==` and `!=`, `.hash()`, `<` and its kin, `print` and text building
then call the method, for the type and for the type as a part of
another value, at every level. Another signature under one of these
names, on a type that names the API, is an error. So is the very
signature on a type that does not name the API, since `==` and the
others would pass it by: `` `P.eq` has the signature `Eq` fixes, but
`P` does not name `Eq`, so `==` does not use it: name it on the header,
`obj P: Eq`, or rename the method ``. A method declared under a bound,
`sub Stack[T: Print].print(?@, out: !Printer)`, is no different: the
type has the API for every `T` or not at all, so the header takes the
bound too, `obj Stack[T: Print]: Print`, and the method is written
`sub Stack[T].print`. A method under one of these names
with another signature, on a type that does not name the API, is an
ordinary method. Naming an API without writing its method keeps the
derived meaning: `Eq`, `Hash`, and `Print` by the fields, and `Ord` by
the fields in declared order. A type with its own `Eq` and no
`hash_into` has no hash: hashing by its fields would not agree with its
`==`.

Three small built-in types serve the methods. `Order` is an enum,
`.less`, `.equal`, `.greater`, and `a.then(b)` is `a` unless it is
`.equal`, then `b`, for ties; `x.order(?y)` gives the `Order` of any two
values of a type that provides `Ord`. `Hasher` takes the parts a
hash is made of, `!h.add(x)`, each a value that provides `Hash`, and
mixes them. `Printer` writes a printed form: `!out.text(s)` writes text
as it is, and `!out.value(x)` a value as `print` shows a part of
another, text in quotes. A `print` method runs once for each time its
value is printed or formatted, and what it prints or warns itself comes
before the line its value is part of, whole. A module that declares a
type of its own named `Order`, `Printer`, or `Hasher` hides the built-in
one.

```rig
obj Name: Eq + Hash + Print
  text: String

  fun eq(?@, other: ?Name) -> Bool
    @text.len == other.text.len

  sub hash_into(?@, h: !Hasher)
    !h.add(@text.len)

  sub print(?@, out: !Printer)
    !out.text("Name ")
    !out.value(@text)

obj Version: Ord
  major: Int
  minor: Int

  fun order(?@, other: ?Version) -> Order
    @major.order(?other.major).then(@minor.order(?other.minor))

sub main()
  a = Name(text: String("ab"))
  b = Name(text: String("cd"))
  print(a == b, a.hash() == b.hash(), a)
  print(Version(major: 1, minor: 9) < Version(major: 2, minor: 0))
```

```output
true true Name "ab"
true
```

```rig reject
obj Name: Eq
  text: String

  fun eq(?@, other: ?Name) -> Bool
    @text.len == other.text.len

sub main()
  print(Name(text: String("a")).hash())
```

```error
`Name` declares its own `==`, so it cannot be hashed by its fields; write `sub hash_into(?@, h: !Hasher)`
```

```rig reject
obj Version: Ord
  major: Int

  fun order(?@, other: Version) -> Order
    @major.order(?other.major)

sub main()
  print(Version(major: 1) < Version(major: 2))
```

```error
`Version.order` takes `other` as `Version`, but `Ord` fixes `fun order(?@, other: ?Self) -> Order`
```

### Max, min, and clamp

The built-in functions `max(a, b)`, `min(a, b)`, and `clamp(x, lo, hi)`
pick one of their arguments by `<`, and need no `use`, as `print`
needs none. Their arguments are values of one type that provides `Ord`
([Bounds](#bounds)), or of one float type, `Float` or `F32` (not `Float?`
or `[]Float`); a literal takes the others' type, as beside `<`. `max`
is `b` when `a < b` and `a` otherwise, so of two equal values it is
`a`; `min` is `b` when `b < a` and `a` otherwise; `clamp` is `lo` when
`x < lo`, `hi` when `hi < x`, and `x` otherwise, and panics when
`hi < lo`. Of floats a NaN loses to a number, whichever side it is on,
and of `0.0` and `-0.0` either may come back ([Floats in
order](#floats-in-order)); `clamp` of floats also panics at a NaN
bound. Neither takes more than two values:
`max(a, max(b, c))`.

Each argument is taken as a parameter of their type takes it: a value
that copies is copied, an owned one moves in (`max(<s, <t)`), and the
one not given back is dropped. A result of views views what either
argument views (`max(?s, ?t)`). A generic body calls them on a type
parameter its bounds order: `[T: Ord]`, or `[T: Num]`, whose floats
are ordered as above.

`min`, `max`, and `clamp` are functions. Write `min(a, b)`,
`max(a, b)`, and `clamp(x, lo, hi)`. Calling them as methods produces a
diagnostic suggesting the corresponding function call.

A type that declares a member of its own by one of these names keeps
it: `Int.max` is the largest `Int`, and `time.Duration.max` the longest
Duration. Beside a type parameter, a literal argument is a value of it,
as beside `<`: `max(x, 0)` in a `[T: Num]` body.

```rig
enum Size: Ord
  small
  medium
  large

sub main()
  s = String("pear")
  t = String("fig")
  print(max(3, 9), min(2.5, Float.nan), clamp(15, 0, 10), max(?s, ?t))
  print(min(max(Size.small, .large), .medium), max(max(3, 9), 4), Int.max)
```

```output
9 2.5 10 pear
.medium 9 9223372036854775807
```

```rig reject
sub main()
  a = 1
  b = 2
  print(a.max(b))
```

```error
no method `max` on type `Int`; it is the built-in function: `max(a, b)`
```

A local or a parameter named `max`, `min`, or `clamp` is no error
(`fun read(n: Int, max: Int)`): in its scope the name is the local's,
and a call of it says that it hides the built-in. A module's own `fun
max` hides the built-in in that module, as a module's own `Order` hides
the built-in type.

```rig reject
obj Point
  x: Int

sub main()
  max = 3
  print(max(1, 2), min(Point(x: 1), Point(x: 2)).x)
```

```error
`max` is an `Int` here, not a function: it hides the built-in `max(a, b)`; rename it to call the built-in
`min` takes two values of a type that provides `Ord`, or two floats, and `Point` cannot be ordered; name `Ord` on its header: `obj Point: Ord`
```

### APIs

An API is a named set of methods a type provides, declared with `api`
at the top of a module: a method with no body is required, and one with
a body is a default, which a type may leave out. Each method takes self
first, as `?@`, `!@`, or `<@`, and `Self` in its signature is the type
that provides the API. An API may build on others, `api Named: Shape`,
and on the built-in APIs, `api Job: Sends`; it takes their methods as
they are, and a type that provides it provides them too. An API holds
no fields and is no type: a value's type, a variable's, and a field's
name a type, and a bound names the API.

A type provides an API by naming it on its header, beside the built-in
ones, `obj Square: Shape + Print`, and declaring its methods among its
own. `add` gives an API to a type the header cannot name: a built-in
type or another module's, written in the API's module, `add Int:
Shape`, or a type only under a bound, `add Wrap[T: Shape]: Shape`. An
addition's methods belong to the API and never become methods of the
type. `add` names a type by its name, never a view, an optional, a
handle, an array, a slice, or a function type, and a type of the
module itself only under a bound, since its header says the rest. It
names no actor, `Actor[T]`, which is reached only through its handle
and is viewed as no API object ([Actors](#actors)). It
names each of the type's compile-time parameters, a value parameter as
a type parameter, `add Slot[n]: Shape`, `add Table[T, n]: Shape`, and
its methods read `n`. A
type provides an API once in the whole program, in its own module or
the API's; an addition gives the APIs its API builds on too, so it is
written where each of them may be.
An addition, or an API's default, may give a method a name the type has
already. A call by that name, `xs.sum()`, is then an error that names
both, whether the other is a method of the type, a chain's word, or a
method the compiler gives (`n.abs()`):
`` `xs.sum()` could be a List's own `sum` or `Tk.sum`, which `Tk` adds; write `List.sum(xs)` or `Tk.sum(xs)` ``.
A call through the type's name, `List.sum(xs)`, `Int.abs(n)`, or
`List.filter(xs, f).count()`, takes self first, with the sigil its dotted
form has (`List.push(!xs, 4)`), and is never an API's: it calls the
type's own method, one the compiler gives, or a chain's word.
`Tk.sum(xs)`, and `x.sum()` on a `T` bounded by `Tk`, always call the
API's. An `eq`, `hash_into`, `order`, or `print` with the signature
`Eq`, `Hash`, `Ord`, or `Print` fixes is an error where an addition
gives it, and where a type takes it as an API's default: `==`, hashing,
`<`, and `print` would pass it by. The type names `Eq` on its header and
writes its own `eq`, and so for the others.

A method meets its API exactly: in how it takes self, in each
parameter's type and mode, in `once`, in its compile-time parameters,
and in its result, how it fails included: the same set, union, `T!`, or
set parameter. Its compile-time parameters are each the same kind, of
the same type, with the same bounds. Only `from` and `keeps` may be narrower than the API's,
compared by position, never wider: a call through the API keeps and
views what the API says. An API's method whose result could view what
it is passed says what with `from`; a box or a handle of an object
whose braces say it holds no view (`^{Job + Owned}`, `*{Job + Syncs}`)
views nothing, and takes no `from`. A method that meets a `pub` API on a
`pub` type is `pub`. A type that provides two APIs giving one method a
default writes the method to choose.

A bound by an API holds at each instance, and a bounded `T` does what
its bounds name and no more. A type parameter meets a bound by an API
only through bounds of its own: `Bag[U]` or `total(x)` in a body whose
`U` has no bound is rejected with the bound to write. `api` and `add` are keywords only at the
start of a module-level declaration, so `user.api` and `!set.add(x)`
stay names.

A call through a bound, `x.area()` on a `[T: Shape]`, is checked
against the API's declaration, `Self` being `T`: how it takes self, its
parameters, its compile-time parameters, and its result and how it
fails, which every implementation has exactly, and its `from` and
`keeps`, which every implementation is within. So `!` passes the API's
set on into a frame whose set holds it, and `catch |e|` gives `e` that
set. A default is checked once, as a method generic over `Self`, a type
parameter bounded by its API, and an addition's methods as methods of
the type it adds to. `Shape.area(c)` calls a method through the API by
name, self first with its sigil as at any call, on a type that provides
the API or a bounded `T`. On a type with no method `area` of its own,
`c.area()` calls the one the API gives it, a default or an addition's,
when exactly one API the module declares or imports gives one; with
two, the call names the API. A call on a `T` with no bound reaches only
a type's own methods.

```rig
api Shape
  fun area(?@) -> Float

  fun sides(?@) -> Int          # a default
    4

obj Square: Shape + Print
  side: Float

  fun area(?@) -> Float
    @side * @side

add Int: Shape
  fun area(?@) -> Float
    Float(@) * Float(@)

fun count[T: Shape](xs: ?List[T]) -> Int
  xs.len

sub main()
  squares: List[Square] = List()
  !squares.push(Square(side: 2.0))
  ints = List([1, 2, 3])
  print(count(?squares), count(?ints), squares[0].area())
```

```output
1 3 4.0
```

```rig reject
api Shape
  fun area(?@) -> Float

obj Label
  text: Int

fun count[T: Shape](xs: ?List[T]) -> Int
  xs.len

sub main()
  labels: List[Label] = List()
  print(count(?labels))
```

```error
`count[Label]` cannot use `T = Label`: `count` needs `T: Shape`, and `Label` does not provide `Shape`; declare `obj Label: Shape`
```

```rig reject
api Source
  fun next(!@) -> Int?

obj Counter: Source
  n: Int

  fun next(?@) -> Int?
    @n

sub main()
  print(Counter(n: 1).n)
```

```error
`Counter.next` takes `self` as `?@`, but `Source` declares `next(!@)`; a method meets its API with the same self: write `fun next(!@) -> Int?`
```

```rig reject
api Watcher
  sub watch(!@, s: ?String)

obj Log: Watcher
  seen: ?String

  sub watch(!@, s: ?String) keeps s
    @seen = s

sub main()
  print(1)
```

```error
`Log.watch` keeps `s`, but `Watcher.watch` keeps nothing: a call through `Watcher` would leave `s` free while `Log` still views it; add `keeps s` to `Watcher.watch`
```

A call through a bound, a default, and a call through the API by name:

```rig
api Shape
  fun area(?@) -> Float

  fun describe(?@) -> String          # a default
    String("a shape of area ", @area())

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

fun total[T: Shape](xs: ?List[T]) -> Float
  t = 0.0
  for x in xs
    t += x.area()
  t

sub main()
  squares = List([Square(side: 1.0), Square(side: 2.0)])
  print(total(?squares), squares[1].describe(), Shape.area(squares[0]))
```

```output
5.0 a shape of area 4.0 1.0
```

```rig reject
api Shape
  fun area(?@) -> Float

api Region
  fun area(?@) -> Float

add Int: Shape + Region
  fun area(?@) -> Float
    Float(@)

sub main()
  n = 3
  print(n.area())
```

```error
`n.area()` could call `Shape.area` or `Region.area`, which both apply to `Int`; name the API: `Shape.area(n)`
```

```rig reject
api Shape
  fun area(?@) -> Float

add Int: Shape
  fun area(?@) -> Float
    Float(@)

fun total[T](x: ?T) -> Float
  x.area()

sub main()
  n = 3
  print(total(?n))
```

```error
`fun total[T]` calls `area` on a `T`, which a generic does through a bound: write `[T: Shape]`
```

A method that exists only for some instances of a generic type states
its bounds in the type's brackets, `fun Wrap[T: Copy].out(?@) -> T`,
outside the type's body. A bound may be any API: a built-in one, `Copy`,
`Clone`, `Owned`, `Sends`, and `Syncs` included, or one of the program's
own. The method has the type's bounds and these. Each use's type
arguments must provide them, checked where the method is used; a type
parameter with no bound provides none. Nothing else about the type
changes: its fields, its other methods, its drop, and whether it copies
or crosses to a task have the type's bounds alone. So a field that needs
a bound (`s: *Signal[T]`) needs it on the type.

Each bound gives only itself: under `Copy`, a `T` may still be a view,
so keeping one where no view is tracked takes `Owned`, and sending one
to another core takes `Sends`. A bound the type gives already is an
error. One name is one method, whatever its bounds. Such a method counts
toward no API, on the type's header or in an `add`, gives the type no
own meaning (with the very signature `Eq`, `Hash`, `Ord`, or `Print`
fixes, it is an error), and is no loop's `next`; `add Wrap[T: Copy]:
Shape` gives an API under a bound. A method's own type parameter takes
bounds as a function's does, `fun of[U: Shape](?@, xs: ?List[U])`.

```rig
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side

obj Wrap[T]
  x: T

fun Wrap[T: Shape].doubled(?@) -> Float
  2.0 * @x.area()

sub Wrap[T: Print].show(?@)
  print("holds", @x)

fun total[U: Shape](ws: ?List[Wrap[U]]) -> Float
  t = 0.0
  for w in ws
    t += w.doubled()
  t

sub main()
  ws = List([Wrap(x: Square(side: 1.0)), Wrap(x: Square(side: 2.0))])
  print(total(?ws))
  Wrap(x: 3).show()
```

```output
6.0
holds 3
```

```rig reject
api Shape
  fun area(?@) -> Float

obj Wrap[T]
  x: T

fun Wrap[T: Shape].doubled(?@) -> Float
  2.0 * @x.area()

sub main()
  print(Wrap(x: 3).doubled())
```

```error
`Wrap[Int].doubled` needs `T: Shape`, and `Int` does not provide `Shape`; write `add Int: Shape` in the module of `Shape`
```

An API may name a type each provider chooses, an associated type,
`type Item`: its methods name it `Item`, and a provider gives it what
its methods give in their place, so `Count`'s `Item` is `Int` when its
`take` gives `Int?`. Each required method that names it gives the same
one, and an API names each of its associated types in a required
method. A body bounded by the API reads it `S.Item`, and bounds it as an
entry of its own in the brackets, `[S: Source, S.Item: Ord]`, by the
built-in APIs; it does what those bounds name, and each instance checks
them at the type its argument gives it. `Iter` is built in: a type that
declares `next(!@) -> T?`, the iterator a `for` loop walks, provides it
with `Item` its `T`, and an API may build on it, `api Stream: Iter`.
A bound by `Iter` takes the iterator itself, never a view of it or a
box that holds it (`show[Words](!w)` passes a `^Words`'s iterator),
whose `next` the module may call. A value of an associated type that a call
on its base gives (`a = !s.take()` of an `S.Item`, an item of
`next`) views that base only at an instance whose associated type may
view memory the base owns (`next(!@) -> (?String)? from @` over the
iterator's own `String`), and there it keeps the base limited as the
same value would outside a generic body. A body that holds one past a change
of its base (a call that writes it, a move, or a drop), directly or
through the generic bodies it calls, is rejected at each such instance,
at the call that makes it, with a note at the change. Items that own
what they hold (an `Int`, a `String`), or view what the iterator only
views, view no base: `s.split(sep)`'s, and those of a `next` whose `from`
names only fields declared as read views (`next(!@) -> (?K)? from
@map`, as a Map's and a Set's iterators declare). A body that holds no
item past a change of its base, as a chain's `count` does, takes every
iterator: `!it.count()` and `!it.sum()` take any iterator
([Chains](#chains)).

```rig
api Source
  type Item

  fun take(!@) -> Item? from @

obj Count: Source
  n: Int
  hi: Int

  fun take(!@) -> Int?
    return none if @n >= @hi
    @n += 1
    @n

  fun next(!@) -> Int?
    !@take()

fun most[S: Source, S.Item: Ord + Copy](s: !S) -> S.Item?
  best = !s.take() ?? return none
  while !s.take() as x
    best = x if x > best
  best

sub main()
  c = Count(n: 0, hi: 4)
  print(most(!c) ?? -1)
  d = Count(n: 0, hi: 4)
  e = Count(n: 0, hi: 4)
  print(!d.count(), !e.sum())
```

```output
4
4 10
```

When the bounds of `M` provide two independently declared associated types
named `Item`, `M.Item` is ambiguous. The diagnostic identifies both
declarations. Rig currently provides no syntax for selecting one directly.

To refer to each separately, use distinct generic parameters, such as
`obj Pair[A: Mk, B: Mj]`, with `A.Item` and `B.Item`, instantiated as
`Pair[M, M]`. Alternatively, pass `M` to a function bounded by the
relevant API.

```rig
api Mk
  type Item

  fun make(?@) -> Item from @

api Mj
  type Item

  fun give(?@) -> Item from @

obj Both: Mk + Mj
  n: Int

  fun make(?@) -> Int
    @n

  fun give(?@) -> String
    String("two")

obj Pair[A: Mk, B: Mj]
  a: A.Item
  b: B.Item

fun pair_of[M: Mk + Mj](m: ?M) -> Pair[M, M] from m
  Pair(a: m.make(), b: m.give())

sub main()
  x = Both(n: 1)
  p = pair_of(?x)
  print(p.a, p.b)
```

```output
1 two
```

```rig reject
obj Floats
  x: Float

  fun next(!@) -> Float?
    none

fun distinct[I: Iter, I.Item: Hash](it: !I) -> Int
  !it.count()

sub main()
  f = Floats(x: 1.0)
  print(distinct(!f))
```

```error
`distinct[Floats]` cannot use `I.Item = Float`: `Float` cannot be hashed
```

### API objects

An API object is a value of some type that provides an API, the type
chosen as the program runs (docs/design/apis.md, Stages 4 and 5). Its
type is the API in braces behind a view, a box, or a handle: `?{Shape}`
a read view of one, `!{Shape}` a write view, `^{Shape}` a box that owns
one, `*{Shape}` a counted handle to one, and `~{Shape}` its weak handle.
Braces
stand only in a type. They name one API of a program's own, which may
build on others, and beside it only the built-in APIs an object serves
itself: `Owned`, `Print`, and `Clone`, joined with `+`, `^{Shape +
Owned + Print}`. A type is spelled with its API first and the
built-in APIs after it in one order. An expression has no spelling of
one, so a type argument in an expression, `List[^{Shape}]()`, names it
with a `type` alias.

```rig
api Shape
  fun area(?@) -> Float

type Boxes = List[^{Shape}]
type Shown = ?{Shape + Print + Owned}

sub main()
  print($name(Boxes), $name(Shown))
```

```output
List[^{Shape}] ?{Shape + Owned + Print}
```

A bare `{Shape}` has no size of its own: it is no value's, field's,
parameter's, result's, element's, or optional's type, and no type
argument, written or inferred. A generic `swap` of two `!{Shape}`
would otherwise write a value of one type where another lives.

```rig reject
api Shape
  fun area(?@) -> Float

obj Holder
  s: {Shape}

sub main()
  print(1)
```

```error
`{Shape}` has no size of its own: hold it behind a view, a box, or a handle, `?{Shape}`, `!{Shape}`, `^{Shape}`, or `*{Shape}`
```

Each other name in the braces says why it does not belong: a type
(`?Square` views one), a type parameter (`[T: Shape]` bounds one), a
second API of a program's own (an object has one table: join them by
name first, `api Both: Shape + Named`), `Copy` (each form copies as
its kind does: `?{Shape}` copies, `^{Shape}` moves), `Eq`, `Hash`, and
`Ord` (two objects may hide two types, which `==` and `<` cannot
compare), and the number APIs. `Sends` and `Syncs` say how the object
crosses tasks (below), each where its form can use it; a handle's
braces name no `Clone`, since its `+` adds a count (below); an API with
an associated type forms objects only with it named,
`^{Source[Item: Int]}`, which a later phase builds.

```rig reject
api Shape
  fun area(?@) -> Float

api Named
  fun name(?@) -> Int

type T = ?{Shape + Named}

sub main()
  print($name(T))
```

```error
`{Shape + Named}` names two APIs of a program's own, and an object has one table: declare `api Both: Shape + Named` and write `?{Both}`
```

An object meets only the built-in bounds its braces name, as the
type it hides is erased: a `Print` its braces or its API name, a
`Clone` and an `Owned` of a box whose braces name them, an `Owned` of
a handle whose braces name it, and a read view's `Copy`; a handle's `+`
adds a count, and a weak handle prints whether its value lives. It
meets no bound by an API, since a box is not its value: `T = ^{Shape}`
does not meet `[T: Shape]`. An object prints as the value it hides
prints in its place: hidden text is written as is by `print(b)` and
`String(b)`, and quoted inside a List or a field. A List, an optional,
or an array of objects prints as its objects do, and no frozen value
holds one but a
`*{A + Syncs}`, another frozen value's handle (below), since the type
it hides may hold a Cell.

```rig reject
api Shape
  fun area(?@) -> Float

obj Bag[T: Shape]
  t: T

type B = Bag[^{Shape}]

sub main()
  print($name(B))
```

```error
`Bag[^{Shape}]` cannot use `T = ^{Shape}`
```

A call through an object reaches each method of its API and of those
it builds on, defaults included, but one that takes compile-time
parameters of its own (types, values, or a set), which each call
passes and a table cannot, and one that names `Self` anywhere but
self, which only the hidden type could give. Calling one of those
says why, and that a bound calls it.

A view makes an object by the view table's last row (Core §4): `?x`
of a value whose type provides the API makes a `?{Shape}`, and `!x` a
`!{Shape}`, through a box, a handle, a frozen handle, and an optional
first (`?b` of a `^Square`, `?h` of a `*Square`, `?o` of a `Square?`
makes a `?{Shape}?`). Only the value reached is erased. The sigil is
written where the object is kept past its statement, and unwritten
where it lasts only for a call, `area_of(sq)`; a value made there, a
literal included, is held in its statement's slot. A bounded `T` makes
one through its bound. The braces' `Print`, `Clone`, and `Owned` are
checked on the value's type where it is erased, in a generic body too,
where `print(x)` of a `T` is an object's only when its braces or API
name `Print`. No value that holds a task or a set of tasks is erased:
the rules that wait for a task (`task.isolate`, an error's field, a
crossing) see it only where its type shows it. A generic body that
erases a `T` is checked at each instance: one whose `T` holds a task is
rejected at the call that makes it.

```rig
api Shape
  fun area(?@) -> Float
  sub grow(!@, by: Float)

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

  sub grow(!@, by: Float)
    @side += by

obj Circle: Shape
  r: Float

  fun area(?@) -> Float
    3.0 * @r * @r

  sub grow(!@, by: Float)
    @r += by

fun area_of(s: ?{Shape}) -> Float
  s.area()

sub grow_all(w: !{Shape})
  !w.grow(1.0)

sub main()
  sq = Square(side: 2.0)
  b = ^Circle(r: 1.0)
  print(area_of(sq), area_of(?b))
  grow_all(!sq)
  shapes: List[?{Shape}] = List()
  !shapes.push(?sq)
  !shapes.push(?b)
  for s in shapes
    print(s.area())
```

```output
4.0 3.0
9.0
3.0
```

A call through an object, `s.area()` or `Shape.area(s)`, is checked
against the API's declaration, with `Self` hidden, and runs the hidden
type's method through the object's table: its own, an addition's, or
the API's default. A method's self sigil holds as at any call: a
`?{Shape}` reaches only `?@` methods, and a method that consumes self
needs a box. A fallible method fails with the API's set, its fields
passed through the slot the call's `!` or `catch` marks. A call passes
on only the views the API's `from` and `keeps` show, never an
implementation's.

An object limits every place the value it hides limits, to its last
use, and only its methods reach the value: through a `!{Shape}`
nothing assigns, swaps, copies, or moves it, an object is never
cloned, compared, or hashed, and it prints only as its braces or API
name `Print`.

```rig reject
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

sub replace(w: !{Shape})
  w = Square(side: 1.0)

sub main()
  print(1)
```

```error
cannot assign through `w`, a `!{Shape}`: the value it views may be of another type; call its methods, or hold a `^{Shape}` and replace the box
```

A read view of plain data, or of a type parameter's value, may be
held as a copy with no address of its own, so the object views a copy,
a local of the block that erases it: it is used there, and never
returned or kept past the block.

```rig reject
api Shape
  fun area(?@) -> Float

obj Point: Shape
  x: Float

  fun area(?@) -> Float
    @x

fun pick(p: ?Point) -> ?{Shape} from p
  p

sub main()
  q = Point(x: 1.0)
  print(pick(?q).area())
```

```error
`?{Shape}` of `p` views a copy held in this block, since `Point` is plain data, so it cannot leave the block; make the view of the value where it lives, or take `p: ?{Shape}`
```

An object meets no bound by an API, `T = ?{Shape}` does not meet `[T:
Shape]`, and a generic body's call on an unbounded `T` reaches no
method of an object: its methods are called where its type is
written.

A box moves into a box of an object and keeps its allocation, `<c` of
a `^Square` or a `^Square(...)` written where a `^{Shape}` goes, and a
`^Square?` into a `^{Shape}?`; nothing is allocated. Only the box's
value is erased: a `!^Square` is no `!^{Shape}`, nor a `List[^Square]`
a `List[^{Shape}]`. A `^{Shape}` gives its `?{Shape}` and `!{Shape}`
as any box gives views of its value, a new box assigned to it replaces the old
one, which is dropped, and it drops its value through its table, a
long chain of boxes without deep recursion, so a recursive type holds
`next: ^{Node}?`. A method that consumes self, `<b.close()`, ends the
box: the value leaves its allocation, which is freed, and the method
owns it, so the value is dropped once even when the method fails.
Only a box has a `+`, through its table, where its braces or API name
`Clone`.

```rig
api Shape: Print
  fun area(?@) -> Float
  sub close(<@)

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

  sub close(<@)
    print("closed a square of", @side)

obj Circle: Shape
  r: Float

  fun area(?@) -> Float
    3.0 * @r * @r

  sub close(<@)
    print("closed a circle of", @r)

sub main()
  shapes: List[^{Shape}] = List()
  !shapes.push(^Square(side: 2.0))
  c = ^Circle(r: 1.0)
  !shapes.push(<c)
  print(shapes)
  b: ^{Shape} = ^Square(side: 1.0)
  b = ^Circle(r: 2.0)
  print(b.area())
  <b.close()
```

```output
[Square(side: 2.0), Circle(r: 1.0)]
12.0
closed a circle of 2.0
```

What a box views stays limited to its drop, which may run the hidden
type's `drop` body and read it. With `Owned` in its braces, checked on
the value's type where it is erased, it holds no view, and may live
where no view is tracked: an owned closure captures a `^{Shape + Owned}`, never
a `^{Shape}`.

```rig reject
api Shape
  fun area(?@) -> Float

obj Note: Shape
  text: ?String

  fun area(?@) -> Float
    1.0

sub main()
  t = String("hi")
  b: ^{Shape} = ^Note(text: ?t)
  print(b.area())
  !t.append("!")
```

```error
cannot change `t` while a read view of it is still in use
```

An object has no default value, so a `Table` of them holds
`^{Shape + Owned}?`. An object goes into no error's field, which holds
no handle, and into no Cell, whose value is replaced through any
handle: a shared object changes through a `Cell` its value holds.

```rig reject
api Shape
  fun area(?@) -> Float

sub main()
  t: Table[^{Shape}, 4] = Table()
  print(1)
```

```error
an API object has no default value: write `^{Shape + Owned}?`
```

**Shared and weak objects.** A counted handle moves into a `*{Shape}`
and keeps its allocation and its count: `<h` of a `*Square`, `+h` of
one (a new count first), and a `*Square(...)` or `*<sq` written where a
`*{Shape}` goes. A handle is erased only as it moves or counts, never
through a view: a `?*Square` is no `?*{Shape}`, since a `!*{Shape}`
could take a `Circle` in a `*Square`'s place. A box's value is never
shared, as its size is erased (`*<b` of a `^{Shape}`), and no other
form becomes a `*{Shape}`: an actor's or a channel's handle, whose
methods are messages, a Cell's, or a `^{Shape}`. Like every handle it
only reads: a call through it reaches the API's `?@` methods, `?s`
makes a `?{Shape}` of the value it holds, `!s` a view of the handle
itself, and `+s` adds a
count; the last count's drop drops the value through its table, a long
chain without deep recursion. `~s` makes its weak handle, a
`~{Shape}`, and `*w` gives a `*{Shape}?`, a new count while the value
lives and `none` after; `+w` makes another weak handle. Both limit
what the value they hold limits until the last count is dropped, since the
hidden type may have a `drop` body, and none with `Owned` in the
braces.

```rig
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

obj Circle: Shape
  r: Float

  fun area(?@) -> Float
    3.0 * @r * @r

sub main()
  h = *Square(side: 2.0)
  shapes: List[*{Shape}] = List()
  !shapes.push(+h)
  !shapes.push(*Circle(r: 1.0))
  s: *{Shape} = <h
  w = ~s
  print(shapes[0].area(), shapes[1].area(), s.area())
  <s
  <shapes
  if *w as again
    print(again.area())
  else
    print("gone")
```

```output
4.0 3.0 4.0
gone
```

The holding follows from the braces. A `*{Shape}` holds a `*T`'s
allocation, counted plainly; a `*{Shape + Syncs}`, `Syncs` in its
braces or its API, holds a frozen value's, counted atomically, so only
a frozen value's handle becomes one: `*Frozen(Square(...))`, or a
`*Frozen[T]` in a generic body, never a `*T` whose `T` syncs. Neither
becomes the other. A `*{Shape + Syncs}` names no `Owned`, as a frozen
value holds no view, and has no weak handle, as a frozen value has
none: `~` of one is rejected, and so is a `~{...}` whose API syncs. A
frozen value may hold one, another frozen value's handle, so a
`*Frozen[List[*{Plugin + Syncs}]]` is a registry many tasks read.

```rig reject
api Shape
  fun area(?@) -> Float

obj Square: Shape
  side: Float

  fun area(?@) -> Float
    @side * @side

sub main()
  s: *{Shape} = *Frozen(Square(side: 2.0))
  print(s.area())
```

```error
a frozen value's handle is erased only to `*{Shape + Syncs}`, which counts atomically: write `*{Shape + Syncs}`
```

**Crossing tasks.** An API object crosses tasks only by a bound it
names, in its braces or in its API (`api Job: Sends`): `Sends` and
`Syncs` are facts of the hidden value, checked where its type is
erased, a type parameter's by its bounds, and the error names the part
that keeps it from crossing. Every bound an object names is checked so,
and a generic body's `^Wrap[U](...)`, whose `U` no bound decides, is
checked at each instance. After that, each form crosses by its row
of [§18's table](#18-tasks): a box goes to another task when its value
sends and is read by several when it syncs; a write view goes when its
value sends and is never read by two; a read view does both when its
value syncs; a `*{Shape + Syncs}` does both, counted atomically, while
a `*{Shape}` stays with its task, as a `*T` does, and a `~{Shape}` goes
to none. So a form's braces name only the bound it can use:
`?{Shape + Sends}` is rejected toward `?{Shape + Syncs}`,
`!{Shape + Syncs}` toward `!{Shape + Sends}`, and `*{Shape + Sends}`
toward `*{Shape + Syncs}`; a weak handle's braces name neither; a box
`^{Shape + Sends + Syncs}` gives a `?{Shape + Syncs}` and a
`!{Shape + Sends}`. An object
without the bound a task needs goes to no task, a local one included,
at any depth of what the task is given, and a value erased where it is
passed, `work(^Sum(...))&` to a `^{Job}`, goes as that object, by its
braces, whatever its known type: its hidden value may hold an
owned closure, whose captures its type does not show. `Sends` never
implies `Owned`: a task keeps limited what it is given views of, but a
channel's values and an actor's state hold none, so they take a
`^{Job + Owned + Sends}`. No object hides a task, and no owned closure
holds one.

```rig
api Job
  fun run(?@) -> Int

obj Sum: Job
  xs: List[Int]

  fun run(?@) -> Int
    n = 0
    for x in @xs
      n += x
    n

fun work(j: ^{Job + Sends}) -> Int
  j.run()

sub main()
  j: ^{Job + Sends} = ^Sum(xs: List([1, 2, 3]))
  k: ^{Job + Syncs} = ^Sum(xs: List([4]))
  t = work(<j)&
  u = ?k.run()&
  v = ?k.run()&
  print(>t, >u + >v)
```

```output
6 8
```

```rig reject
api Job
  fun run(?@) -> Int

obj Note: Job
  cache: *Map[String, Int]

  fun run(?@) -> Int
    @cache.len

sub main()
  j: ^{Job + Sends} = ^Note(cache: *Map[String, Int]())
  print(j.run())
```

```error
`Note` is erased to `^{Job + Sends}`, which goes to other tasks, but its field `cache` is a `*Map[String, Int]`, a `*` handle whose count is not atomic, so two cores could change it at once
```

### Type aliases

`type Name = T` gives a type a second name. An alias is transparent: it
is the same type as `T`. An alias names its type in every role, in this module or, when `pub`,
in another (`lib.Alias`). An alias of an object or enum (this module's
or an imported one) constructs values, calls associated functions, and
names variants; one of a generic instance (`Wrap[Int]`, `List[Int]`,
`Cell[Int]`) constructs it as naming the instance does; one of a number
type converts to it (`Byte(x)`) and names its limits (`Byte.max`).
An alias is not a value, and an alias of any other type (`?String`,
`Int?`) has no constructor.

```rig
obj Point
  x: Int
  y: Int

  fun origin() -> Point
    Point(x: 0, y: 0)

enum Color
  red
  green

type P = Point
type C = Color
type Byte = U8

fun next(b: Byte) -> Int
  Int(b) + 1

sub main()
  p = P(x: 3, y: 4)
  o = P.origin()
  c = C.green
  n = 300
  print(p.x + o.x, c == .green, Byte(n - 100), Byte.max, next(7))
```

```output
3 true 200 255 8
```

The type an alias names nests at most 200 deep, counting each type it
is built from (`List[A]`, `A?`, `[2]A`, `fun(A) -> Int`): aliases, each
naming the next inside another type, would otherwise nest one in another
without end. An alias that names a deeper type is rejected.

### Tests

`test "name"` (or `test 'name'`) declares a block that is checked like
a function body that may fail. It takes one argument, its name, and its
body decides its result:

- it fails when its last line, or a `return`, gives a `Bool` that is
  `false`, as a `fun` body's last line is its value;
- it fails when a `!` passes an error out of it, or when it panics;
- otherwise it passes.

`rig test X` runs the tests of `X` itself and no others, as
Go's `go test pkg` does: the test blocks of the file `X`, or, when `X` is a
directory module, those of its files and its `*_test.rig` files
([§14](#directory-modules)). The test blocks of the modules `X` imports,
the standard library's included, are checked and not run. `X` may also
name a module of the standard library, `rig test std.NAME`
(`std.crypto`, `std.crypto.x25519`): the module the library in use
holds, the one built into `rig` or `RIG_STD`'s, loaded as the library
loads it, its `extern zig` blocks included, and its test blocks run as a
program's are, a directory module's `*_test.rig` files with them.
`rig test std` names no module and is rejected, and a path is always a
program's file or directory. It prints
`ok    test "name"` for each test that passes, or
`FAIL  test "name": ...` with the reason, and then `N passed, M failed`.
For a `false`, the reason is the source of the `Bool`
(`sum([1, 2, 3]) == 7 is false`); for `return false`, the rest of its
line, which holds any guard (`return false if xs.len != 2`); for a last
line `false`, where it is (`reached false on line 12`).
`rig run` ignores test blocks. `rig check --tests X` checks what
`rig test X` builds, without building or running it.

`rig test` runs deterministically, so a test that makes tasks passes or
fails the same way every time:

- the tasks run on one thread, and a seed picks which ready task runs
  next, and whether a long loop lets another run;
- the monotonic clock (`time.Stopwatch.start()`, `time.sleep`, deadlines) is virtual:
  it starts at 0, and when no task can run, it jumps to the next timer,
  so a sleep takes no time. Each yield check and `task.check()` moves it
  1 µs, so a computation that never waits still reaches its deadline;
- when every task waits on another and no timer is set, none can ever
  run, and the program panics, naming the deadlock.

The seed is 1, `--seed=N` gives another, and `--seeds=K` runs the
tests with each seed from 1 to K, stopping at the first that fails. A
run with failures ends with the seed that runs it the same way again.
`rig run --seed=N`, or a program started with `RIG_SEED=N` set, runs
so too. But an executable from `rig build` may have no yield checks
([Tasks](#18-tasks)), and a seeded run sends no signal in their place:
its tasks then switch only where one waits, so a loop that never waits
keeps the others from running. The wall clock, `datetime.Timestamp.now()`, stays
real.

```rig
error Parse
  empty

fun sum(xs: []Int) -> Int
  total = 0
  for x in xs
    total += x
  total

fun parse(s: ?String) -> Int!
  return Parse.empty if s.len == 0
  s.len

# One check: the last line decides.
test "sum adds the elements"
  sum([1, 2, 3]) == 6

# Several checks: `return false if ...` partway, the last line at the end.
test "a list grows and shrinks"
  xs: List[Int] = List()
  !xs.push(1)
  !xs.push(2)
  return false if xs.len != 2
  n = !xs.pop() ?? -1
  n == 2 and xs.len == 1

# A call that can fail: `!` fails the test with its error.
test "parse reads text"
  parse("abc")! == 3

# Expecting an error: `catch` decides, and getting no error fails.
test "parse rejects empty text"
  _ = parse("") catch |e| return e matches Parse.empty
  false

test "sum is wrong on purpose"
  sum([1, 2, 3]) == 7

# Not ending in a Bool: it passes unless it panics or fails.
test "prints and passes"
  print(sum([4, 5]))
```

`rig test` prints:

```text
ok    test "sum adds the elements"
ok    test "a list grows and shrinks"
ok    test "parse reads text"
ok    test "parse rejects empty text"
FAIL  test "sum is wrong on purpose": sum([1, 2, 3]) == 7 is false
9
ok    test "prints and passes"
5 passed, 1 failed
seed 1: `rig test --seed=1` runs these tests the same way again
```

### Constants

A binding at module level is a constant, `name = value` or
`name: T = value`, and `pub` exports it. Its value must be known at
compile time: a literal, `.variant`, a constant, a compile-time
function's value (`TABLE = squares[16]`,
[§16](#compile-time-functions)), or operators, ternaries
(`a if c else b`), array literals, and plain-data objects over them. Every function, type, and constant in the module
reads it, wherever it is declared; nothing can reassign or move it,
and a local or parameter may not reuse its name (`new` shadows it on
purpose).
Arithmetic on constants alone is checked at compile time; with a value
known only when the program runs, it is checked then, like any other.
Only a constant scalar is folded: an element of a constant array
(`table[0]`), a field of a constructed value, and a payload are read
when the program runs, so `table[0] + 1` with `Int.max` in `table[0]`
is a panic there, in every build mode, not a compile error.
A module constant's integer arithmetic is computed when Rig checks the
program, so each of its operands must be a value Rig computes. A
constant that branches on something other than integers (an enum
constant, or `target.arch`, [The target](#the-target)) has none, and
arithmetic on it in another constant is rejected; in a function it is
checked when it runs.

```rig
limit = 10
half = limit / 2
names = ["low", "high"]

fun over(n: Int) -> Bool
  n > limit

sub main()
  print(limit, half, names[1], over(12))
```

```output
10 5 high true
```

A **table** is a constant of plain-data objects
([Kinds of value](#kinds-of-value)): an object built from constants,
`Item(weight: 1, value: 1)`, or `.(...)` where its type is known (an
annotation such as `[_]Item`, or a field's type), and arrays, fields,
and ternaries of them, other constants among them, this module's or
another's. It is a compile-time value, held in the program's read-only
data and never built as the program runs: `for it in ITEMS`,
`ITEMS[i].value`, and `?ITEMS[..]` read it where it is. An object that
owns memory, views it, holds a handle, or is unique is rejected, naming
the field that makes it so; so is a value, not `none`, of an optional
that keeps its `none` in the object's own bytes, which is laid out as
the program runs: one of an object that names its none (`NodeId?`), or
that holds one, a `Bool`, an enum, or text. (A field's default is held
to the same.) A spread
(`..base`) and a field given by a call are no compile-time values.

```rig
obj Item
  weight: Int
  value: Int

ITEMS: [_]Item = [.(weight: 1, value: 1), .(weight: 3, value: 4), .(weight: 4, value: 5)]
LIGHT = Item(weight: 0, value: 2)

fun value_of(items: []Item) -> Int
  total = 0
  for it in items
    total += it.value
  total

sub main()
  print(value_of(?ITEMS[..]), ITEMS[2].weight, LIGHT.value)
```

```output
10 4 2
```

```rig reject
obj User
  name: String

ADMIN = User(name: "root")

sub main()
  print(ADMIN.name)
```

```error
an object in a module constant must be plain data, known at compile time, and field `name` of `User` is a `String`, which owns memory: make the value in a function
```

Constants are folded in the order they name each other, and the
compile-time functions they call, not the order they are written, so a
constant that depends on itself is rejected:

```rig reject
A = B + 1
B = A * 2

sub main()
  print(A)
```

```error
constant `A` depends on itself (`A` → `B` → `A`)
```

There are no mutable module-level variables: a module-level binding,
written with `=` as a local is, is a constant.

### The target

`use std.target` names facts about the target, the machine the program
is compiled for ([STD.md](docs/STD.md#stdtarget)), and the three enums
they are values of, `target.Arch`, `target.Os`, and `target.Feature`.
`target.arch` is its processor architecture, a `target.Arch`, whose
variants are Zig's names for every architecture Zig compiles for
(`std.Target.Cpu.Arch`): `.x86_64`, `.aarch64`, `.wasm32`, `.wasm64`,
`.riscv64`, and the rest. `target.Arch` lowers to that Zig enum, all of
it, so every target has a name and each name means what it means to Zig.
`target.os` is the operating system the program is compiled for, a
`target.Os`, whose variants are Zig's (`std.Target.Os.Tag`): `.macos`,
`.linux`, `.freebsd`, `.windows`, `.wasi`, and the rest, built as
`target.Arch` is. Two of Zig's names, `3ds` and `switch`, are not Rig
names: they print as `.3ds` and `.switch` and are matched only by `_`.
`target.has_feature(f)` is whether the CPU the program is compiled for
has feature `f`, a `target.Feature`, whose variants are Zig's names for
the features of x86-64 and arm64 (`std.Target.x86.Feature` and
`std.Target.aarch64.Feature`), merged: `.avx2`, `.bmi2`, `.sse4_2`,
`.neon`, `.sha3`, `.sve`, and the rest. It is false when the target's
architecture has no feature by that name, so `target.has_feature(.avx2)`
is false on arm64; a name both have, such as `.aes`, is each one's own
feature. Five of Zig's names, such as `3dnow` and `64bit`, are not Rig
names, and print and match as `target.Os`'s do. The three are built
into the compiler, like `Endian`, but named through std.target alone: a
bare `Os` is unbound, and a module may declare its own.

`target.is_debug` is whether the build is a debug build, which checks
for leaks (`rig run`, `rig test`, and `rig build` without `--release`),
and false in a release build.

`target.arch`, `target.os`, and `target.is_debug` are known at compile
time, as is `target.has_feature(f)` for an `f` known at compile time,
and each stands wherever a constant can: in a module constant's
initializer, as a compile-time argument of type `target.Arch` or
`target.Os`, and in ordinary code, where `==` and `!=` compare one with
a variant and `target.is_debug` is a condition. Rig never knows their
values: Zig sets them when it compiles the program for a target, so
`rig check` gives a program the same verdict on every machine. Rig
checks both branches of `a if target.arch == .x86_64 else b`, and Zig
keeps the one the target picks, when it compiles, so a function called
only in the other branch is never compiled or linked. A constant whose
value names `target.arch`, `target.os`, `target.is_debug`, or
`target.has_feature` is set by the target too, and so is a local that
is a compile-time constant ([§4](#4-bindings-and-assignment)): after
`os = target.os`, Zig keeps only the branch of `if os == .linux` the
target picks.

```rig
use std.target

TIER = 0 if target.arch == .x86_64 else 16

fun lanes(a: target.Arch) -> Int
  match a
    .x86_64 => 32
    _ => 16

sub main()
  print(TIER == 0 or TIER == 16, lanes(target.arch) >= 16)
```

```output
true true
```

Where Rig needs a value when it checks the program, a value the target
sets is rejected: an array length, a vector's lane count, a compile-time
integer argument, the lanes `lag` takes, a range pattern's bounds, an
enum's value, and the operands of a module constant's arithmetic, which
Rig computes when it checks the program and Zig computes again when it
compiles (`100 / TIER` divides by zero on x86_64 alone). Write each
branch's value instead: `DOUBLE = 0 if target.arch == .x86_64 else 32`.
In a function, arithmetic on such a constant is checked when it runs,
as on any value Rig does not know.

```rig reject
use std.target

TIER = 0 if target.arch == .x86_64 else 16
RATIO = 100 / TIER

sub main()
  a: [TIER]U8 = [4 of 0]
  print(RATIO, a)
```

```error
the operands of a module constant's arithmetic must be known when Rig checks the program; the value of `TIER` is chosen for each target when Zig compiles the program, so Rig does not know it
an array length must be known when Rig checks the program; the value of `TIER`
```

### Other declarations

`use` imports a module ([§14](#14-modules)), `pub` exports a
declaration ([§14](#14-modules)), and `extern` declares a C symbol
([§15](#15-raw-code-and-ffi)).

---

## 4. Bindings and assignment

The forms are in [SYNTAX §9](docs/SYNTAX.md#9-bindings-and-assignment). `x =
e` binds a new local `x` when no `x` is visible, and otherwise assigns
the visible one: through it, when `x` holds a write view
([View places](#view-places)). `_ = e` evaluates `e` and discards it, and an
owning value discarded so is dropped at once. `_ = w` of a write view
reads as `x = w` does and keeps nothing: of a value that copies, it
copies what `w` sees and discards the copy, and `w` stays a write view;
of one that does not, it is rejected as `x = w` is, and `_ = <w` ends
the view. A binding's type comes
from its annotation or its value. A local that is never reassigned and
never written through a view, whose value is known at compile time, is
a compile-time constant: it works as an array length and a compile-time
argument (`k = 3`, then `a: [k]Int`), and a branch on it is chosen when
Zig compiles ([The target](#the-target)). One assigned again, or given
a write view, anywhere in its function is not, and neither is a call's
result or a float (Zig would compare a compile-time NaN as equal to
itself). A closure's copy of one (`|+k|`) is a capture, not a
compile-time constant.

A compound assignment `x op= e` stores `x op e` in `x`, finding the
place `x` once, and keeps its target's type: an arithmetic operator
needs a number, a bitwise operator or shift an integer, and a shift
amount may be any integer. Each behaves like its operator
([§5](#operators)): `/=` truncates, `%=` takes the dividend's sign, and
`<<=` panics when bits are lost.

```rig
sub main()
  x = 100
  x %= 7
  x <<= 3
  x ^= 5
  print(x)
```

```output
21
```

An assignment evaluates its value first, then its target from left to
right: the value its path starts from (a call, `pick(!t, !i)[0] = s[i]`,
runs after `s[i]` is read), then its indexes (the outermost index
first), and only then finds the place and stores into it; a compound assignment reads the place there, combines, and
writes it back. A call on the right that grows the List an element is
in, or replaces the value a field is in, is safe: the store lands in
the value as the call left it, and panics if the element is gone.
So `place op= value` is `{ __v = value; place op= __v }`: the value
runs to its end, every block, arm, and handler in it and the drops
that end them included, before the target is evaluated, so a store
through a view goes where the value left the view, and the view may
not point at anything the value's own scopes dropped. A temporary the
value makes outside those scopes lives until after the store, as every
statement's temporaries do.

```rig
fun grow(v: !List[Int]) -> Int
  !v.push(v.len)
  v.len

fun at(i: Int, what: ?String) -> Int
  print(what)
  i

sub main()
  v: List[Int] = List()
  !v.push(0)
  v[0] = grow(!v)
  v[at(1, "index")] += at(10, "value")
  n = 1
  n += grow(!v)
  print(v, n)
```

```output
value
index
[2, 11, 2] 4
```

There is no implicit shadowing. A local may not reuse the name of a
visible local, parameter, or module-level declaration. To reuse a name
on purpose, write `new`:

```rig
sub main()
  x = 1
  new x = x + 10
  print(x)
  new x = "now a string"
  print(x)
```

```output
11
now a string
```

`new` takes a typed binding too: `new x: T = e`.

```rig
sub main()
  limit = 3
  new limit = limit * 2
  n = 7
  new n: U8 = U8(n)
  print(limit, n)
```

```output
6 7
```

```rig reject
fun total() -> Int
  0

sub main()
  total = 5
```

```error
local `total` has the same name as the module-level declaration `total`
```

The names a pattern, `catch`, and `as` bind are new in the same way,
each of the several names `as a, b` binds included, in an `if`, a
`while`, and a ternary alike:

```rig reject
fun pair(k: Int) -> (Int, Int)?
  return none if k <= 0
  return k, k + 1

sub main()
  a = 1
  if pair(3) as a, b
    print(a + b)
  print(a)
```

```error
optional binding `a` shadows the local `a`; use a different name
```

A binding cannot refer to itself in its own initializer. Parameters,
loop bindings, and names bound by patterns and `as` are immutable,
though one that holds a write view writes through it
([View places](#view-places)).

Every local must be read. Any use counts: an argument, an operand, a
view `?x` or `!x`, a move `<x`, a clone, a field access, a closure
capture, a drop `<x`. Assigning does not: a local that is only ever
assigned, like a misspelled `totl = 5`, is rejected. A name bound by
`for`, a match pattern, `as`, or `catch |e|` must be read too, or be
`_`. Discard a value on purpose with `_ = e`. A value with drop glue
([§8](#8-drop-and-drop-glue)) is read by its own release, so a local
held only for its `drop` at the end of the scope is fine. Parameters
are exempt.

```rig reject
sub main()
  total = 0
  totl = 5
  print(total)
```

```error
`totl` is assigned but never read
```

### View places

> **Core §6:** Assigning a view to a place that holds one re-points it, and assigning a value writes through.

A write view is assignable, whether a `!T` parameter or a local
holding one: `p.f = v`, `p = v`, and `p += 1` write through to the
viewed value (the old value is dropped first). Assigning a view
points the place at another place instead: `w = !m`, `w = <w2`, or a
call returning a `!T` re-points a local `w`, which then views `m`
alone (a `![]T` local alike), and a bare `w = w2` reads the value `w2`
reaches and writes it through `w`. A new local holds a write view the
same way, with or without a type: `w = slot(!n)`, a call returning a
`!Int`, holds the view, as `w: !Int = slot(!n)` does, so `w = 5`
writes `n`, and so does a branching value or a loop used as a value
each of whose values hands one over (`l = loop` with `break
slot(!n)`); a bare name, or a value that branches among them, binds
the value it reaches. A parameter is never re-pointed:
`w = !m` of a `!T` parameter is rejected, and `new w = !m` binds a new
name instead. A bare name only reads (Core sentence 1): a bare `w` of
type `!Int` where a value is taken copies the value it reaches (`x = w`,
an argument, an operand, a branching value of them); `x = <w` moves the
view instead, and `x = !w` passes it on. A write view of a value that
does not copy (an owner or a unique value) is never read out this way,
and one bound with a `!T` type (`x: !Int = w`) would copy the view, so
both are rejected. A write view of a plain object, array, or optional
reads it as one of a number does (`q = p` with `p: !Point`).

A write view a call returns is assigned through, with no binding to
hold it: `slot(!v, 0) = 5`, `slot(!v, 0) += 1`, and `(!b).first() *=
2` write the value the view reaches, the old value dropped first. So is
the write view a call's `!` or `?` gives (`get(!v)! += 1` for a
`(!Int)!`, `(!m).edit(k)? += 1` for a `(!Int)?`). `f(x) op= e` is
`__v = e`, then `w = f(x)`, then `w op= __v`: the value runs first,
then the call, as a field's or element's base does, so
`slot(!v, 0) += v.len` reads `v.len` before `slot` runs. Nothing else
is assigned through: not a call that returns a value, a read view, or
a `![]T` (a `![]T`'s elements are: `all(!v)[0] = 5`), and not `?` or
`!` around anything but a call.

```rig
obj Bag
  items: List[Int]

  fun first(!@) -> !Int
    !@items[0]

fun slot(v: !List[String], i: Int) -> !String from v
  !v[i]

sub main()
  b = Bag(items: List())
  !b.items.push(5)
  (!b).first() += 1
  (!b).first() *= 2
  names: List[String] = List()
  !names.push(String("ada"))
  slot(!names, 0) = String("bob")
  print(b.items, names)
```

```output
[12] ["bob"]
```

```rig reject
fun count(v: ?List[Int]) -> Int
  v.len

sub main()
  v: List[Int] = List()
  count(?v) += 1
```

```error
cannot assign to a call's result, an `Int`; only a write view (`!T`) a call returns is assigned through
```

```rig reject
fun bump(w: (!Int)?) -> Int?
  w? += 1
  0

sub main()
  n = 1
  print(bump(!n))
```

```error
cannot assign to `w?`: only a call that returns a write view (`!T`), or that call's `!` or `?`, is assigned through
```

A write view is never stored inside a value (Core §5): `!T`,
also as `(!T)?` and `(!T)!`, is only a parameter's, self's, a
result's, or a local or header binding's type, never a field's, an
element's, or a type argument. To change a value from another one,
pass `!x` to each call that changes it, or hold the value itself.

```rig
obj Counter
  hits: Int

sub bump(c: !Counter)
  c.hits += 1

sub reset(c: !Counter)
  c = Counter(hits: 0)

sub main()
  c = Counter(hits: 5)
  bump(!c)
  print(c.hits)
  reset(!c)
  print(c.hits)
```

```output
6
0
```

```rig
sub main()
  n = 1
  w = !n
  w = 5
  w += 1
  m = 10
  new w = !m
  w *= 2
  print(n, m)
```

```output
6 20
```

```rig
fun slot(a: !Int) -> !Int
  a

sub main()
  n = 1
  w = slot(!n)
  w = 5
  print(n)
```

```output
5
```

```rig reject
obj Tally
  count: !Int

sub main()
  n = 0
  m = 100
  xs = [!n, !m]
  print(n, m)
```

```error
a write view is never stored inside a value, and `!Int` cannot stand here
```

---

## 5. Expressions

### Operators

The operators and their precedence are in
[SYNTAX §6](docs/SYNTAX.md#6-operators-and-precedence), and how they are
spaced in [SYNTAX §5](docs/SYNTAX.md#5-prefixes-infixes-and-suffixes): an
infix operator has the same spacing on both sides, and a sigil touches
what it marks. A sigil before a method call
applies to the method's self ([§3](#objects)); a call of a field
holding functions (`!p.f()`, `!p.fs[0]()`) has no self, so a sigil
there is rejected.

Arithmetic needs numeric operands of one type (a literal adapts to the
other operand). Integer `/` truncates toward zero and `%` takes the sign
of the dividend, so `(a / b) * b + a % b == a`. A literal takes the type
its context expects through `+`, `-`, and `*`, so `h: Float = 2 * 3` is
`6.0`, but not through `/` and `%`: a division of whole-number literals
divides integers, `x = 7 / 2` is `3`, and where its value would be a
float (`h: Float = 7 / 2`, `7 / 2 + 1.5`) it is rejected, since it would
silently be `3.0`. A float literal makes it a float division:
`7.0 / 2` is `3.5`. In arithmetic over a type parameter `T`, integer
literals take `T`'s type in each instance, and an instance whose `T` is
a float is rejected where the body gives a `T` a whole-number division
(`@v + 1 / 2`). Unsigned values cannot be negated.

```rig
sub main()
  x = 7 / 2
  h: Float = 7.0 / 2
  k: Float = 2 * 3
  print(x, h, k, -7 % 3)
```

```output
3 3.5 6.0 -1
```

```rig reject
sub main()
  h: Float = 7 / 2
  print(h)
```

```error
`7 / 2` divides whole numbers (3); for 3.5 write `7.0 / 2`
```

Bitwise operators need integers; a shift amount may be any
integer below the bit count of the shifted type, and not negative: a
constant one outside that is rejected, and one computed when the program
runs panics, ``shift amount `9` is out of range for `U8` (0..7)``. A left shift that
loses bits (or the sign) overflows: a constant one is rejected, and one
computed when the program runs panics, like `+` and `*`.

`+%`, `-%`, and `*%` are wrapping arithmetic, as in Zig: on overflow
the result wraps around in two's complement, keeping the low bits in
the operands' integer type, and never panics. They take integers of
any type; a `Float` is rejected, as is a literal operand that would
take a float type or a type parameter a float fills. The same holds
for the integer operators `&`, `|`, `^`, `<<`, `<<%`, and `>>`. `+%=`, `-%=`, and `*%=` assign the
wrapped result. Constant wrapping arithmetic is computed in its type,
as the program computes it.

On a vector, an operator works lane by lane, and a scalar of its lane
type stands for every lane ([Vectors](#vectors)).

`+|` and `-|` are saturating arithmetic, as in Zig: a result past the
limits of the operands' integer type stops at the limit it passes, so
`U8(250) +| 10` is 255 and `I8(-100) -| 100` is -128, and never panics
or wraps. They bind as `+` and `-` do, take integers as the wrapping
forms do, and `+|=` and `-|=` assign the result. Constant saturating
arithmetic is computed in its type.

```rig
sub main()
  a: U8 = 250
  i: I8 = -100
  n: U8 = 3
  n -|= 5
  print(a +| 10, a -| 251, i -| 100, i +| 100 -| 100, n)
```

```output
255 0 -128 -100 0
```

`<<%` is the wrapping left shift: the high bits it shifts out are
dropped, where `<<` panics. It binds as `<<` does, and its amount is
checked as `<<`'s is: it must be below the bit count of the shifted type,
and one at or over it is rejected if constant and panics when the
program runs, never masked. `<<%=` assigns the shifted result.

```rig
sub main()
  a: U8 = 0b1100_0001
  n = 4
  a <<%= 1
  print(a, a <<% n, 255 <<% 60)
```

```output
130 32 -1152921504606846976
```

```rig reject
sub main()
  a: U8 = 1
  print(a <<% 8)
```

```error
shift amount `8` is out of range for `U8` (0..7)
```

```rig
fun fnv1a(s: []U8) -> U64
  h: U64 = 14695981039346656037
  for b in s
    h ^= U64(b)
    h *%= 1099511628211
  h

sub main()
  a: U8 = 250
  i: I8 = 127
  print(a +% 10, a -% 255, i +% 1, fnv1a("rig"))
```

```output
4 251 -128 9948945366585317705
```

```rig reject
sub main()
  x = 1.5
  print(x +% 1.0)
```

```error
operator `+%` requires integer operands; got `Float`
```

`x.bit_not()` is the bitwise complement of an integer of any type: it
flips every bit, so `0.bit_not() == -1` and, for a `U8`,
`5.bit_not() == 250`. `not x` on an integer is rejected, since `not`
takes a `Bool`.

```rig
sub main()
  a: U8 = 5
  s: I32 = 0
  b: U128 = 0
  print(a.bit_not(), s.bit_not(), b.bit_not(), not true)
```

```output
250 -1 340282366920938463463374607431768211455 false
```

```rig reject
sub main()
  x = 5
  print(not x)
```

```error
`not` takes a Bool; for the bitwise complement write `x.bit_not()`
```

The other methods of an integer's bits take no arguments and work on
its bit pattern, so a negative value counts as its two's complement.
`x.leading_zeros()`, `x.trailing_zeros()`, and `x.count_ones()` give
an `Int`: the zero bits above the highest set bit, the zero bits below
the lowest, and the set bits. For `0` both zero counts are the bit count of
its type, and `(-1).count_ones()` is 64. `x.swap_bytes()` reverses the
bytes, in the integer's own type. A value that is not an integer is
rejected.

```rig
sub main()
  m: U64 = 0x0000_0080_0000_8000
  b: I8 = -128
  z: U16 = 0
  print(m.trailing_zeros() / 8, m.leading_zeros(), m.count_ones())
  print(b.leading_zeros(), b.trailing_zeros(), b.count_ones())
  print(z.leading_zeros(), z.count_ones())
  w: U32 = 0x1234_5678
  print(w.swap_bytes() == 0x7856_3412)
```

```output
1 24 2
0 7 1
16 0
true
```

```rig reject
sub main()
  x = 1.5
  print(x.count_ones())
```

```error
type `Float` has no method `count_ones`
```

`==` and `!=` compare two values of the same type, by content. The
equatable types are numbers, `Bool`, `?String`, errors, and plain enums,
and, when everything they hold is equatable: optionals, where `none`
equals only `none` and a value compares with an optional as its value;
arrays and `[]T` slices, element by element; objects, field by field;
and payload enums, by variant and then payload. A variant literal,
`.red` or `.dot(at: p)`, takes its enum type from the other operand, on
either side. A bare `.variant` tests only which variant a value holds,
one with a payload too, so it compares with any enum, or optional of
one, whatever its payloads hold; so does the variant named with its
enum (`Shape.dot`), beside a value of that enum. A payload literal
compares the payload too, so the enum must have `==`. Floats compare as IEEE numbers wherever they are, so a
object holding a NaN is not equal to itself. A viewed operand (`?P`,
`!P`) compares as the value it reaches, and so does a view inside an
optional: `(?P)?` compares as a `P?`, with a `P`, a `P?`, `none`, or
another `(?P)?`, and `(?String)?` with any text or optional of text.
`==` calls a method `eq` only on a type whose header names `Eq`
([APIs](#apis)).

```rig
fun first(xs: ?List[Int]) -> (?Int)?
  if xs.len > 0
    return ?xs[0]
  none

sub main()
  xs = List[Int]([3])
  ys = List[Int]()
  print(first(xs) == 3, first(ys) != 3, first(ys) == none, first(xs) == first(xs))
```

```output
true true true true
```

A handle `*T` or `~T` has no `==`, since it could compare identity or
content; nor does a function or closure, a List, Cell, or Signal, a
object that declares `drop`, or an object or payload that holds a `?T`,
`!T`, or slice. Neither does a type that holds one of these, and the
diagnostic names the field that does. Two handles' contents compare
through views: `?a == ?b`.

Ordering comparisons (`<`, `<=`, `>`, `>=`) take two numbers, two
values of one plain enum, ordered by their variants' values
([Enums](#enums)), or two `?String` values or two `[]U8` slices,
ordered by their bytes: the first byte that differs decides, and a
prefix sorts before the longer string. Objects, enums with payload
variants, and other slices have no ordering.

```rig
obj Point
  x: Int
  y: Int

enum Shape
  dot(at: Point)
  empty

sub main()
  a = Point(x: 1, y: 2)
  b = Point(x: 1, y: 2)
  s: Shape = .dot(at: a)
  found: Point? = none
  maybe: Point? = b
  print(a == b, s == .dot(at: Point(x: 2, y: 1)), found == none, [a] == [b], a == maybe)
  print("abc" < "abd", "ab" < "abc", "b" <= "a", "Zoo" < "apple")
```

```output
true false true true true
true true false true
```

```rig reject
obj Node
  n: Int

obj Link
  id: Int
  to: *Node

sub main()
  a = Link(id: 1, to: *Node(n: 1))
  print(a == a, a < a)
```

```error
`==` is not defined for `Link`: field `to` is a handle `*Node`, which could compare by identity or by content
operator `<` orders values of one type that provides `Ord`, and `Link` cannot be ordered; name `Ord` on its header: `obj Link: Ord`
```

```rig
obj Node
  n: Int

enum Slot
  held(to: *Node)
  empty

sub main()
  s: Slot = .held(to: *Node(n: 1))
  print(s == .empty, s != .empty)
```

```output
false true
```

```rig reject
obj Node
  n: Int

enum Slot
  held(to: *Node)
  empty

sub main()
  s: Slot = .empty
  print(s == .held(to: *Node(n: 1)))
```

```error
`==` is not defined for `Slot`: field `held.to` is a handle `*Node`
```

`x.hash()` is a `U64` computed from a value's content, on exactly the
types `==` compares less a `Float` and what holds one, since `==` calls
`0.0` and `-0.0` equal and a NaN equal to nothing (hash a float's bits,
`x.bits().hash()`). Values `==` calls equal hash equal: text hashes
its bytes whatever its type (`String`, `?String`, `Static`, or a boxed
String), an optional holding a value hashes as that value, an integer
as its value, and the rest by their parts, as `==` compares them. The
seed is fixed, so a value hashes the same in every run. `x.hash()` reads
`x` where it is, as `==` does. A method merely named `hash` is an
ordinary method, which `x.hash()` calls on that type; the built-in
`.hash()` of a type parameter's value, and a Map's, hash it by its
parts. A type gives `==` or hashing a meaning of its own by naming the
API on its header ([Own meanings](#own-meanings)). In a generic body,
`k.hash()` on a type parameter's value is checked at each instance, as
`==` is, or against its bounds ([Bounds](#bounds)). Map and Set ([docs/STD.md](docs/STD.md#map-and-set))
key on it.

```rig
obj P
  x: Int
  name: String

sub main()
  a = P(x: 1, name: String("q"))
  b = P(x: 1, name: String("q"))
  t = String("q")
  print(a == b, a.hash() == b.hash(), t.hash() == "q".hash())
```

```output
true true true
```

```rig reject
obj Reading
  at: Int
  value: Float

sub main()
  r = Reading(at: 1, value: 2.5)
  print(r.hash())
```

```error
`.hash()` does not take a `Reading`: field `value` is a `Float`
```

`and`, `or`, and `not` take `Bool`s, and `and` and `or` short-circuit:
the right side runs only when the left does not decide. The spellings
`&&` and `||` are rejected with a hint. Prefix `!` always makes a write view, never
negation, and is rejected wherever reading it as `not` would also
type-check ([§3](#objects)): a `!x` whose `Bool` value would be read (a
condition, an operand, a binding, an argument) is rejected. It is valid only where a
`!Bool` is expected, as for an argument to a `flag: !Bool` parameter.

`not` binds looser than a comparison and tighter than `and` and `or`:
`not a and b` is `(not a) and b`. Since `not a > b` could be read as
`(not a) > b`, a comparison directly under `not` is written in
parentheses, `not (a > b)`, or flipped: the diagnostic offers `a <= b`
where that means the same, for integers, plain enums, text, and any
`==` or `!=`, though not for a `Float`, which may be NaN.

```rig reject
sub main()
  done = false
  if !done
    print("working")
```

```error
`!` makes a write view; use `not` for negation
```

```rig
sub main()
  a = 7
  print(-7 / 2, -7 % 2, a & 3, a << 2, a ^ 1)
  print(not (a == 3), a > 3 and a < 10, false or true)
  print(1 if a > 5 else 2)
```

```output
-3 -1 3 28 6
true true true
1
```

```rig reject
obj Item
  qty: Int

sub main()
  it = Item(qty: 4)
  if not it.qty > 3
    print("few")
```

```error
write `it.qty <= 3`, or `not (it.qty > 3)`: `not` applies to the whole comparison
```

```rig reject
sub main()
  a = true
  b = a && false
```

```error
`&&` is not a Rig operator; use `and`
```

### Floats in order

Floats order as IEEE 754 says: a NaN is neither below, above, nor equal
to any float, itself included, so `<`, `<=`, `>`, `>=`, and `==` beside
a NaN are false. So a float provides no `Ord` ([Bounds](#bounds)), as
it provides no `Hash`, and as Rust's floats are `PartialOrd` and not
`Ord`: `<` cannot sort floats, and `order` would have no answer for a
NaN. A bound `T: Ord` (`!xs.sort()`), an `obj` or `enum`
whose header names `Ord` with a float field, a float's `x.order(?y)`,
and `<` on an optional, an array, or a slice of floats are rejected,
with the fix. The built-in functions `max(a, b)`, `min(a, b)`, and
`clamp(x, lo, hi)` ([Max, min, and clamp](#max-min-and-clamp)), and a
float's own method `x.total_order(?y)`, compare floats where a NaN must
have a place. `min(x, y)` and `max(x, y)` are the smaller and the larger,
where a NaN loses to a number (IEEE 754's minimumNumber and
maximumNumber), so neither depends on which side a NaN is on; of `0.0`
and `-0.0`, either may come back. `clamp(x, lo, hi)` is `lo` below
`lo`, `hi` above `hi`, and `x` otherwise, a NaN `x` included; it panics
when `hi < lo` or a bound is a NaN. `x.total_order(?y)` is the `Order`
of IEEE 754's totalOrder, Rust's `f64::total_cmp`, which places every
float: `-NaN`, `-inf`, the negative numbers, `-0.0`, `0.0`, the
positive numbers, `inf`, `NaN`. `Float.nan` is a positive NaN; one an
operation makes, `0.0 / 0.0`, may carry either sign, as the target
gives it. Floats that may hold a NaN sort by it, with the NaNs last:
`!xs.sort_with(|a, b| a.total_order(?b) == .less)`. All four take
floats of one type, `Float` or `F32`. A type that holds
a float orders by its own `order`, written with `total_order`
([Own meanings](#own-meanings)).

```rig
sub main()
  nan = Float.nan
  inf = Float.inf
  print(nan < 1.0, 1.0 < nan, nan == nan, min(2.5, nan), max(nan, -1.0), clamp(7.5, 0.0, 5.0))
  print(nan.total_order(?inf), (-0.0).total_order(?0.0), 1.0.total_order(?1.0))
  xs = [2.0, nan, -0.0, -inf, 0.0, 1.5]
  !xs.sort_with(|a, b| a.total_order(?b) == .less)
  print(xs)
```

```output
false false false 2.5 -1.0 5.0
.greater .less .equal
[-inf, -0.0, 0.0, 1.5, 2.0, nan]
```

```rig reject
obj Reading: Ord
  at: Int
  value: Float

sub main()
  print(Reading(at: 1, value: 0.5) < Reading(at: 2, value: 0.25))
```

```error
`Reading` names `Ord`, so it is ordered by its fields, but its field `value` is a `Float`, which cannot be ordered: a NaN is neither below nor above a number; order floats by `x.total_order(?y)`
```

```rig
obj Reading: Ord
  at: Int
  value: Float

  fun order(?@, other: ?Reading) -> Order
    @at.order(?other.at).then(@value.total_order(?other.value))

sub main()
  a = Reading(at: 1, value: Float.nan)
  b = Reading(at: 1, value: 0.25)
  print(a < b, b < a, a.order(?a))
```

```output
false true .equal
```

### Block expressions

`if` and `match` are expressions when their value is used: as a
function's last expression, a binding's value, or a `return` value.
Every branch must then produce a value of one type (a branch may also
leave with `return`), so an `if` needs an `else` and a `match` must
cover every value. The inline ternary `a if c else b` is the one-line
form. After `return` or `break`, an `if` is a guard, never a block:
a returned `if` is the function's last expression, or the ternary.
`return match` takes its arms below, since `match` has no guard form.

```rig
fun classify(x: Int) -> ?String
  if x > 0
    "positive"
  else if x < 0
    "negative"
  else
    "zero"

sub main()
  n = 5
  label = if n > 3
    doubled = n * 2
    doubled + 1
  else
    0
  print(classify(-2), label)
```

```output
negative 11
```

A value that may come from several places (an `if` or `match` value, a
`loop`'s `break` values, `a ?? b`, `e catch b`) is a *join*, and the
values that may reach it are its *leaves*. Where nothing gives the
join a type, its leaves' types meet: `T`, `?T`, and `!T` meet at `?T`
when `T` does not copy (in a generic body, a `T` not bound `Copy`) and
at `T` when it does, and `String`, `?String`, and `Static` meet at
`?String`. The join is then a read view, and a leaf a name holds is
read where it stands, as a bare argument is: with `a: ?P` and `b: P`,
`print((a if c else b).name)` needs no mark. Kept in a name, it needs
its one `?`, `k = ?(a if c else b).name`, or `+` for a value of its own
([§7](#views)); a binding whose every leaf is a read view written `?`
(`k = ?oi ?? ?0`) keeps the view as `k = ?(oi ?? 0)` does. Where the
place has a type, a literal leaf takes it: `x: String = s if c else
"lit"` makes the literal a `String`.

```rig
obj P
  name: String

sub show(a: ?P, c: Bool)
  b = P(name: String("bee"))
  print((a if c else b).name)
  k = ?(a if c else b).name
  print(k)

sub main()
  x = P(name: String("ay"))
  show(?x, true)
  show(?x, false)
```

```output
ay
ay
bee
bee
```

A block form takes the sigil before its keyword: `?if c`, `?match n`,
`?loop`, and `?$out: loop` are the block with `?` on each leaf, and
`+if c`, `+match n`, and `+loop` with `+` on each, a leaf of a nested
block or of a `break` to the loop included. A string literal among the
leaves of a `+` is a `String`, as the other leaves' clones are. `<` and
`!` go on each leaf.
A labeled loop takes the sigil after `=` or `return` only.

```rig
sub main()
  a = String("ay")
  b = String("bee")
  n = 1
  k = ?match n
    1 => a
    _ => b
  i = 0
  c = +loop
    i += 1
    break b if i > 2
  print(k, c)
```

```output
ay bee
```

A join kept where it cannot be gets one message, which names the
leaves an owner holds and offers only fixes that compile (test/hints.py
applies each one):

- A leaf an owner holds, kept with no `?`: `` `(a if c else b).name`
  may give `b.name`, which `b` owns: write `?(a if c else b).name` to
  view it or `+(a if c else b).name` to clone it ``. A leaf that is its
  own owner takes no clause (`` `(o ?? d)` may give `d` ``), a leaf
  reached through a write view is named so (`` may give `w.name`,
  through the write view `w` ``), and a type with no clone gets no
  clone half. A block form is named by its first line, and the `?` or
  `+` goes before it: `` `match n` may give `a` or `b`: write `?match n`
  to view it or `+match n` to clone it ``.
- Beside a value made there, no `?` is offered, since it would view a
  temporary: `` `(load(p) catch dflt)` may give `dflt`: write `catch
  <dflt` to move it or `catch +dflt` to clone it ``.
- A value made there kept as a view: `` `(cache.get(k) ?? load(k))` may
  give the new value `load(k)`, and a view of a value made here ends
  with the statement: write `+(cache.get(k) ?? load(k))` for a value of
  its own ``. On a block form the made arm stays and each other leaf is
  cloned (`` write `+a` in its arm ``); with no clone, `` …, and an `R`
  has no clone: use each where it is made, with `if cache.get(1) as c` …
  `else` … ``. The clone is offered only where the join is bound to a
  new name; where a call, an element, or a field keeps the view, the
  message says to bind `+(…)` to a name first and use a view of that
  name.
- A handle beside a view of what it holds is a type error,
  `` incompatible types `?P` and `?*P` ``. Where a field follows the
  join, the message goes on: `` `?h` views the handle, not the `P` it
  holds: view the field on each branch, `?(a.name if c else h.name)` ``;
  with no field (`?(a if c else h)`), it binds a view of the value first:
  `` bind a view of the `P` first, `v: ?P = ?h`, and give `v` in place
  of `h` ``.
- A name bound to a write view inside a branch (`w = !dp`) and given as
  that branch's value is written `?w` when the join is kept, since the
  join keeps a read view of it: `` a view of `w` is kept here, so it is
  written `?w` ``.
- A method that writes its self, called on a join of places:
  `` this `P` may be `a` or `b`, which a write view reaches only through
  each leaf: write `(!a if c else !b)` ``.

A ternary's condition binds names as an `if` condition does, with
`as` ([§12](#12-optionals)) and `matches`
([§12](#testing-a-pattern-matches)), joined by `and`, and they are
visible only in the value before `if`: not in the `else` value, and not
after the expression. The condition runs first, as in every
conditional, so `v.id if r.decl as v else 0` reads `v` before the
condition that binds it is written. Each binding is held as an `if`
holds it: the value inside a temporary is owned by the binding and
dropped after the value, `?a` and `!a` bind views, and `<a.f` takes the
value out of a field. A postfix guard binds no names.

```rig
obj Decl
  id: Int

enum Shape
  circle(r: Int)
  rect(w: Int, h: Int)
  point

fun find(k: Int) -> Decl?
  Decl(id: k * 10) if k > 0 else none

fun area(s: Shape) -> Int
  r * r if s matches .circle(r) else w * h if s matches .rect(:w, :h) else 0

sub main()
  d = find(4)
  print(v.id if d as v else 0, v.id if find(0) as v else 0)
  print(v.id if d as v and v.id > 50 else -1)
  print(area(.circle(r: 3)), area(.rect(w: 2, h: 5)), area(.point))
```

```output
40 0
-1
9 10 0
```

```rig reject
fun get(k: Int) -> Int?
  k if k > 0 else none

sub main()
  print(x if get(1) as x else x)
```

```error
use of unbound name `x`; the condition binds `x` only for what runs when it holds, not for `else`
```

A statement `<e` moves `e` nowhere, so what it takes is dropped now
([Drop](#drop)): `<x` drops the binding `x`, `<s.f` and `<v[i]` take an
optional field or element and drop it, leaving `none`, and `<mk()`
drops the value `mk()` makes. Where a value is expected, `<e` moves it
there: in an operand, an argument, a binding's value, a `return` or
`break` value, and on the last line of a `fun` or a closure (its value)
or of a branch or arm whose value is used. A
closure whose type returns nothing (from the parameter it is passed to,
or a typed binding) treats its last line as a statement, as a `sub`
does, so `<x` drops there and a value on it does nothing, which is
rejected. An untyped closure (`f = || ...`) takes its last line as its
value, and so does the last line of a branch that ends it, so it drops
there with `_ = <x`. A statement `<?x` or `<!x` moves a view nowhere, and a view
owns nothing to drop, so it does nothing, and is rejected. `-x` always
negates: a statement `-e` does nothing, and is rejected, with the drop
to write where `e` holds something `<e` drops: not a view parameter,
a closure's capture, or a `for` element that views a slot of the List it
walks, which `<` rejects.

```rig
obj F
  n: Int

  drop(!@)
    print("drop", @n)

obj S
  f: F?

sub main()
  s = S(f: F(n: 1))
  <s.f
  print(s.f == none)
```

```output
drop 1
true
```

```rig reject
sub main()
  v: List[Int] = List()
  -v
```

```error
to drop `v` now, write `<v`
```

A statement must have some use. An expression whose value is used (the
last line of a `fun`, a binding, an argument) may be anything, but one
whose value would be thrown away must do something: call, propagate
(`e!`, `e?`), or `catch`. A name, literal, field read, or view alone on
a line has no use and is rejected, and a function name alone is taken
for a forgotten call.

```rig
sub greet()
  print("hi")

fun pick() -> sub()
  greet

sub main()
  greet()
  say = pick()
  say()
```

```output
hi
hi
```

```rig reject
sub greet()
  print("hi")

sub main()
  greet
```

```error
`greet` is a function; call it with `greet()`
```

### Builtins

`$builtin(args)` calls a compiler builtin: the `$` touches its name, and
the name its `(`, which a builtin always takes. Rig's own work anywhere:
`$size(T)` and `$align(T)` are a type's size and alignment in bytes,
`$name(T)` is its name, `$plain(T)` is whether it is plain data
([Generic bodies](#generic-bodies)), and `$type(x)`, only as the
argument of one of these four, is the type of `x`. `$type` does not
run `x`, so `x` holds nothing that would run or change ownership: a
call, a move, a write view, a clone, a box or handle, a propagation, a
`catch`, or a `panic` in it is rejected. `$variants(T)` is the variants of a
plain enum ([§3](#enums)). A type argument is written as one is
in an expression (`List[Int]`, `?P`, `Int?`; a slice, array, or function
type through a `type` alias). A builtin computes a value and runs
nothing of its own, so one alone as a statement does nothing, and is
rejected.

```rig
obj P
  a: I32
  b: I64

sub main()
  x: I16 = 5
  print($size(I64), $align(P), $size($type(x)), $name(Int))
```

```output
8 8 2 Int
```

`$name(T)` is the type as Rig writes it, the spelling the diagnostics
print: `Int` (also for `I64`, the same type), `List[Int]`, `Int?`,
`?P`, `*P`, `fun(Int) -> Int!`. An alias is the type it names (`type
Byte = U8` gives `U8`), and another module's type is qualified the way
this module names that module (`geo.Point`, or `g.Point` after `use
geo as g`). In a generic body, a type parameter is named for each
instance, as the generic's module writes it:

```rig
obj Pair[A, B]
  a: A
  b: B

fun name[T]() -> ?String
  $name(T)

type Byte = U8

sub main()
  print($name(List[Int]), $name(Byte), name[Pair[Int, String]](), name[*Pair[U8, Bool]?]())
```

```output
List[Int] U8 Pair[Int, String] *Pair[U8, Bool]?
```

An instance is spelled as the printer spells that type, parentheses
included: `T?` with `T = Int?` is `(Int?)?`, and `*T` is `*(Int?)`. A
type parameter is named from the program's own type for it, where a
read view of a number is the number and a `[]U8` is the bytes a
`?String` is, so an instance that holds a view or a slice, but a
`?String`, cannot be named, and is rejected where it is made:

```rig reject
fun name[T](x: T) -> ?String
  $name(T)

sub main()
  n = 5
  v: (?Int)? = ?n
  print(name(v))
```

```error
`name[(?Int)?]` cannot use `T = (?Int)?`
```

`$embed(path)` gives a file's bytes as a `Static`, read when the
program is compiled. The path is a string literal, named from the
directory of the file that holds the call, with `/` between its names.
It may not be absolute, and may not leave the program's directory, the
one its root's imports are found in ([§1](#1-programs)), so a program
is the files under that directory, wherever it is copied, as a Zig
module is. The bytes are taken as they are: nothing in them is escaped
or read as Rig, and Zig builds them into the program, so a file of many
megabytes costs a build about what copying it costs. A `Static` is
text, which is UTF-8 ([§2](#2-types)), so the compiler reads the file
and rejects one that is not, naming the byte where it stops being
UTF-8, `$embed: "table.bin" is no text: text is UTF-8, and byte 0
(0xff) starts no rune`, unless the call is written where bytes go: as
the argument of a `[]U8` parameter (of a call that keeps no view of
it) or a branch of one at any depth, beside text or bytes
(`$embed("a") if c else ?xs`), as the argument of `extend_from_bytes`, which makes records of
the bytes and checks the values of their `Bool`s and enums
([List](#list)), or inside `raw`, where text may hold any bytes. `rig check` reads no other
file it embeds, and the program checks nothing
when it runs. A file that cannot be read, a directory, and a
file of 2 GiB or more are rejected where the call is written. A build
after the file's bytes change builds again. The call is a constant, so
a module constant may be one, but a compile-time function, which holds
no text, cannot make one. Its bytes are placed as the program is linked,
so a template that holds them is not fixed text, no module constant
compares them (`G == "x"`), and `print` writes them as the program runs.

```rig file=greeting.txt
hello
```

```rig
GREETING = $embed("greeting.txt")

fun first_line(s: Static) -> Static
  for i in 0..s.len
    return s[0..i] if s[i] == 10
  s

sub main()
  print(GREETING.len, first_line(GREETING), first_line($embed("greeting.txt")) == "hello")
```

```output
6 hello true
```

```rig reject
sub main()
  print($embed("../notes.txt"))
```

```error
$embed: "../notes.txt" leaves the program's directory
```

Every other builtin is Zig's, keeps its Zig name after Rig's `$`, and
works only inside a `raw` block ([§15](#15-raw-code-and-ffi)): the
casts `$bitCast`, `$intCast`, `$floatCast`, `$truncate`, `$trunc`,
`$floatFromInt`, and `$fromBackingInt`, and Zig's names for Rig's
four, `$sizeOf`, `$alignOf`, `$typeName`, and `$TypeOf`, which mean
what Rig's do, except that `$typeName(T)` is the name the emitted Zig
gives the type (`i64` for `Int`). Rig's names work inside `raw` too.
Outside it, Zig's name for one of Rig's is rejected, with the call to
write:

```rig reject
sub main()
  print($sizeOf(I64))
```

```error
write `$size(I64)`: Rig's builtin is `$size`; `$sizeOf`, Zig's name for it, works only inside `raw`
```

---

## 6. Control flow

The forms of each statement are in
[SYNTAX §10](docs/SYNTAX.md#10-statements-and-control-flow); this section
says what they do.

**Headers.** An `if` or `while` condition, a `match` guard, and the
subject of a `match` or `for` are each a statement of their own
([§7](#temporaries)). A bare place there is read where it is, `?` and
`!` make a view of it, and `<`, or a value made there, is taken
([§7](#reading)).

### if

Conditions must be `Bool`. `if e as name` tests an optional and binds
its value ([§12](#12-optionals)), and bindings join with `and`
([Joined bindings](#joined-bindings)).

### Guards

A simple statement (a call, a binding or assignment, a drop, `return`,
`break`, or `continue`) that ends with a guard, `if cond`, runs only
when `cond` holds. The guard covers the whole statement, a `catch`
handler included, and ends it: a deeper line after a guard is rejected
([SYNTAX §10](docs/SYNTAX.md#guards)).

### while

`while cond` repeats its block. `while cond : step` runs `step`, an
assignment or a call (which may propagate, `f()!`), after each
iteration (including after `continue`). `while e as x` repeats
while the optional `e` has a value. A jump in the condition or the step
(`?? break`, `catch continue`, [§12](#the-fallback-of-)) targets this
loop: `break` leaves it, `continue` in the condition runs the step and
tests again (so a step that reads a binding of the condition cannot be
paired with one, which would leave the binding unbound), and `continue`
in the step ends the step. A `while` gives no value, and its condition
is one that can end it: `while true` is rejected, with "write `loop`"
([loop](#loop)).

The step runs after the body, so a view it reads, whether the
condition binds it or a name declared before the loop holds it, is in
use through the body, and what it views stays limited until the step
([How long a view lasts](#how-long-a-view-lasts)):

```rig reject
fun all(v: ?List[Int]) -> ([]Int)?
  if v.len < 40
    return ?v[..]
  none

sub main()
  v: List[Int] = List()
  !v.push(1)
  k = 0
  while all(?v) as s: k += s[0]
    !v.push(2)
  print(k, v.len)
```

```error
cannot change `v` while a read view of it is still in use
```

### loop

`loop` repeats its block until a jump leaves it: a `break`, a `return`,
or a jump after `??` or `catch`. It has no condition, so it is the loop
that ends only where its body says, and the one loop that gives a value
([Loops as values](#loops-as-values)). A function may end with a `loop`
no `break` leaves, since it ends only by `return`.

```rig
fun first_power(n: Int, over: Int) -> Int
  p = 1
  loop
    p *= n
    if p > over
      return p

sub main()
  i = 0
  loop
    i += 1
    break if i == 3
  r = loop
    i += 1
    if i % 5 == 0
      break i
  print(i, r, first_power(2, 100))
```

```output
5 5 128
```

### for

`for x in source` walks an array, a slice, a `?String` (bytes), a
`List`, a Map or a Set (below), an iterator (below), or a range: `a..b` from `a` up to, not
including, `b`, or `a..=b` from `a` through `b`, which may be its
type's largest value (`for b in 0..=U8.max` runs 256 times); the
bounds have one integer type, the element's, and are evaluated once.

Two names are a key, then its value. `for i, x in xs` binds each
element's index and the element, of an array, a slice, a `?String`, or
a `List`; `for k, v in m` each key and value of a Map; and over an
iterator, a chain, or a Set, the first name counts the items from 0:
`for n, line in s.lines()`. A range has no key: its element is already
the position. A chain with a `zip` among its stages gives its two
items, in order: `for x, y in xs.zip(ys)`, and after a `filter` or a
`map` of the pair too. Over a chain of a Map's entries
(`m.filter(f)`), write one name, `for e in m.filter(f)`, and use
`e.key` and `e.value`; two names there are an error. Where a
loop written element first gives a binding the other's type, the error
says so. A `for` gives no value, and no loop
has an `else`: to act when nothing matched, test first (`if not
xs.any(f)`), or take a chain's result (`xs.find(f) ?? d`). A
source that is a place is walked where it stands: `for x in v`, as
`for x in ?v`, makes a read view of `v` for the whole loop ([§10](#list)),
so an element of plain data is a copy and any other element a view of
its slot (`?E`), which `x` names for use, or to keep where the header says
`?v` ([Names a header binds](#names-a-header-binds)). A value the source makes is taken: a List a call
returns is consumed, and an array made there whose elements move is
held for the loop, which owns its elements. A part of a value made
there (`mk().arr`) is walked in that value, which the loop holds until
it ends.

A `?` on such a part is rejected, also where the value copies: the loop
takes the value with no `?`, to the same meaning, and a `?` there keeps
no view past the loop. Write `for x in mk().arr`, or bind the value to a
name first to keep a view of an element. A `?` stays legal on a view a
call returns (`?first(?ls)`), on what a view reaches, and on a whole
value made there that copies (`?[1, 2]`).

```rig reject
obj Row
  arr: [3]Int

fun mk(n: Int) -> Row
  Row(arr: [n, n + 1, n + 2])

sub main()
  for x in mk(1).arr
    print(x)
  for x in ?mk(4).arr
    print(x)
```

```error
this `?` views a part of `mk(4)`, which the loop's header makes and no name holds: remove the `?`; to keep a view past the loop, bind `mk(4)` to a name first: `t = mk(4)`, then `for x in ?t.arr`
```

A List or an array that a shared handle holds (`h: *List[T]`,
`*Frozen[List[T]]`, `*[N]T`, or a view of one) is walked through the
handle: `for x in ?h`, or `for x in h`, reads each element where it
stands, as `?h` makes a view of the value the handle holds
([§9](#shared-handles)), which leaves `h` read-only. The handle is a binding, or a field or element of
one. Nothing is written or taken through it, so `for x in !h` and
`for x in <h` are rejected; a shared List that changes is a
`*Cell[List[T]]`.

```rig
fun total(f: *Frozen[List[Int]]) -> Int
  n = 0
  for x in ?f
    n += x
  n

sub main()
  v: List[String] = List()
  !v.push(String("ada"))
  !v.push(String("grace"))
  names = *<v
  for i, s in ?names
    print(i, s, s.len)
  f = *Frozen(List([1, 2, 3]))
  a = total(+f)&
  print(>a)
```

```output
0 ada 3
1 grace 5
6
```

`for 0..8` repeats its body 8 times: a range written there needs no
variable, in parentheses too. Any other loop names its variable, or
writes `_`: `for _ in xs` runs the body once per item and binds nothing,
with the sources, sigils, and checks of `for x in xs`. `for xs`,
`for !it`, and `for (0..8).reverse()` are errors, whose fix writes the
`_ in`. `it` is not special.

```rig
sub find(xs: ?[4]Int, target: Int)
  for i, x in xs
    if x == target
      print("found at", i)
      return
  print("not found")

sub main()
  total = 0
  for i in 0..5
    total += i
  print(total)
  xs = [3, 1, 4, 1]
  find(?xs, 4)
  find(?xs, 9)
```

```output
10
found at 2
not found
```

Loop bindings are immutable, and may not reuse a visible name. Two
source sigils change that:

- `for x in !xs` views each element of a `List` or array for writing:
  assigning `x` (or a field of it) writes the element in place, and a
  resource element that is replaced is dropped. `xs` must be a binding
  or a field of one, which no read view stands on: a binding that holds
  a read view (`out = ?a`) is written through no more than `!out` can
  make a write view of it.
- `for x in <v` consumes the List: each element is handed to `x`, which
  owns it for one iteration and may move it on. Elements a `break` or
  `return` leaves behind are dropped with the buffer, and `v` is moved.
  `v` must own the List: through a view, loop over `?v` or `!v`.

```rig
obj B
  n: Int

  drop(!@)
    print("drop", @n)

sub keep(b: *B)
  print("kept", b.n)

sub main()
  xs = [1, 2, 3]
  for x in !xs
    x *= 10
  print(xs)
  v: List[*B] = List()
  for i in 0..3
    !v.push(*B(n: i))
  for i, b in <v
    if i == 1
      keep(<b)
      continue
    print("saw", b.n)
  print("after")
```

```output
[10, 20, 30]
saw 0
drop 0
kept 1
drop 1
saw 2
drop 2
after
```

A sigil before a method call makes the view of the call's self, as before any call
([§3](#objects)): `for x in !b.items()` is `for x in (!b).items()`,
and `for x in ?b.each()` is `for x in (?b).each()`. The loop walks
what the call gives as its type says: a write view (`!List[T]`,
`![]T`) for writing, as `!xs` walks a place, a read view where it
stands, and a List made there is consumed. So `!` and `<` before a
source are the loop's mode only for a place, or a value the sigil
makes a view of whole (`!all(!xs)`, a call that is no method's).

```rig
obj Bag
  xs: List[Int]

  fun items(!@) -> !List[Int] from @
    !@xs

  fun drain(!@) -> List[Int]
    swap(!@xs, List())

sub main()
  b = Bag(xs: List([1, 2]))
  for x in !b.items()
    x *= 10
  for x in !b.drain()
    print(x)
  print(b.xs.len)
```

```output
10
20
0
```

A List source is a place, which the loop walks in place. A List of plain
data may also be a value made there (a call, or a branching value whose
every branch is made there), whose new List the loop consumes as `<v`
does. A branching value that may be a name's (`a if c else b`) is a
value, never a place, so walking it in place would make a view of it,
which is rejected ([§7](#views)): put the sigil on each branch,
`for e in ?a if c else ?b`.
A List whose elements move (a `List[String]`, a List of owners) is
walked in place where it outlives the loop's header: where a name holds
it, a field or element of one, where a view of places alone reaches it
(CORE §9), as a view a call returns does (`for x in first(?ls)` walks
`ls[0]`), or where the loop holds the value it is a part of
(`mk().items`), written with no sigil. Each name then views its element,
or copies it where a plain use copies.
A List a call makes (`names()`) is consumed, whatever its elements, a
type parameter's included: each name owns its element. It may move it on
(`<x`) and, where the element is an owner, change it in place
(`x.n = 9`), though no loop name is assigned anew. What it still has is
dropped at the end of its turn; `break`, `return`, and an error drop the
rest. A List a view of a value made there reaches (`first(?mk())`) is
bound to a name first:

```rig
obj H
  items: List[String]

fun names() -> List[String]
  v: List[String] = List()
  !v.push(String("ada"))
  !v.push(String("grace"))
  v

fun mk() -> H
  H(items: names())

sub main()
  kept: List[String] = List()
  for i, x in names()
    !x.append("!")
    print(i, x)
    !kept.push(<x)
  for t in mk().items
    print(t.len)
  print(kept)
```

```output
0 ada!
1 grace!
3
5
["ada!", "grace!"]
```

```rig reject
obj H
  items: List[String]

fun mk() -> H
  H(items: List())

fun first(h: ?H) -> ?List[String]
  ?h.items

sub main()
  a: List[Int] = List()
  b: List[Int] = List()
  for e in ?(a if a.len > 0 else b)
    print(e)
  for t in first(?mk())
    print(t)
```

```error
cannot make a view of `a if a.len > 0 else b`: it may be `a`, a value a name holds, which a view of the branching value would copy; put the sigil on each branch: `?a if a.len > 0 else ?b`
a loop over a List of `String` walks a List that a name holds, or a field or element of one; bind `mk()` to a name first: `t1 = mk()`, then `for t in first(?t1)`
```

An iterator is a value whose type declares `next(!@) -> T?`. A
`for` over one is the loop `while !it.next() as x`, so each `x` is
what `as` binds over the `T?` the call gives, the loop ends when `next`
gives `none`, and `break`, `continue`, and labels work as they do for a
`while`.
The loop advances the iterator where it stands, so the iterator must be
writable, and one a `break` leaves is there to resume. How the source is
written decides what the loop does with it:

| Source | The loop is |
|---|---|
| `!it`: a name, or a field path from one (`a.b`); a bare `it` is rejected | `while !it.next() as x` |
| `mk()`: a value made there | `h = mk()` held for the loop, then `while !h.next() as x`; `h` ends with the loop |
| `<it`: a name or field path the loop takes | `h = <it` held for the loop, then `while !h.next() as x`; `it` is moved |
| `?b.each()`, `!b.drain()`: a method call, whose sigil makes the view of its self as before any call | `h = ?b.each()` held for the loop, then `while !h.next() as x`; `b` stays read-only while the loop holds `h` |
| `?it` | rejected: reading an iterator cannot advance it |

A type with a `next` of another shape (`next(?@)`, one that takes
more than `@`, or one that gives no optional) is not an iterator, and
a `for` over it is rejected with the shape to write. An element
(`xs[i]`), whose index the body could change, is bound to a name first.
With two names, `for n, x in !it` counts the items it takes, from 0, as
a chain's loop does (below), and, as a chain does, holds `it` for the
whole loop: the body may not use `it` itself, as it may in `for x in
!it`. The `List`, array, slice, `?String`, and range sources
keep the meanings above. A type that is an iterator provides `Iter`,
the built-in API a bound names, `[I: Iter]`, whose `I.Item` is the `T`
its `next` gives: the loop and the bound decide it by one rule
([APIs](#apis)), and no header names it.

```rig
obj Count
  lo: Int
  hi: Int

  fun next(!@) -> Int?
    return none if @lo >= @hi
    @lo += 1
    @lo - 1

fun upto(n: Int) -> Count
  Count(lo: 0, hi: n)

sub main()
  c = upto(5)
  for n in !c
    break if n == 1
  for n in !c
    print("then", n)
  ws = "a bb ccc".words()
  first = loop
    w = !ws.next() ?? break "none"
    break w if w.len > 1
  print(first)
  for n in upto(2)
    print("made", n)
  for n in <c
    print("rest", n)
```

```output
then 2
then 3
then 4
bb
made 0
made 1
```

An iterator a method returns may view the value the method was called
on. `?b.each()` makes a read view of `b` for the call, as before any
call, so the loop holds the iterator and keeps `b` read-only while it
walks it:

```rig
obj Cur
  xs: ?List[Int]
  i: Int

  fun next(!@) -> Int?
    return none if @i >= @xs.len
    @i += 1
    @xs[@i - 1]

obj Bag
  xs: List[Int]

  fun each(?@) -> Cur from @
    Cur(xs: @xs, i: 0)

sub main()
  b = Bag(xs: List())
  !b.xs.push(4)
  !b.xs.push(5)
  for x in ?b.each()
    print(x)
  !b.xs.push(6)
  print(b.xs)
```

```output
4
5
[4, 5, 6]
```

```rig reject
obj Reads
  n: Int

  fun next(?@) -> Int?
    none

obj Count
  lo: Int

  fun next(!@) -> Int?
    none

sub main()
  r = Reads(n: 0)
  for x in r
    print(x)
  c = Count(lo: 0)
  for x in ?c
    print(x)
  for x in c
    print(x)
```

```error
cannot iterate over `Reads`: a `for` walks a type with `next(!@) -> T?`, but its `next` takes `?@`
`for x in ?c` would only read an iterator, which `next` cannot advance; write `for x in !c` to advance it in place
write `for x in !c`: the loop advances `c`
```

A Map or a Set is walked where it stands, read, in the order its keys
were first put in (a HashMap's or a HashSet's order is unspecified):
`for k, v in m` is the loop over the entries its `items()` gives, each
entry's key and value bound to `k` and `v`, read views of them. One
name binds each entry, an `Item` whose `key` and `value` are those
views; a Set gives each member, and with two names counts them. A loop
writes no entry and takes none: `for k, v in !m` and `for k, v in <m`
are rejected, and so is a Map made where it stands, which is bound to a
name first. A loop over `?m.items()` itself is written over `m`.

```rig
sub main()
  ages = Map[String, Int]()
  !ages.put(String("ann"), 31)
  !ages.put(String("bo"), 27)
  for name, age in ages
    print(name, age)
  for e in ages
    print(e.key.len + e.value)
  seen = Set[Int]()
  !seen.add(7)
  !seen.add(3)
  for n, x in seen
    print(n, x)
```

```output
ann 31
bo 27
34
29
0 7
1 3
```

### Chains

A chain is a `for` loop written as calls: stages on any `for` source
(a List, an array, a slice, a range, a Map or a Set, whose items are
its entries or members, or an iterator), ended by a
consumer, or used as a `for` loop's source. It is the loop it means,
checked and emitted as that loop, so it costs what the loop costs: no
allocation but `collect`'s, and each function a stage takes is called
directly. A type's own method of the same name, or its own field that
holds a function, is called instead, also where more of a chain follows:
`(!it).take(1).sum()` calls the `take` that `it`'s type declares, and sums
what it gives. A field that holds anything else leaves the chain's word.
In a function over `[I: Iter]`, only what `Iter` says of `I` is known, so
`(!it).take(1)` there is the chain's word for every `I`, one with a
`take` of its own too.
Where an addition or an API's default gives the name, the call is an
error ([APIs](#apis)).

| Stage | Gives each item |
|---|---|
| `reverse()` | of the source, from its last to its first; a chain's first stage only |
| `filter(f)` | `x` where `f(x)` holds |
| `map(f)` | `f(x)` |
| `take(n)`, `skip(n)` | the first `n`, or all but them |
| `zip(ys)` | `x, y`, until either source ends; one `zip` a chain |

| Consumer | Result |
|---|---|
| `count()`, `sum()` | how many items; their sum, `0` when there are none |
| `any(f)`, `all(f)` | a `Bool`, stopping at the first item that decides |
| `find(f)` | the first item `f` passes, or `none` |
| `min()`, `max()`, `min_by(key)`, `max_by(key)` | the smallest or largest item, or `none`; `min` keeps the first of equal items and `max` the last, as Rust's do |
| `reduce(start, f)` | as `xs.reduce` |
| `collect()` | a new `List` of the items, the chain's one allocation |

Each item is what the source's `for` gives: a copy of plain data, else a
view, which keeps the source read-only while a result that is one lives. A
stage after `zip` passes its function two values, of
which it may take the first alone; `sum`, `min`, `max`, `min_by`,
`max_by`, and `collect` take one value per item, so a `map` makes one
of each pair first, and `min_by`'s key takes that value alone. Each
function a chain takes is bound once, before the loop, so a capture
holds for the whole chain; a function that can fail is rejected for
now. `take` stops before the item it does not need, so a chain on an
iterator pulls no item past it. An iterator in a place advances, so a
chain takes a write view of it, `!it.map(f).sum()`; a call whose result
views its self takes a read view, `m.keys().count()`, written `?` where
the chain's result keeps it. A chain is
checked stage by stage before it becomes its loop, so an error names
the stage and the items it meets: `` `sum` adds numbers, and these items
are `String`s ``, `` `filter`'s function gives a `Bool` ``.

A consumer that gives items (`collect`, `find`, `min`, `max`,
`min_by`, `max_by`) gives what the source's `for` gives, views of
elements that are not plain data, and copies none: its result keeps
the source read-only while it lives. Bound to a name or returned, it
is written with the sigil, `vs = ?names.filter(f).collect()`, as any
call whose result keeps its argument limited is ([§7](#views)); used
within its statement, `print(names.find(f) ?? "")`, it views unmarked.
`.map(|x| +x).collect()` collects copies, which keep nothing limited.
In a `for` header, a sigil before a chain makes a view of its source as
it does of a method call's self (`for x in !xs.filter(f)` walks
`(!xs).filter(f)`); one that reaches no place does nothing and is
rejected, and a `<` is written on the source it takes,
`(<xs).filter(f)`.

`reverse()` walks its source from the last item to the first, and leaves
it as it is: `for x in xs.reverse()`, `(0..n).reverse()`. The source has
two ends, a List, an array, a slice, or a range, and `reverse` comes
first, so every later stage and consumer takes the items in that order:
`take(2)` gives the last two, `find` finds the last that passes, and the
count of `for i, x in xs.reverse()` runs from 0. It is the loop that
counts down, and costs what one written by hand does; a range may start
or end at its type's limit, `(0..=U8.max).reverse()`. A Map, a Set, and an
iterator are walked one way: collect them first,
`s.lines().collect().reverse()`. A range is written in parentheses, since
`0..n.reverse()` reverses `n`. `!xs.reverse()` is the List's own method,
which reverses it in place and gives nothing to loop over
([§10](#list)).

```rig
sub main()
  xs = List([1, 2, 3, 4])
  for i, x in xs.reverse().take(2)
    print(i, x)
  print((0..4).reverse().collect(), xs.reverse().find(|x| x < 3) ?? 0)
  !xs.reverse()
  print(xs)
```

```output
0 4
1 3
[3, 2, 1, 0] 2
[4, 3, 2, 1]
```

A chain is not a value: bound, passed, or returned without a consumer,
it is rejected with the ways to end it, and so is a chain on a line of its
own, which nothing uses. A chain has at most 64
stages. `for x in xs.filter(f)` is a loop whose body runs for each
item the stages pass; its `break` and `continue` are its own. With two
names, `for i, x in xs.filter(f)`, the first counts the items that
reach the body, from 0; `enumerate` is no stage.

```rig
obj P
  name: String
  age: Int

sub main()
  xs = List[Int]([3, 8, 1, 9, 4, 7])
  print(xs.filter(|x| x > 3).map(|x| x * 10).take(2).collect(), xs.filter(|x| x % 2 == 1).count())
  print((1..10).filter(|i| i % 3 == 0).sum(), xs.any(|x| x == 9), xs.find(|x| x > 5) ?? -1)
  ps = List[P]()
  !ps.push(P(name: String("ann"), age: 30))
  !ps.push(P(name: String("bo"), age: 20))
  !ps.push(P(name: String("cy"), age: 20))
  young = ?ps.min_by(|p| p.age) ?? return
  old = ?ps.max_by(|p| p.age) ?? return
  print(young.name, old.name)
  for i, p in ps.filter(|p| p.age > 15)
    print(i, p.name)
```

```output
[80, 90] 4
18 true 8
bo ann
0 ann
1 bo
2 cy
```

### Labels, break, and continue

A loop may be labeled `$name:`; `break $name` and `continue $name` then
refer to it from an inner loop. A `match` or `raw` statement may be
labeled too, and `break $name` leaves it. A label on a line of its own
names the indented block under it, which `break $name` leaves; no
`continue` names a block, and a `break` leaving one carries no value.
No other statement takes a label, since no jump could use it, and none
takes two. A jump after `??` or `catch`
may name a label too ([§12](#the-fallback-of-)), also in a `while`
header (`while more() ?? break $outer : i += 1`). A label may repeat an
enclosing one's name; the innermost is meant. A `for` source is
evaluated before its loop is entered, so a jump in it (`for j in
0..(n ?? break v)`) leaves or continues the loop around that `for`, and
a `break` value there is that loop's value.

```rig
sub main()
  grid = [[1, 2], [3, 4]]
  $rows: for row in grid
    for x in row
      continue $rows if x == 2
      print(x)
  $check:
    for row in grid
      if row[0] == 3
        print("found")
        break $check
    print("missing")
```

```output
1
3
4
found
```

A label is `$` and a name, which the `$` touches. Where it is declared
the `:` touches the name too (`$outer:`), and it stands before a
statement that starts a line (or another label), alone on a line over
the block it names, or before the `loop` a binding or `return` takes
(`r = $found: loop`); the statement after `=>`, `defer`, or
`errdefer` takes none. After `break` or `continue` it is written with
no `:` (`break $outer`). `$name(...)`, with the `(` touching the name,
is a builtin call ([Builtins](#builtins)) instead, after a jump too:
`break $outer (x)` leaves `outer` with the value `(x)`, and `break
$size(T)` leaves the innermost loop with the value `$size(T)`. A jump's
value stands apart from its label (`break $outer -1`, not `break
$outer-1`). A keyword is not a label name.

```rig reject
sub main()
  n = 3
  $done: if n > 1
    print(n)
```

```error
a label names a loop, `match`, or `raw` block that `break` or `continue` can leave, or, on a line of its own, the block under it; `$done` cannot label an `if`
```

### Loops as values

`loop` is the one loop that gives a value. A `loop` that `break` leaves
with a value (`break v`, or `break $name v` from an inner loop) is an
expression, whose value is the value of the `break` that leaves it: it
ends only by a jump, so its value is always defined. Every `break`
leaving it carries a value, and they meet in one type. A `break` value
is consumed like a returned value: a name the loop declares moves out
bare (`break x`), since its scope ends with the move, an owning name
from outside the loop is moved with `<x`, and a view may not outlive
what it views. The value must be used; a `loop` used as a statement
takes plain `break`s.

A labeled `loop` is a value too, where a binding or `return` takes it:
`r = $found: loop`, which a `break $found v` from an inner `for` leaves,
is the search a loop's value is for.

A `for` or `while` only repeats: it gives no value, and a `break` in one
carries none. A search that gives a value is a chain
(`xs.find(f) ?? d`, [Chains](#chains)), `xs.index_of(x)` ([List](#list)), a function
that returns from its loop, or a `loop`.

```rig
fun make(n: Int) -> List[Int]
  loop
    v: List[Int] = List()
    for k in 0..n
      !v.push(k)
    break v

sub main()
  xs = [4, 7, 9]
  i = 0
  first_odd = loop
    if i == xs.len
      break -1
    if xs[i] % 2 == 1
      break xs[i]
    i += 1
  ys = List[Int]([2, 9, 4])
  big = $found: loop
    for y in ys
      break $found y if y > 5
    break $found -1
  print(first_odd, make(3).len, big)
```

```output
7 3 9
```

```rig reject
sub main()
  xs = [1, 2]
  r = for x in xs
    print(x)
  print(r)
```

```error
a `for` or `while` loop gives no value; use `loop` with `break v`, a chain such as `xs.find(f) ?? d`, or `return` from a function
```

### match

`match` runs the first arm whose pattern matches, and no other. It works
on enums, integers, `Bool`, symbols ([Symbols](#symbols)), error
values (`catch |err|`,
[§13](#naming-the-error)), text, and, by slice patterns, slices,
arrays, and Lists ([Slice patterns](#slice-patterns)); [SYNTAX §12](docs/SYNTAX.md#12-patterns) lists
the patterns. A range pattern's bounds are constants. Every match must
cover every value, whether its value is used
or it is a statement: its arms name every variant or value, or a
catch-all (`_`, or a name that binds) covers the rest. Duplicate and unreachable
arms are rejected. An arm with no work to do is `_ => pass`
([pass](#pass)).

An arm is `pattern => body`: its body is a statement on the arm's line,
or a block indented below it, and either way its pattern, and its
guard if it has one, ends with `=>`. An arm without `=>` is rejected:
"an arm takes `=>` after its pattern: write `.plus =>`".

```rig
enum Op
  plus
  minus

fun apply(o: Op, a: Int, b: Int) -> Int
  match o
    .plus => a + b
    .minus =>
      d = a - b
      max(d, 0)

sub main()
  print(apply(.plus, 5, 3), apply(.minus, 3, 5))
```

```output
8 0
```

A guard `if cond` after a pattern is a `Bool` that may read the
pattern's bindings; when it is false, the later arms are tried, as if
the arm's pattern had not matched. A guard changes nothing it matches:
it moves nothing, and makes a write view of neither the matched value
nor a binding of the arm (as Rust's guards do not). A guarded arm covers none
of its values: a later arm may repeat its pattern, and
the match still needs arms for them. Alternatives
are literals, ranges, variants, or slice patterns, listed without parentheses (`.a, .b
=>`, `[], [_] =>`), and none may be a catch-all. They bind names only when every one
binds the same names, each with one type (`.failed(code: c), .timed_out(c)
=> report(c)`); otherwise none binds. Alternatives match
different values: two of one variant test its optional fields apart
(`.ready(_?), .ready(none)`), and bind each name to one field.
Alternatives of an error bind none.

```rig
enum Shape
  circle(r: Int)
  square(s: Int)
  point

fun describe(s: Shape) -> ?String
  match s
    .circle(r) if r > 10 => "big circle"
    .circle, .square => "small shape"
    .point => "point"

sub main()
  print(describe(.circle(r: 20)), describe(.square(s: 1)), describe(.point))
  match 4
    1, 2, 3 => print("low")
    n if n % 2 == 0 => print("even", n)
    _ => print("other")
```

```output
big circle small shape point
even 4
```

A pattern binds a variant's fields by name, any of them, in any order:
`:w` binds the field `w` under its own name, and `w: width` binds it as
`width`, the field on the left as in a constructor's `w: 1`. A variant
with one field also binds it by position, under any name: `.circle(r)`,
`.circle(radius)`, and `.circle(:r)` are one pattern. A field a pattern
leaves out is not bound: it stays with the subject, or under `match <e`
it is dropped at the end of the arm. Inside the parentheses `:x` always
names a field, never a symbol. Each idea has one spelling, and the
others are rejected, each with that spelling in the message:

- binding a variant of several fields by position, which a change to
  the order of its fields would silently rebind: `.rect(w, h)` is
  `.rect(:w, :h)`, and `.rect(h, w)` is `.rect(w: h, h: w)`;
- `w: w`, which is `:w`, and `w: w?`, which is `:w?`;
- a pattern that binds and tests nothing: `.rect(_, _)`, `.circle(_)`,
  `.rect(w: _)`, and `.dot()` are `.rect`, `.circle`, and `.dot`, and a
  field bound as `_` beside others is left out.

`_?` and `none` test a field ([§12](#testing-a-pattern-matches)), so they
stay: `.ready(_?)`, `.got(value: none)`.

```rig
enum Shape
  rect(w: Int, h: Int, label: String)
  point

sub main()
  s: Shape = .rect(w: 3, h: 4, label: String("box"))
  match s
    .rect(h: tall) if tall > 3 => print("tall", tall)
    .rect(:w, :h) => print(w * h)
    .point => pass
  match !s
    .rect(label: l, :w) =>
      w = 30
      l = String("wide")
    .point => pass
  match <s
    .rect(label: l) => print(l)
    .point => pass
```

```output
tall 4
wide
```

```rig reject
enum Shape
  rect(w: Int, h: Int)

sub main()
  match Shape.rect(w: 1, h: 2)
    .rect(w, h) => print(w, h)
```

```error
`rect` has 2 fields; bind them by name: `.rect(:w, :h)`
```

```rig reject
enum Shape
  rect(w: Int, h: Int)
  point

sub main()
  s = Shape.rect(w: 1, h: 2)
  print(s matches .rect(_, _))
```

```error
`.rect(_, _)` binds nothing: write `.rect`
```

A field's value is tested where a name would bind it, by the pattern
a `match` on the field would take: a literal, an enum value, a symbol,
a range, or a module constant's name (`.bad_char(at: 2)`,
`.paint(color: .red)`, `.tag(kind: :red)`, `.run(pri: 0..3)`,
`.circle(K)`), by name or, in a variant of one field, by position
(`.circle(0)`). A symbol follows the field's name, since `:w`
alone names a field. The field is of a type `match` takes, an integer,
a `Bool`, a `Symbol`, text, or an enum, and not optional; any other is
compared in a guard. The arm runs only when each field it tests holds
its value, and, as a guarded arm, it covers none of its variant: a
later arm or `_` covers the variant even when the arms test every value
a field may hold. An arm that follows arms covering its variant never
runs, nor does one that matches only values an earlier unguarded arm
that tests fields matches (`.circle(5)` after `.circle(0..10)`), and
alternatives that test a field apart match different values
(`.circle(1), .circle(2)`). A variant with fields inside a payload
(`.a(s: .circle(r))`) is not a pattern yet: bind the field and match it.

```rig
error CalcError
  bad_char(at: Int)
  empty

enum Shape
  circle(r: Int)
  rect(w: Int, h: Int)

fun size(s: Shape) -> ?String
  match s
    .circle(0) => "dot"
    .circle(1), .circle(2) => "small"
    .rect(w: 0..=2, :h) if h <= 2 => "small"
    .circle, .rect => "large"

fun parse(s: ?String) -> Int!
  return CalcError.empty if s.len == 0
  for i in 0..s.len
    c = s[i]
    return CalcError.bad_char(at: i) if c == '$'
  s.len

sub main()
  print(size(.circle(r: 0)), size(.circle(r: 2)), size(.rect(w: 1, h: 1)), size(.rect(w: 3, h: 1)))
  _ = parse("7 $ 2") catch |e| print(e matches .bad_char(at: 2))
```

```output
dot small small large
true
```

```rig reject
enum Job
  run(id: Int, pri: Int)
  idle

fun label(j: Job) -> Int
  match j
    .run(pri: 0) => 0
    .idle => 1

sub main()
  print(label(.idle))
```

```error
`match` is not exhaustive: it misses `.run` (its arm tests a field's value)
```

A range pattern `lo..hi` is half-open like the range it is written as,
so `0..10` matches 0 through 9, and its end may be one past the type's
largest value: `100..256` covers the rest of a `U8`. An inclusive
pattern `lo..=hi` matches through `hi`, a value of the subject's type:
`200..=255` covers the top of a `U8`.

```rig
fun size(n: U8) -> ?String
  match n
    0..10 => "small"
    10..200 => "medium"
    200..=255 => "large"

sub main()
  print(size(5), size(42), size(200))
  match 7
    1 => print("one")
    other => print("something else:", other)
```

```output
small medium large
something else: 7
```

A string pattern, `"/"` or `'/'`, matches text with the same bytes.
The subject is text: a `String`, a `?String`, a `Static`, or a String a
box or handle holds. No set of strings covers every text, so a match on
text needs `_`, or a name that binds the rest as a catch-all binds any
subject. A string an earlier arm matches is reported, however it is
written. The arms test their strings in order, each by its bytes.

```rig
fun route(path: ?String) -> ?String
  match path
    "/" => "home"
    "/hits", "/stats" => "counter"
    p if p.len > 12 => "too long"
    _ => "not found"

sub main()
  print(route("/"), route("/stats"), route("/nope"))
  print(route("/a/long/path/here"))
```

```output
home counter not found
too long
```

```rig reject
fun route(path: ?String) -> Int
  match path
    "/" => 1
    "/hits" => 2

sub main()
  print(route("/"))
```

```error
`match` on text is not exhaustive without `_ =>`
```

#### Slice patterns

A slice pattern matches a slice `[]T` or `![]T`, an array `[N]T`, or a
`List[T]` (its elements, as `for` walks them) by its length, and binds
its elements. Inside `[ ]`, separated by commas, each element is a name,
which binds the element there, or `_`; and at most one rest, anywhere,
spans the elements the others leave: `..rest` binds them (always a new
name, never a constant), and `..` leaves them unbound. `[]` matches
length 0, `[a, b]` length 2, and `[first, ..rest]`, `[..init, last]`,
and `[first, .., last]` every length of at least the elements they
name. No element is tested in the pattern: test one in a guard,
`[x, ..rest] if x > 0 =>`. Text is no subject: a `?String` is matched by
strings.

The subject is read where it stands, as `?xs`, never copied, and takes
a `match`'s sigils ([match](#match)), which set how every name is
bound:

| Subject | Element | Rest |
|---|---|---|
| `match xs`, `match ?xs` | a copy of plain data, a read view `?T` of anything else | a `[]T`, as `?xs[1..]` is |
| `match !xs`, or a subject that makes a write view (`match !xs if c else !ys`) | a write view `!T` | a `![]T`, as `!xs[1..]` is |

When the match writes, a pattern binds one name, an element or the rest: a
write view of an element covers its whole array or List
([CORE](docs/CORE.md), sentence 5), so two would write `xs` twice.
`match <xs` with a slice pattern is rejected: take what you need with
`!xs.pop()`, or match `?xs`. While a binding is in use the subject is
read-only, and under `match !xs` unusable, as for any `match`.

Coverage is by lengths alone: an arm of `n` names covers length `n`,
and one of `k` names and a rest every length from `k`; `[]` and
`[_, ..]` together cover every length. An arm whose lengths the
unguarded arms before it cover never runs, and is rejected; so is an
arm of another length than an array's `N`. A generic `N` is any
length, as a slice's is, so an arm one instance never reaches is no
error (`[] => 0` and `[x, ..] => x` serve every `N`); a match with no
`_` is checked at each instance, and one whose `N` no arm matches is
rejected where it is made. An alternative whose lengths the arms before
it cover never matches, and alternatives match different lengths. A
name is bound once in a pattern. A match that misses a
length names the least one. Alternatives of slice patterns bind no
names, and `matches` takes a slice pattern as it takes any
([§12](#testing-a-pattern-matches)).

```rig
obj Item
  weight: Int
  value: Int

fun best(items: []Item, room: Int) -> Int
  match items
    [] => 0
    [item, ..rest] =>
      skip = best(rest, room)
      return skip if item.weight > room
      max(skip, item.value + best(rest, room - item.weight))

sub ends(xs: []Int)
  match xs
    [] => print("empty")
    [only] => print("one", only)
    [first, .., last] => print(first, "to", last)

sub main()
  items = [Item(weight: 1, value: 1), Item(weight: 3, value: 4), Item(weight: 4, value: 5), Item(weight: 5, value: 7)]
  print(best(?items[..], 7))
  a = [3, 5, 8]
  ends(?a[..1])
  ends(?a[..])
  match !a
    [.., last] => last = 13
  print(a)
```

```output
9
one 3
3 to 8
[3, 5, 13]
```

A pattern is a length test, then reads at indexes the test proved
(with no bounds check of their own), and one slice for the rest:

```rig fragment
match xs                       # if xs.len == 0
  [] => A                      #   A
  [x, ..rest] => B             # else (xs.len >= 1)
                               #   x = xs[0]       (a copy, or ?xs[0])
                               #   rest = ?xs[1..]
                               #   B
```

`[..]` and `[.._]` match everything and bind nothing (write `_`),
`[..rest]` is the whole subject (write `rest`), and `.._` binds nothing
(write `..`); each is rejected with that spelling, as are a second rest,
a rest outside `[ ]`, and `[x ..rest]`, a missing comma.

```rig reject
sub main()
  xs = [1, 2]
  match !xs
    [first, ..rest] => first = 3
```

```error
under `match !xs` a slice pattern binds one name
```

One arm that falls to `else`, or a test that is a `Bool`, is written
with `matches`: `if s matches .circle(r)`
([§12](#testing-a-pattern-matches)).

A module constant's name, `NAME` or `m.NAME`, is a pattern when its
value is an integer, a `Bool`, or an enum value that Rig knows when it
checks the program. It compares with that value and binds nothing, and
it covers that value as its literal would: an arm that repeats a
literal, a range, or a variant it covers is reported. Its type is the
subject's, as a literal's would be. Any other constant (a float, a
string, an array, an error, or a value the target sets) is compared in
a guard instead: `x if x == LIMIT =>`. A local made with `new` hides
the constant here as anywhere: the name binds, and shadows that local.
The same holds for a field's value in a payload, by the constant's bare
name: `.circle(K)` and `.circle(r: K)` test the field against `K`'s
value, while `.circle(:K)` names the field `K`.

```rig
enum Color
  red
  green

ESC: U8 = 0x1B
WARM = Color.red

fun kind(c: U8) -> ?String
  match c
    ESC => "escape"
    0x20..0x7F => "printable"
    _ => "other"

fun hue(c: Color) -> ?String
  match c
    WARM => "warm"
    .green => "cool"

sub main()
  print(kind(0x1B), kind(0x41), hue(.red))
```

```output
escape printable warm
```

```rig
enum Shape
  circle(r: Int)
  dot

K = 2

fun size(s: Shape) -> ?String
  match s
    .circle(K) => "k"
    .circle(r: 0) => "zero"
    _ => "other"

sub main()
  print(size(.circle(r: 2)), size(.circle(r: 3)), Shape.circle(r: 2) matches .circle(r: K))
```

```output
k other true
```

```rig reject
ESC = 0x1B

fun kind(c: U8) -> Int
  match c
    ESC => 1
    _ => 0

sub main()
  print(kind(0x1B))
```

```error
type mismatch: expected `U8`, got `Int`
```

The subject takes the sigil of what the arms do with it, as a `for`
source and `if … as` do:

| Subject | Payload bindings |
|---|---|
| `match e`, `match ?e` | read the fields: a copy of plain data, a read view of anything else |
| `match !e` | write views of the fields: assigning one writes the field in place |
| `match <e` | own the fields: `e` is consumed, and what an arm does not move on is dropped at the end of the arm |

A bare `match e` of a place only reads it, and its bindings are for use
([Names a header binds](#names-a-header-binds)); under `match ?e` they
are read views of it: `y = <s` moves that view (Core §2 sentence 2), and
`e` stays read-only while `y` is in use. A payload taken where an owner
goes takes `match <e`. So does a match of a view a call
returns, of a branching value, or of a field or element of either. A call's result is taken, as
`match <e` would take it ([§7](#temporaries)): `match make()` owns its
payloads. A binding of `match <e`
owns what it binds: a resource it holds may be written and given a
write view. A `Bool` is not matched with `!`: `match !flag` reads as
negation and is rejected, as `!flag` is anywhere a `!Bool` is not
expected. `match !e` needs a place that may be
written, as `!e` does, and while one of its bindings is in use `e` is
unusable; `y = <s` moves the binding's view into `y`, which then limits
`e` as the binding did, until `y`'s last use. `swap(!s, none)` takes the
value out of an optional payload. `match <e` needs a value `e` owns, not a view. A
boxed enum is matched where the box holds it, `match b` (as `match ?b`)
or `match !b` ([§10](#boxes-t)), and so is the value a handle holds,
`match h`, which reads it. A write view the subject makes, a call's
result (`match get(!h)`) or a branch whose every leaf is a write view,
a call's result, or a write view taken with `<w`
(`match (!a if c else !b)`, `match optw(!e) ?? !d`), is
passed on, as `if … as` passes one on: its bindings write, as under
`match !e`. A branch is a value, never a place, so a header that reads
one where it stands makes a view of it there: a subject that branches,
or a path through one (`match (a if c else b)` of `!E` names,
`for x in (a if c else b).v` of objects that own a List), is viewed by
its sigil or, bare, as a read view, and a leaf a name holds is
rejected, for `match`, `if … as`, and `for` alike: put the sigil on
each leaf, `?a` to read or `!a` to write. A bare subject the header
copies (plain data) or a branch of read views is read as a value. A
part of a branch of write views is matched to write once the branch
has a name: `t = (!a if c else !b)`,
then `match !t.e`. Any other read match never writes through its
bindings: write `match !e` to write through them, and for a part of a
value made in the header, bind that value to a name first. A read
binding that is not plain data is a view (`?F`) of the field where it
is, so it keeps the subject read-only:
a view of it may be returned, stored past the arm, or given as the
match's value, for as long as the subject may be viewed. The subject may
not change, move, or end while such a view is used; to keep what a
binding holds past that, copy it (`+r`, or a plain field), or take the
subject with `match <e`. A match on a part of a value made there (`match mk().e`)
holds that value until the match ends when the part is not plain data,
so its payloads are read where they are; a part of plain data is read
in the header, whose temporaries end with it.

```rig
obj B
  n: Int

  drop(!@)
    print("drop", @n)

enum Slot
  full(b: *B, uses: Int)
  empty

sub keep(b: *B)
  print("kept", b.n)

sub main()
  s: Slot = .full(b: *B(n: 1), uses: 0)
  match !s
    .full(:uses) => uses += 1
    .empty => print("empty")
  match s
    .full(:b, :uses) => print(b.n, uses)
    .empty => print("empty")
  match <s
    .full(:b) => keep(<b)
    .empty => print("empty")
  print("end")
```

```output
1 1
kept 1
drop 1
end
```

```rig reject
obj B
  n: Int

  drop(!@)
    print("drop", @n)

enum Slot
  full(b: *B)
  empty

sub keep(b: *B)
  print("kept", b.n)

sub main()
  s: Slot = .full(b: *B(n: 1))
  match s
    .full(b) => keep(<b)
    .empty => print("empty")
```

```error
cannot move `b` out of `s`: `match s` reads `s`; write `+b` to copy it, or `match <s` if nothing uses `s` after (no view, closure, task or `defer` of it)
```

```rig
obj Res
  n: Int
  t: String

enum E
  a(r: Res)
  b(r: Res)

fun inner(e: ?E) -> ?Res
  match e
    .a(r) => ?r
    .b(r) => ?r

fun name(e: ?E) -> ?String
  match e
    .a(r) => r.t
    .b(r) => r.t

sub main()
  e = E.a(r: Res(n: 1, t: String("hi")))
  print(name(?e), inner(?e).n)
```

```output
hi 1
```

```rig reject
obj Res
  n: Int
  t: String

enum E
  a(r: Res)
  b

sub main()
  e = E.a(r: Res(n: 1, t: String("hi")))
  k = Res(n: 0, t: String("k"))
  saved = ?k
  match e
    .a(r) => saved = ?r
    .b => pass
  e = E.b
  print(saved.n)
```

```error
cannot reassign `e` while a read view of it is still in use
```

### pass

`pass` is a statement that does nothing. It stands where a statement
is needed and there is no work: a match arm (`_ => pass`), a loop
body, an `if` branch, or a function body. It has no value, so a match
arm, branch, or block whose value is used cannot end with it.

```rig
sub main()
  n = 4
  match n % 2
    0 => print("even")
    _ => pass
  if n > 10
    pass
  else
    print("small")
```

```output
even
small
```

```rig reject
fun sign(n: Int) -> Int
  match n
    0 => pass
    _ => 1

sub main()
  print(sign(0))
```

```error
`pass` does nothing and has no value
```

### defer and errdefer

`defer stmt` (or `defer` with a block) runs when the enclosing block
exits, in reverse order of the defers. `errdefer` runs only when the
function exits with an error, so it is written only where one can: in
a `fun f() -> T!`, a `sub f()!`, `sub main()`, a closure whose type can
fail, or a test. In a function, closure, or `drop` body that cannot
fail, or inside deferred code, it is rejected: write `defer`. A deferred body may not move or drop
outer bindings, even one it assigns again (`defer x = f(<x)`), or
propagate with `!`; `errdefer <u` below names a drop, and is no body.
It may take an optional out of a field or an element of one, `defer <u.a`
or `defer <l[0]`, which leaves `none`, but nothing out of a parameter or
a captured name that the body owns, `@` included.
It runs after the values declared after it are
dropped, so it may not read, through a view, a name declared after it,
one with nothing to drop included. An exit inside a call's arguments,
`!v.push(parse(w)!)`, leaves before the call starts, so a deferred body
it runs may write `v`, the call's self: the call never takes it. The same
goes for a view that an earlier argument made, `keep(!v, parse(w)!)`.
A one-line `defer` or `errdefer` cannot declare a name,
nor several results' names (`defer q, r = f()`); a deferred block can.
Nor is its statement a `defer` or an `errdefer` itself: it runs at the
exit already.

```rig reject
sub main()
  s = 1
  defer t = s
  print(s)
```

```error
a deferred statement runs at scope exit and cannot declare `t`; use an indented `defer` block
```

```rig reject
sub log(n: Int)
  errdefer print("failed")
  print(n)

sub main()
  log(1)
```

```error
`errdefer` runs only when the function fails, and `log` cannot fail; use `defer`
```

**`errdefer <u`.** Alone on its line, straight after `u` is declared, this
says that `u` is given up where an error leaves the function. It runs
nothing and changes no order: what `u` still holds there is dropped in its
turn, as it would be without the line, and a `u` that was moved or waited
for by then has nothing to drop. A task that can fail needs it before a
`!` that would drop it ([§18](#18-tasks)); on any other owner it only
says so.

- **Straight after** is a rule of the text alone. The line stands right
  after the statement that declares `u`, or first in the body that `u` is
  a parameter of, or first in the block that `u` heads: a loop's round,
  the block of an `if` or `while` with `as u`, a match arm. Only other
  lines of this form stand between, so `a, b = mk()` is followed by one
  for each. Where the block starts with `rarely`, the line stands right
  after that. It is written once for a `u`, and covers what is assigned to
  `u` later; `new u` declares another name, with a line of its own.
- **An error leaves the function** at a `!` that passes one on, and at a
  `return` whose every value is surely an error: `return Bad.no`, or
  `return Bad.no if k > 0 else stop()`, where `stop` never returns. The
  line says nothing about a `return` that gives a value or may give one, a
  `break`, a `continue`, an `x?`, or the end of the block.
- **A closure is a function here.** An error that leaves a closure leaves
  the closure only. The line in its body names what the closure declares,
  takes as a parameter, or, where it is called once, captures with `<`,
  never a name of the function around it.
- **Where there is no room** for a line (an arm or a closure on one line, a
  ternary with `as u`) it cannot be written: write that part as a block.
  A `!` in an arm's guard, or in the same condition as the `as u`, stands
  before the block, so what it takes the error from is bound to a name
  first.
- **It has one form,** with no parentheses, block, condition, or second
  name, and names what the body itself owns: a field (but an optional one
  may be emptied there, as a body does), `@`, a module's name, a view, an
  optional view, and plain data are rejected. In a generic body
  a `T` may turn out to be plain data; there the line does nothing.

```rig
error Bad
  no

obj Noisy
  n: Int
  drop(!@)
    print("drop", @n)

fun check(n: Int) -> Int!
  return Bad.no if n > 1
  n

fun f(n: Int) -> Int!
  a = Noisy(n: 1)
  errdefer <a
  b = Noisy(n: 2)
  check(n)! + a.n + b.n

sub main()
  print(f(5) catch -1)
```

```output
drop 2
drop 1
-1
```

```rig reject
fun work(n: Int) -> Int!
  n

fun f() -> Int!
  u = work(1)&
  k = 2
  errdefer <u
  k + work(3)! + >u!

sub main()
  print(f() catch 0)
```

```error
`errdefer <u` stands straight after `u` is declared
```

---

## 7. Ownership

Every owning value and handle has exactly one owner, which decides when
it is released. The sigils mark ownership effects where they happen; a
value is used without a mark, a `?` is written to keep a read view, and
once established a read view flows through the reads after it
([Views](#views)), and a value that is not moved is dropped where its scope ends, with no mark:

| Sigil | Name | Effect |
|---|---|---|
| `<x` | move | ownership passes on; `x` is unusable until reassigned |
| `?x` | read view | `x` keeps ownership and is read-only while the view is in use |
| `!x` | write view | `x` keeps ownership and is unusable while the view is in use (only read-only, for a cell) |
| `+x` | clone | a new owner, as the type says ([Clone](#clone)) |
| `<x` (a statement) | drop | release `x` now |
| `^x` | box | move `x` into a new box with one owner ([§10](#boxes-t)) |
| `*x` | share | move `x` into a new shared handle ([§9](#9-shared-and-weak-handles)) |
| `~x` | weak | a weak handle to a shared value ([§9](#9-shared-and-weak-handles)) |

Plain data and read views copy, so they are used freely
([§2](#kinds-of-value)). `<x` always means "done with `x`", whatever its
type: a value that copies is copied out, and `x` is unusable until it
is assigned again. Of a field or element, `<` takes an optional one and
rejects any other ([Moves](#moves)).

```rig reject
sub main()
  n = 1
  m = <n
  print(n)
```

```error
use of `n` after move
```

### Reading

> **Core 1:** A bare name only reads.

An expression either **takes** its value or only **reads** it. A
binding, an argument to a parameter that owns it, `return`, a stored
field or element, and `<` take. A `print` or `String(...)` argument, an
`==` operand, `?e`, a `?@` self, and a field or element read
only read. Reading never moves a name, whatever form reads it: a read
passes through `a if c else b`, `??`, `catch`, `e!`, and `e?` to their
operands, so `print(a if c else b)` reads `a` or `b` where it is and
moves nothing.

Where its value is taken, a bare name copies plain data and read views
([§2](#kinds-of-value)). It never clones, so a bare owner or handle
there is an error, because two owners would release it twice: write
`<x` to move it or `+x` to make a new owner. It moves only where the
value leaves for good: `return x`, or `x` as the last value of the
function or block that declares it. As
an argument where a parameter takes a view, or as a header's subject,
it is passed as a read view where it is ([Views](#views)).

```rig reject
obj Wrap
  n: Int

sub main()
  a = *Wrap(n: 1)
  b = a
```

```error
`a` is a `*Wrap` handle, which can't be copied by `=`: write `<a` to move it, `+a` for another handle, or `?a` to view it
```

A view of a value that copies ([§2](#kinds-of-value)) is copied out
wherever the value is expected, whether a name holds the view or an
expression yields it (`f(!x) + 1`, `take(f(!x))`, `if flag(!b)`,
`p: Point = r` with `r: ?Point`); the view taken to reach it ends
there, and the copy limits only what the views it holds limit. An
operator, and a binding with no type, read a view of a number, `Bool`,
`?String`, or plain enum as the value; a binding with no type copies a
read view of anything else as the view. A bare name or place only
reads, so a binding with no type reads the value a name's write view
sees when that value copies (`x = w`), and holds
a write view a call yields, which is a value, not a place ([View
places](#view-places)). A value that does not copy is not copied out of
a view: pass it on, as `?T` or `!T`. A `!x` written where its
view would only be read is rejected instead
([Views](#views)).

```rig
fun slot(a: !Int) -> !Int
  a

sub main()
  n = 4
  m: Int = slot(!n)
  print(slot(!n) + slot(!n), Float(slot(!n)), m)
```

```output
8 4.0 4
```

### Moves

> **Core 2:** `<x` moves, `+x` makes a new owner. A statement `<x` moves `x` nowhere, so it drops now.

A value moves when it is passed to a parameter of owning type, bound to
another name, stored in a field, or returned. Write `<x` when `x`
stays in scope after the move; where `x`'s scope ends with the move,
the move is plain: `return x`, `x` as the last value of the function
or block that declares it, and `break x` of a name the loop declares.
After a move the name cannot be used until it is reassigned.

```rig
obj Packet
  id: Int

  drop(!@)
    print("released", @id)

sub send(p: Packet)
  print("sent", p.id)

fun make(id: Int) -> Packet
  p = Packet(id: id)
  p

sub main()
  p = make(1)
  send(<p)
  p = make(2)      # reassigning makes `p` usable again
  q = <p
  print(q.id)
```

```output
sent 1
released 1
2
released 2
```

```rig reject
obj Packet
  payload: Int

  drop(!@)
    print("released")

sub send(p: Packet)
  print(p.payload)

sub main()
  p = Packet(payload: 42)
  send(<p)
  print(p.payload)
```

```error
use of `p` after move
```

The checker follows every path. A value moved in one branch of an `if`
or `match` is moved after it; a value moved inside a loop is moved at
the top of the next iteration, unless the loop is left or the value is
reassigned first.

```rig reject
obj Wrap
  n: Int

sub eat(b: *Wrap)
  print(b.n)

sub main()
  b = *Wrap(n: 1)
  i = 0
  while i < 2 : i += 1
    eat(<b)
```

```error
use of `b` after move
```

`<` always leaves its source done: a name is ended, an optional field
or element is emptied to `none` ([Places](#places)), any other field
of an object a local or parameter owns moves out as a name does
(below), and `<` on any other place is rejected, as on a function or a
module's constant, which lives for the whole program. A field or element
that copies would stay as it was, so `<p.n` is rejected too, and a
plain read, `m = p.n`, copies it.
A part of a value made in the statement (`<mk().n`, `<mk().v`) is
dropped with it, so nothing would see it ended or emptied: it is
rejected too, and the value is bound to a name first. A branching value
gives up only its leaves made there, so a leaf that is a name or a
part is moved where it is: `<a if c else <b`, `(<o)?`.

```rig reject
obj P
  n: Int

sub main()
  p = P(n: 1)
  m = <p.n
  print(m, p.n)
```

```error
cannot move out of `p.n`: it copies, so `<` would leave it as it was; remove the `<` to copy it
```

```rig reject
fun first(o: Int?) -> Int?
  x = <o?
  print(o)
  x
```

```error
`<` here would copy `o` out without moving it; move it before the `?` or `!`: `(<o)?`
```

**Partial moves.** A local or parameter that owns an object acts as
one name per field, and so on down: `<p.f` moves `p.f` as `<x` moves
`x`, and `p` is partly moved. Its other fields stay usable, and `p.f =
x` makes a local's field usable again; a parameter is never assigned,
so it stays partly moved. Where `p`'s scope ends, or at any exit on the
way (`!`, `break`, `return`), only the fields it still holds drop, last
field first, and `p.f = x` and `p = x` drop only what is still held.
Until every moved field is assigned again on every path, no use touches
all of `p` except `p = x`: printing it, a view of it, a method of it,
moving or cloning it, returning it, `swap` of a moved field, a capture,
deferred code, and `<p` are rejected. `<p.a.b` leaves `p.a` and `p`
partly moved: `p.a.c` stays usable, and nothing is stored below the
moved field.

```rig
obj Entry
  key: String
  value: String

sub main()
  e = Entry(key: String("k"), value: String("v"))
  v = <e.value
  print(e.key, v)
  e.value = String("w")
  print(e)
```

```output
k v
Entry(key: "k", value: "w")
```

```rig reject
obj Entry
  key: String
  value: String

sub main()
  e = Entry(key: String("k"), value: String("v"))
  v = <e.value
  print(e, v)
```

```error
`e` is partly moved: `e.value` was moved out; assign it first
```

No field moves out through a view, a handle (other handles may still
use it), a box (`<b.unbox()` takes its value first), an element of a
container, or an optional's value, and none out of a type on its path
with a `drop` body, which expects every field: move the object whole,
or exchange the field with `swap` ([Places](#places)). An optional
field keeps its take, which leaves `none` and the object whole. Of a
binding whose fields cannot be assigned (a parameter or a capture), a
take could not write that `none`, so an optional field
moves like any other, and the binding stays partly moved. Owned
bindings are names: `if <o as s`, `match <x`, and `for x in <v` each
give their fields up. Closures and deferred code move no field, as they
move no name, and a `defer` body neither moves nor assigns one.

```rig reject
obj File
  name: String

  drop(!@)
    print("close", @name)

sub main()
  f = File(name: String("a.txt"))
  n = <f.name
  print(n)
```

```error
`File` has a `drop` body, which expects every field
```

```rig
obj Pair
  name: String
  tags: List[String]?

fun count(tags: List[String]?) -> Int
  if <tags as t
    return t.len
  0

fun total(p: Pair) -> Int
  count(<p.tags) + p.name.len

sub main()
  print(total(Pair(name: String("ab"), tags: List[String]())))
```

```output
2
```

### Clone

`+x` makes a new owner. For a shared or weak handle it bumps the
count; for plain data it copies; for a String, a List, a Map, a Set, a
box, an optional, an array, or an object or enum of any module, it
clones each part the same way: a String's bytes and a List's elements
are copied, a box's value is boxed again, and a handle inside is
counted again (a deep copy). A type with a `drop` body, a unique type
(one holding a `Cell`, or declared `unique`), and a `Signal` have no
clone. `+p.a` clones
the value in a field, and `+v[i]` an element. `+` of an optional of a
view clones what the view reaches: `+m.get(k)` and `+o` of a `(?T)?`
give a `T?` of their own, `none` staying `none`, and a `(?String)?` gives a
`String?`.
`+e` only reads `e`: a value made there (`+make()`) is a temporary its
statement drops, and `+(a if c else b)` is `+a if c else +b`: it clones
the leaf chosen, where it is, in its branch (`catch`, `e!`, and an
optional of a view, `+(m.get(k) ?? d)`, clone the value they give, whole).
`+` of a value made there of a type with no clone is rejected: it is a
value of its own already, so drop the `+`.

A clone that makes a new owner (a String's bytes or a value's parts
copied, not a bit copy or a handle's count), given to a read view,
`peek(+w)` where `peek` takes a `?T`, a `[]T`, or a `?String`, or made
for a method's `?@` self, `(+w).len()`, is only read and then dropped,
and is rejected: `` pass `?w` instead: a
clone into a read view is only read, then dropped ``. Where the same
call also takes a write view of the original or moves it, `g(+w, !w)`, the
clone keeps the two apart and stays.

### Drop

> **Core 3:** An owner that is not moved is dropped where its scope ends.

A statement `<x` moves `x` nowhere, so it releases `x` now; afterwards
`x` cannot be used. Every owning local and parameter that is still live
is dropped automatically when its block ends, including on early
`return`, `break`, and `continue`, and on every path through branches.
So a drop is only needed to release something early, or to end a view
a binding holds. A view parameter cannot be dropped: the caller owns
what it views. Plain data owns nothing, so `<n` of an `Int` or an object
of numbers drops nothing, and is rejected. A `?String` may view a `String`
(§10), so `<s` of a `?String`, or of an object holding one, ends the view
of that `String`.

```rig
obj Noisy
  id: Int

  drop(!@)
    print("drop", @id)

sub run(early: Bool)
  a = Noisy(id: 1)
  b = Noisy(id: 2)
  if early
    <b
    print("dropped b early")
  print("end of run")

sub main()
  run(true)
  run(false)
```

```output
drop 2
dropped b early
end of run
drop 1
end of run
drop 2
drop 1
```

Automatic drops at the end of a block run in reverse order of
declaration. A List or an array that is dropped drops its elements last
first, and so does `!l.clear()`. So a value whose drop uses its views, in a `drop` body or
as a task's handle does, may not view a value declared after it that has
something to drop: that value is dropped first. A value with nothing to
drop lasts until every drop in its block has run.

### Views

> **Core 4:** `?x` makes a read view of the place `x`, and `!x` a write view, whichever the context expects.

A view lets a value be used without giving it up, and view parameter
types say the same thing: `b: ?Wrap` reads, `b: !Wrap` writes. A read
view changes nothing: no field, element, or `Cell` changes through it,
and a method that changes a `Cell` takes `!@` ([Changes and shared
storage](#changes-and-shared-storage), [§10](#cell)). A `!` is always
written.

**Use a value without a mark. Write `?` to keep a read view. Once
established, a read view flows naturally through subsequent reads.** A
view kept in a binding or a field is written: `r = ?x`. So is one a
`return` makes, on each branch of a returned `if` or `match`, and one a
call, a closure, or a task holds on to; and so is one a call's result
keeps, when that result is kept: `r = head(?v)`, `xs = ?b.all()`,
`!xs.push(head(?v))`, `return head(?b.l)`. A place that
holds a write view makes a new view too, so it is marked as an owner is:
with `q: !List[Int]`, `r: ?List[Int] = ?q`, `H(v: ?q)`, `return ?q`, and
`t = sum(?q)&`. Plain data is copied; on plain data, `?` makes a view
instead. No view outlives what it views, whatever is written.

A read view is *established* where its `?` is written: in a type (a `?T`
parameter, field, or element, a name declared `?T`, `@` of a `?@` method)
or on a value (`?rr`, `for p in ?ps`, `first(?rs)`). What is read from an
established read view is one too, with no other `?`: a name bound to it; a
field, element, or slice of it, through any handle or box on the way; a
name a header binds from it ([Names a header binds](#names-a-header-binds));
a call's read-view result when every input the result may view is
established; and an `if`, `match`, or `??` value when each value that
reaches it is. So a kept read view has one `?` between it and its owner,
and a place `x` reached this way means exactly `?x`: the same checks, the
same loans, the same code. With `p: ?P`, `k = p.name` keeps a view and
`return p.name` returns one; with `rs: ?List[P]`, so does
`k = first(rs).name`; and `return v` of a `v: ?T` forwards the view it
holds. A value that copies is still copied (`n = p.age`), and where an
owner is expected the place is still a view: `s: String = p.name` is
rejected, offering `+p.name`. A `?` written on a read view already
established is allowed and changes nothing.

A new view of something you own or can write takes its one `?`, written
where the owner is read. An owner, a handle, and a write view are not
established read views; neither is a name a header binds from one with no
`?`, nor a call's result given one bare. So `k = ?p.name` of an owner `p`,
`k = ?w.name` of a `w: !P`, `k = ?s.name` of a handle `s`, `for p in ?ps`,
and `k = first(?rs).name`. A `?` where the view is kept says the same and,
for a value that is not plain data, makes the same code:
`k = ?first(rs).name`. With plain data the two differ: `first(?rs).age`
copies the `Int`, and `?first(rs).age` keeps a view of it. A whole owner
kept takes a choice: `<rr` moves it, `+rr` clones it, `?rr` views it.

```rig
obj Person
  name: String
  age: Int

fun first(rs: ?List[Person]) -> ?Person
  rs[0]

fun name_of(p: ?Person) -> ?String
  k = p.name
  k

sub main()
  ps = List[Person]()
  !ps.push(Person(name: String("Ada"), age: 36))
  a = first(?ps).name
  b = ?first(ps).name
  n = first(?ps).age
  k: ?String = ""
  for p in ?ps
    k = p.name
  print(a, b, n, k, name_of(?ps[0]))
```

```output
Ada Ada 36 Ada Ada
```

Anywhere else the view is only used, and the `?` may be left out:

- an argument to a view parameter: `balance_of(acct)` is
  `balance_of(?acct)`, `total(w[1..3])` is `total(?w[1..3])`, and a
  function's name passed on as a read view is `?f`
  ([§11](#callable-views));
- a method's self ([§3](#objects)), a slice too: `w[1..3].contains(2)`;
- what `print(...)` and `String(...)` read, and a part a path reads:
  `print(w[1..3])`, `s[1..].len`, `s[1..] == "x"`;
- the subject of a `for`, `if … as`, or `match` ([§6](#6-control-flow)),
  and every place a call there reads, its self, its arguments, and those of
  a chain: `for line in body.lines()`, `for a, b in xs.zip(ys)`;
- a result used within its statement: `print(head(v).len)`,
  `n = body.lines().count()`.

The `?` may be written in each of these too, and means the same: the same
checks, the same program. The place stays read-only, or unusable, for as
long as the view is used, a `for` header's until its loop ends. A held
write view given bare where a read view goes is only read, so `p: !List[T]`
goes bare to a `?List[T]` or a `[]T`, twice in one call if need be, and a
`!String` to a `?String`; a name that keeps what such a call gives is
written `r = head(?p)`. A value
made there (`balance_of(open())`) is viewed as a temporary of its
statement. So is a value of plain data that branches, whatever its
leaves are: `m.get(o ?? 2)` views a copy of `o`'s value or `2`, which
reads as a view of either would ([CORE §3](docs/CORE.md#3-temporaries)).

```rig
obj Account
  balance: Int

fun balance_of(a: ?Account) -> Int
  a.balance

sub deposit(a: !Account, n: Int)
  a.balance += n

sub main()
  acct = Account(balance: 100)
  deposit(!acct, 50)
  print(balance_of(?acct), balance_of(acct))
```

```output
150 150
```

A variant literal whose enum comes from the view it goes to
(`.table(...)` where a `?Val` goes) is that value, `Val.table(...)`,
made there and viewed the same way; where `Val.table(...)` is rejected (a
view kept or returned, a `!Val`), so is the literal. A plain enum's read
view holds a copy of the value, so `.red` goes wherever a `?Color` does.

```rig
enum Val
  num(n: Int)
  table(m: List[Int])

sub show(v: ?Val)
  match v
    .num(n) => print(n)
    .table(m) => print(m.len)

sub main()
  show(.table(m: List()))
  show(.num(n: 3))
```

```output
0
3
```

```rig reject
enum Val
  num(n: Int)
  table(m: List[Int])

fun made() -> ?Val
  return .num(n: 3)
```

```error
type mismatch: expected `?Val`, got `Val`
```

A constant (a literal, `none`, a function, a module's constant, an
enum variant that holds no payload or an error value, a number type's
limit such as `Int.max`, or a type's function such as `P.origin`, of
any module, an operator applied to constants, or a value that
branches, every value of which is a constant) lives for the whole
program and never changes, so it never has a write view:
`setb(!false)`, `setc(!Color.red)`, `inc(!Int.max)`, and `setf(!f)`
are rejected. A local binding is no constant, whatever it holds:
`g = f` may be given a write view.

`?x` and `!x` make the view the context expects:

| `x` is | `?x` makes | `!x` makes |
|---|---|---|
| any `T` | `?T` | `!T` |
| `[N]T`, `List[T]` | `[]T` | `![]T` |
| a place `p.f` or `v[i]` | the views of the field or element | its write views |
| a held `!T` | `?T` | `!T` (passed on) |
| `![]T` | `[]T` | `![]T` (passed on) |
| `String` | `?String` (also `(?String)?`) | `!String` |
| `^T` | the views of `T`, through any number of boxes | the write views of `T` |
| `*T` | the read views of `T` | `!*T`, the handle itself; of a `T` that is a cell, also a `!T` ([§9](#write-views-of-a-cell)) |
| `X?` | `View?` for each view of `X` | `!(X?)`, by the first row |
| a function or closure | `?fun` | |

So `!v.sort()` works on a List as it does on an array, and one `fun
area(s: ?Shape)` takes `?s` of a `Shape`, a `^Shape`, and a
`*Shape` ([§9](#shared-handles), [§10](#boxes-t)). A slice `x[a..b]` is the
same view, of part of `x` ([§2](#slices)), and as an argument it goes
unwritten where `x` does.

A written `!` must make a write view
([Core 4](docs/CORE.md#2-the-core-in-ten-sentences)): `!x` is kept only
where the type it goes to is a write view (a `!T` parameter, a write
self, a type spelled or expected with one, or a value
whose type it gives: a binding with no type, an array literal, or an
`if`, `match`, or loop each of whose values is one), and rejected
wherever `x` is only read. A written `!x` binds a generic's `T` to the
value it reaches where that copies, so `Opt.some(v: !n)` would store an
`Int`, and is rejected: write `Opt.some(v: n)` to store a copy. No
value keeps a write view ([write views](#write-views)), so `Opt[!Int]`
is rejected too. A value that branches
or loops is decided at each of its leaves. A held write view (`w`,
a `!T` parameter) has no `!` written, and is read, or passed where a
read view goes, as a bare name is.

| Written | Where it goes | Write instead |
|---|---|---|
| `bump(!n)` | `bump(x: !Int)` | kept: `bump` may write `n` |
| `!n + 1`, `arr[!i]`, `print(!n)` | read as a value | `n` |
| `Opt.some(v: !n)` | an `Opt[Int]` | `n` |
| `rd(!n)` | `rd(x: ?Int)`, which only reads | `rd(?n)` |

```rig reject
enum Opt[T]
  some(v: T)
  nothing

sub main()
  n = 1
  o = Opt[!Int].some(v: !n)
  print(n)
```

```error
a write view is never stored inside a value, and `!Int` cannot stand here
```

```rig reject
enum Opt[T]
  some(v: T)
  nothing

sub main()
  n = 1
  o = Opt.some(v: !n)
  match !o
    .some(v) => v += 1
    .nothing => pass
  print(n)
```

```error
`!n` here is read, not held: `Opt.some` stores an `Int`. Write `Opt.some(v: n)` to store a copy
```

```rig reject
sub main()
  n = 1
  print(!n + 1)
```

```error
`!n` here is read, not held: only its `Int` is read here. Write `n`
```

```rig reject
fun rd(x: ?Int) -> Int
  x

sub main()
  n = 1
  print(rd(!n))
```

```error
`!n` here is read, not held: `rd` only reads `n`; write `rd(?n)`
```

A `!x` view needs a binding that may change: a parameter (other than
`!T`), a module constant, a capture, or a loop binding is never given a
write view. `!` makes a write view of any value, named or temporary
([Core 4](docs/CORE.md#2-the-core-in-ten-sentences)): a temporary, such
as a call's result or an object literal, or a field or element of one,
is kept in its statement's slot until the statement ends
([Temporaries](#temporaries)), where the change is seen, and a view of
it may be used only within the statement. A branching value that may
be a name's (`!(a if c else b)`), or a field, element, or method
self reached through one (`!(a if c else b).w`), would be viewed as a
copy, which the change would miss, so it is rejected: put the sigil on
each branch, `!a if c else !b`. A constant is no temporary, and never
has a write view (above).

```rig
obj Wrap
  n: Int

  fun next(!@) -> Int
    @n += 1
    @n

sub grow(b: !Wrap)
  b.n += 1
  print(b.n)

sub main()
  grow(!Wrap(n: 1))
  print((!Wrap(n: 5)).next())
```

```output
2
6
```

```rig reject
obj Wrap
  n: Int

fun first(b: !Wrap) -> !Int
  !b.n

sub main()
  w = first(!Wrap(n: 1))
  print(w)
```

```error
a view of the temporary `Wrap(n: 1)` outlives its statement, which drops it; bind the value to a name first: `t = Wrap(n: 1)`, then `w = first(!t)`
```

A view of a place is never the base of a path: `(!p).x`, `(?arr)[0]`,
`(!v)[0..2]`, the view moved, `(<(!p)).x`, and a field holding
functions, `(!t).ops[1](5)`, are rejected wherever they stand, a
closure's or a function's last value included. The sigil goes on the
whole path (`!p.items.push(3)`, `if !arr[0] as v`, `match !p.e`,
`?arr[0..1]`, `x = ?p.items`), and an assignment or a read needs none
(`p.x = 5`, `arr[i] += 7`, `v.len`). A part of a temporary is not
assigned to or bound by a header: bind the value to a name first. A
read view is not written through, `(?p).x = 5`. Three forms are not this
rule's: a method's self, `(!s).insert(k)`
([SYNTAX §5](docs/SYNTAX.md#self-sigils)); a value that branches,
`(!a if c else !b).x`, whose views pick the place its path reaches;
and a view of a slice, `(?t[..])[0]`, which makes the view the path
indexes. A written `!` on such a slice the path only reads,
`(!arr[..])[0]`, is rejected as any `!` only read is: write
`(?arr[..])[0]`.

```rig
obj P
  x: Int
  o: Int?

sub main()
  p = P(x: 1, o: 2)
  q = P(x: 3, o: none)
  arr = [1, 2]
  p.x = 5
  arr[1] += 7
  if !p.o as v
    v += 1
  c = true
  (!p if c else !q).x += 1
  print(p.x, p.o, q.x, arr)
  t = String("abc")
  print((?t[1..])[0], (?arr[1..]).len)
```

```output
6 3 3 [1, 9]
98 1
```

```rig reject
sub main()
  arr = [1, 2]
  (!arr)[0] += 7
  print(arr)
```

```error
`(!arr)[0]`: put the sigil on the whole path, not its base: `arr[0] += 7`
```

#### Names a header binds

**When a header reads something you own or can write with no `?`, the
names it binds are for use: to keep one, or a part of one, write the `?` on
the header (`for p in ?ps`, `for line in ?text.lines()`) or there
(`k = ?p.name`, `best = ?line`).** A header is a `for`
([for](#for)), a `match` ([match](#match)), a `matches`, or an `if … as` or
`while … as`. Such a name stands for a place in what the header reads, so it
is held to the rule of any place. It is kept by what keeps a view: another
name, inside the block too, a field, a `return`, the value of the `match` or
`if`, and a call that stores it or whose kept result holds it
(`!xs.push(?line)`, `w = first_word(?line)`).

| The header reads | A name it binds | Kept by |
|---|---|---|
| an owner: `for x in xs`, `match t`, `match t[1..]`, `if o as v`, `for line in t.lines()` | is for use | `?x` |
| an owner by `?`: `for x in ?xs`, `match ?t`, `for line in ?t.lines()` | is a view | `x` |
| a view: a `t: ?String`, a `xs: ?List[String]`, a `List[?String]`'s items, a payload declared `T` of a `G[?List[Int]]`, or of a `G[?T]` in a generic body, a part of a `p: ?P` | is a view | `x` |
| a value it makes or takes: `match mk()`, `match mk().name`, `for x in <xs` | owns what it binds, or views a part of it until the header ends | `?x`, within the header |
| plain data | is a copy for use; `?x` views the slot, as `?xs[i]` does, over an owner read bare as over a view | `x`, or `?x` |

The first two make the same program, with the same checks. A part of a name
is held to the rule as the name is: `?line[1..]`, `?e.value` of a name for
use, and `line[1..]`, `e.value` of a view. A name for use is the owner's
place under another name, not an established read view, so nothing read
from it is one; a name that is a view is established, so a part of it is a
view kept bare. After `for p in ?pets`, `name = p.name` keeps a view of
`pets`; the `?` written in `name = ?p.name` below is allowed and changes
nothing. A field that is a view is forwarded bare, and one of plain data
copied:

```rig
obj Pet
  name: String
  kind: ?String
  age: Int

sub main()
  pets: List[Pet] = List()
  !pets.push(Pet(name: String("Rex"), kind: "dog", age: 3))
  name: ?String = ""
  kind: ?String = ""
  age = 0
  for p in ?pets
    name = ?p.name
    kind = p.kind
    age = p.age
  print(name, kind, age)
```

```output
Rex dog 3
```

Where a header reads another header's name, the `?` belongs to the one that
reads the owner: in `for p in pets`, `for w in p.name.words()`, `w` is kept
by `?w`, or by `for w in ?p.name.words()`. Over a read view the same
header binds views: with `t: ?Out`, `match t.item` with `.named(n) =>
return n` needs no `?`, and over an owner it asks for one:

```rig reject
enum Item
  named(n: String)
  other

obj Out
  item: Item

sub main()
  t = Out(item: .named(n: String("Ada")))
  k: ?String = ""
  match t.item
    .named(n) => k = n
    .other => k = ""
  print(k)
```

```error
`n` is for use: the `match` that binds it reads `t.item` with no `?`; to keep it in `k`, write `?n`, or `match ?t.item`
```

One of the two fits where the other cannot:

- an item that holds views among other things, an `Item[?K, ?V]` of `for e
  in m` kept whole (`last = e`), or a clone of a name that views, is marked
  on the header, `for e in ?m`, since `?e` would view the item, which each
  pass makes anew;
- an element of type `T` in a generic body is kept by `?x`, a `?T` that views
  it where the List holds it, and a bare `x` is a `T`;
- what the header makes or takes is kept by `?x`, and no longer than the
  header: no `?` in either place lets a view outlive what it views.

```rig reject
obj Pet
  name: String

fun mk() -> Pet
  Pet(name: String("Rex"))

sub main()
  keep: ?String = ""
  match mk().name
    v => keep = ?v
  print(keep)
```

```error
a view of the temporary `mk()` outlives its statement, which drops it; bind the value to a name first: `t = mk()`, then `match ?t.name`
```

#### Write views

A write view of an ordinary value is the only view of what it views
while it is in use. A write view can be passed on, written `!p` as an
owned value's view is, or moved into a local with `<p`, but not copied; assigning it writes through
([View places](#view-places)). It is never stored inside a value (Core
§5): a field, an element, a type argument, and what a read view
or a handle reaches never hold one.

```rig reject
sub peek(w: ?(!Int))
  print(w)

sub keep(ws: List[!Int])
  print(ws.len)
```

```error
a write view is never stored inside a value, and `!Int` cannot stand here
```

### Read-only and unusable

> **Core 5:** Any view leaves its place read-only until its last use, and a write view of an ordinary value leaves it unusable.

While any view of a place is in use, the place is read-only: it may be
read, copied, and given more views, but not changed, assigned, moved,
or dropped. While a write view of an ordinary value is in use, its
place is unusable, whatever its type: even a number is not read until
the view's last use, so `w = !n` then `w += n` is rejected. A write
view of a cell leaves its place read-only ([Write views of a
cell](#write-views-of-a-cell)). A view of a place covers every place
inside it, and a field is a place of its own, so `p.a` and `p.b` may
be viewed apart, while `p` and `p.a` may not ([Paths](#paths)).

```rig reject
obj User
  name: ?String

sub main()
  u = User(name: "ada")
  r = ?u
  w = !u
  print(r.name)
```

```error
cannot change `u` while a read view of it is still in use
```

Unwrapping is a read. `??`, `e?`, `if … as`, and `match` unwrap a read
view of an optional, `?o` of an `o: R?`, to a read view of its value,
`?R`, one level per unwrap: with `o: (R?)?`, `?o` unwrapped once is a
`?(R?)`, and again a `?R`. Plain data is copied out: `n = ?oi ?? 0`
copies the `Int`, since the `?` binds to `oi`. The view loans the whole
optional while it is used, so `o = none`, `<o`, `!o`, and the end of
`o`'s scope wait for it. A `?` written over `??`, `catch`, or `e?` goes
on each leaf, as over a branch: `?(o ?? d)` is `?o ?? ?d`, `?(o?)` is
`(?o)?`, and `?(oi ?? 0)` keeps a view of `oi`'s value or of `0`, so
`oi` cannot change while it is used. Every literal is static data: a view
of one (`?0`, `?"none"`) is a constant, which never ends. Where an owned
`String` is expected, a literal is still a `String`.

```rig

obj R
  name: String

sub main()
  o: R? = R(name: String("oh"))
  d = R(name: String("dee"))
  k = ?(o ?? d).name
  oi: Int? = 7
  n = ?oi ?? 0
  v = ?(oi ?? 0)
  print(k, n, v)
```

```output
oh 7 7
```

### How long a view lasts

> **Core 6:** A place stays read-only or unusable until the last use of every view of it.

A view passed to a call ends when the call returns, so two calls in one
statement may each make a write view of the same value. A method call
views its self for the whole call, so `rc.show(<rc)` is rejected. A view
stored in a binding, or in a view ([below](#second-class-views)), lasts
until its last use. Every later use on a path the code runs counts: a use further on, a use
anywhere in a loop around it that the binding was declared outside of
(the next iteration runs it again), a use in a `while` step, which
counts after the body, where the step runs ([while](#while)), a closure that captured it (and
every use of that closure), a binding that views the view in turn,
deferred code, where it runs, at its scope's exits, and the drop at scope exit of a value whose drop runs a
`drop` body (its own, or one of a value it holds and drops), which could
read the view. Any other drop only releases memory, so a `List[?T]`, or
an object holding views without a `drop` body, keeps what they view
limited only until its last use. The binding's block ending, `<r`, or reassigning it
also end the view. Within its own statement a use counts while it is
ahead, in the order the statement runs ("Evaluation order within a
call", below): `!v.push(Item(n: x.n))` with `x = ?v[0]`
reads `x.n` before the push makes its view of `v`, so it is accepted,
while `f(x, grow(!v))` hands `x` over as a view, which keeps `v`
read-only until `f` returns. A call's arguments are evaluated in the
order the call writes them, a keyword argument given out of its
parameter's order too, and an assignment's value before the target's
indexes, so a name read in one is used where it is written, a view
binding (`r = ?v[0]`) among them.

```rig
obj Wrap
  n: Int

  sub bump(!@)
    @n += 1

obj View
  box: ?Wrap

sub main()
  x = Wrap(n: 1)
  r = ?x
  print(r.n)
  !x.bump()
  v = View(box: ?x)
  print(v.box.n)
  x = Wrap(n: 7)
  print(x.n)
```

```output
1
2
7
```

```rig reject
obj Wrap
  n: Int

  sub bump(!@)
    @n += 1

sub main()
  x = Wrap(n: 1)
  r = ?x
  i = 0
  while i < 2 : i += 1
    print(r.n)
    !x.bump()
```

```error
cannot change `x` while a read view of it is still in use
```

```rig reject
fun grow(v: !List[Int]) -> Int
  !v.push(1)
  v.len

sub main()
  v: List[Int] = List()
  !v.push(7)
  w = !v[0..1]
  k = 0
  w[0] = match k
    0 => grow(!v)
    _ => 3
  print(v[0])
```

```error
cannot change `v` while a write view of it is still in use
```

**Evaluation order within a call.** A call evaluates its self, then its
arguments in the order the call writes them, never the parameters'
order, named or positional, fallible or not, and uses them all when it
runs, so what an earlier argument
holds is still in use while the later ones are evaluated. A view (`?v`)
or a slice (`?v[..]`) in an earlier argument keeps its place read-only
until the call ends. So does an argument that reads a place by value when that
value shares storage the place owns: a List, a `^T`, a `*T` or `~T`
handle, an object holding one, or what a write view reaches, as
`print(v)` reads it. A later argument of the same call (`print`
included) cannot make a write view of that place or move it, since the call
would see a stale value, or memory already freed: `print(v, grow(!v))`
is rejected ([CORE §6](docs/CORE.md#6-bindings-and-assignment)). Plain
data is copied whole when it is read, so `print(v.len, grow(!v))` and
`print(p, bump(!p))` for a plain object `p` are accepted, and print the
values as they were read. A write self's arguments may read it,
`!v.push(v.len)`, since they finish before the call writes.

```rig
obj P
  x: Int

fun grow(v: !List[Int]) -> Int
  !v.push(7)
  v.len

fun bump(p: !P) -> Int
  p.x += 1
  p.x

sub main()
  v: List[Int] = List()
  !v.push(v.len)
  print(v.len, grow(!v), v)
  p = P(x: 1)
  print(p, bump(!p), p)
```

```output
1 2 [0, 7]
P(x: 1) 2 P(x: 2)
```

The same holds wherever a value is read in place before a later
operand of the same form runs: a read self that is no place
(`(a if c else b).peek(!a)`), the value a call calls (`h.f(reset(!h))`
for an owned closure in a field), the left operand of `==`, `!=`, or an
ordering operator while its right operand runs, and a value that is no
place while its index runs. A later operand cannot make a write view
of that place or move it. `grow(!a) == a` is accepted: the write finishes
before `a` is read.

```rig reject
fun grow(t: !String) -> String
  !t.append("more")
  String("x")

sub main()
  a = String("a")
  print(a == grow(!a))
```

```error
cannot change `a` while the left operand's read of it is still in use
```

**Leaving partway.** A value built of several parts makes them left to
right: a call's arguments, an array literal's elements, an object's
fields, a variant's payload, the parts of `String(a, b)`, and the
results of `return a, b`. A part may leave before the value is built,
by `!` or `?`, or by a `catch` or a branch that returns, breaks, or
continues. The parts made before it are then dropped, and the value is
never built.

```rig
error E
  bad

fun mk(n: Int) -> String!E
  return E.bad if n == 0
  String("b")

fun pair(n: Int) -> Int!E
  xs = [String("a"), mk(n)!]
  xs[0].len + xs[1].len

sub main()
  print(pair(1) catch -1, pair(0) catch -1)
```

```output
2 -1
```

A view of a place (`!v[i]`, `?p.xs[i]`, a slice `!v[i..]`, or the
self of a method call) finds the place up to each index before the
index runs, so an index cannot make a write view of the place's root
or move it:
it could grow or free the memory the place is in. A place that is read
or taken (`<v[i]`) is found up to each index before the index runs too.
Its index may make a write view of the root or move it only where the element is
read from an array held in place or from a List's buffer, which is read
after the index runs, and what is indexed lies in the root's own
storage, reached through fields of objects and elements of arrays:
`vs[grow(!vs)]` and `p.v[grow(!p)]` find `vs` and `p.v` where they were
and read the element after. So may an index of a slice root
(`xs[partition(!xs)]` for `xs: ![]Int`): a write view of a slice writes the
elements it views but never moves or frees them. Anywhere else, past a List's buffer, a box,
a handle, or a Cell, the index could free what the place is in, so
`v[0][grow(!v)]`, `p.bx.vals[rebox(!p)]`, and `h[reh(!h)]` for a
handle `h: *List[Int]` are rejected. An
assignment finds its target only after the indexes run
([§4](#4-bindings-and-assignment)), so `v[grow(!v)] = 1` is accepted.

```rig reject
obj P
  a: [4]Int

fun grow(v: !List[P]) -> Int
  !v.push(P(a: [0, 0, 0, 0]))
  1

sub set(n: !Int)
  n = 9

sub main()
  ps: List[P] = List()
  !ps.push(P(a: [1, 2, 3, 4]))
  set(!ps[0].a[grow(!ps)])
```

```error
cannot change `ps` in an index of a view being made of it
```

```rig reject
fun grow(v: !List[List[Int]]) -> Int
  !v.push(List())
  0

sub main()
  v: List[List[Int]] = List()
  !v.push(List())
  !v[0].push(5)
  print(v[0][grow(!v)])
```

```error
cannot change `v` in an index of a view being made of it
```

### Second-class views

> **Core 7:** A call passes on only the views its signature shows.

Views are values the checker follows, not types you annotate: there is
no lifetime syntax. A view can be held by a parameter, a local, an object
field (which makes the object a view too), or a function's result, and
the checker tracks where every one came from.

- A function may return a view only of something its caller passed it as a view, or
  of something that lives for the whole program (literals, module
  constants, `std.os.args()`): a view of its own local is rejected
  ([CORE 7](docs/CORE.md#2-the-core-in-ten-sentences)). The result then
  views from every argument whose type could hold what it views, a
  `?String` argument included: it may view a String ([§10](#string)). An
  argument that could not (an `Int` key for a `?Item` result, a `?String`
  for a `?Item`) is free again after the call.
- A result that holds no write view only reads what it views, so it
  counts as a read view, even of an argument passed as a write view,
  whose write view ends as the call returns unless the call may store
  it (a generic callee, whose `T` could hold anything, may): after
  `r = head(!v)`, `v` is read-only while `r` lives: it may be read, but
  not written, moved, or dropped, and so it may in the call's own statement (`print(head(!v), v.len)`), the
  body of `for x in head(!v)`, and the arms of a `match` on such a call. A result that is a write view (`-> !Int`, `-> (!Int)?`)
  keeps the argument unusable.
- A result may say which parameters it views: `-> ?Item from a` (also
  `from a, b`, `from @`, and `from static`, for only what lives for
  the whole program). The result then views from those arguments
  alone, and the compiler checks the body against the clause: a body
  that returns a view of a parameter it does not name is rejected. A
  name must be a parameter whose type could hold what the result
  views. A method's clause may name a path of self, `from @text` or
  `from @a.b`, through fields and boxes, of at most 8 fields: the
  result then counts as the views self holds and as a view of that
  path alone, or, for a field declared as a read view, as no view of
  self ([Places](#places)). A task (`!s.m()&`) is its call, still
  running, and keeps all of self limited. An API names no fields. A
  function passed as a view (`?first`) is called
  with what its type says, as if it had no clause.
- A view reached through another view views what that view views,
  not what holds it: `?c.items[0]`, with `items: ?List[Item]`, views
  the List, not `c`.
- A call keeps only what its signature shows. A view passed to it (a
  `?T`, `!T`, `[]T`, `![]T`, `?String`, an optional of one, or a `?@`
  or `!@` self) it keeps only when the signature names that
  parameter in `keeps`: `sub watch(!@, s: ?String) keeps s` (also
  `keeps s, t` and `keeps @`, after the result type and any `from`).
  It may then store what the view sees in what its write self and
  write arguments lead to, and the view lasts while that holder is used;
  every other view ends when the call returns. A value passed by value
  is the callee's, which may keep it, and the views it holds, wherever
  its type fits; `keeps` does not name it. A function called as a value
  (`?watch`) keeps what its type could hold, as if every view parameter
  were named, and so does a method of a built-in generic (`!v.push(x)`,
  a Cell's `set`). The compiler checks each body against its `keeps`: a body
  that stores a view parameter where its caller reaches it, on any path
  (into `@`, a write argument, or through a call that keeps it),
  without naming it, is rejected at the store with the clause to write.
  `keeps` names view parameters, each once, that something the function
  writes could hold. A place passed to a kept parameter has its sigil
  written: `!b.watch(?t)`, `?a.register(!out)`.
- An object holding a view keeps the viewed value limited while the
  object is alive. So does a stack closure that captured a view, and
  a value a call may have stored a view into (its self passed as a
  write view, and what its `!` arguments and other write views lead to):
  a view of each argument the call keeps, as above.
- A signature that keeps more is a breaking change too: adding a
  parameter to `keeps` or `from`, or removing a `from`.
- A view may not outlive the value it views: not past the end of
  its block, not through `break`, and not out of the function.

```rig
obj Wrap
  payload: Int

obj View
  box: ?Wrap

fun pick(a: ?Wrap, b: ?Wrap, first: Bool) -> ?Wrap
  if first
    a
  else
    b

sub main()
  x = Wrap(payload: 1)
  y = Wrap(payload: 2)
  r = pick(?x, ?y, false)
  v = View(box: ?x)
  print(r.payload, v.box.payload)
```

```output
2 1
```

```rig reject
obj Wrap
  payload: Int

  drop(!@)
    print("drop")

fun first(a: ?Wrap, b: ?Wrap) -> ?Wrap
  a

sub main()
  x = Wrap(payload: 1)
  y = Wrap(payload: 2)
  r = first(?x, ?y)
  <y
  print(r.payload)
```

```error
cannot drop `y` while a read view of it is still in use
```

```rig
obj Bag
  items: List[Int]
  taken: Int

  fun take(!@) -> []Int
    @taken += 1
    ?@items[..1]

sub main()
  b = Bag(items: List(), taken: 0)
  !b.items.push(4)
  r = !b.take()
  print(b.taken, b.items.len)
  print(r)
```

```output
1 1
[4]
```

A view parameter can be forwarded (`g(?b)` with `b: ?B`). The caller
still owns a viewed value: a view parameter cannot be dropped or
move-captured, and a field cannot be moved out of it.

### Temporaries

> **Core §3:** A view of a temporary may be used only within its statement.

A value made where it is only read (a call's result, a constructor's
included, `+x`, `<x`, or a block or `match` value) has no name: its
statement is its scope, so it is a **temporary**. One that owns a
resource is dropped when its statement ends, last made first, also
when the statement fails (`!`) or leaves early (`?? return`). A
temporary that nothing reads or takes (an expression statement) is
rejected: bind it to a name first. A temporary may be given a read
view or a write view; it lives until its statement ends, and any change
made through the view lands in it and is dropped with it. So a
temporary given a write view (`!make().bump()`, `grow(!make())`) is
kept in its statement's slot, where the change is seen, and dropped
when the statement ends ([Views](#views)). A value that holds a Cell is
never a temporary: it lives only behind a shared handle
([Cell](#cell)).

```rig
obj B
  n: Int

  drop(!@)
    print("drop", @n)

fun size(s: ?String) -> Int
  s.len

sub main()
  a = B(n: 2)
  b = B(n: 3)
  print(B(n: 1), size(?String("four")))
  print(a if b.n > 5 else b)
  print("next")
```

```output
B(n: 1) 4
drop 1
B(n: 3)
next
drop 3
drop 2
```

A `match` arm's body is a statement of its own, as each line of a
block is: a temporary made there is dropped where the arm ends, while
the arm's bindings are still in scope, so it may view them.

```rig
obj Tag
  n: ?Int

  drop(!@)
    print("drop tag", @n)

fun show(t: ?Tag) -> Int
  t.n + 1

sub main()
  for i in 0..2
    match i
      0 => print("zero")
      m => print("m", show(?Tag(n: ?m)))
    print("after", i)
```

```output
zero
after 0
m 2
drop tag 1
after 1
```

```rig
obj Log
  lines: List[Int]

  fun count(?@) -> Int
    @lines.len

fun make() -> Log
  Log(lines: List())

sub main()
  print(make().count(), make().lines.len)
```

```output
0 0
```

A `!@` method called on a temporary, or on a field or element of
one, makes a write view of it, and every change is marked by `!`: without one
the call is rejected, with the hint to add it. `!Counter(n: 1).bump()`
is `(!Counter(n: 1)).bump()` ([SYNTAX §5](docs/SYNTAX.md#self-sigils)).
The method sees the temporary in its statement's slot, and its result
may be used, or not:

```rig reject
obj Counter
  n: Int

  sub bump(!@)
    @n += 1

sub main()
  Counter(n: 1).bump()
```

```error
`bump` changes `self`, a temporary no name holds; add `!`: `!Counter(n: 1).bump()`
```

```rig
obj Counter
  n: Int
  log: List[Int]

  fun bump(!@) -> Int
    @n += 1
    !@log.push(@n)
    @n

  fun at(!@) -> !Int
    !@n

fun counter() -> Counter
  Counter(n: 1, log: List())

sub add(n: !Int, k: Int)
  n += k

sub main()
  !counter().bump()
  print((!counter()).bump(), counter().log.len)
  add((!counter()).at(), 10)
  print((!counter()).at() + 1)
```

```output
2 0
2
```

A view of a temporary (`?S(n: 1)`, `?make()`, `?make()[1..]`), and
any view made from one (a call's result that views it), may be used
anywhere in its statement, and nowhere after: held by a binding, a
field, a List, or a returned value, it is rejected.

**Headers are their own statements:** an `if` or `while` condition, a
`match` guard, and the subject of a `match` or `for`. A header's
temporaries end with the header, before the body runs; what the header
binds lives through the body. So `if String(a, b).starts_with("x")`
works, but `if String(a, b).split_once("=") as before, after` must bind the
String first, because `before` and `after` outlive the header. A value made there that
`if … as`, `while … as`, `match`, or `for` binds is taken, as `<e`
would take it: a call's result, or a branching value whose every
branch is made there (`make() if c else <a`). An arm of `match make()`
may move a payload out. A view of a
branching value that may be a name's (`?(a if c else b)`), or of a
path through one (`?(a if c else b).items`), would copy that name's
value, so it is rejected: put the sigil on each branch, `?a if c else ?b`.

```rig
sub main()
  print(String("  padded  ").trim() == "padded")
  n = String("abc").index_of("b") ?? -1
  if String("x", n).starts_with("x1")
    print("starts")
  kv_text = String("k=v")
  if kv_text.split_once("=") as before, after
    print(before, after)
```

```output
true
starts
k v
```

```rig reject
obj S
  n: Int

sub main()
  r = ?S(n: 1)
  s = String(" a ").trim()
  print(r.n, s)
```

```error
a view of the temporary `S(n: 1)` outlives its statement, which drops it; bind the value to a name first: `t = S(n: 1)`, then `r = ?t`
a view of the temporary `String(" a ")` outlives its statement, which drops it; bind the value to a name first: `t = String(" a ")`, then `s = ?t.trim()`
```

A header that makes a temporary is evaluated before that temporary
ends. When its subject is a place reached from outside the header's
temporaries (from a name, or from a view whose evaluation makes none),
through an index or an argument that makes one, the header binds the
place's own, as it would with no temporary: a write through what it
binds reaches the place.

```rig
fun idx(s: ?String) -> Int
  s.len - 1

sub main()
  arr: [1]Int? = [1]
  if !arr[idx(?String("a"))] as n
    n = 50
  print(arr)
```

```output
[50]
```

Any other subject that makes a temporary, a value made in the header or
a part of one, has no place that outlives the header, so what the header
binds would be a copy of it, which a write through the binding would
miss: it is rejected, whatever it binds, unless it takes
the value made there (`match parse(?String(s))`, `if find(?String(s)) as
i`) or binds plain data of it. Bind the value, the index, or the
argument to a name first.

```rig reject
obj P
  o: Int?

fun mk(s: ?String) -> P
  P(o: s.len)

sub main()
  if mk(?String("a")).o as n
    print(n)
```

```error
this header binds a copy of its subject, since a temporary it makes ends with the header
```

A `?@` or `!@` self is viewed as `?e` or `!e` would be when the
method may keep a view of it, in its result or through a write
argument. A temporary self, plain data included, then lives until
its statement ends, so the view may be used there and nowhere after (a
`!@` method's temporary self is written `!e`:
[Temporaries](#temporaries)). A
self that branches makes a view of each leaf where it is:
`(a if c else b).name()` keeps both `a` and `b` read-only, so neither
may change while the view lives.

```rig
obj S
  t: String

  fun name(?@) -> ?String
    @t

sub main()
  a = S(t: String("aa"))
  b = S(t: String("bb"))
  n = (a if a.t.len > 1 else b).name()
  print(n, S(t: String("cc")).name())
```

```output
aa cc
```

```rig reject
obj S
  t: String

  fun name(?@) -> ?String
    ?@t

sub main()
  a = S(t: String("aa"))
  b = S(t: String("bb"))
  n = (a if a.t.len > 1 else b).name()
  a.t = String("zz")
  print(n)
```

```error
cannot assign to `a.t` while a read view of `a` is still in use
```

A temporary handle to a value that holds a Cell changes the value it
shares, whose `drop` sees the change when its last handle goes, here
when the statement ends; a branch that takes a name's handle changes
the value that name shares:

```rig
obj Counter
  hits: Cell[Int]

  drop(!@)
    print("drop", @hits.get())

  sub hit(!@)
    !@hits.set(@hits.get() + 1)

fun fresh(n: Int) -> *Counter
  *Counter(hits: Cell(n))

sub bump(c: !Counter)
  !c.hits.set(c.hits.get() + 10)

sub main()
  !fresh(0).hit()
  !fresh(1).hits.set(5)
  bump(!fresh(2))
  k = fresh(3)
  !(k if k.hits.get() > 5 else fresh(4)).hit()
  !(k if k.hits.get() < 5 else fresh(6)).hit()
  print(k.hits.get())
```

```output
drop 1
drop 5
drop 12
drop 5
4
drop 4
```

### Places

> **Core §5:** Each field and element is a place.

A field `p.f` or an element `v[i]` is read bare ([Reading](#reading)),
viewed with `?` and `!` ([Views](#views)), and assigned, which drops
its old value. An optional field or element is also **taken**: `<p.f`
takes the value out and leaves `none` behind, in one step, so the object
stays whole and nothing is dropped twice. Taking writes the place, so it
needs a path that may write it (an owned local, a `!T`, not a `?T` or a
`*T`), and no other view of the value may be live, and it needs an
owner: a field of a temporary cannot be taken. Whether a field can be
taken is decided by its type where it is named: inside a generic body a
`T?` field can be, a `T` field cannot, whatever `T` is. An `as`, `match
<x`, or `for x in <v` binding that owns a resource moved into it (`if <o
as n`, a `String`, a List, a box, a handle) is written like a local's:
its fields can be written and taken, and it is given write views (`grow(!n)`,
`bump(!h)` of a `bump(h: !*Node)`). One that takes plain data, or a
type parameter's value, holds it as a pattern binding holds a copy and
is not written: `new n = n` (`new n = <n` for a type parameter's) binds
one that is. A local binding is still moved whole:
`<x` leaves `x` unusable, never `none`. A field or element that is not
optional is neither ended nor emptied, so `<` on it is rejected
([Moves](#moves)). `<`'s operand is a place or a value made there:
`<(a if c else b)` and `<o?` are rejected, and written
`<a if c else <b` and `(<o)?`. A path that passes through a value of a
view type (`!T`, `?T`, a slice) or a handle reaches its place through
it, whatever its syntax: `w.f` of a held `w: !T`, `(?a if c else ?b).f`,
and `wrap(!p).f` of a call returning a `!T`. Through a write view an
optional is taken there; through a `?T` or a handle nothing is, since
the take writes the place. Nothing else is moved out through any of
them (`swap(!p.f, v)` exchanges it).

```rig
obj Node
  value: Int
  next: ^Node?

obj Stack
  top: ^Node?

  sub push(!@, v: Int)
    @top = ^Node(value: v, next: <@top)

  fun pop(!@) -> Int?
    if <@top as n
      @top = <n.next
      return n.value
    none

  sub reverse(!@)
    cur = <@top
    prev: ^Node? = none
    while <cur as n
      cur = <n.next
      n.next = <prev
      prev = <n
    @top = <prev

sub main()
  s = Stack(top: none)
  for v in [1, 2, 3]
    !s.push(v)
  !s.reverse()
  print(!s.pop(), !s.pop(), !s.pop(), !s.pop())
```

```output
1 2 3 none
```

#### Paths

> **Core §5:** A field is a place of its own.

A place is named by a **path**: a name and the fields after it. The
path goes on through an object's fields, through what a write view the
name holds sees (`@a` in a `!@` method, `p.a` of `p: !P`), and
through a box (`b.a` of `b: ^T`, which has one owner). It stops at an
element (`p.items[i]` is a place of `p.items`: an index is a value the
program computes, and a push may move the buffer), a handle (`p.h.a`
with `h: *T` is a place of `p.h`, whose contents other handles reach),
a read view (what `p.v.a` with `v: ?T` reaches is what the view views,
and a view of it limits what that view limits, not `p`), and an
optional's value. A view limits the path so far.

Two places conflict when one path is a prefix of the other. A use
touches the path it names: `?p.a`, `!p.a`, `<p.a`, `p.a = x`,
`(!p.a).m()`, `!p.a.m()`, and `swap(!p.a, !p.b)` touch `p.a` (and
`p.b`); a bare `p`, `<p`, `p = x`, `(!p).m()`, and `!p.m()` touch all of
`p`. A closure captures a name, so `|?p|` views all of `p`. So a write
of one field may stand beside a view of another:

```rig
obj Scanner
  text: String
  flags: Int

  sub tag(!@)
    t = ?@text[0..2]
    @flags |= 1
    print(t, @flags)

sub main()
  s = Scanner(text: String("abcd"), flags: 0)
  !s.tag()
```

```output
ab 1
```

A method views all of self: its signature says `!@`, and a
caller does not look into its body. To view only the fields a step
writes, pass them, `!@ast.add(...)`, or make the step a function
of those fields, which a caller gives disjoint paths:

```rig reject
obj Parser
  value: String
  count: Int

  sub bump(!@, t: ?String)
    @count += t.len

  sub step(!@)
    !@bump(@value)

sub main()
  p = Parser(value: String("id"), count: 0)
  !p.step()
```

```error
cannot change `@` while a read view of `@value` is still in use
make write views of the fields it writes
```

```rig
sub bump(count: !Int, t: ?String)
  count += t.len

obj Parser
  value: String
  count: Int

  sub step(!@)
    bump(!@count, @value)

sub main()
  p = Parser(value: String("id"), count: 0)
  !p.step()
  print(p.count)
```

```output
2
```

A value never holds a view of itself: storing in a part of `p` a value
that views a part of `p`, by assignment, through a write
view, or by a call that stores its argument, is rejected.

```rig reject
obj Holder
  t: ?String

  sub keep(!@, t: ?String) keeps t
    @t = t

obj P
  a: Holder
  b: String

sub main()
  p = P(a: Holder(t: ""), b: String("x"))
  !p.a.keep(?p.b)
  print(p.a.t)
```

```error
cannot let this call store a view of `p.b` in `p.a`: a value never holds a view of itself
```

A method's view result counts as a view of all of its self, where
self's type could hold what it views, unless its `from` names the path
of self it views (`-> ?String from @text`, Core sentence 7): then it
counts as the views self holds and as a view of that path alone, so the
caller may use self's other fields while the result lives; a use of all
of self (`!s.m()`, `<s`, `s = x`) still touches the path. A path
that is a field declared as a read view (`text: ?String` here) limits
self not at all, so `number` makes a write view of `@` again while
`whole` lives:

```rig
obj Scanner
  text: ?String
  pos: Int
  value: String

  fun digits(!@) -> ?String from @text
    start = @pos
    while @pos < @text.len and @text[@pos] >= 0x30 and @text[@pos] <= 0x39
      @pos += 1
    @text[start..@pos]

  sub number(!@)
    whole = !@digits()
    @pos += 1
    frac = !@digits()
    print(whole, frac)

sub main()
  s = Scanner(text: "12.50", pos: 0, value: String())
  !s.number()
```

```output
12 50
```

#### Swap

`swap` exchanges. `swap(!a, !b)` exchanges the values of two places of
one type, which may be different fields of one value
(`swap(!t.left, !t.right)`), two places neither of which holds the
other ([Paths](#paths)). `old = swap(!place, v)` exchanges a place's
value for `v`: it stores `v` and hands back the value that was there,
owned. Its second argument is a place when it is a write view, `!b` or
a held `!T`, and a value otherwise. The places are unusable for the
call, and the values hold no `?T`, `!T`, or slice. A place that holds a
view, a `?String` among them, is never given a write view: assign to it
to point it at other text. Like `print`, `swap` is a name a declaration
may hide.

A swap with a value is meant to keep what it hands back: as a
statement it is rejected, since the old value would be thrown away. To
store without it, assign (`x = v`); to exchange two places, pass a
write view of each (`swap(!a, !b)`); to drop the old value on purpose, write
`_ = swap(!x, v)`.

```rig
obj Pair
  left: String
  right: String

sub main()
  p = Pair(left: String("a"), right: String("b"))
  swap(!p.left, !p.right)
  old = swap(!p.left, String("c"))
  print(p, old)
```

```output
Pair(left: "c", right: "a") b
```

`swap(!p, v)` takes the old value out and stores `v`, as
`t = <p; p = v` would. What it hands back is no view of `p`: it views
what `p`'s value viewed, so `p` may be viewed again while it lives, and
the value may be put back:

```rig
obj Scanner
  text: ?String
  value: String

sub main()
  src = "abc"
  s = Scanner(text: ?src, value: String())
  taken = swap(!s, Scanner(text: "", value: String()))
  _ = swap(!s, <taken)
  print(s.text)
```

```output
abc
```

Two elements of one collection are not two places: `swap(!a[i],
!a[j])` makes two write views of `a`, and is rejected with the collection's
own `swap`, which exchanges them ([§2](#slices)):

```rig reject
sub main()
  a = [1, 2, 3]
  swap(!a[0], !a[2])
  print(a)
```

```error
cannot change `a` while a write view of it is still in use: to swap two elements of `a`, write `!a.swap(0, 2)`
```

### Changes and shared storage

> **Core 9:** You change what a write view sees with `!`. What you share through `*` changes only by a marked call, and only a cell has such calls.

A name's own value changes by assigning it
([§4](#4-bindings-and-assignment)). A `Cell` is what handles share: a
value that holds one lives only behind a shared handle, and the Cell
changes only by a marked call, `!c.set(5)` ([§10](#cell)). A **cell**
is a `Cell`, or a value that holds one directly: a `Signal`, a channel,
an actor, or an object with a `Cell` field. The mark makes a write view
of the cell `c` holds, as `!v.push(x)` makes one of `v`, but a cell is
not ordinary: it changes only through its own calls, each one complete
step, so the view leaves `c` read-only, not unusable. Other views of
`c`, and other handles to the same Cell, may be in use across the mark,
while `c` itself may not be assigned, moved, or dropped
([Write views of a cell](#write-views-of-a-cell)). A write view of a
value that holds a Cell changes its Cells and nothing else.
A write view is never stored inside a value
([Write views](#write-views)). A `Cell`, a `Signal`, and an owned
closure accept only values that hold no view ([§10](#string),
[§11](#owned-closures)).

---

## 8. Drop and drop glue

An object may declare one `drop` body, which runs when a value of the
type is released. It takes exactly one parameter, a write view of
self, spelled as a method's: `drop(!@)`.

```rig
obj File
  fd: Int

  drop(!@)
    print("closing", @fd)

sub main()
  f = File(fd: 3)
  print("using", f.fd)
```

```output
using 3
closing 3
```

**Drop glue** is generated for every type that owns something: a
object with a `drop` body or an owning field, an enum with an owning
payload, and a generic instance with an owning argument. Releasing a
value runs its `drop` body first, then releases its owning fields in
reverse declaration order, recursively. Glue does not depend on the
order of declarations in the file.

```rig
obj Noisy
  id: Int

  drop(!@)
    print("noisy", @id)

obj Pair
  a: *Noisy
  b: *Noisy

  drop(!@)
    print("pair")

sub main()
  p = Pair(a: *Noisy(id: 1), b: *Noisy(id: 2))
  print("built")
```

```output
built
pair
noisy 2
noisy 1
```

A drop body may read and assign fields, call methods on `@`
(including `!@` methods), and use `raw`. It may not move, drop, or
reassign `@` directly, since a replaced `@` would be dropped,
running the body again. A `!@` method that replaces self
recurses the same way, as it would in Rust. No field can be moved out,
because the fields are released after the body returns.
`drop` bodies are only for non-generic objects; enums and generic
objects get structural glue only.

Giving a type a `drop` body is a breaking change:

- its fields can no longer be taken;
- neither it nor a type that holds it can be copied or cloned;
- neither has the built-in `==` any more;
- a value it views must be declared before it, unless the viewed value
  has nothing to drop.

A method named `drop` that takes only self, in a type or an API, is an
error: a `drop` body is written `drop(!@)`, with no `sub` or `fun`.

```rig reject
obj File
  fd: Int

  sub drop(!@)
    print("closing", @fd)

sub main()
  f = File(fd: 3)
  print("using", f.fd)
```

```error
a method named `drop` that takes only self never runs by itself
```

---

## 9. Shared and weak handles

### Shared handles

> **Core 8:** `*<x` moves `x` into a counted box, and `*S(...)` boxes a new value.

`*T` is a shared handle: a reference-counted box holding a `T`,
single-threaded, like Rust's `Rc<T>`. `*expr` moves a value into a new
box; for a named owning value, write the move: `*<x`. `+h` makes
another handle to the same box, and the value is released when the last
strong handle goes.

```rig
obj User
  name: ?String

  drop(!@)
    print("released", @name)

sub main()
  a = *User(name: "ada")
  b = +a
  <a
  print(b.name)
  print("end")
```

```output
ada
end
released ada
```

Releasing a long chain of handles, such as the head of a 200,000-node
list, does not exhaust the stack: past 256 nested releases, a release
is queued, and the queue runs, in the order the nested releases would
have, once the releases in progress finish.

A handle is its own kind ([§2](#kinds-of-value)): a bare copy (`b = a`,
`f(a)`) is rejected; write `<a` or `+a`. Sharing a value that is already
a shared handle (`*a` with `a: *T`, or the type `*(*T)`) is rejected;
clone it instead.

**Access is read-only.** Field reads, element reads (`h[i]` of a
`*[N]T`, `*List[T]`, or `*?String`), and `?@` methods reach through a
handle automatically, including through fields and loop elements. `?h`
makes the value's read views ([§7](#views)), a `?Shape` of a `*Shape`
and a `?String` of a `*String`, and a `for` walks the List or array it
views in place ([§6](#for)); `h` is read-only meanwhile, so it may not
be dropped, moved, or reassigned while the view is used. `!h` makes a
write view of the handle itself, a `!*T` the callee may point
elsewhere, and so leaves `h` unusable. Writing a field, calling a `!@` method, or consuming the value
through a handle is rejected, because other handles share it, so
`!h.push(x)` through a `*List[T]` is rejected too. Only a cell (Core
sentence 9: a `Cell`, or a value that holds one directly, a `Signal`, a
channel, an actor, or an object with a `Cell` field) changes through a
handle. Such a call, or `!h` making its `!T`, leaves `h` only read-only
([Cell](#cell), [below](#write-views-of-a-cell)). Shared state
that changes goes in a `Cell` ([§10](#cell)): a shared List is a
`*Cell[List[T]]`.

```rig reject
obj User
  age: Int

sub main()
  u = *User(age: 1)
  u.age = 2
```

```error
cannot assign through a shared handle
```

### Write views of a cell

`!x` leaves `x` unusable, except where it makes a write view of a
cell: a `Cell`, or a value that holds one directly, a `Signal`, a
channel, an actor, or an object with a `Cell` field
([Core §4](docs/CORE.md#4-one-view-table)). There it leaves `x`
read-only, and many such views may be in use at once. That is judged
by the concrete type of the value the view sees, not by the view it
becomes; a value whose type is an API object `{A}` or a type parameter
is no cell, so `!s` of a `*{A}` makes a write view only of the handle.
`swap` exchanges no cell whole: a Cell's value is exchanged by its own
`!c.swap(v)`, one step every handle sees. `!h` that makes a write view
of the handle itself, a `!*T` the callee may point elsewhere, still
leaves `h` unusable, assigning and dropping `h` are refused while any
view of it is in use, and a marked call through a read view is
rejected. The view begins before the call's arguments are evaluated
and lasts as long as it is used: for the call, for the life of a task
that holds self, or until a select returns; an actor's call keeps none.
No call gives a write view of the value a cell holds.
Each kind of handle, accepted and rejected:

**`*Cell[T]`.** Two marked calls of one Cell may nest; a write to the
place that holds the handle, while a call through it is made, may not.

```rig
sub main()
  c = *Cell(1)
  !c.add((!c).swap(4))
  print(c.get())
```

```output
5
```

```rig reject
fun grow(cs: !List[*Cell[Int]]) -> Int
  !cs.push(*Cell(0))
  1

sub main()
  cs = List[*Cell[Int]]()
  !cs.push(*Cell(1))
  _ = !cs[0].add(grow(!cs))
```

```error
cannot change `cs` while a write view of it is still in use
```

`swap` does not exchange two Cells: each changes only by its marked
calls, which another task's may race.

```rig reject
sub trade(a: !Cell[Int], b: !Cell[Int])
  swap(!a, !b)
```

```error
`swap` moves values whole, and a `Cell[Int]` changes only by its marked calls, which every handle shares: exchange its value with the Cell's own `old = (!c).swap(v)`
```

**`*Cell[List[T]]`.** Calls on its List make views as `set` does;
nothing makes a view of an element.

```rig
sub main()
  c = *Cell(List[Int]())
  !c.push(1)
  !c.push((!c).pop() ?? 0)
  print(c.len, c[0])
```

```output
1 1
```

```rig reject
sub bump(x: !Int)
  x += 1

sub main()
  c = *Cell(List[Int]())
  !c.push(1)
  bump(!c[0])
```

```error
cannot make a view of an element of a Cell's List
```

**`?*Cell[T]`.** A read view of a handle reads the Cell and changes
nothing.

```rig
fun peek(c: ?*Cell[Int]) -> Int
  c.get()

sub main()
  c = *Cell(3)
  print(peek(?c))
```

```output
3
```

```rig reject
sub bump(c: ?*Cell[Int])
  !c.set(5)
```

```error
cannot make a write view through a read view `?*Cell[Int]`
```

**`*Signal[T]`.** A read view of the signal lives across a `set`.

```rig
sub main()
  sig: *Signal[Int] = *Signal(0)
  r = ?sig
  !sig.set(7)
  print(r.get())
```

```output
7
```

```rig reject
sub poke(s: ?*Signal[Int])
  !s.set(1)
```

```error
cannot make a write view through a read view `?*Signal[Int]`
```

**`*Chan[T]`, sending and receiving.** A receive may feed a send on the
same channel.

```rig
sub main()!
  ch = *Chan[Int](2)
  !ch.send(1)!
  !ch.send((!ch.recv()! ?? 0) + 5)!
  print(!ch.recv()! ?? -1)
```

```output
6
```

```rig reject
fun grow(xs: !List[*Chan[Int]]) -> Int
  !xs.push(*Chan[Int](1))
  8

sub main()!
  xs = List[*Chan[Int]]()
  !xs.push(*Chan[Int](1))
  !xs[0].send(grow(!xs))!
```

```error
cannot change `xs` while a write view of it is still in use
```

**`*Chan[T]`, a select's arms.** Two arms may name one channel; an arm
through a write view, of the handle or of the channel, leaves the handle
read-only, and one through a read view is rejected.

```rig
use std.task

sub main()!
  ch = *Chan[Int](1)
  !ch.send(7)!
  match task.select(got: !ch.on_recv(), put: !ch.on_send(8))!
    .got(v?) => print("got", v)
    .got(none) => print("closed")
    .put => print("put")
```

```output
got 7
```

```rig reject
use std.task

sub take(r: ?*Chan[Int])!
  match task.select(got: !r.on_recv())!
    .got(v?) => print("got", v)
    .got(none) => print("closed")
```

```error
cannot make a write view through a read view `?*Chan[Int]`
```

**`Task[T]`, a select's arm.** An arm on a task's end makes a read view
of the task.

```rig
use std.task

fun nine() -> Int
  9

sub main()!
  t = nine()&
  match task.select(done: ?t.on_end())!
    .done => print(>t)
```

```output
9
```

```rig reject
use std.task

fun nine() -> Int
  9

sub main()!
  t = nine()&
  match task.select(done: !t.on_end())!
    .done => print(>t)
```

```error
an arm on a task's end makes a read view of the task
```

**`*Actor[T]`, a `!@` method.** Two calls through one handle may nest.

```rig
obj Counter
  n: Int

  fun add(!@, k: Int) -> Int
    @n += k
    @n

sub main()
  a = *Actor(Counter(n: 0))
  print((!a).add((!a).add(1)))
```

```output
2
```

```rig reject
obj Counter
  n: Int

  fun add(!@, k: Int) -> Int
    @n += k
    @n

fun grow(xs: !List[*Actor[Counter]]) -> Int
  !xs.push(*Actor(Counter(n: 0)))
  8

sub main()
  xs = List[*Actor[Counter]]()
  !xs.push(*Actor(Counter(n: 0)))
  print(!xs[0].add(grow(!xs)))
```

```error
cannot change `xs` while a write view of it is still in use
```

**`*Actor[T]`, a `?@` method.** It is called bare.

```rig
obj Counter
  n: Int

  fun count(?@) -> Int
    @n

sub main()
  a = *Actor(Counter(n: 4))
  print(a.count())
```

```output
4
```

```rig reject
obj Counter
  n: Int

  fun count(?@) -> Int
    @n

sub main()
  a = *Actor(Counter(n: 0))
  print((!a).count())
```

```error
`count` only reads the actor: call it bare
```

**`*Actor[T]`, a call made a task.** It keeps nothing limited, so the handle
may be reassigned while the task runs.

```rig
obj Counter
  n: Int

  fun add(!@, k: Int) -> Int
    @n += k
    @n

sub main()
  a = *Actor(Counter(n: 0))
  t = !a.add(1)&
  a = *Actor(Counter(n: 5))
  print(>t, (!a).add(0))
```

```output
1 5
```

```rig reject
obj Counter
  n: Int

  sub add(!@, k: Int)
    @n += k

sub poke(a: ?*Actor[Counter])
  !a.add(1)
```

```error
cannot make a write view through a read view `?*Actor[Counter]`
```

**`*Frozen[T]`.** Nothing changes through it.

```rig
obj Page
  n: Int

fun size(p: ?Page) -> Int
  p.n

sub main()
  p = *Frozen(Page(n: 1))
  print(size(?p), p.n)
```

```output
1 1
```

```rig reject
obj Page
  n: Int

  sub bump(!@)
    @n += 1

sub main()
  p = *Frozen(Page(n: 1))
  !p.bump()
```

```error
cannot call method `bump`, which writes `self`, through a shared handle
```

**A plain `*T`.** `!h` makes a write view of the handle itself, which the callee may
point elsewhere; the value does not change through it.

```rig
obj User
  age: Int

sub reset(h: !*User)
  h = *User(age: 0)

sub main()
  h = *User(age: 7)
  reset(!h)
  print(h.age)
```

```output
0
```

```rig reject
obj User
  age: Int

sub older(u: !User)
  u.age += 1

sub main()
  h = *User(age: 7)
  older(!h)
```

```error
expected `!User`, got `!*User`
```

**A `*T` whose `T` holds a Cell: calls.** Calls through one handle may
nest, and a read view may live across one.

```rig
obj Hits
  n: Cell[Int]
  step: Int

  fun bump(!@, k: Int) -> Int
    !@n.add(k)

sub show(r: ?Hits, k: Int)
  print(r.n.get(), k)

sub main()
  h = *Hits(n: Cell(0), step: 2)
  print((!h).bump((!h).bump(1)))
  show(?h, !h.bump(3))
```

```output
2
5 5
```

```rig reject
obj Hits
  n: Cell[Int]

  sub bump(!@)
    _ = !@n.add(1)

sub poke(h: ?*Hits)
  !h.bump()
```

```error
cannot make a write view through a read view `?*Hits`
```

**... tasks.** A task of such a call keeps the handle read-only while
it runs: the handle may be read, and the task may go into a set, but the handle
is not reassigned.

```rig
obj Hits
  n: Cell[Int]
  step: Int

  fun bump(!@) -> Int
    !@n.add(@step)

sub main()
  h = *Hits(n: Cell(0), step: 2)
  t = (!h).bump()&
  print(h.step)
  ts = Tasks[Int]()
  !ts.add((!h).bump()&)
  for r in >ts
    print(r > 0)
  a = >t
  print(a > 0, h.n.get())
```

```output
2
true
true 4
```

```rig reject
obj Hits
  n: Cell[Int]
  step: Int

  fun bump(!@) -> Int
    !@n.add(@step)

sub main()
  h = *Hits(n: Cell(0), step: 2)
  t = (!h).bump()&
  h = *Hits(n: Cell(5), step: 1)
  print(>t)
```

```error
cannot reassign `h` while a write view of it is still in use
```

**... a result that views self.** It keeps the handle read-only while
it lives.

```rig
obj Hits
  n: Cell[Int]

  fun cell(!@) -> !Cell[Int]
    !@n

sub main()
  h = *Hits(n: Cell(0))
  w = !h.cell()
  print(h.n.get())
  _ = !w.add(1)
  print(h.n.get())
```

```output
0
1
```

```rig reject
obj Hits
  n: Cell[Int]

  fun cell(!@) -> !Cell[Int]
    !@n

sub main()
  h = *Hits(n: Cell(0))
  w = !h.cell()
  h = *Hits(n: Cell(5))
  _ = !w.add(1)
```

```error
cannot reassign `h` while a write view of it is still in use
```

**... `!h` alone.** `!h` that makes a `!Hits` leaves `h` read-only; one
that makes a write view of the handle itself, a `!*Hits`, leaves it
unusable.

```rig
obj Hits
  n: Cell[Int]

sub hit2(a: !Hits, b: !Hits)
  _ = !a.n.add(1)
  _ = !b.n.add(1)

sub main()
  h = *Hits(n: Cell(0))
  hit2(!h, !h)
  print(h.n.get())
```

```output
2
```

```rig reject
obj Hits
  n: Cell[Int]

sub both(a: !*Hits, b: !*Hits)
  a = *Hits(n: Cell(1))

sub main()
  h = *Hits(n: Cell(0))
  both(!h, !h)
```

```error
cannot make a write view of the handle `h` while a write view of it is still in use
```

**A `!*Cell[T]` parameter.** Marked calls through it leave it
read-only; assigning it changes it.

```rig
fun bump(c: !*Cell[Int]) -> Int
  !c.add((!c).swap(4))

sub main()
  c = *Cell(1)
  print(bump(!c))
```

```output
5
```

```rig reject
sub f(c: !*Cell[Int])
  r = ?c
  c = *Cell(9)
  print(r.get())
```

```error
cannot reassign `c` while a read view of it is still in use
```

**A `!Cell[T]`, or `!@` of a value that holds a Cell.** A write view of
such a value is a write view of a cell, as one through its handle is:
it leaves its place read-only.

```rig
obj Hits
  n: Cell[Int]

  fun bump(!@, k: Int) -> Int
    !@n.add(k)

  fun twice(!@) -> Int
    (!@).bump((!@).bump(1))

fun swapped(c: !Cell[Int]) -> Int
  !c.add((!c).swap(4))

sub main()
  h = *Hits(n: Cell(0))
  c = *Cell(1)
  print((!h).twice(), swapped(!c))
```

```output
2 5
```

```rig reject
sub put(c: !Cell[Int], d: ?Cell[Int])
  c = d
```

```error
only a value that copies is copied out of a view
```

**`*{A}`.** The handle only reads; `!h` of a `*Hits` passed as two
`!{Bump}` leaves `h` read-only, while two `!{Grow}` of one owned value
are two ordinary write views.

```rig
api Bump
  sub bump(!@)
  fun count(?@) -> Int

obj Hits: Bump
  n: Cell[Int]

  sub bump(!@)
    _ = !@n.add(1)

  fun count(?@) -> Int
    @n.get()

sub both(a: !{Bump}, b: !{Bump})
  !a.bump()
  !b.bump()

sub main()
  h = *Hits(n: Cell(0))
  both(!h, !h)
  s: *{Bump} = +h
  print(s.count())
```

```output
2
```

```rig reject
api Grow
  sub grow(!@)

obj Bag: Grow
  xs: List[Int]

  sub grow(!@)
    !@xs.push(1)

sub both(a: !{Grow}, b: !{Grow})
  !a.grow()
  !b.grow()

sub main()
  b = Bag(xs: List[Int]())
  both(!b, !b)
```

```error
cannot change `b` while a write view of it is still in use
```

```rig reject
api Bump
  sub bump(!@)

obj Hits: Bump
  n: Cell[Int]

  sub bump(!@)
    _ = !@n.add(1)

sub main()
  s: *{Bump} = *Hits(n: Cell(0))
  !s.bump()
```

```error
`*{Bump}` only reads, as any handle
```

**`~T`.** A weak handle reaches its value once upgraded, and the new
handle makes views as any does.

```rig
sub main()
  c = *Cell(1)
  w = ~c
  if *w as h
    !h.set(2)
  print(c.get())
```

```output
2
```

```rig reject
sub main()
  c = *Cell(1)
  w = ~c
  !w.set(2)
```

```error
reaches its value only once upgraded
```

**`Tasks[T]`.** A set of tasks is an owned value, and `!ts.add(...)`
makes a write view of it.

```rig
obj Hits
  n: Cell[Int]

sub work(h: *Hits)
  _ = !h.n.add(1)

sub main()
  h = *Hits(n: Cell(0))
  ts = Tasks[Void]()
  !ts.add(work(+h)&)
  >ts
  print(h.n.get())
```

```output
1
```

```rig reject
sub work(n: Int)
  print(n)

sub main()
  ts = Tasks[Void]()
  !ts.add(work(1)&)
  r = ?ts
  !ts.add(work(2)&)
  print(r.len)
  >ts
```

```error
cannot change `ts` while a read view of it is still in use
```

**std.shared's `*Map`.** A view `ensure` gives leaves `m` read-only, so
the map takes more keys while it lives, but is not reassigned.

```rig
use std.shared

sub main()
  m = *shared.Map[Int, String]()
  r = !m.ensure(1, String("ten"))
  _ = !m.put_if_absent(2, String("twenty"))
  print(m.len(), r)
```

```output
2 ten
```

```rig reject
use std.shared

sub main()
  m = *shared.Map[Int, String]()
  r = !m.ensure(1, String("ten"))
  m = *shared.Map[Int, String]()
  print(r)
```

```error
cannot reassign `m` while a write view of it is still in use
```

### Weak handles

`~h` makes a weak handle `~T` from a shared one. A weak handle does not
keep the value alive. `*w` upgrades it: it reads `w`, which stays
usable, and gives an optional strong handle `*T?`, a new count while
the value is alive and `none` after. `w` may be a `~T` or a view of one
(`?~T`), a name, a field, or an element. A weak handle reaches nothing
else: its fields and methods are reached only through `*w`, and one
held in a box or behind a handle is viewed first (`u: ?~T = ?c`, then
`*u`).

```rig
obj Node
  id: Int

  drop(!@)
    print("drop", @id)

sub show(w: ?~Node)
  if *w as n
    print("alive", n.id)
  else
    print("gone")

sub main()
  rc = *Node(id: 7)
  w = ~rc
  show(?w)
  <rc
  show(?w)
```

```output
alive 7
drop 7
gone
```

`*` of a weak handle always upgrades it. `*w` reads `w`; `*<w` takes
it, so `w` is moved and its weak count dropped once upgraded, and a
later use of `w` is a use after move. A weak handle made there (`*~h`,
`*f()`) is taken the same way. So no counted handle holds a weak one:
`*~T` is rejected, as every holding sigil over a held value is
([§10](#boxes-t)). A suffix binds tighter than a prefix, so
`*w?` is `*(w?)`; to return `none` from the function once the value is
gone, write `(*w)?`. In a generic body, `*x` of a `T` copies `x` into a
new handle, whatever `T` an instance gives it, so a `T` that is a weak
handle does not suit it ([§3](#generic-bodies)).

```rig
obj Node
  id: Int

fun id_of(w: ?~Node) -> Int?
  n = (*w)?
  n.id

sub main()
  rc = *Node(id: 3)
  w = ~rc
  p = *w
  print(id_of(?w), p != none)
  <p
  <rc
  print(id_of(?w) ?? -1, *w == none)
```

```output
3 true
-1 true
```

### Cycles

A cycle of strong handles is never released: it leaks, as in Rust and
Swift. This is the one leak the compiler does not prevent. Break cycles
with weak handles: a child holds its parent weakly, and a callback
that refers back to its owner captures it weakly (`|~owner|`,
[§11](#captures)). Every test and example in this repository runs
leak-free, with no use of freed memory, under the sanitizing allocator.

---

## 10. Cell, List, Box, String, and Signal

These built-in types are part of the language's substrate. Their names
are reserved, as `Actor` is, which [§18](#actors) describes.

Other built-in types are named with no import, as these are, and are
declared in Rig: `Map[K: Hash, V]` and `Set[K: Hash]`, whose entries a
table built into the compiler holds, with the types their members give (`Item`, `Items`, `Keys`, `Values`, `Members`)
([docs/STD.md](docs/STD.md#map-and-set)); `HashMap[K: Hash, V]` and
`HashSet[K: Hash]`, the same over an unordered table, whose iteration
order is unspecified, with `HashItems`, `HashKeys`, `HashValues`, and
`HashMembers` ([docs/STD.md](docs/STD.md#hashmap-and-hashset)); `Lanes`, the iterator of a
mask's true lanes ([Vectors](#vectors)), and
`Order`, `Hasher`, and `Printer` ([Own meanings](#own-meanings)). Their
names are not reserved: a module that declares a type of its own of one
of these names hides the built-in one, as a variant, a local, a
parameter, or a file's `use ... as Map` of the name does where it is
seen.

`Table[T, n]` and `Slot[n]` ([Table](#table)) are built into the
compiler, as a List is, but their names are not reserved either: a
module's own `Table` or `Slot` hides the built-in one.

### Cell

`Cell[T]` holds one value that can be replaced through any handle to it,
by a marked call: it is what shared handles share
([§7](#changes-and-shared-storage)), and `*Cell[T]` is a shared value
that changes. A value that holds a Cell (a `Cell[T]`, or an object or
enum a field of which holds one) lives only behind a shared handle
(Core sentence 9): `*Cell[T]`, or `*S`. Its type may be a field's, of a
value itself so held, or stand behind `*`, `~`, or a read view; a
parameter takes a `?Cell[T]` or `?S`, to which a handle is passed. It
is never a local's, a parameter's, or a result's type by value, a type
argument (`List[Cell[Int]]`: write `List[*Cell[Int]]`), an element, or an
optional. A constructor call that makes one stands only as the operand
of `*` (`*Cell(0)`, `*Counter(hits: Cell(0))`), as a field argument of
a constructor of an object or enum that stands so, or as a field's
default (`hits: Cell[Int] = Cell(0)`).

| Member | Meaning |
|---|---|
| `*Cell(v)` | construct, behind a shared handle |
| `c.get()` | a copy of the value (a `T` that copies only) |
| `!c.set(v)` | store `v`; the old value is dropped |
| `!c.swap(v)` | store `v` and return the old value |
| `(!c).compare_swap(old, new)` | store `new` if the value is `old`, at once; whether it did (a Cell of one word) |
| `!c.add(n)`, `!c.sub(n)` | count, and return the new value (a `Cell[Int]`) |
| `!c.push(x)`, `!c.pop()`, `!c.truncate(n)`, `!c.clear()`, `c.len` | a `Cell[List[T]]`: its List's members |
| `c[i]`, `(!c)[i] = x`, `c.get(i)` | a `Cell[List[T]]` whose `T` copies: an element, bounds-checked, or `T?` |

`T` is plain data ([§2](#kinds-of-value)), a value that copies and
whose only views are `?String`s (a `?String`, or an object holding
one), an owning type, or a type declared `unique`. An owning or unique value is never copied out of a
cell: it moves in with `set` / `swap` and moves out with `swap`.
What goes into a cell, by any of its members or `c[i] = x`, holds no
view: no `?T`, `!T`, or slice, nor a `?String` that may view a
String ([String](#string)), since every handle to the cell reaches it.

A `Cell[List[T]]` answers its List's members as `set` does, each a marked
call: `push` moves or clones an owning element in (`<x`, `+x`), `pop`
hands the last one out as `T?`, `truncate(n)` drops all but the first `n`, and
`clear` drops them all. No user code runs while the cell's List is in use:
`clear` leaves the cell holding an empty List before it drops the
elements, and `truncate` pops each element before it drops it, so a `drop`
body that reaches back into the cell finds a valid List. For the same reason an element is a
copy: `c[i]` and `c.get(i)` read one and `c[i] = x` writes one only
when `T` copies, nothing makes a view of an element, and a field of one is
not written in place. The elements of a List of handles are taken out
with `pop`, or by taking the whole List out with `swap`.

**Across tasks.** A Cell of one word, an `Int`, `Bool`, `Float`, or a
plain enum with no type parameters and no variant written with
parentheses, may go to other tasks ([§18](#18-tasks)), each through a
handle of its own (`+c`) or as a read view (`?c`). In a program that makes
tasks, its handles are counted atomically, and each of its operations is
one indivisible instruction, sequentially consistent, so a program sees
one order of them all and no change is lost; elsewhere it is plain
memory, as any Cell is. In such a program each `*Cell` of one word has
a cache line of its own, so tasks changing Cells made one after another
do not slow one another. A Cell of more than one word stays with one
task.

So does a *word-Cell object*: an object that holds a Cell and whose
every field, as declared, is plain data ([§2](#kinds-of-value)), a
Cell of one word, or another word-Cell object. Through a handle only
its Cells change, each change one such instruction, so its handles,
weak ones too, are counted atomically and its strong ones go to other
tasks, as a word Cell's do, each allocation has a cache line of its
own, and its `drop` runs in whichever task drops the last handle. An
object that holds a Cell and any other field (a `String`, a `List`, a
handle, a value with a `drop` body) stays with one task, and the
crossing error names that field. A generic object is decided by its
declaration, the same for every instance: a field `v: T` keeps
`Box[Int]` with one task too. `shared.Map` is one
([STD, std.shared](docs/STD.md#stdshared)).

Each Cell operation is one change; a `get` then a `set` are two, and a
change another task makes between them is lost. Count with `add` or
`sub`, and replace a value with `compare_swap` or `swap`, not by
reading and storing it.

```rig
obj Hits
  n: Cell[Int]
  step: Int

  sub bump(!@)
    _ = !@n.add(@step)

sub work(h: *Hits)
  for 0..1000
    !h.bump()

sub main()
  h = *Hits(n: Cell(0), step: 2)
  ts = Tasks[Void]()
  for 0..8
    !ts.add(work(+h)&)
  >ts
  print(h.n.get())
```

```output
16000
```

```rig
sub work(hits: *Cell[Int])
  for 0..1000
    !hits.add(1)

sub main()
  hits = *Cell(0)
  ts = Tasks[Void]()
  for 0..8
    !ts.add(work(+hits)&)
  >ts
  print(hits.get())
```

```output
8000
```

Every call that changes a Cell is marked: `set`, `swap`, `push`,
`pop`, `truncate`, `clear`, `c[i] = x` (written `(!c)[i] = x`), and a `Signal`'s `set`
and `subscribe`. They take `!@`, so the self-sigil rule enforces
the mark, and a read view (`?Cell[T]`, a `?@` method of an object
holding one) cannot change a Cell. A marked call makes a write view of
a cell, which leaves the place it names read-only, not unusable. So
does `!h` handing over a `!Cell[T]`, or a `!S` of a value that holds a
Cell. The place keeps the value alive, and what changes is only what
every handle shares. So two such views of one place may be in use at
once, `!c.add((!c).swap(4))`, and a read view may live across one,
`r = ?c`, `!c.set(5)`, `r.get()`. This holds whether `c` is a
`*Cell[Int]`, a `!*Cell[Int]`, or a `!Cell[Int]`. A task made by a call
through a value that holds a Cell, `(!h).bump()&`, keeps the place
read-only for its life. `!c` that makes a write view of the handle
itself, a `!*Cell[T]`, leaves `c` unusable ([Write views of a
cell](#write-views-of-a-cell)). A closure or a `Signal` subscriber marks the handle it
captured, `|+c| !c.set(1)`. Reading (`c.get()`, `c.len`, `c[i]`) is
unmarked.

```rig reject
sub main()
  c: *Cell[Int] = *Cell(0)
  c.set(5)
```

```error
method `set` needs a write view of `self`; write `!c.set(5)`: changing a shared Cell is marked with `!`
```

```rig reject
sub bump(c: ?Cell[Int])
  !c.set(c.get() + 1)
```

```error
cannot make a write view through a read view `?Cell[Int]`
```

A write view of a value that holds a Cell changes its Cells and nothing
else, since the value lives only behind a handle and a handle's other
fields only read: `swap` does not exchange it whole. A
write view of a handle is of the handle itself, `!*C`, which a callee
may point elsewhere, only where the handle may be written (an owned mutable local, a `!*C` parameter,
a handle field of a write view); anywhere else (a parameter that
is not a `!` view, a capture, a field of a value another handle shares) `!h`
makes a write view of what it holds, a `!C`, and a `!*C` parameter is a
type mismatch whose hint is to pass `+h` for a handle of your own. No
write view is made through a read view of a handle, or of a value that
holds one: a read view changes nothing.
That holds however the view is reached: a `?*C` parameter, a field
handle of a `?W`, an element of a `[]*C`, which is a read view of its
elements (`?xs[..]` of a `?List` too), a binding of a read `if … as`,
`while … as`, `match`, or `for` (`if @head as n` in a `?@` method), or
a closure's `|?h|`. A handle of your own changes the Cell: `mine = +n`,
then `!mine.c.set(5)`.

```rig reject
obj Node
  c: Cell[Int]

sub bump(n: ?*Node)
  !n.c.set(5)
```

```error
cannot make a write view through a read view `?*Node`; take a write view, or share a handle of your own with `+h`
```

```rig reject
obj S
  n: Int
  c: Cell[Int]

obj O
  a: S
  b: S

sub main()
  o = *O(a: S(n: 1, c: Cell(1)), b: S(n: 2, c: Cell(2)))
  swap(!o.a, !o.b)
```

```error
`swap` moves values whole, and `S` holds a Cell, so it lives only behind a shared handle, whose other fields only read
```

```rig reject
obj C
  n: Cell[Int]

obj W
  h: *C

sub repoint(h: !*C, other: *C)
  h = <other

sub main()
  w = *W(h: *C(n: Cell(0)))
  repoint(!w.h, *C(n: Cell(1)))
```

```error
type mismatch: expected `!*C`, got `!C`
```

```rig
obj Counter
  hits: Cell[Int]

  sub hit(!@)
    !@hits.set(@hits.get() + 1)

sub bump(c: !Cell[Int])
  !c.set(c.get() + 10)

sub main()
  count: *Cell[Int] = *Cell(0)
  other = +count
  !other.set(other.get() + 5)
  local: *Cell[Int] = *Cell(1)
  bump(!local)
  k = *Counter(hits: Cell(0))
  !k.hit()
  !k.hit()
  print(count.get(), local.get(), k.hits.get())

  shared: *Cell[List[Int]] = *Cell(List())
  !shared.push(7)
  !shared.push(8)
  (!shared)[0] = shared[0] + 1
  print(shared.len, shared[0], shared.get(1), shared.get(2))

  # Anything else: take the value out, use it, and put it back.
  v = !shared.swap(List())
  sum = 0
  for x in ?v
    sum += x
  !shared.set(<v)
  print(sum, shared.len)
  if !shared.pop() as last
    print("popped", last, shared.len)
```

```output
5 11 2
2 8 8 none
16 2
popped 8 1
```

```rig reject
sub main()
  c = Cell(0)
  v: List[Cell[Int]] = List()
  print(c.get(), v.len)
```

```error
`Cell(0)` makes a `Cell[Int]`, which holds a Cell, so it lives only behind a shared handle: write `*Cell(0)`
a value of `Cell[Int]` holds a Cell, so it lives only behind a shared handle: write `*Cell[Int]`
```

### List

`List[T]` is a growable array that owns its elements. The binding is the
buffer: a `List` is an owning value whatever its elements are, and they
are of any type but a write view or a value that holds a Cell
([CORE §5](docs/CORE.md#5-containers-and-fields-hold-values)): plain
data, owning values (a `String`, a `List`, a box, a handle, an object that
owns one), and read views.

| Member | Meaning |
|---|---|
| `List()`, `List(capacity: n)` | an empty List (typed by context) |
| `List(a)`, `List[T](a)` | a new List holding a copy of each element of the array or slice `a`, in one allocation of exactly their count, as `String("abc")` copies text: `List([1, 2, 3])`; typed by `a`, by context, or by brackets; the elements are plain data, which limit no place |
| `List.filled(n, x)`, `List[T].filled(n, x)` | a List of `n` copies of `x` (typed by `x`, by context, or by brackets); `x` must copy (below); panics when `n` is negative |
| `!v.push(x)` | append; an owning `x` is moved or cloned in |
| `!v.push[T, e](x)` | of a `List[U8]`: append the bytes of the number `x`, a `T`, in byte order `e` ([Bytes](#bytes)) |
| `v.len` | the number of elements, at most `2^62 - 1`: a List never grows past it, and growth that would panics ("length out of range"), so reading the length makes no test |
| `v.is_empty()` | `v.len == 0`; it only reads, so `!v.is_empty()` is rejected (negate with `not`) |
| `v[i]`, `v[i] = x` | the element at `i`, a place as a field is: read in place, viewed with `?v[i]` or `!v[i]`, taken with `<v[i]` when `T` is optional, and assigned, which drops the old value (bounds-checked) |
| `v.get(i)` | a copy of the element as `T?` (a `T` that copies; otherwise read `v[i]` or view it, `?v[i]`) |
| `v.contains(x)`, `v.index_of(x)` | whether some element equals `x`, and the index of the first that does, as `Int?`, `none` when no element is (`==`, a type's own `eq` included); `T: Eq`. std's, from the prelude ([STD, List](docs/STD.md#list)), as are `reverse` and the sorts, each of which an array and a slice have too |
| `!v.pop()` | remove the last element, as `T?`; a handle is handed over to the caller |
| `!v.shift()`, `!v.unshift(x)` | remove the first element, as `T?`, moving the rest down by one; and put `x` at the front, moving the elements up by one |
| `!v.truncate(n)` | keep the first `n` elements and drop the rest, last first; `n == v.len` changes nothing, `n == 0` drops every element; panics unless `0 <= n <= v.len` |
| `!v.resize(n, x)` | grow to `n` elements with copies of `x`, or shrink to `n` as `truncate` does; `n == v.len` changes nothing; `x` must copy (below); panics when `n` is negative |
| `!v.insert_at(i, x)` | put `x` at index `i`, moving the elements from `i` on up by one; `i` may be `v.len`; panics past it |
| `!v.remove_at(i)` | remove the element at `i` and hand it over, moving the rest down by one; panics out of range |
| `!v.swap_remove_at(i)` | remove the element at `i` and hand it over, moving the last element into its place: one element moves, not the rest, and the order of what is left changes; panics out of range |
| `!v.reverse()` | reverse the order of the elements in place |
| `!v.sort()`, `!v.sort_by(key)`, `!v.sort_with(less)` | sort the elements in place, stably: by `<` (`T: Ord`), by the key `key(x)` gives (`K: Ord`), or by the comparator `less(a, b)`, true when `a` belongs before `b` |
| `!v.retain(f)` | keep the elements `f`, a `?fun(?T) -> Bool`, is true for, in order, dropping each it rejects then |
| `!v.clear()` | drop every element |
| `!v.shrink_to_fit()` | give back the room past the elements, so the List's buffer holds exactly `v.len` of them (none when it is empty, and its inline room when they fit there); the elements, their order, and `v.len` are unchanged, and the List grows again as before. A large buffer is cut where it lies, a small one copied |
| `!v.extend(s)` | append a copy of each element of `s`, a `[]T` (`?ys[a..b]`, an array, or a List), in one copy, growing once; `T` copies and holds no view (below), and `s` may not view `v`, which is unusable meanwhile |
| `!v.extend_from_bytes(s)` | append the records the bytes of `s`, a `?String` (or a `Static`), hold, in one copy, growing once; `T` is a type whose every bit pattern is a value, or with `Bool`s and enums when `s` is written `$embed(path)` (below); panics unless `s.len` is a whole number of `$size(T)` |

**Inline room.** `List[T, inline: n]` keeps its first `n` elements
inside the List value itself, and allocates only once it holds more,
when they all move to the heap: a short-lived List of a few elements
then makes no allocation at all. `n` is a constant from 1 to 1024. It
has every member a `List[T]` has, and is a type of its own:
`List[Int, inline: 4]` is not `List[Int]`, nor `List[Int, inline: 8]`,
so a function that takes one names it (or a slice, `[]T`). A move of
such a List copies its inline elements; a view of one points into the
List, which stays in place because the view leaves it read-only.

```rig
sub main()
  xs = List[Int, inline: 4]()
  for i in 0..3
    !xs.push(i)
  !xs.push(10)
  !xs.push(11)
  print(xs, xs.len)
```

```output
[0, 1, 2, 10, 11] 5
```

An array literal is an array, not a List: `xs: List[Int] = [1, 2, 3]` is
a type mismatch, since a List allocates and the allocation is shown at the
place it happens. `List([1, 2, 3])` makes the List.

```rig
sub main()
  xs = List([1, 2, 3])
  !xs.push(4)
  a = [5.5, 6.5]
  ys = List(a)
  zs = List[Int](?xs[1..3])
  print(xs, ys, zs)
```

```output
[1, 2, 3, 4] [5.5, 6.5] [2, 3]
```

`truncate`'s count is the length that remains, as `!t.push(v, keep: k)` keeps
the first `k` bytes of `v` ([String](#string)): a rewind saves
`mark = v.len` and later calls `!v.truncate(mark)`.

```rig
obj Step
  name: String

  drop(!@)
    print("undo", @name)

sub main()
  steps: List[Step] = List()
  !steps.push(Step(name: String("open")))
  mark = steps.len
  !steps.push(Step(name: String("read")))
  !steps.push(Step(name: String("parse")))
  !steps.truncate(mark)
  print(steps.len, steps[0].name)
  nums: List[Int] = List()
  for i in 1..8
    !nums.push(i)
  !nums.truncate(2)
  print(nums)
```

```output
undo parse
undo read
1 open
[1, 2]
undo open
```

**`extend` copies plain data,** as `List(a)` does: each element of the
source is copied in, so `T` is a type that copies and holds no view,
whose copies the List owns, viewing nothing of the source. An owning `T`,
such as a `String`, would need a clone of each element, which Rig
writes where it happens: `for y in ys` with `!xs.push(+y)`. A `T` that
holds a view, such as a `?String`, is pushed one element at a time,
`!xs.push(y)`, where the List keeps what each view views read-only. A
source that views the List itself, `!xs.extend(?xs[..2])`, is
rejected: the List is given a write view while the source keeps it
read-only.

```rig
sub main()
  xs = List([1, 2])
  ys = List([3, 4, 5])
  a = [6, 7]
  !xs.extend(?ys[1..])
  !xs.extend(?a)
  !ys.push(8)
  print(xs, ys)
```

```output
[1, 2, 4, 5, 6, 7] [3, 4, 5, 8]
```

```rig reject
sub main()
  xs: List[String] = List()
  ys = [String("a"), String("b")]
  !xs.extend(?ys)
  print(xs.len)
```

```error
`extend` copies every element of its source, and a `String` owns a resource, so it cannot be copied: write a loop that makes each element with `+x` (`for y in ys` with `!xs.push(+y)`)
```

**`extend_from_bytes` makes elements from bytes,** so every bit pattern
of `$size(T)` bytes must be a `T`: an integer, a float, or an `exact`
object ([Objects](#objects)) or a fixed array made only of these. Each
such value is its fields' bytes in declaration order, each field's in
the machine's own byte order, with nothing between them, which is how
an `exact` object is held, so the bytes are copied whole. Any other
object is rejected with the fix, "add `exact` to `obj Span`", since
Zig lays out its fields in an order of its own; so is another module's
object with a field that module keeps to itself (a private or
read-only one), as its constructor is, and an object that names its
none ([Optionals](#12-optionals)), whose none bytes could make, and
`get`, `pop`, and a `T?` would read as `none`. An optional, text, a
box, a handle, a `Slot`, and a vector are not records: the message
names the field that is not. A literal or an embedded file
([Builtins](#builtins)) that is not a whole number of records is
rejected where the call is written. The List keeps no view of `s`: its
bytes are copied. A large run of the program's own bytes, 64 KiB or
more of an embedded file or a literal, added to an empty List may be
mapped rather than copied, in a Linux or macOS release build: its pages are read
from the program's file when first touched and copied when first
written, so a table the program only reads costs no copy and no memory
it does not touch. The List owns its elements as any List does, and
nothing else sees what it writes.

**An embedded file's records may hold `Bool`s and enums.** Not every
bit pattern is a `Bool` or an enum, so bytes known only when the
program runs, a `?String` or any other `Static`, cannot make them; but
when `s` is written `$embed(path)` at the call, the compiler reads the
file and checks every record, each `Bool` 0 or 1 and each enum a
variant's value, and rejects the program at the first that is not,
naming the record, its field, and the byte. A `Bool` is one byte; a
plain enum whose variants declare values is four, its value; any other
plain enum is its variant's place in the fewest of 1, 2, or 4 bytes
that hold every place. An enum of one variant holds no bytes, and an
enum with a variant written `a()` is not a record.

```rig
obj Span exact
  start: U32
  len: U16
  kind: U16

sub main()
  spans: List[Span] = List()
  !spans.extend_from_bytes("\x05\x00\x00\x00\x03\x00\x01\x00\x09\x00\x00\x00\x02\x00\x02\x00")
  words: List[U16] = List()
  !words.extend_from_bytes("\x01\x00\x02\x01")
  print(spans.len, spans[1].start, spans[1].kind, words)
```

```output
2 9 2 [1, 258]
```

```rig reject
obj Flag exact
  on: Bool
  n: U8

sub main()
  flags: List[Flag] = List()
  !flags.extend_from_bytes("\x01\x02")
```

```error
field `on` of `Flag` is a `Bool`, which is only 0 or 1; an `$embed(path)`'s bytes may make one, since the compiler checks their values
```

```rig file=flags.txt
on
```

```rig reject
obj Flag exact
  on: Bool

sub main()
  flags: List[Flag] = List()
  !flags.extend_from_bytes($embed("flags.txt"))
```

```error
`extend_from_bytes` reads whole `Flag`s from "flags.txt": field `on` of record 0 (byte 0) holds 111, and a `Bool` is only 0 or 1
```

**`List.filled` and `resize` copy one value into many elements,** as
`fill` and `[n of x]` do, so the element must copy
([CORE §5](docs/CORE.md#5-containers-and-fields-hold-values)): plain
data or a read view, each copy limiting what the view limits. A call that
is handed one owner never makes several: a List of Strings, Lists,
boxes, handles, or objects that own one is grown by a loop whose `+x`
makes each element, and shrunk with `truncate`. `n` is evaluated first,
then `x`, once, even when nothing is added.

```rig
sub main()
  seen = List.filled(4, false)
  depth: List[Int] = List.filled(3, 0)
  seen[2] = true
  !depth.resize(5, 7)
  print(seen, depth)
  !depth.resize(2, 0)
  print(depth)
  s = String("ab")
  names = List.filled(2, ?s)
  print(names)
```

```output
[false, false, true, false] [0, 0, 0, 7, 7]
[0, 0]
["ab", "ab"]
```

```rig reject
sub main()
  rows = List.filled(3, String("row"))
  print(rows.len)
```

```error
`List.filled` copies its value into every element, and a `String` owns a resource, so it cannot be copied: write a loop that makes each element with `+x` (`for 0..n` with `!xs.push(+x)`)
```

```rig
sub main()
  rows: List[String] = List(capacity: 3)
  base = String("row")
  for 0..3
    !rows.push(+base)
  print(rows)
```

```output
["row", "row", "row"]
```

A `for` loop makes a read view of the List for the whole loop
([§6](#for)), so it cannot be modified inside it. An element that owns a resource is a
view of its slot, where `v` must be a binding, or a field or element of
one: it can be read, called, and cloned (`+x` is a new handle), but not
moved, dropped, or stored.

```rig
sub main()
  total: *Cell[Int] = *Cell(0)
  steps: List[*sub()] = List()
  !steps.push(*|+total| !total.set(total.get() + 1))
  !steps.push(*|+total| !total.set(total.get() + 10))
  for step in ?steps
    step()
  nums: List[Int] = List()
  !nums.push(3)
  !nums.push(4)
  while !nums.pop() as n
    !total.set(total.get() + n * 100)
  print(total.get(), steps.len)
```

```output
711 2
```

```rig
sub main()
  v: List[?String] = List()
  !v.push("b")
  !v.insert_at(0, "a")
  !v.insert_at(v.len, "c")
  gone = !v.remove_at(1)
  print(gone, v)
```

```output
b ["a", "c"]
```

```rig
obj P
  x: Int
  y: Int

obj B
  n: Int

  drop(!@)
    print("drop", @n)

sub main()
  ps: List[P] = List()
  !ps.push(P(x: 1, y: 2))
  ps[0].y = 5
  print(ps[0], ps.len)
  bs: List[*B] = List()
  !bs.push(*B(n: 1))
  !bs.push(*B(n: 2))
  if !bs.pop() as last
    print("popped", last.n)
  print("left", bs.len)
```

```output
P(x: 1, y: 5) 1
popped 2
drop 2
left 1
drop 1
```

### Table

`Table[T, n]` holds `n` slots from the moment it is made, each `T()`
until it is written, and `Slot[n]` is a number below `n` that names one
of them. Only the table's `push`, `Slot[n].of(i)`, and a literal below
`n` make a slot, so a `Slot[n]` is in range of every `Table[_, n]`: `t[s]`
reads or writes its slot with no test, whichever table gave `s`. A
table is an owning value whose slots are places, as a List's elements
are; a slot is plain data.

| Member | Meaning |
|---|---|
| `Table()`, `Table[T, n]()` | a table of `n` slots, each `T()` (typed by context or by brackets); made as the program runs, so it is never a field's default |
| `!t.push(x)` | write slot `len`, add one to `len`, and give that slot as a `Slot[n]`; panics with "a table of `n` slots is full" when all `n` are pushed |
| `!t.grow(k)` | push `k` slots at once, each holding what it reads as (`T()` unless written by slot), and give nothing; panics as `push` does when `len + k` would pass `n`, and on a negative `k`; `k = 0` does nothing |
| `t.len` | the number of slots pushed |
| `t[s]`, `t[s] = x` | slot `s`, a `Slot[n]`, a place as a List's element is: read in place, viewed with `?t[s]` or `!t[s]`, and assigned, which drops the old value; no test |
| `t[i]` | with an integer `i`, the slot tested `0 <= i < n` (not `len`) |
| `for x in t`, `?t`, `!t` | the pushed slots, `0..len`; a loop takes no slot out |
| `Slot[n].of(i)` | `Slot[n]?`: the slot `i` names when `0 <= i < n`, else `none` |
| `Int(s)` | the slot's number (any integer type: `U32(s)`) |
| a literal `k` | a `Slot[n]` where `0 <= k < n`, checked at compile time; inside a generic body, where `n` is a parameter, write `Slot[n].of(k)` |

A slot copies, compares with `==` and `<` (with another slot, or a
literal below `n`, which is a slot there: `s == 0`), hashes, and prints
as its number, so it keys a `Map`. It has no arithmetic, and nothing converts
another value to it but `of`: `Slot[8](3)`, `s + 1`, and an `Int` where a
`Slot[8]` goes are rejected. A slot of one `n` indexes only a table of
the same `n`; convert with `Slot[m].of(Int(s))`. Its value is the
smallest of `U8`, `U16`, `U32`, and `U64` that holds `n - 1`.

```rig
obj Ty
  flags: U32 = 0

sub main()
  t: Table[Ty, 1024] = Table()
  a = !t.push(Ty(flags: 1))
  b = !t.push(Ty(flags: 2))
  t[b].flags += 40
  print(a, b, t[b].flags, t.len)
  far: Slot[1024] = 1000
  print(t[far].flags)
  if Slot[1024].of(Int(b) + 1) as next
    print(next, t[next].flags)
```

```output
0 1 42 2
0
2 0
```

**Every slot holds a value.** `T` has a default, `T()`: a number,
`Bool`, `Slot`, String, List, optional, or object whose every field has
one. A view is no element (a slot holds a value before it is written).
How the slots are held follows from `T`:

- When `T` is plain data whose default is all zero bytes (integers,
  `Bool`, slots, a plain enum's variant whose value is 0, and objects
  and arrays of these), the table **reserves** `n * $size(T)` bytes of
  address space, and the system gives each page as zeros when it is
  first touched: a slot never written takes no memory. Up to 64 TiB.
- Otherwise (a float, which may be `-0.0`; an optional; a value that
  owns; any other default), every slot is **made** with the table, up to
  64 MiB, and dropping the table drops all `n` slots.

A table past its limit is rejected. On a target whose system gives no
lazily zeroed pages (wasm32, Windows), a reserved table holds the slots
it has been written up to and tests each slot against them, with the
same meaning. A system that refuses the reservation (`ulimit -v`,
strict overcommit) makes `Table()` panic; a table is never smaller than
`n`.

```rig reject
obj File
  name: String = String()

sub main()
  files: Table[File, 4194304] = Table()
  print(files.len)
```

```error
a `Table[File, 4194304]` makes every slot up front; `File` owns what it holds, so its 4194304 slots would take 96 MiB
```

```rig reject
sub main()
  t: Table[Int, 8] = Table()
  i = 3
  s: Slot[8] = i
  print(t[s])
```

```error
type mismatch: expected `Slot[8]`, got `Int`
```

A table grows only by `push` and `grow` and never shrinks: it has no
`pop`, `clear`, or `truncate`, and no clone (`+t`). An id read from data
enters with `of`, its one test.

`!t.grow(k)` readies slots that are read by slot before they are
written, such as an index from one store's ids to another's. On Linux a
reserved table gives the grown slots' pages to the program at once, for
writing, so the first read of such a slot finds a page of its own: a
page first touched by a read is the system's shared page of zeros,
which the first write copies.

```rig
sub main()
  links: Table[Int, 8] = Table()
  !links.grow(3)
  links[1] = 5
  s = !links.push(9)
  print(links.len, links[0], links[1], s, links[s])
```

```output
4 0 5 3 9
```

### Boxes, `^T`

`^T` is a box: one `T` alone on the heap, with one owner. An object or
enum can hold itself through a box (`next: ^Node?`), since a box is a
pointer whatever `T` is. A box moves (`<b`), is never copied, `+b`
boxes a clone of its value ([§7](#clone)), and dropping it drops the
value and frees the memory. Long chains of boxes are released without
deep recursion. The sigil binds tighter than a suffix: `^Node?` is an
optional box, and a box of an optional is `^(Node?)`.

An object's optional, `Node?`, is laid out from the object's own
layout (it holds `none` in bytes no `Node` holds), as is an enum's
with a payload, so a field that
`Node`'s layout needs may not name `Node?` anywhere in its type: not
in `^(Node?)`, `List[Node?]`, `*(Node?)`, a view `?Node?`, or a
generic instance whose fields name it, declared in this module or
another. The field holds an optional
box (`^Node?`) or an optional view (`(?Node)?`), which are laid out
without `Node`'s layout, whatever its type arguments. The fields of a
generic instance held behind a List, a box, or a table, such as a
map's entries in `List[Slot[K, V]]`, are laid out after `Node`, so an
enum with a payload may name its optional there (a `Value` holding a
map of `Value`s); an object may not, since its optional's layout still
needs the object's.

```rig reject
obj Node
  n: Int
  kids: List[Node?]

sub main()
  print(1)
```

```error
`Node?` in `kids` is laid out from `Node`'s layout, which needs `kids` first; hold an optional view (`(?Node)?`) or a box (`^Node?`) instead
```

| Member | Meaning |
|---|---|
| `^Node(...)` | a box of a new `Node` |
| `^<x` | move the owner `x` into a new box |
| `^x` | copy the plain value `x` into a new box |
| `b.f`, `b.m(...)` | a field or method of the boxed value, reached through the box (and through any boxes it holds): an object's or enum's, a List's (`!b.push(x)`, `b.len`), a String's (`!b.add(s)`, `b.len`) |
| `?b`, `!b` | a view of the box, or, where a view of the value is expected, that view: `?T` or `!T`, a `[]T` of a boxed array or List, a `?String` of a boxed String, through any number of boxes |
| `<b.unbox()` | move the value out; the box is freed |
| `<s.f` | take an optional box out of a field, leaving `none` ([§7](#places)) |
| `match b`, `match !b` | match a boxed enum where it is |

The box is reached as it is held: through an owned box or a `!^T`
its value can be written, through a `?^T` only read. A parameter
reads a box's value as a `?T`, which takes a `^T` too: a parameter
`?^T` is rejected, `` write `?T`, not `?^T` ``, since it reads nothing
more and turns a plain `T` away. A `!^T` parameter stays: it may
replace the box. A consuming
(`<@`) method of the value, `<b.m()`, takes the value out of the box
first. `T` may be a read view (`^?v`, a `^?List[Int]`): the box keeps
`v` read-only while it is used, and reaches the value only to read it, as
`?v` does, so no consuming or write method, write view, assignment, or
`match !b` goes through it. `T` holds no write view. A box has no field
of its own: `b.value` of a `^Int` names nothing, and the number is
viewed (`?b`) or taken apart. A List holds boxes as it holds handles: walked by
viewed slot and moved out with `pop` ([List](#list)).

**A value is held one way on the heap:** `^T` with one owner, `*T`
counted, or `~T` weak. A holding sigil over a held value (`^^T`, `^*T`,
`*^T`, `^~T`, `**T`, `*~T`), or over an optional of one (`*(~T?)`,
`^(*T?)`), is rejected: in a written type or an alias, in the type of a
value (`*<o` of an `o: (~T)?`), and in the fields and signatures of
every generic instance the program makes, written or named in an
expression (`W[~S](h: none)` where `W[T]` holds a `(*T)?`). `^none`
boxes nothing (an optional box with no value is `none`), and a
function has no box: `^fun` is rejected and reserved, and an owned
closure is `*|...| body`.

```rig reject
obj Holder
  inner: ^*Int
  twice: ^^Int
  weak: *~Int
  maybe: *(~Int?)
```

```error
`^*Int` stacks one heap holding on another
`^^Int` stacks one heap holding on another
`*~Int` stacks one heap holding on another
`*(~Int?)` stacks one heap holding on another
```

A generic body's own holding of a `T` (`*<x`, `List[*T]`) at an instance
whose `T` is held is decided and not yet built: it will be rejected at
that instance, as the generic per-instance requirements are.

```rig pending
obj N
  n: Int

fun hold[T](x: T) -> Int
  h = *<x
  <h
  1

sub main()
  s = *N(n: 1)
  print(hold(~s))
```

```error
`*~N` stacks one heap holding on another
```

A recursive enum holds its children in boxes, and a function reads one
through a view of its value, which a box gives:

```rig
enum Expr
  num(n: Int)
  add(l: ^Expr, r: ^Expr)

fun eval(e: ?Expr) -> Int
  match e
    .num(n) => n
    .add(:l, :r) => eval(?l) + eval(?r)

fun num(n: Int) -> ^Expr
  ^.num(n)

sub main()
  e = ^Expr.add(l: num(2), r: num(3))
  print(eval(?e))
```

```output
5
```

With `if ?o as x` and `if !o as x` ([§12](#12-optionals)), an optional
box is used where it is:

```rig
obj Node
  key: Int
  left: ^Node?
  right: ^Node?

sub insert(slot: !^Node?, key: Int)
  if !slot as n
    if key < n.key
      insert(!n.left, key)
    else
      insert(!n.right, key)
  else
    slot = ^Node(key: key, left: none, right: none)

sub walk(slot: ?^Node?)
  if slot as n
    walk(n.left)
    print(n.key)
    walk(n.right)

sub main()
  root: ^Node? = none
  for k in [5, 2, 8, 1]
    insert(!root, k)
  walk(?root)
```

```output
1
2
5
8
```

### String

`String` is owned, growable text: UTF-8 bytes on the heap,
released when the String is dropped. It is an owning value, so a bare
name moves nothing: `<t` moves it and `+t` copies its bytes into a new
String. A `?String` is the view of text; a String is where text is built.

| Member | Meaning |
|---|---|
| `String()` | an empty String; nothing is allocated until text is added |
| `String(a, b, ...)` | a String holding each value as `print` writes it ([§17](#17-printing-and-stopping)), with no separators |
| `!t.append(a, b, ...)` | append each value the same way; a `U8` is written as a number |
| `String.from_utf8(b)` | a new String of a copy of the bytes `b`, a `[]U8`, or the error `TextError.utf8` when they are not UTF-8 |
| `!t.push[T, e](v)` | in `raw`: append the `$size(T)` bytes of the integer `v`, a `T`, in byte order `e` (`.little` or `.big`), in one write; a one-byte `T` takes no `e` |
| `!t.push(v, keep: k)`, `!t.push[T, e](w, keep: k)` | in `raw`: append the first `k` bytes of `v`, a `Simd[U8, n]`, or of the integer `w` in byte order `e`; `0 <= k <= size of v`, else it panics (a constant `k` out of range is an error); with no `keep:`, `push[T, e]` keeps every byte |
| `!t.reserve(n)` | make room for `n` more bytes, so the next `n` bytes of `push` allocate nothing; the length is unchanged |
| `!t.truncate(n)` | keep the first `n` bytes; panics unless `0 <= n <= t.len` and byte `n` starts a char |
| `!t.clear()` | empty it |
| `t.len` | its length in bytes, read-only |
| `t[i]` | byte `i`, a `U8` copied out, bounds-checked, through a `!String`, a box, or a handle too; a byte is never assigned (`t[0] = 65`, `!t[0]`), so that `t` stays UTF-8 |
| `?t[a..b]`, `?t[a..]`, `?t[..]` | a `?String` viewing its bytes from `a` up to `b`, bounds-checked like any slice ([§2](#slices)) |
| `?t`, with or without a `?String` or `(?String)?` expected | `?t[..]`; a bare `t` argument too ([§7](#views)) |
| a view `p: ?String` (a name, or a call's result) | a `?String`: `p[a..b]` is a view of its bytes, with no further `?` |
| a write view `w: !String` (also of a `*String` or a `^String`) | `?w[a..b]`, which views `w`, as a slice of the String itself does: `w` may add to the String or replace it |
| `?b[a..b]`, `?b` of a `^String` | the same, through the box |
| `+t`, `+s` of a `?String` | a new String holding the same bytes |
| `t == u`, `t == s` | compares its bytes with a String's or a `?String`'s; a boxed String too |

A string literal where a `String` goes is the `String` it makes, as
`String("…")` makes it: it allocates, as a template where a String goes
does. A `String` goes where the place has that one type: a binding
declared `String` (or `String?`), a field in a constructor or a field's
default ([Objects](#objects)), an argument, a returned value, an
element, a field or element assigned, and the right of `??` after a
`String?`. A number literal takes its place's type the same way
(`w: Float = 2`). Where the place has more than one candidate, the
literal keeps its own type, `Static`: a type parameter inferred from
the arguments (`both(<s, "lit")` of `both[T](a: T, b: T)` binds `T` to
`String` and `Static`, and the error names `String("lit")`), and a branch
beside a `String` with no type given (`u = <s if c else "lit"`; declare
`u: String`). A local bound to a literal with no type given is a
`Static` ([Static](#static)).

```rig
obj User
  name: String
  role: String = "guest"

fun greet(name: String) -> String
  String("hi ", name)

sub main()
  name: String = "ada"
  !name.append("!")
  u = User(name: "bob")
  nick: String? = none
  print(name, u.name, u.role, greet("cy"), <nick ?? "anon")
```

```output
ada! bob guest hi cy anon
```

Each value is written as `print` writes it at the top level: a `?String`
or a String as its text, a number as `print` shows it, an object, enum,
optional, array, or List as `print` writes it, with the `?String` values inside
it quoted. Rig has no `+` on text: text is built with `String(...)`,
`!t.append(...)`, and a template where a String goes
(`` u.name = `{first} {last}` ``, [Templates](#templates)), and every
change to a String is written with `!`.

```rig
obj Point
  x: Int
  y: Float

sub main()
  t = String("n=", 42, " p=", Point(x: 1, y: 2.5))
  !t.append(" ok=", true, " ", ["a", "b"])
  print(t)
  print(t.len, t == "n=42", t[..4])
  u = +t
  !u.clear()
  !u.append("fresh")
  print(u, u.len)
```

```output
n=42 p=Point(x: 1, y: 2.5) ok=true ["a", "b"]
45 false n=42
fresh 5
```

Each `push` writes bytes, not text, so it is written in `raw`
([Strings](#strings)), by code that keeps the String UTF-8 itself, as
an encoder of ASCII does; outside `raw` every `push` on a String is
rejected (`utf8.push`), and bytes go in a `List[U8]`, which
`String.from_utf8` makes text of. `push[T, e]` is the writing side of
`bytes.read[T, e](at)` ([Bytes](#bytes)):
`T` is an integer type (or a type parameter every instance gives one),
`e` a compile-time `Endian`, and a multi-byte `T` without `e` is an
error. `reserve(n)` is amortized: it grows the buffer at least
geometrically, so reserving a little at a time stays linear.

`keep: k` appends only the first `k` bytes of a vector of bytes, or of an
integer's bytes in order `e`, for text copied a block at a time while it
is scanned. `k` is an `Int`, `0 <= k <= size of v`; outside that it
panics in every build mode (when `k` is a constant, the program is
rejected). It desugars to `reserve(size)`, one unaligned store of all
`size` bytes after the length, and a length of `len + k`. The bytes
stored past the new length are spare capacity: `len`, indexing, slices,
`read`, printing, and `clone` never reach them, and the next push
overwrites them. A vector is appended only with `keep:`; its lanes must be
one-byte (`U8`).

```rig
sub main()
  src = String("abcdefghijklmnopqrstuvwxyz")
  v: ?String = ?src
  block = v.read[Simd[U8, 16]](0)
  t = String()
  raw
    !t.push(block, keep: 5)
    !t.push[U32, .big](0x2d2d2d2d, keep: 2)
    !t.push(block, keep: 0)
  print(t, t.len)
```

```output
abcde-- 7
```

```rig reject
sub main()
  t = String("abcdefghijklmnop")
  v: ?String = ?t
  block = v.read[Simd[U8, 16]](0)
  !t.push(block, keep: 17)
  !t.push(block, keep: -1)
```

```error
`keep: 17` is more than the 16 bytes pushed
`keep: -1` is negative; `push` keeps 0 up to the size of the value
```

```rig
sub main()
  t = String()
  !t.reserve(16)
  raw
    !t.push[U16, .big](0x4869)
    !t.append("!")
    !t.push[U32, .little](0x2e2e2e2e)
  v: ?String = ?t
  print(t, t.len, v.read[U16, .big](0), v.read[U32, .little](3))
```

```output
Hi!.... 7 18537 774778414
```

```rig reject
sub main()
  t = String()
  !t.push[U16](1)
  !t.push[F32, .big](1.5)
```

```error
`push` of a `U16` takes a byte order too: `push[U32, .little](value)`
`push` appends an integer type; got `F32`
```

**A `?String` is a view of its String.** `?t[a..b]` makes a view of the
String as a slice does of an array, and the String is read-only while
the `?String` it makes is in use: it cannot be changed, moved, or
dropped, and the `?String` cannot outlive it. That holds wherever the
`?String` goes: into a binding, an object field, a `List[?String]`, an optional, a
closure's captures, and a call's result, since a function returning a
`?String` may return a view of a `?String` it was passed
([§7](#second-class-views)). Once the last use of the `?String`, and of
every value holding it, is past, the String is free again; a List holding
one is in use until its last use, since dropping it reads no `?String`
([§7](#how-long-a-view-lasts)).

`String(...)` and `!t.append(...)` only read their arguments, as `print`
does: a place is read where it is when the call runs, after its later
arguments, and a value made there is a temporary its statement drops
([§7](#temporaries)). A `?String` viewing a temporary String, as in
`String(a, b).trim()`, may be used within its statement, and within
a header only by the header itself ([§7](#temporaries)); bind the String
to a name to keep the view longer.

```rig
fun first_word(s: ?String) -> ?String
  i = 0
  while i < s.len and s[i] != 32
    i += 1
  s[..i]

obj Entry
  name: ?String

sub main()
  t = String("hello world")
  w = first_word(?t)
  e = Entry(name: ?t[6..])
  names: List[?String] = List()
  !names.push(w)
  print(w, e, names)
  <names
  !t.append("!")
  print(t)
```

```output
hello Entry(name: "world") ["hello"]
hello world!
```

```rig reject
fun first_word(s: ?String) -> ?String
  s[..5]

fun local() -> ?String
  t = String("gone")
  ?t[..]

sub main()
  t = String("hello world")
  w = first_word(?t)
  !t.append("!")
  print(w, local())
```

```error
cannot change `t` while a read view of it is still in use
cannot return a view of `t`, which belongs to this function
```

A `?String` whose origin a function cannot see, a parameter or a value
built from one, may view a String, so it stays where views are
followed. It cannot be stored in a `Cell` or a `Signal` (by `Cell(v)`,
`set`, `swap`, `push`, or `c[i] = v`), or captured by an owned
closure, since every handle to those reaches what they hold;
nor can a closure store its `?String` parameter through a capture. A
generic body that stores a `T` in a `Cell`, a `Signal`, or an owned
closure cannot be instantiated with a `T` that holds a `?String`, even
when every `?String` passed is a literal. A `Static` limits no place, so
it can be stored there ([Static](#static)): a `Cell[Static]`, a
`Signal[Static]`, an owned closure that captures one, and a generic
body's `T = Static`. Where a `?String` must outlive the String it came from,
copy it into a String of its own: `String(s)`.

A String owns its bytes, and a `List[String]` owns its Strings, as
`List[^String]` does through its boxes. A List that
holds views keeps their Strings read-only until its last use, not until it is
dropped, since dropping it reads none of them.

```rig
sub main()
  owned: List[^String] = List()
  !owned.push(^String("one"))
  !owned.push(^String("two"))
  t = String("a b")
  views: List[?String] = List()
  !views.push(?t[..1])
  print(owned, views)
  !t.append("!")
  print(t)
```

```output
["one", "two"] ["a"]
a b!
```

```rig reject
sub keep(c: !Cell[?String], s: ?String)
  !c.set(s)

sub main()
  c: *Cell[?String] = *Cell("")
  keep(!c, "a")
```

```error
cannot store a view of `s` in a `Cell`
```

### Signal

`Signal[T]` holds a value of plain data, or a value that copies and
whose only views are `?String`s, and a list of subscribers, owned
closures of type `*sub()`. It holds a Cell
([CORE §9](docs/CORE.md)), so it lives only behind a shared handle,
`*Signal[T]`: never a local, parameter, element, or type argument by
value, nor in an object kept by value. A view of the Signal itself,
`?Signal[T]` or `!Signal[T]`, is made from that handle.

```rig reject
sub show(s: Signal[Int])
  print(s.get())
```

```error
a value of `Signal[Int]` holds a Cell, so it lives only behind a shared handle: write `*Signal[Int]`
```

| Member | Meaning |
|---|---|
| `*Signal(v)` | construct |
| `s.get()` | the current value |
| `!s.set(v)` | store `v`, then call every subscriber in subscription order |
| `!s.subscribe(cb)` | take ownership of the handle `cb` (pass `+cb` to keep yours) |

Both are marked calls, and make views as a Cell's do. A `set` from inside a subscriber is queued and delivered after the
current round, with the latest value winning. Subscribing from inside a
subscriber panics. A subscriber that reads its own signal must capture
it weakly, or the signal and its subscriber keep each other alive.

```rig
sub main()
  sig: *Signal[Int] = *Signal(0)
  !sig.subscribe(*|~sig|
    if *sig as s
      print("now", s.get())
  )
  !sig.set(7)
  !sig.set(9)
```

```output
now 7
now 9
```

Signal is deliberately minimal: richer reactive libraries are built in
Rig from `Cell`, `List`, and owned closures (see
`examples/memo_canary.rig`).

---

## 11. Closures

### Bar lists

A closure starts with its bar list, which holds its **captures**, each
with a sigil, and then its **parameters**, bare names
([SYNTAX §11](docs/SYNTAX.md#closures)). A closure reaches the enclosing
function's locals only through its captures. A bare entry that names a visible local is rejected, with the
sigils that would capture it, because the spelling alone decides what
an entry is:

```rig reject
sub main()
  n = 1
  f = |n| n + 1
```

```error
closure parameter `n` has the name of the local `n`
```

### Captures

| Capture | Outer value | Inside the closure |
|---|---|---|
| `\|+x\|` | a value that copies, or a view of one | a copy of the value |
| `\|+x\|` | `*T` or `~T`, or a view of one | a clone of the handle |
| `\|+x\|` | an owner, or a view of one | a deep copy, as `+x` makes ([§7](#moves)) |
| `\|<x\|` | any | the value, moved in; the outer `x` is gone |
| `\|?x\|` | any | a read view `?T`, as `?x` gives it |
| `\|!x\|` | any a write view may take | a write view `!T`, as `!x` gives it |
| `\|~x\|` | `*T` | a weak handle `~T` |
| `\|?p.a\|`, any sigil | a field, of `p` or of self (`@a`) | what the sigil gives of that field in an expression |

The closure's environment owns what it captured and releases it once,
when the closure is released, not after each call. The body may use,
call, and clone a captured owning value, but not move, drop, or
reassign it: the closure may be called again, so it cannot be the
closure's value either. For the same reason `<` of any capture is
rejected, a copy (`|+n|`) too: `<n` would leave the closure's `n` as
it was for the next call, and a plain `n` copies it. A closure passed
to a parameter its callee calls once is the exception
([Closures called once](#closures-called-once)). A captured view
may be passed to a call, which views it for the call. A captured read view may be the
closure's value, and a call's result then views what the closure
captured. Through a captured write view the body can write fields,
call `!@` methods (`!w.push(x)`), pass it on to a
call (`!w`), and assign the whole value (`w = v`, `w += 1`), which
writes through to what it views. Nothing the closure owns or receives
as a parameter may be stored through it: those last one call at most,
and the captured value outlives them. A name may be captured once per
list.

`|?x|` and `|!x|` make a view of `x` that lasts as long as the closure
lives, which is until its last use: `|!x|` is `w = !x` followed by
`|<w|`. While the closure lives, `x` is read-only or unusable
([§7](#read-only-and-unusable)); after its last call, `x` is free
again.

```rig
sub main()
  total = 0
  names = ["ada", "bob"]
  add = |!total, ?names, k: Int| total += k * names.len
  add(1)
  add(10)
  print(total)
  total = 0
  print(total)
```

```output
22
0
```

A capture's sigil may take a field path, `|?p.a|` or `|!@cache|`: the
closure captures that field alone, as the sigil does it in an
expression (`?p.a` makes a view of the field, `+p.a` copies or clones
it, `<p.f` takes an optional field, `~p.h` holds a field's handle
weakly). The view is of that place, so another field of `p` stays free while the
closure lives, and in the body the path names the capture. The body
reaches the path and what is below it (`p.a.len`), never `p` or
another field of it, and no `new p` in it names another `p`; two
captures in one list, one inside the other (`|?p, ?p.a|`), are
rejected, and an element (`|?xs[i]|`) is viewed by a name first.

```rig
obj RenderState
  cache: Map[String, String]
  template: String

  fun render(!@, name: ?String) -> String
    +!@cache.ensure_with(String(name), |?@template, k| String(@template, k, "!"))

sub main()
  s = RenderState(cache: Map[String, String](), template: String("Hello, "))
  print(!s.render("Ada"))
  print(!s.render("Ada"))
  print(s.cache.len)
```

```output
Hello, Ada!
Hello, Ada!
1
```

```rig reject
obj P
  a: Int
  b: Int

sub main()
  p = P(a: 1, b: 2)
  f = |?p.a| p.a + p.b
  print(f())
```

```error
the closure captured `p.a`, not `p.b`: capture `?p.b` too
```

A closure nested in another captures from the scope where it is
created: the outer closure's captures, parameters, and locals. It may
copy or clone an outer capture (`|+x|`) or hold it weakly (`|~x|`), but
not move it (`|<x|`), since the outer closure may run again.

```rig
sub main()
  total: *Cell[Int] = *Cell(0)
  add = |+total, k: Int|
    step = |+total, +k| !total.set(total.get() + k)
    step()
    step()
  add(3)
  add(4)
  print(total.get())
```

```output
14
```

### Parameters and results

A bare parameter takes its type from the type the context expects: a
binding annotation, the parameter of the function being called, a
`List`'s element type, an object field, or a function's return type. An
annotation is allowed anywhere and must agree with the context; with no
context, every parameter must be annotated. A closure may ignore a
parameter by naming it `_`, and, where its type is known, may leave out
the trailing parameters it does not use: it is the same closure with a
`_` for each one it omits. Only trailing parameters can be left out
(`|_, c|` skips the second, `|c|` binds it), a closure never takes more
parameters than its type passes, and an untyped closure (`f = || ...`)
keeps the parameters it declares. An argument passed for an omitted
parameter is handled as one passed to `_`: a view ends as any view
does, and an owned argument nothing binds is dropped when the closure
returns, after its body, in reverse order of the parameters. A
capture list is unaffected: entries with a sigil are captures, and bare
names are parameters, so `|+count, a|` still captures `count`.

```rig
obj Gone
  n: Int

  drop(!@)
    print("drop", @n)

sub each(f: ?sub(Int, Gone))
  f(1, Gone(n: 2))

sub main()
  each(|| print("none"))
  each(|i| print("i", i))
  each(|_, g| print("g", g.n))
```

```output
none
drop 2
i 1
drop 2
g 2
drop 2
```

With a type from context, the body is checked against its return type,
and a body whose type can fail may propagate with `!`
([§13](#13-errors)), as one whose type returns an optional may return
`none` with `?` ([§12](#12-optionals)). Where a generic call takes it
as `?fun(...) -> R!`, the body may propagate too, and its value binds
`R`; a body that gives nothing binds `R` to `Void`, as it does for
`?fun(...) -> R`.
Otherwise the closure returns the type of its last expression, or of
its `return`s when it ends in one, and these give each other no type: a
`return max(3, 4)` beside a `return x` of a `U8` is still an `Int`. A
body ending in any other statement, or in an `if` without `else`,
returns nothing. `return` inside a closure
leaves the closure.

```rig
fun apply(f: fun(Int) -> Int, x: Int) -> Int
  f(x)

fun twice(n: Int) -> Int
  n * 2

sub main()
  add: fun(Int, Int) -> Int = |a, b| a + b
  clamp = |x: Int|
    return 100 if x > 100
    x
  print(add(2, 3), clamp(700), apply(twice, 4))
```

```output
5 100 8
```

### Function types

| Type | Meaning |
|---|---|
| `fun(Int, Int) -> Int` | takes two `Int`s, returns an `Int` |
| `sub(?String)` | takes a `?String`, returns nothing |
| `*fun(Int) -> Int`, `*sub()` | an owned closure of that shape |
| `~fun(Int) -> Int`, `~sub()` | a weak handle to an owned closure |
| `?fun(Int) -> Int`, `?sub()` | a callable view ([below](#callable-views)) |

Function types describe closures bound to locals and function names
used as values. A function type carries no options: a function with
options, inline or in a group, is not a value, and a closure that calls
it names the options it gives ([Functions](#functions)). A function type
writes its result after `->`, as a declaration does; a suffix belongs to the result, so `fun(Int) -> Int!`
returns an `Int!`, and an optional function is `(fun(Int) -> Int)?`. An owned closure is a
shared handle, so `~f` makes a weak handle to it, which upgrades like
any other ([§9](#weak-handles)).

```rig
sub main()
  f: *fun(Int) -> Int = *|a| a + 1
  w: ~fun(Int) -> Int = ~f
  if *w as g
    print(g(1))
  <f
  print(*w == none)
```

```output
2
true
```

### Stack closures

A closure literal without `*` lives in the stack frame of the function
that writes it, so it may not escape. It may be bound to a local
(`f = |...| body`, then called as `f(...)`), called where it is written
(`(|+n| print(n))()`), or passed to a call as a view ([below](#callable-views)).
Anywhere else (a field, an array element, a return value) it is
rejected; make it owned instead. A closure binding is fixed and cannot
be copied or moved; `?f` makes a view of it.

```rig reject
fun make() -> fun() -> Int
  n = 1
  |+n| n
```

```error
closures cannot escape their defining scope
```

A closure's body runs only when the closure is called, so one that is
never called is rejected: alone on a line, discarded with `_ =`, or
bound and never used.

```rig reject
sub main()
  n = 1
  _ = |+n| print(n)
```

```error
this closure is never called: bind it and call it (`f = |...| ...`, then `f()`), or remove it
```

### Callable views

A parameter of type `?fun(A) -> R` or `?sub(A)` takes a **callable
view**: a read view of something to call. It accepts

- a closure literal written in the argument, without `*`;
- a named stack closure passed as `?f`;
- a function name or a `fun` value, as it is;
- an owned closure passed as `?cb`.

A callable view is a view like any `?T` ([§7](#second-class-views)):
the callee may call it and forward it, and the caller's values stay
viewed while it lives. A closure literal passed as a view views what it
captures for the call, so its captures conflict with the call's other
views, and its environment lives until the call returns, dropping
what it moved in. It costs one indirect call per invocation and
allocates nothing.

```rig
obj Res
  id: Int

  drop(!@)
    print("drop", @id)

fun apply(f: ?fun(Int) -> Int, x: Int) -> Int
  f(x)

sub each(xs: ?List[Int], f: ?sub(Int))
  for x in xs
    f(x)

fun double(n: Int) -> Int
  n * 2

sub main()
  v: List[Int] = List()
  !v.push(1)
  !v.push(2)
  total = 0
  each(?v, |!total, n| total += n)
  k = 10
  add_k = |+k, a: Int| a + k
  cb: *fun(Int) -> Int = *|a| a - 1
  print(total, apply(double, 4), apply(?add_k, 4), apply(?cb, 4))
  r = Res(id: 7)
  n = apply(|<r, a| a + r.id, 1)
  print(n)
```

```output
3 8 14 3
drop 7
8
```

No value holds a callable view: it is only a parameter's, a local's,
or a result's type, never a field's, an element's, a module-level
binding's, or a type argument. A function may return one only where it
returns a view its caller passed it, and a closure literal is not
passed to a call whose result could hold it. A call never changes a
closure's environment, so a closure has only read views: `!f` is
rejected.

Only `?fun(...)` and `?sub(...)` written as such are callable views.
A `?T` whose `T` is a function type, in a generic function, a field, or
a payload, is a read view of a function value, and `!fun(...)` a
write view of one, which can be reassigned through; a closure is not
passed there (`?f` of a closure where a `?T` goes is rejected).
`*|...|` makes an owned closure, which is not what a `?fun` parameter
takes:

```rig reject
fun apply(f: ?fun(Int) -> Int, x: Int) -> Int
  f(x)

sub main()
  print(apply(*|a| a + 1, 2))
```

```error
views a closure for the call; write the closure without `*` (remove the `*`)
```

A closure passed to a call is checked with the call's other arguments:

```rig reject
sub each(xs: ?List[Int], f: ?sub(Int))
  for x in xs
    f(x)

sub main()
  c: List[Int] = List()
  each(?c, |!c, n| !c.push(n))
```

```error
cannot change `c` while a read view of it is still in use
```

### Closures called once

A parameter written `f: once ?fun(A) -> R` is a callable view its
function calls at most once. The body calls it, `f(x)`, or passes it to
another `once` parameter, and either uses it up: a second call, a call
in a loop, or a pass to any other parameter is rejected. `once` comes
before a closure's type only.

A closure literal passed to a `once` parameter owns what it moves in
(`|<x|`) as a function owns a parameter taken by value: its one call may
move it out, and drops what it keeps. When the callee never calls it,
the closure's environment drops it. Every other capture is as for any
closure. `time.within` takes its closure this way, so a deadline can
wait for a task started before it ([Deadlines](#deadlines)).

```rig
fun run(f: once ?fun() -> Int) -> Int
  f() + 1

fun take(s: String) -> Int
  s.len

sub main()
  name = String("Ada")
  print(run(|<name| take(<name)))
```

```output
4
```

```rig reject
fun twice(f: once ?fun() -> Int) -> Int
  f() + f()

sub main()
  print(twice(|| 1))
```

```error
`f` is called at most once (`once`), and it is used up already
```

### Owned closures

`*` before the bar list makes an **owned closure**: its environment is
allocated on the heap behind a shared handle of type `*fun(...) -> R` or
`*sub(...)`, which can be stored, passed, returned, cloned (`+cb`),
held weakly, and dropped like any `*T`.

```rig
fun make_counter(start: Int) -> *fun(Int) -> Int
  count: *Cell[Int] = *Cell(start)
  *|+count, step|
    !count.set(count.get() + step)
    count.get()

sub main()
  next = make_counter(100)
  print(next(1), next(10))
  handlers: List[*fun(Int) -> Int] = List()
  !handlers.push(<next)
  !handlers.push(*|x| x * 10)
  for h in ?handlers
    print(h(3))
```

```output
101 111
114
30
```

An owned closure is a method on its own environment: `*|<a, +b, p, q|`
checked against `*fun(P, !Q) -> R` is a value `*Env(a: <a, b: +b)` of
a type whose fields are the captures and whose one method is
`fun invoke(?@, p: P, q: !Q) -> R`, and `h(x, !y)` is
`h.invoke(x, !y)`. So the body reads its captures, and a re-entrant
call is one more read of them. Its parameters and result are any a
function's may be, and follow a function's rules
([Core sentences 4 and 7](docs/CORE.md#2-the-core-in-ten-sentences)): a view it is given,
read or write, lasts the call; what it is given to own, it drops,
returns, or stores through a write parameter, once, also when its body
fails or leaves the parameter out; and its result views only what the
call passed it as a view, never its environment. A function type's parameters and
result are not parts of a value of that type, so a
`List[*sub(!Checker)]` holds no write view.

A stored closure takes a write view as an argument, for one call:

```rig
obj Mapper
  f: *fun(!Checker, Int) -> Int

obj Checker
  calls: Int
  mappers: List[Mapper]

  fun map(!@, m: Int, t: Int) -> Int
    f = +@mappers[m].f
    f(!@, t)

sub main()
  c = Checker(calls: 0, mappers: List())
  double: *fun(!Checker, Int) -> Int = *|k, t|
    k.calls += 1
    t * 2
  !c.mappers.push(Mapper(f: <double))
  r = !c.map(0, 21)
  print(r, c.calls)
```

```output
42 1
```

Calling a closure reads what holds it until the call returns, so a
closure held in `@` is not called with `!@`: the call could
replace it there and free the environment it runs in. Clone the handle
first, as `map` does above, `f = +@mappers[m].f`, which adds one
count.

State that changes between calls lives in a captured `*Cell`, and
what the closure owns it captures with `<`:

```rig
obj Checker
  lookups: Int

  fun global_type(!@, name: ?String) -> Int
    @lookups += 1
    name.len

fun resolver(name: ?String) -> *fun(!Checker) -> Int
  owned = String(name)
  cache: *Cell[Int?] = *Cell(none)
  *|<owned, <cache, c|
    if cache.get() as v
      return v
    n = !c.global_type(?owned)
    !cache.set(n)
    n

sub main()
  c = Checker(lookups: 0)
  array = resolver("Array")
  a = array(!c)
  b = array(!c)
  print(a, b, c.lookups)
```

```output
5 5 1
```

A closure takes a view or an owner, and returns an owner:

```rig
sub main()
  shout: *fun(?String) -> String = *|s| String(s, "!")
  sum: *fun(List[Int]) -> Int = *|v|
    t = 0
    for x in v
      t += x
    t
  v: List[Int] = List()
  !v.push(2)
  !v.push(3)
  print(shout("hi"), sum(<v))
```

```output
hi! 5
```

An owned closure can be stored anywhere, so its environment holds no
view ([§7](#changes-and-shared-storage)): it cannot capture a `?T`,
`!T`, or slice, or a value holding one, nor a `?String` that may view a
String ([§10](#string)); a stack closure can. Nor does it hold a task
or a set of tasks, or a value holding one: its type does not show its
captures, so the task would leave the scope that waits for it, out of
`task.isolate` or hidden in an API object. `*` applies only to a
closure literal, not to a function name or a closure binding: write
`*|a| f(a)`.

```rig reject
fun sq(n: Int) -> Int
  n * n

sub main()
  t = sq(2)&
  f: *fun() -> Int = *|<t| 7
  print(f())
```

```error
an owned closure holds no task: `t` is a `Task[Int]`, which only the scope that waits for it may hold; wait for it first and capture its value
```

---

## 12. Optionals

`T?` holds a `T` or `none`. A plain `T` is accepted where a `T?` is
expected, and `none` needs a known optional type. An object's `T?` is
the size of a `T` when a field of it has a value no `T` holds (address
0 for a `String`, `List`, box, or handle, a spare value for a `Bool` or
a plain enum whose tag has one, the value an object names as its none
([below](#an-object-that-names-its-none)), directly or in a field's own
object), and a `T` beside a flag otherwise, as any other type's is.

| Form | Meaning |
|---|---|
| `a ?? b` | the value inside `a`, or `b` when `a` is `none`; where a `T?` is expected, `b` may be a `T?` too (as may a `catch` handler); where `a` holds a view of a value that copies and `b` is that value, the value the view reaches, copied out ([The fallback of `??`](#the-fallback-of-)) |
| `a == none`, `a != none` | test for absence |
| `a == v`, `a != v` | whether `a` holds the value `v`, a `T` |
| `if a as x` | run the block with `x` bound to the value inside `a`; `else` runs when `a` is `none` |
| `if ?a as x`, `if !a as x` | the same, with `x` a view of the value inside `a` |
| `?a` where a `View?` is expected | a view of the value inside `a`, or `none`: `?a` of an `S?` where a `(?S)?` is expected, of a `String?` where a `(?String)?` is, of a `List[Int]?` where a `([]Int)?` is; `?a` itself is a `?(S?)` |
| `if <a.f as x` | the same, taking the value out of a field and leaving `none` ([§7](#places)) |
| `while a as x` | repeat while `a` produces a value |
| `if a as x and b as y`, `if a as x and x > 0` | bindings and `Bool` conditions joined by `and`; `else` runs when any fails |
| `v if a as x else w` | the same in a ternary: `x` is visible in `v` only, and `w` is the value when `a` is `none` ([Block expressions](#block-expressions)) |
| `a?` | the value inside `a`; when `a` is `none`, the enclosing function returns `none` |

Fields and methods are not reachable through an optional; take the
value out first (`a?.name` does). The name bound by `as` is visible only in its block,
and `as _` tests without binding.

```rig
fun positive(n: Int) -> Int?
  if n > 0
    n
  else
    none

fun describe(m: Int?) -> Int
  if m as v
    v * 2
  else
    0

sub main()
  print(positive(3) ?? 0, positive(-1) ?? 0)
  print(describe(4), describe(none), positive(-5) == none)
```

```output
3 0
8 0 true
```

`a?` mirrors `e!` ([§13](#13-errors)): it is allowed only in a
function returning `T?` (or `T?!`), or in a closure whose type returns
one ([§11](#parameters-and-results)), and not in deferred code. The early return runs deferred code and drops what the
function owns, including values already computed for the same call.

```rig
obj User
  name: ?String
  boss: Int?

fun find(id: Int) -> User?
  return User(name: "ada", boss: 2) if id == 1
  return User(name: "grace", boss: none) if id == 2
  none

fun boss_name(id: Int) -> (?String)?
  find(find(id)?.boss?)?.name

sub main()
  print(boss_name(1), boss_name(2), boss_name(3))
```

```output
grace none none
```

An optional of an owning value (such as the `*T?` `*w` gives) owns
what it holds. `if e as x` over a temporary gives `x` ownership, and it
is dropped at the end of the block. An optional held in a binding is
read where it is: `if m as x` is `if ?m as x`. To take its value, move
or clone it: `if <m as x`, `if +m as x`, and it is unwrapped the same
way: `(<m)?`.

To use the value where it is, make a view of the optional: `if ?m as
x` binds `x` as a read view of the value (`?T`), and `if !m as x` as a
write view (`!T`), through which `x.f = v` changes the value in place
and `x = v` replaces it. `m` stays read-only, or unusable, for the
block, as for any view. A view made through `x` (`!x.f`) may outlive
the block: it keeps `m` limited while it lives, and `x` is not used
while it does (*Core 7*). A `?T?` parameter, or another read view of an
optional, gives its value the same way with `if p as x`; a held write
view is passed on as `!p`, and a write view a call returns is bound as
one.
Plain data read through a `?T?` is copied. In a generic body a `T`,
which may own, is read where it stands, as a `for` reads an element:
only taking it out (`return x`) needs `Copy`. A view cannot give up
a resource it holds, so `?` and `??` reject one.

```rig
obj Res
  n: Int

  drop(!@)
    print("drop", @n)

sub grow(o: !Res?)
  if !o as r
    r.n += 10

fun peek(o: ?Res?) -> Int
  if o as r
    r.n
  else
    0

sub main()
  m: Res? = Res(n: 1)
  grow(!m)
  print(peek(?m))
  if !m as r
    r = Res(n: r.n + 1)
  print(peek(?m))
```

```output
11
drop 11
12
drop 12
```

```rig reject
obj User
  name: ?String

sub main()
  u: User? = none
  print(u.name)
```

```error
`User?`
```

### Joined bindings

An `if` or `while` condition may join several bindings, and `Bool`
conditions among them, with `and`: `if a as x and b as y`,
`if a as x and x > 3`, `while !q.pop() as n and n > 0`. `as` binds
tighter than `and`, and the parts run in order, each only when the ones
before it held. Each binding is visible to the parts after it and to
the body, not to `else`, which runs when any part fails (and a loop
ends then). Each binding takes its own form: `if ?o as x and !p as y`
views from both. A binding made before a part that fails is dropped
before `else` runs. A `while` step may read the bindings (it runs
after the body, before they go) when every binding of the condition is
plain data and no `continue` in the condition can skip one. A
ternary's condition binds the same way, for the value before `if`
([Block expressions](#block-expressions)). `as` stands nowhere else:
not under `or` or `not`, not in a postfix guard's condition (the
statement before it sees no name), and not in an expression.

```rig
fun get(k: Int) -> Int?
  k if k > 0 else none

fun sum(a: Int, b: Int) -> Int
  if get(a) as x and get(b) as y and x < y
    x + y
  else
    0

sub main()
  print(sum(1, 2), sum(2, 1), sum(0, 2))
  xs: List[Int] = List()
  for n in 1..6
    !xs.push(n)
  total = 0
  while !xs.pop() as n and n > 2
    total += n
  print(total, xs.len)
```

```output
3 0 0
12 1
```

```rig reject
fun get(k: Int) -> Int?
  k if k > 0 else none

sub main()
  if get(1) as x or true
    print(1)
```

```error
`as` binds only in the condition of an `if` or `while` block or of a ternary, alone or joined to the rest by `and`
```

### An object that names its none

An object whose one field is an integer or a plain enum may name a
value that field never holds, a member line `none field == value`: its
optional then holds that value for `none`, so a `T?` is the size of a
`T`, and testing one is one compare. Nothing else changes: `none`,
`if n as x`, `??`, `?`, and `==` mean what they mean for any optional,
and an optional of it, `(Node?)?`, holds a flag beside it, since the
none is one value. An object holding a `Node` in a field has an
optional the size of the object too.

- No value of the object holds its none. A constructor given it as a
  constant is an error; one given a value known only when the program
  runs checks it there, and panics when it is the none.
- The field is read-only everywhere, its own module too: only a
  constructor sets it. Make a new object to change it.
- Only a non-generic object with one field names a none, and that field
  is an integer, whose none is a constant it can hold, or a plain enum,
  whose none is one of its variants (`none kind == .empty`). A field's
  default is never its none.

```rig
obj Node
  id: U32
  none id == 0

fun parent_of(parents: ?List[U32], n: Node) -> Node?
  p = parents[Int(n.id)]
  return none if p == 0
  Node(id: p)

sub main()
  parents = List[U32]([0, 0, 1, 1, 2])
  depth = 0
  cur: Node? = Node(id: 4)
  while cur as n
    depth += 1
    cur = parent_of(parents, n)
  print(depth)
```

```output
3
```

```rig reject
obj Node
  id: U32
  none id == 0

sub main()
  n = Node(id: 0)
  m = Node(id: 2)
  m.id = 3
  print(n.id, m.id)
```

```error
a `Node` never holds `id` 0, which is what a `Node?` holds for `none`; write `none` where no `Node` is meant
cannot assign to `m.id`: `id` names the none of `Node` (`none id == ...`), so only its constructor sets it; make a new `Node`
```

### Testing a pattern: `matches`

`x matches P` is a `Bool`: whether `x` matches the pattern `P`, which is
a `match` arm's ([SYNTAX §12](docs/SYNTAX.md#12-patterns)): `.point`,
`.circle(r)`, `.rect(:w, :h)`, `.rect(h: tall)`, a literal, a range, or
a slice pattern (`if xs matches [first, ..rest]`, [Slice
patterns](#slice-patterns)). Several alternatives are a list in parentheses after a
space, `x matches (.a, .b, .c)`, which may end with a comma and spread
over lines. It is the `match` with `P => true` and `_ => false`, and
costs what that `match` costs. Negation follows the comparison rule:
`not x matches (.a, .b)` is `not (x matches (.a, .b))`, as `not s ==
.ready` is `not (s == .ready)`.

In the condition of an `if` or `while`, the names a pattern binds are
bound in the body, and in the rest of the condition after an `and`:
`if s matches .circle(r) and r > 10`. It is a `match` with that one
arm, whose other values fall to `else`. In a ternary's condition they
are bound in the value before `if`, `r * r if s matches .circle(r)
else 0` ([Block expressions](#block-expressions)). Anywhere else, the names flow
right through `and`, and only there: `x matches .ready(s) and s
matches (.done, .cached)` is a `Bool` in a closure too. A name nothing
reads is rejected, as anywhere: where it ends a `Bool`, the pattern
without it is what is meant (`ok = s matches .rect`).
`while e matches .item(x)` repeats while the value matches; its step
cannot read the fields, which live only in the body.

The subject takes a `match`'s sigils, with their meaning
([match](#match)), and one sigil sets how every binding is held: `s`
reads the fields where they are (a copy of plain data, a view of
anything else), `!s` binds write views of them, and `<s` hands the test
the whole value, matched or not; a value made here gives the bindings
its fields. A pattern never clones. Under `<s`, the fields a pattern
leaves out drop at the end of the block, and a value it does not match
drops as the test fails, before `else` runs.

Alternatives bind names only when every one binds the same names, each
with one type: `x matches (.failed(c), .timed_out(c))`. A `match` arm's
alternatives follow the same rule ([match](#match)).

- A list holds two or more alternatives: `x matches (.a)` is rejected
  for `x matches .a`. A pattern followed by a comma, outside brackets or
  before another `.name` inside them, is a list missing its parentheses,
  and `matches(` is no call: write `matches (`.
- No alternative matches everything: `_` or a bare name after
  `matches` is rejected, and to compare with a local, use `==`. A name
  of a module constant compares with it, as in a match arm
  (`n matches LIMIT`).
- No `if` guard in the pattern: the condition joins with `and`.
- `x matches .p` replaces `x as .p`, which is rejected: `as` names a
  value (`if o as v`, `if f() as a, b`), and `matches` tests a pattern.
- A test that always holds is rejected: a pattern of an enum with one
  variant, or alternatives that name every variant, matches every
  value. Bind its fields with `match`.
- An optional subject is rejected rather than failing to match on
  `none`: take its value out first, `if m as s and s matches
  .circle(r)`, or test a payload's optional with `name?` (below).
- `matches` is a word only after a value; anywhere else it is a name.

A payload field that is optional takes `name?`, which matches when it
holds a value and binds the value, or `none`, which matches when it
holds none; `_?` tests that it holds one. An arm with such a test
covers the values it tests, each optional field holding a value or
none: `.ready(r?)` and `.ready(none)` cover `.ready`, and so do four
arms over two fields, or arms over different fields that leave no value
out. An arm whose values the arms before it cover never runs, and is
rejected; a match that misses some names one, `.d(p: none, r: none)`.
By name, the test follows the field: `:note?` binds the field `note`
when it holds a value, `note: n?` binds it as `n`, and `note: none` and
`note: _?` test it. An error's optional field takes no test: bind it,
`.bad(n)`, and test `n == none`.

```rig
enum Shape
  circle(r: Int)
  rect(w: Int, h: Int)
  point

enum State
  failed(code: Int, why: String)
  timed_out(code: Int)
  ready(note: String?)

fun kind(s: Shape) -> ?String
  if s matches .circle(r) and r > 10
    return "big circle"
  if s matches .rect(h: tall) and tall > 3
    return "tall rect"
  if s matches .point
    return "point"
  "other"

fun radius(m: Shape?) -> Int
  if m as s and s matches .circle(r)
    r
  else
    0

fun code(s: ?State) -> Int
  if s matches (.failed(code: c), .timed_out(c))
    return c
  0

sub main()
  print(kind(.circle(r: 20)), kind(.rect(w: 1, h: 5)), kind(.point), kind(.circle(r: 1)))
  print(radius(.circle(r: 5)), radius(.point), radius(none))
  shapes: List[Shape] = List()
  !shapes.push(.point)
  !shapes.push(.rect(w: 2, h: 2))
  flat = 0
  for s in ?shapes
    flat += 1 if s matches (.point, .rect)
  print(flat, code(.timed_out(code: 7)), code(.ready(note: none)))
  s: State = .ready(note: String("hi"))
  if <s matches .ready(note?)
    print(<note)
```

```output
big circle tall rect point other
5 0 0
2 7 0
hi
```

A tested arm, and a module constant after `matches`:

```rig
LIMIT = 3

enum Job
  run(id: Int?, note: Int?)
  idle

fun kind(j: Job) -> Int
  match j
    .run(id: _?, note: _?) => 1
    .run(id: _?, note: none) => 2
    .run(id: none) => 3
    .idle => 0

sub main()
  print(kind(.run(id: 1, note: none)), kind(.run(id: none, note: 2)), kind(.idle))
  n = 3
  print(n matches LIMIT, n matches (1, 2))
```

```output
2 3 0
true false
```


### The fallback of `??`

The fallback of `??` may be a jump: `a ?? return v`, `a ?? return`,
`a ?? break`, `a ?? break v`, or `a ?? continue`. When `a` is `none`
the jump runs, exactly as the statement would: `return` is checked
against the function's result, `break` and `continue` apply to the
innermost loop or name a label (`a ?? continue $outer`), and leaving
drops what the scope owns. In a `while` header the first `:` starts the
step, even after a jump (`while a ?? break : i += 1`), and a jump there
may name a label (`while a ?? break $outer : i += 1`). The jump takes the rest of the expression as its value,
and the left side of `?? return` is the whole expression before it, as
for `catch` (`a and b ?? return` is `(a and b) ?? return`), except in a
chain of `??`, where the jump belongs to the nearest one:
`a ?? b ?? return v` is `a ?? (b ?? return v)`. A chain of `??` reads
left to right, and gives what `a ?? (b ?? c)` gives, so each fallback is
the value inside, not another optional.
Where `a ?? b` is only read, it reads the value inside `a`, or `b`,
where it is ([§7](#temporaries)). Where it is taken, it takes from each
side: the optional may hold an owning value when it is made there
(`make(k) ?? return`, `make(k) ?? make(0)`) or moved (`<o ?? return`,
`<h.f ?? return`, which leaves `none`), but not when it is reached
through a view, which gives up nothing. Anything
else on the right of `??` is a value of the optional's type, or of the
value it views (below), so a bare error value is no fallback:
`?? E.missing` is rejected, and failing is written
`?? return E.missing` in a fallible function.

```rig
error E
  missing

fun find(xs: ?List[Int], k: Int) -> Int?
  for i, x in xs
    return i if x == k
  none

fun index_of(xs: ?List[Int], k: Int) -> Int!
  i = find(xs, k) ?? return E.missing
  i + 1

sub main()
  xs: List[Int] = List()
  for n in 1..4
    !xs.push(n * 10)
  total = 0
  for k in [10, 15, 30]
    i = find(?xs, k) ?? continue
    total += i
  print(total, index_of(?xs, 20) catch 0, index_of(?xs, 25) catch 0)
```

```output
2 2 0
```

When `a` holds a view, `?T` or `!T` (a `(?T)?`, such as `get` returns),
and the fallback is no view of the value but the value itself, `a ?? b`
is the value: what the view reaches, copied out when `a` has one, and
`b` when it is `none`. It is `if a as v` then `v` else `b`, with `v`
copied ([Reading](#reading)), so it needs a `T` that copies: a number,
a plain object or enum, or an optional of one. The copy limits nothing
but what the views it holds limit, so `n = m.get(k) ?? 0` leaves `m`
free to change. A fallback that is a view (`?? ?d`), a jump, or `none` where
an optional view is expected keeps the view instead, and a binding
with no type then reads a view of a number as the number. `catch` does
the same for a fallible view (`(?T)!`). A `T` that does not copy, such
as a `String` or a `List`, is not copied out: make the fallback a view,
which gives the view, and clone that for a value of its own. A fallback
made in the statement is viewed there, so the value is a view of either:
used in its statement it works, `print(m.get(k) ?? String("none"))`, and
kept it is rejected, since the new value ends with the statement;
`s = +(m.get(k) ?? String("none"))` clones the value found or the new
one, since a `+` on `m.get(k)` would copy only the view. Nor is a type parameter `T` in a generic body copied out, which may
not copy in every instance: `o ?? d` of an `o: ?(T?)` and a `d: ?T` is a
`?T`.

```rig

obj Point
  x: Int
  y: Int

sub main()
  counts = Map[String, Int]()
  for w in ["a", "b", "a"]
    n = counts.get(w) ?? 0
    !counts.put(String(w), n + 1)
  print(counts.get("a") ?? 0, counts.get("z") ?? 0)
  at = Map[String, Point]()
  !at.put(String("home"), Point(x: 1, y: 2))
  p = at.get("home") ?? Point(x: 0, y: 0)
  !at.put(String("home"), Point(x: 5, y: 5))
  print(p.x, (at.get("away") ?? Point(x: 0, y: 0)).y)
  names = Map[String, String]()
  !names.put(String("a"), String("ada"))
  s = +(names.get("b") ?? ?String("nobody"))
  print(s)
```

```output
2 0
1 0
nobody
```

```rig reject

sub main()
  names = Map[String, String]()
  s = names.get("a") ?? String("nobody")
  print(s)
```

```error
`(names.get("a") ?? String("nobody"))` may give the new value `String("nobody")`, and a view of a value made here ends with the statement: write `+(names.get("a") ?? String("nobody"))` for a value of its own
```

---

## 13. Errors

> **Core 10:** `e!` propagates a failure, and `e?` propagates an absence.

A function whose return type is `T!` may fail, and so may a `sub`
marked `!` (`sub save(n: Int)!`, of type `sub(Int)!`). A call to it
must say what happens to the failure, visibly:

- `f()!` propagates it: the enclosing function fails with the same
  error. The enclosing function must itself return a `T!`, be a
  fallible `sub`, or be the top-level `sub main()` or a `test`. A failure
  that leaves `main` ends the program after `main`'s drops: it writes
  `error: E.name` to stderr, then, in a debug build, its trace
  ("A failure's trace"), and exits with status 1.
- `f() catch fallback` handles it: the value of the call, or `fallback`
  when it fails. The fallback may be a jump, as after `??`
  ([§12](#12-optionals)): `f() catch return -1`, `f() catch |e| return e`,
  `f() catch break`, `f() catch continue`.
- `catch` binds as `??` does, and the two read left to right, as Zig's
  `catch` and `orelse` do ([SYNTAX §6](docs/SYNTAX.md#6-operators-and-precedence)):
  `f() catch none ?? -1` is `(f() catch none) ?? -1`, and a handler is
  an operand of the operators that bind tighter, so one that compares,
  joins with `and` or `or`, or chooses with `if` is parenthesized:
  `f() catch |e| (1 if e == E.bad else 2)`. A jump handler takes the rest
  of the expression, and the whole expression before it, as a jump
  after `??` does; a handler below `catch |e|` is a block.
- A `catch` whose value goes nowhere, a statement or the value of
  `_ =`, may have a handler that gives nothing: `f() catch |e| print(e)`
  handles the failure and goes on. A handler that gives a value gives
  the fallback, as anywhere (`f() catch 0`). A value that owns what it
  must release is dropped visibly, so only `_ = make() catch |e| ...`
  may throw it away so.

An error is a value a caller handles. A state the program cannot go on
from is a bug, for `panic` ([§17](#panic)), which no caller sees.

```rig
error Parse
  empty

fun parse(s: ?String) -> Int!
  return Parse.empty if s.len == 0
  s.len

sub main()
  parse("") catch |e| print("failed", e)
  parse("") catch 0
  print("done")
```

```output
failed Parse.empty
done
```

A bare call to a fallible function is rejected, and so is `!` on a call
that cannot fail. A call of one of std's listed makers, `Date.new`,
`Time.new`, `DateTime.new`, `Timestamp.from_unix_s`, `from_unix_ms`,
`from_unix_us`, and `TimeZone.fixed` of `std.datetime` ([STD](docs/STD.md#stddatetime)),
and `Duration.from_parts` of `std.time`, whose every argument is an integer Rig computes as it checks the
program (a literal, a constant ([§3](#constants)), a compile-time
function's value, a type's limit such as `Int.max`, a binding of the
same function that never changes and holds one, and operators and
ternaries over these; not a closure's capture, nor a compile-time
parameter in its function's body) is checked as Rig compiles: it cannot
fail, so it gives the plain type and takes no `!`, and a constant the
maker refuses is rejected, a task of the call too. With any argument
known only as the program runs, the call is fallible, as declared, and
the error that asks for its `!` names that argument. `TimeZone.named`
of `std.datetime` given a string literal is checked the same against
the names of its zone data: a name the data holds gives the plain
`TimeZone`, and one it does not is rejected, offering the nearest name.
The `format` of a `Date`, `Time`, `DateTime`, or `ZonedDateTime` takes
only a format string Rig knows as it checks the program, a string
literal or a constant bound to one, and checks its directives against
the type: a string that suits gives the plain `String`, one that does
not is rejected naming the directive, and any other argument is
rejected with `try_format`, which is fallible, as the fix.
`time.duration` of
a duration form that cannot fail gives the plain `Duration` the same way
([Durations](#durations)):

```rig
use std.datetime

fun new_year(y: Int) -> datetime.Date!
  datetime.Date.new(y, 1, 1)!

sub main()!
  print(datetime.Date.new(2026, 1, 31), new_year(2027)!)
```

```output
2026-01-31 2027-01-01
```

```rig reject
use std.datetime

sub main()
  print(datetime.Date.new(2023, 2, 29))
```

```error
February 2023 has 28 days; write a day from 1 to 28
```

A `drop` body and a `defer` cannot propagate, and a
closure propagates only when its type can fail: one checked against
`?fun(?String) -> Int!`, `?sub(?String)!`, or `*fun(?String) -> Int!`
sends the failure of its `!` to whoever calls it, as a function does.
A closure whose type cannot fail, or whose type is inferred from its
body, handles failures with `catch`. A fallible type stands only where
a call's result is named: the return type of a function or of a
function type (`fun(Int) -> Int!`, `sub(Int)!`, `*fun(Int) -> Int!`),
and the result a task holds, `Task[Int!]` ([§18](#18-tasks)). A plain
`T` is accepted where `T!` is expected. `E!` for an error set `E` is
rejected: a failure and a success would both be `E` values. So is a
generic `T!` whose `T` an error set fills.

```rig
error Parse
  empty

fun parse(s: ?String) -> Int!
  return Parse.empty if s.len == 0
  s.len

sub each(xs: []?String, f: ?sub(?String)!)!
  for x in xs
    f(x)!

sub main()
  total = *Cell(0)
  each(["ab", "c"], |+total, l| !total.set(total.get() + parse(l)!))!
  each(["ab", ""], |+total, l| !total.set(total.get() + parse(l)!)) catch |e| print("failed", e)
  print(total.get())
```

```output
failed Parse.empty
5
```

```rig
error SaveError
  full

sub save(n: Int, used: !Int)!
  return SaveError.full if used >= 2
  used += 1
  print("saved", n)

sub main()
  used = 0
  save(1, !used)!
  save(2, !used)!
  save(3, !used) catch |e|
    print("not saved:", e)
```

```output
saved 1
saved 2
not saved: SaveError.full
```

```rig
fun parse_len(s: ?String) -> Int!
  s.len

fun double_len(s: ?String) -> Int!
  parse_len(s)! * 2

sub main()
  print(double_len("four")!)
  print(parse_len("abc") catch 0)
```

```output
8
3
```

```rig reject
fun parse_len(s: ?String) -> Int!
  s.len

sub main()
  n = parse_len("abc")
```

```error
must be wrapped with `!` (propagate) or `catch` (handle)
```

A jump as the handler leaves instead of giving a value:

```rig
error E
  bad

fun parse(s: ?String) -> Int!
  return E.bad if s == "x"
  s.len

fun size(s: ?String) -> Int
  n = parse(s) catch return -1
  n * 10

sub main()
  seen = 0
  for w in ["a", "bb", "x", "dddd"]
    seen += parse(w) catch break
  print(size("abc"), size("x"), seen)
```

```output
30 -1 3
```

### Failing

A fallible function fails by returning an error value: `return E.name`
(a member of an error set, [§3](#error-sets)), a binding of an error
set's type, or an error it caught. The error value may be a branch of
the returned value, of a ternary or a `match` (`return n if ok else
E.bad`), and nowhere deeper: failing is always written, so an error
value anywhere else a `T!` is expected, such as a function's last
expression or a branch block's, is rejected
([CORE 10](docs/CORE.md#2-the-core-in-ten-sentences) shows it). The
failure leaves the function the way `!` does: every `defer` and
`errdefer` of the scopes it leaves runs. Only a function returning `T!`
can fail.

```rig
error Bad
  odd

fun half(n: Int) -> Int!
  return n / 2 if n % 2 == 0 else Bad.odd

sub main()
  print(half(4) catch -1, half(3) catch -1)
```

```output
2 -1
```

Failing always names the error set. Where a `T!` is expected, a bare
`.name` is a variant of `T`, even when an error set has a member of the
same name, and it is rejected when `T` has no such variant: in a
`return`, a function's last expression, a branch or arm value, and a
closure whose type can fail.

```rig
enum Color
  red
  missing

error Lookup
  missing

fun pick(n: Int) -> Color!
  return Lookup.missing if n < 0
  return .missing if n == 0
  .red

sub main()
  print(pick(1) catch .red, pick(0) catch .red, pick(-1) catch .red)
```

```output
.red .missing .red
```

```rig reject
error Lookup
  missing

fun find(n: Int) -> Int!
  return .missing if n < 0
  n
```

```error
`.missing` is not a value of `Int`; to fail, name the error set: `Lookup.missing`
```

### A failure's trace

In a debug build (`rig run`, `rig test`, `rig build` without
`--release`), a failure that leaves `main` is shown with its trace: after
the `error:` line, a line `  file.rig:L:C in NAME` for each site the
failure passed, innermost first: its place, then the function it is in,
named as Rig names it elsewhere (`Date.add` for a method, `a closure in
main` for a closure, `test "name"` for a test; a task's body is its
function). The first is the failing `return` where it
began, and each after it a `!` that passed it on, out to the `!` in
`main`. `rig test` shows a failing test's trace the same way, after its
`FAIL` line. The trace is what happened:

- A failure a `catch` handled leaves no site, and one made in a handler
  (`f() catch |e| return Other.bad`) keeps the sites of the failure it
  handled, then its own `return`.
- A failure that passes through a closure, or a function that calls one,
  keeps the sites it passed in each.
- A failure a task gives its waiter (`>t!`, a set's wait, `task.all`),
  and one `task.isolate` or `par` passes on, keeps the sites it passed in
  the task, then the waiter's.
- A failure that began in the runtime or a Zig shim starts at the first
  `!` in Rig code.
- A `defer` or `errdefer` that handles another failure with `catch`, as
  the failure leaves its function, drops the place where the failure
  began: the trace then starts at the first `!` that passed it on.

A trace holds the first 32 returns the failure made, the runtime's
among them, and counts the rest on a last line, `  (N more)`. An
executable carries its own places, and reads each address's line from
its debug information: without it, as from `rig build --strip`, or on
the Mac once the objects Zig left in the package are removed, a failure
shows the `error:` line alone. So does an interrupt that ends `main`,
which shows nothing at all. A release build (`--release`) shows the
`error:` line alone: the trace comes from Zig's error return traces,
which a release build leaves out, as they cost a few percent on code
that can fail.

```rig
error Config
  missing

fun port(line: ?String) -> Int!
  return Config.missing if line.len == 0
  line.len

fun ports(a: ?String, b: ?String) -> Int!
  port(a)! + port(b)!

sub main()
  print(ports("80", "8080")!)
  print(ports("80", "")!)
```

```output
6
```

```stderr exit=1
error: Config.missing
  main.rig:5:3 in port
  main.rig:9:14 in ports
  main.rig:13:9 in main
```

### Naming the error

`f() catch |err| handler` names the error for the handler. Its type is
the set `f` declares ([Declared sets and fields](#declared-sets-and-fields)):
`-> T!E` gives `err` the type `E`, and a `match` that names every
member of `E` needs no `_`. A function declared `-> T!` may fail with
any error, so `err` then has the type `error` ([Any error](#any-error)),
and a `match` on it ends with a `_` arm. `err` is tested for a
member (`err matches E.name`), matched by them (`E.name =>`),
printed, and returned from a fallible function. It is the handler's own: `<err` or `return
err` moves it on, and `+err` clones it. The handler may be a block.

An error is its set's member: a failure with `Net.timeout` is not
`Disk.timeout`, so `err matches Disk.timeout` is false for it and a
`Disk.timeout =>` arm does not match it. A set of another module is
named through the module: `io.IoError.eof`, also as a pattern. A bare
`.name` tested or matched with `err` is the member of the one error
set that may mean it: the module's own sets, private ones included, and
the `pub` sets of the modules it reaches through its imports; another
module's private set never counts. It is rejected when no such set has
a member `name`, and when several do: the error lists each as the
module writes it, saying which module to import to name one it only
reaches, and the comparison or pattern names the set.

```rig
error ParseError
  empty
  too_long

fun parse_len(s: ?String) -> Int!
  return ParseError.empty if s == ""
  return ParseError.too_long if s.len > 5
  s.len

fun describe(s: ?String) -> ?String
  n = parse_len(s) catch |err|
    match err
      .empty => return "empty"
      _ => return "too long"
  "length ok" if n > 2 else "short"

sub main()
  print(parse_len("abc") catch -1, parse_len("") catch -1)
  print(describe(""), describe("abcdefg"), describe("abcd"))
  x = parse_len("") catch |err|
    print("failed with", err)
    0
  print(x)
```

```output
3 -1
empty too long length ok
failed with ParseError.empty
0
```

```rig
error Net
  timeout
  refused

error Disk
  timeout

fun fetch(n: Int) -> Int!
  return Net.timeout if n == 1
  return Disk.timeout if n == 2
  return Net.refused if n == 3
  n

fun describe(n: Int) -> ?String
  _ = fetch(n) catch |err|
    match err
      Net.timeout => return "network timeout"
      Disk.timeout => return "disk timeout"
      .refused => return "refused"
      _ => return "other"
  "ok"

sub main()
  print(describe(1), describe(2), describe(3), describe(4))
  x = fetch(2) catch |err|
    print(err, err matches Net.timeout, err matches Disk.timeout)
    0
  print(x)
```

```output
network timeout disk timeout refused ok
Disk.timeout false true
0
```

```rig reject
error Net
  timeout

error Disk
  timeout

fun fetch() -> Int!
  return Disk.timeout

sub main()
  n = fetch() catch |err| (1 if err matches .timeout else 2)
  print(n)
```

```error
error sets `Net` and `Disk` both have a member `timeout`; name the set: `Net.timeout` or `Disk.timeout`
```

```rig reject
error ParseError
  empty

fun plain(n: Int) -> Int
  return ParseError.empty if n < 0
  n
```

```error
type mismatch: expected `Int`, got `ParseError`
```

### Any error

> **Core §2:** A failure moves its error.

The type `error` holds an error of any set, wherever a type goes: a
parameter, a field, a result, an optional, a List's element. A member of
any set is accepted where an `error` is expected. Written without its
set, `.name` or `.name(fields)`, a member where an `error` goes is of the
one set that may mean it, as one compared with `err` is
([Naming the error](#naming-the-error)), and where a union goes, of the
one set the union joins that has it; it then goes there as `E.name`
does. `error` is owning in
every program ([kinds](#kinds-of-value)): a bare use where its value is
taken is rejected, `<e` moves it, `+e` clones it, and `?e` views it. It
is compared, matched, and printed as `err` is above, and a fallible
function fails with it by `return e`. `error!` is rejected, as `E!` is.

```rig
error Net
  timeout

error Disk
  full

fun fetch(n: Int) -> Int!
  return Net.timeout if n == 1
  return Disk.full if n == 2
  n

sub main()
  seen: List[error] = List()
  for n in [1, 2, 3]
    v = fetch(n) catch |e|
      !seen.push(<e)
      0
    print(v)
  for e in seen
    print(e)
```

```output
0
0
3
Net.timeout
Disk.full
```

```rig
error Parse
  bad(at: Int)

error Disk
  full

error Load = Parse | Disk

sub report(e: error, why: Load)
  print(e, why)

sub main()
  report(.bad(at: 3), .full)
  seen: List[error] = List()
  !seen.push(.full)
  print(seen[0])
```

```output
Parse.bad(at: 3) Disk.full
Disk.full
```

```rig reject
error E
  bad

fun f() -> Int!
  return E.bad

sub main()
  n = f() catch |err|
    a = err
    print(a)
    0
  print(n)
```

```error
`err` owns an `error`, which can't be copied by `=`: write `<err` to move it, `+err` to clone it, or `?err` to view it
```

### Declared sets and fields

A function may declare the set it fails with, `-> T!E` or `sub f()!E`,
and `T!` stays any error. Sets combine by a named union,
`error L = A | B`, which lists no members of its own. `catch |err|`
gives `err` the type of the callee's set, so a `match` on it names
every member and needs no `_`, and an arm `g: E =>` narrows an `error`,
or a union, to a set. `!` and a failing `return` keep to the set the
function declares: the callee's set, or the error's, must be inside it,
and `error` is inside none. No conversion runs at `!`; a union is how a
function takes in several callees' sets. A function that fails with `A`
is passed where a `?fun(...) -> T!L` goes when `L` holds `A`. An error
of `A` goes where an `L` or `error` goes, and is viewed where a view of
one goes: a member without fields as itself, a constant; an error a
binding holds, of a set with fields, as itself where a view of `error`
or of a union with fields goes; and a member with fields made there
once a binding holds it as the union (`k: L = A.x(n: 1)`, then `?k`).
Waiting for
a task also fails with `task.Error`, so a task's set, and the set of an
actor's method called through a handle, holds it (`time.sleep` and
`task.check` declare `!task.Error`).

A member may also carry fields, as an enum's variant does
([CORE §2](docs/CORE.md#2-the-core-in-ten-sentences), "A failure moves
its error"). A field never holds a view or a `*` or `~` handle, and
always clones; a member that holds `error`, or a set whose members have
fields, holds it boxed (`cause: ^error`). The error moves up through
`!`, and `catch |err|` owns it: the handler reads it, matches it, keeps
it, or passes it on (`return err`), and it drops when the handler ends.
A `catch` that binds no name drops it before its handler runs. A
pattern names a member with its set, `E.name(fields)`, or alone,
`.name(fields)`, where one set the subject may be has it; `E.name`
without parentheses, a pattern or `e matches E.name`, tests the member
and compares no fields. `==` compares two errors, fields and all, and
`e == E.name` is rejected, its fix `e matches E.name` (`!=`, `not e
matches E.name`), since it read as a test of the member that compared
fields. An error prints as `E.name(field: value, ...)`; a
set named `Error` that a module other than the program's root declares
has the module's name before it, `file.Error.not_found`. `main` or a
`test` that fails with one shows it so. A task, a set's
waits, `task.all`, `par`, `task.isolate`, `task.supervise`,
`time.within`, and an actor's method hand a failure's fields to whoever
waits. The fields are kept apart from the result, made only as a
function fails: a `T!E` is as large as a `T!` whose set has none, and
the error a handler holds is two words, its member and where its fields
are. So an error of a set with fields owns them, and moves, as `error`
and a union with fields do, whatever its fields' types; `+e` clones it.

A set declared `open error E` may gain members, and its members fields,
in a later version without breaking the programs that use it, as
std's sets do (`file.Error`, `json.Error`). A `match` on one, or on a
union that joins one, ends with `_` (an arm `g: E =>` covers all of
`E`), and a pattern binds an open member's fields by name only,
`.not_found(:path)`, never by place, so a field added later breaks no
pattern. A field added to an open set's member later has a default, and
the member is built naming its fields, `file.Error.not_found(path:
root)`, never by position, so building it breaks no program either: a
defaulted field is left out, and a one-field member built by position,
`file.Error.not_found(root)`, is fixed by naming the field. A member
with fields written bare, `file.Error.not_found`, is rejected with the
fields it needs named. A
`match` whose value goes nowhere is fixed with `_ => pass`,
which none of today's members reach; elsewhere the fix is a suggestion,
since the writer chooses the value.

```rig
error GlobError
  bad_range
  star_star

fun error_text(err: GlobError) -> Static
  match err
    .bad_range => "bad range"
    .star_star => "star star"

fun parse(p: ?String) -> Int!GlobError
  return GlobError.star_star if p == "a**"
  return GlobError.bad_range if p == "["
  p.len

fun loose(p: ?String) -> Int!
  parse(p)!

sub main()
  for p in ["ab", "[", "a**"]
    n = parse(p) catch |e|
      print(error_text(e))
      0
    print(n)
  m = loose("[") catch |e|
    match e
      g: GlobError => print(error_text(g))
      _ => print("other")
    -1
  print(m)
```

```output
2
bad range
0
star star
0
bad range
-1
```

```rig
error Net
  timeout

error Disk
  full(path: String)

fun fetch(n: Int) -> Int!
  return Net.timeout if n == 1
  return Disk.full(path: String("/tmp")) if n == 2
  n

sub main()
  seen: List[error] = List()
  for n in [1, 2, 3]
    v = fetch(n) catch |e|
      !seen.push(<e)
      0
    print(v)
  for e in seen
    print(e)
```

```output
0
0
3
Net.timeout
Disk.full(path: "/tmp")
```

```rig
error IoError
  closed

error ParseError
  bad(pos: Int)

error LoadError = IoError | ParseError

fun read(n: Int) -> Int!IoError
  return IoError.closed if n < 0
  n

fun parse(n: Int) -> Int!ParseError
  return ParseError.bad(n) if n > 9
  n

fun load(n: Int) -> Int!LoadError
  parse(read(n)!)!

sub main()
  for n in [3, -1, 12]
    v = load(n) catch |e|
      match e
        IoError.closed => -1
        ParseError.bad(pos) => -100 - pos
    print(v)
```

```output
3
-1
-112
```

```rig reject
error A
  x

fun loose() -> Int!
  1

fun narrow() -> Int!A
  loose()!
```

```error
`loose` may fail with any error, and `narrow` declares `Int!A`: catch it, or declare `-> Int!`
```

```rig reject
error A
  x

error B
  y

fun f() -> Int!A
  return B.y
```

```error
`B.y` is not in `A`, the error set `f` declares
```

```rig reject
error P
  bad(text: ?String)
```

```error
an error's field never holds a view: hold a `String` or a `Static`
```

```rig reject
obj Random unique
  seed: Int

error U
  bad(r: Random)
```

```error
an error's fields must clone, and `Random` is unique
```

```rig reject
error A
  x

error L = A
  extra
```

```error
a union of error sets lists no members of its own; declare a set for `extra` and join it
```

```rig reject
error E
  bad(msg: String)

fun f() -> Int!E
  return E.bad(msg: String("x"))

sub main()
  n = f() catch |err|
    keep = <err
    print(err)
    0
  print(n)
```

```error
use of `err` after move
```

```rig
open error Net
  timeout
  refused(address: String)

fun connect(n: Int) -> Int!Net
  return Net.timeout if n == 1
  return Net.refused(address: String("x:80")) if n == 2
  n

sub main()
  for n in [1, 2, 3]
    v = connect(n) catch |e|
      print(e matches .timeout)
      match e
        .refused(:address) => print("refused", address)
        _ => pass
      0
    print(v)
```

```output
true
0
false
refused x:80
0
3
```

```rig reject
open error Net
  refused(address: String)

fun why(e: Net) -> Int
  match e
    .refused(a) => a.len
    _ => 0
```

```error
`refused` is a member of an open error set, which may gain fields: bind its field by name, `.refused(address: a)`
```

### Generic sets

A function may take the set it fails with as a type parameter written
after `!`: `fun total[E](xs: []?String, f: ?fun(?String) -> Int!E) -> Int!E`.
Such a parameter is bound only to a set, a union, or `error`, and a
call binds it from the failure of a callback, as `T` binds from a
value: one failing with `Bad` gives `E = Bad`, one failing with any
error `E = error`. Two callbacks of different sets conflict, and the
caller names a union that holds both, `total[L](...)`. A closure
literal binds no set: it fails with the set another argument, the type
expected of the result, or brackets give, and with none of them with
any error. The call fails with the set it binds, so its `catch` names
`Bad`'s members and needs no `_`.

In the body, `!` passes a failure of `E` into a function that declares
`E`, and no other set fits: `E` may be any set, and only `E` and
`error` hold it. `catch |e|` of such a call gives `e: E`, which does
what an `error` does (a `match` with `_`, narrowing, printing, widening
to `error`), and `return e` fails with it again. A signature writes the
parameter only after `!` and only in a callable view: `e: E`,
`List[E]`, `-> E`, and `fun(Int) -> Int!E` or `*fun(Int) -> Int!E` as
a parameter's type are rejected. A task over such a function needs a
set that holds `task.Error`, as every task does.

```rig
error Bad
  empty
  long(n: Int)

fun size(s: ?String) -> Int!Bad
  return Bad.empty if s.len == 0
  return Bad.long(n: s.len) if s.len > 3
  s.len

fun total[E](xs: []?String, f: ?fun(?String) -> Int!E) -> Int!E
  n = 0
  for x in xs
    n += f(x)!
  n

sub main()
  for xs in [["ab", "c"], ["ab", "abcde"], ["", "a"]]
    v = total(xs, size) catch |e|
      match e
        .empty => -1
        .long(n) => -n
    print(v)
```

```output
3
-5
-1
```

```rig reject
error Bad
  empty

fun g(n: Int) -> Int!Bad
  return Bad.empty if n == 0
  n

fun apply[E](n: Int, f: ?fun(Int) -> Int!E) -> Int!E
  g(n)! + f(n)!
```

```error
`g` may fail with `Bad`, which `E`, the error set `apply` declares, does not hold
```

---

## 14. Modules

A module is a file or a directory, named by its path from the directory
of the program's root file, whichever module says it: `use name`
imports `name.rig` or the directory `name/` (a program may not have
both), and `use a.b.c` the directory `a/b/c/`. The import binds the
path's last name, so `use a.b.c` names the module `c`. Each name of the
path is spelled as on disk, case included, and names starting with
`__rig` are reserved for the compiler. `use std.name` imports the
standard library's module `name` ([STD.md](docs/STD.md)), which ships
with the compiler; it is a different module from a `name.rig` beside
the program. The module's `pub` declarations
are then reached as `name.decl`, and its types are named `name.Type` in
annotations. Only its own declarations are: a built-in that every
module sees, `List` or `print`, is no member of any (`geo.List` is
"no member `List` in module `geo`", as an expression and as a type). A type's members are named through the module too:
`name.Type.function(...)` calls an associated function, and
`name.Enum.variant` names a variant. Imports are checked in dependency
order, each module once; a cycle is an error.

```rig file=geo.rig
pub obj Point
  pub x: Int
  pub y: Int

  pub fun at(x: Int, y: Int) -> Point
    Point(x: x, y: y)

  pub fun sum(?@) -> Int
    @x + @y

pub enum Dir
  north
  east

pub fun origin() -> Point
  Point(x: 0, y: 0)
```

```rig
use geo

fun total(p: ?geo.Point) -> Int
  p.sum()

sub main()
  p: geo.Point = geo.Point(x: 1, y: 2)
  q = geo.Point.at(3, 4)
  d = geo.Dir.east
  print(total(?p), geo.origin().sum(), q.sum(), d)
```

```output
3 0 7 .east
```

`use ... as other` names the module `other` in this file instead. Two
imports may not bind one name, so a program that uses both
`std.math` and its own `math.rig` names one of them with `as`:

```rig file=math.rig
pub fun twice(n: Int) -> Int
  2 * n
```

```rig
use std.math
use math as mine

sub main()
  print(math.gcd(12, 18), mine.twice(4))
```

```output
6 8
```

```rig file=math.rig
pub fun twice(n: Int) -> Int
  2 * n
```

```rig reject
use std.math
use math

sub main()
  print(math.twice(4))
```

```error
two imports bind the name `math`; name one of them with `as`
```

A `use` whose module its file never names is an error, and the fix
`rig check --fixes=json` gives deletes its line. A name counts wherever
the check meets it: in an expression, a type, a test block, a generic
body, and either branch of an `if` on the target
([The target](#the-target)), which Rig checks for every target alike,
so a module only one target's code names is used.

```rig reject
use std.math
use std.text

sub main()
  print(math.gcd(12, 18))
```

```error
`text` is imported but never used; delete `use std.text`
```

Only `pub` declarations are visible to importers. A `pub` function may
take or return a private type: importers can hold the value and use its
`pub` fields and methods, though they cannot name the type.

A field or method is private to its module unless it is declared `pub`:
`pub x: Int`, `pub x: Int = 0`, `pub fun sum(?@) -> Int`,
`pub sub push(!@, x: Int)`. Inside the declaring module every member
is visible; another module that reads or writes a private field, or
calls a private method or associated function, is rejected, whichever
way it reaches the member: through a view, a `*T` handle, a `^T`, or
an instance of a generic type. Another module constructs an object with
its fields given only when every one of its fields is `pub`; a type with
a private field is made by its own module, which can hand it out
through a `pub` function. `T()`, with no fields given, makes an object
whose every field has a default, from any module, private fields
included, since it sets only the values the type itself chose; it is a
field's default too ([§3](#objects)), as `List()` is, and works for a
generic object (`boxes.Stack[Int]()`). An enum's variants and their
payload fields are always public, since they are the type's shape; its
methods follow the rule above. A `drop` body is not called by name, so
it takes no `pub`.

A field declared `pub ?name: T` (also `pub ?name: T = v`) is public to
read and private to write: any module reads it, makes read views of
it, and walks it, and only its own module writes it. Another module
that assigns it or a part of it, makes a write view of it (a `!`, a call of a
method that writes it, `swap`, a `for` or header that writes
it), or takes it out with `<`, is rejected, through a view, a `^T`, or
an instance alike. The `?` is the read sigil: other modules get a read
view. It needs `pub`, since a private field is read by no other module,
and it is not an optional type: `pub ?len: Int` is a read-only `Int`,
and `pub len: Int?` an optional one anyone writes. Read-only stops at a
shared handle: with `pub ?h: *Cell[Int]`, another module cannot point
`h` at another Cell, but `!t.h.set(5)` changes the shared Cell, since a
handle is only read and a Cell changes by a marked call.

```rig file=bank.rig
pub obj Account
  pub owner: ?String
  balance: Int

  pub fun total(?@) -> Int
    @balance

  sub audit(?@)
    print("audit", @balance)

pub fun open(owner: ?String) -> Account
  Account(owner: owner, balance: 100)
```

```rig
use bank

sub main()
  a = bank.open("ada")
  print(a.owner, a.total())
```

```output
ada 100
```

Here `audit` and `balance` are private to `bank`:

```rig file=bank.rig
pub obj Account
  pub owner: ?String
  balance: Int

  pub fun total(?@) -> Int
    @balance

  sub audit(?@)
    print("audit", @balance)
```

```rig reject
use bank

sub main()
  a = bank.Account(owner: "bo", balance: 5)
  a.audit()
  print(a.balance, a.total())
```

```error
method `audit` of `bank.Account` is private to module `bank`; declare it `pub sub audit` there to call it from here
only module `bank` can construct `bank.Account`: its field `balance` is private
field `balance` of `bank.Account` is private to module `bank`; declare it `pub balance: ...` there to use it from here
```

```rig file=tally.rig
pub obj Tally
  pub ?count: Int = 0
  marks: List[Int] = List()

  pub sub add(!@, n: Int)
    !@marks.push(n)
    @count += 1
```

```rig
use tally

obj Report
  votes: tally.Tally = tally.Tally()

sub main()
  r = Report()
  !r.votes.add(7)
  !r.votes.add(9)
  print(r.votes.count)
```

```output
2
```

```rig file=tally.rig
pub obj Tally
  pub ?count: Int = 0
  marks: List[Int] = List()
```

```rig reject
use tally

sub main()
  t = tally.Tally()
  t.count = 5
```

```error
cannot assign to `t.count`: field `count` of `tally.Tally` is read-only outside module `tally`, which declares it `pub ?count`
```

Another module's `pub` generic types and functions are used as local
ones are: `boxes.Wrap[Int]` names an instance in a type or an
expression, its type arguments are given or inferred, and its methods
and variants are reached through it. Each instance a module makes is
checked where it is made: against the bounds the declaring module
states, since every generic states them ([Bounds](#bounds)), and
against what its bodies do with the facts no API names, such as a
literal's fit ([§3](#generic-bodies)), with a note at that body's line,
in its file. An instance is
one type wherever it is reached from: `boxes.Wrap[Int]` spelled here is
the type another module's function returns as `boxes.Wrap[Int]`, even
through a module that does not import `boxes`. A public signature may
hold an instance of a private generic type, which importers hold and
use as they do a private type.

```rig file=boxes.rig
pub obj Wrap[T: Copy]
  pub v: T

  pub fun get(?@) -> T
    @v

pub fun larger[T: Ord](a: T, b: T) -> T
  a if a > b else b
```

```rig
use boxes

fun unbox(b: ?boxes.Wrap[Int]) -> Int
  b.get()

sub main()
  b = boxes.Wrap[Int](v: 3)
  s = boxes.Wrap(v: "s")
  print(unbox(?b), s.get(), boxes.larger(2, 7), boxes.larger[I32](1, 2))
```

```output
3 s 7 2
```

```rig file=stats.rig
pub fun mean[T: Num](a: T, b: T) -> T
  (a + b) / 2

pub fun per_mille[T: Num](a: T) -> T
  a * 1000
```

```rig reject
use stats

sub main()
  print(stats.mean(4, 6), stats.per_mille(U8(3)))
```

```error
`stats.per_mille[U8]` cannot use `T = U8`: the generic body applies `*` to a `T` and the literal `1000`, which `U8` cannot hold
`*` used here
```

Every check (types, arity, keyword
arguments, view modes, fallibility, ownership) applies across modules
exactly as within one, and a type is identified by the module that
declares it: `a.Point` and `b.Point` are different types. A module
whose import has errors is not checked; the import's errors are
reported.

### Directory modules

A directory is a module made of its `.rig` files, as a Go package is.
Its files share one namespace: a declaration of any file, private or
`pub`, is visible in every other, a constant may name a constant of
any file, and a method may be declared outside its type's body
([§3](#methods-outside-the-body)) in any file of the type's module.
Every `.rig` file in a subdirectory belongs to that directory's
module, so a module beneath another is a directory of its own:
`checker/binder.rig` is part of module `checker`, and
`checker/binder/` is the module `checker.binder`. Each file closes its
own blocks and brackets, and a diagnostic names the file it is in.

Files that call each other belong in one module: modules may not
import each other in a cycle, so mutual recursion across files lives
inside a directory. A `use` binds its name in its own file only, and
each file uses the modules it names. Two files may bind one name to
different modules, and a name another file binds is free in this one,
for a parameter or a local. In the file that binds it, the name is
taken: a parameter of that name needs the module imported under
another (`use ast as a`), and a local can also hide the module for the
rest of its scope with `new ast = ...`.

```rig file=checker/expr.rig
pub obj Checker
  pub depth: Int

  pub fun expr(?@, n: Int) -> Int
    0 if n == 0 else @stmt(n - 1)
```

```rig file=checker/stmt.rig
use checker.binder

pub fun Checker.stmt(?@, n: Int) -> Int
  binder.bump(@expr(n))
```

```rig file=checker/binder/bump.rig
pub fun bump(n: Int) -> Int
  n + 1
```

```rig
use checker

sub main()
  print(checker.Checker(depth: 0).expr(3))
```

```output
3
```

```rig file=m/a.rig
use std.math

pub fun a() -> Int
  math.gcd(4, 6)
```

```rig file=m/b.rig
pub fun b() -> Int
  math.gcd(2, 4)
```

```rig reject
use m

sub main()
  print(m.a() + m.b())
```

```error
`math` is imported by another file of module `m`; add `use std.math` to this file
```

A file whose name ends in `_test.rig` belongs to its directory's module
only when that module is the root of `rig test X` (`X` is the directory),
so its tests see the module's private names. `rig run`, `rig check`, and
a `use` of the module leave it out, and `rig check --tests X` checks the
module with it.

---

## 15. Raw code and FFI

A `raw` block is the boundary of what the checker guarantees. Inside
it, and only there, a program may:

- call one of Zig's builtins (`$intCast`, `$bitCast`, ...;
  [§5](#builtins));
- call an `extern` function.

An `extern` function can only be called; it cannot be bound, passed,
or stored as a value, even inside `raw`. Rig has no raw pointers yet ([roadmap](docs/ROADMAP.md)).

Everything else inside a `raw` block is still checked. A `raw` block
can yield a value, and a safe function may wrap raw code, which is the
intended pattern: its callers need no `raw`. Text may hold any bytes
inside `raw`, but must be UTF-8 again as it leaves, which a debug build
checks ([Strings](#strings)):

```rig
sub put_bytes(out: !String, bytes: []U8)
  raw
    for i in 0..bytes.len
      !out.push(bytes[i])

sub main()
  t = String("caf")
  e: [2]U8 = "\xc3\xa9"
  put_bytes(!t, ?e[..])
  print(t, t.len)
```

```output
café 5
```

Given only `C3`, the first of é's bytes, `put_bytes` would leave `t`
holding a byte that is no text, and a debug build would panic as the
block ends: "text leaving `raw` is not UTF-8 (byte 3)", after the
block's place in the file.

```rig
extern fun abs(n: I32) -> I32

fun safe_abs(n: I32) -> I32
  raw
    abs(n)

sub main()
  x: Int = 300
  raw
    small: U8 = $intCast(x - 100)
    print(small, x)
  print(safe_abs(-5))
```

```output
200 300
5
```

`extern fun name(params) -> R` and `extern sub name(params)` declare C
functions; `extern name: T` declares C data, which is an integer, a
float, or a `Bool`. Only integers, floats, and `Bool` cross the C boundary, and a C function
cannot return a Rig error union. A call to a C function and a use of C
data both need `raw`. A view of C data is only a call's argument or self,
inside `raw`, where the call keeps no view of it and gives none back.
An `extern` is visible to importers only through `pub` wrappers.

```rig reject
extern fun abs(n: I32) -> I32

sub main()
  print(abs(-5))
```

```error
call to extern function `abs` requires `raw` block
```

C links a name only as it is spelled, so a C declaration cannot take a
name the Zig that Rig writes uses itself: `std`, `rig`, `main`, a name starting with `__rig`, or a name Zig's standard library
looks for in a program (`debug`, `os`, `std_options`, `_start`, and
the like). A name Zig reserves (`var`, `fn`, `u8`) links as spelled.

```rig reject
extern fun rig(code: Int) -> Int

sub main()
  print(1)
```

```error
a C declaration cannot be named `rig`
```

### What `raw` code may rely on

- A `raw` block turns off no check but those this section names. Moves,
  views, and drops are checked inside it as outside, a value it declares
  is dropped where the block ends, and an index, an overflow, or a
  division that panics outside `raw` panics inside it.
- A cast gives the value or panics, in every build mode. `$intCast`
  panics where the integer does not fit, `$trunc` where the float's
  integer part does not, and `$fromBackingInt` where no variant has the
  number. `$truncate` keeps the low bits, and `$bitCast` reads a
  number's bits as another number type of the same size, and nothing
  else.
- Only integers, floats, and `Bool` cross to C, as arguments, results,
  and data.
- Text may hold any bytes inside `raw`, and must be UTF-8 as it leaves
  ([Strings](#strings)). Text that leaves otherwise breaks this contract
  and never memory safety.

### What `raw` code must keep

- An `extern` declaration matches the C it names: Rig cannot check its
  types, and a wrong one is undefined behavior.
- A C function called from Rig leaves Rig's values as they were.

### What is not promised

- **The thread.** A task may move to another thread between any two
  calls in a `raw` block, so C state kept for each thread (`errno`, a
  library's "current" context) may not be there at the next call.
- **Layout.** `$size` and `$align` say what this compiler chose. The
  order of an object's fields, the padding, and how an optional, an
  enum, or a String is held may change in any release.
- **Addresses.** Rig has no raw pointers, and no builtin gives or takes
  an address. A number that C returns as one is only a number to Rig.
- **The Zig underneath.** The Zig a program becomes, its names, and any
  Zig builtin SPEC does not list are not part of the language.

### Zig-backed declarations

The standard library binds declarations to Zig code: a `fun` or `sub`
without a body inside `extern zig "file.zig"` is the function of the
same name in that Zig file, which ships with the library. A call to one
is checked exactly as a call to a Rig function with that signature
(moves, views, and what its result views) and needs no `raw`:
the Zig file is trusted as the runtime is, and each function's Zig type
is checked, when the program is compiled, to be the one its Rig
signature lowers to. Its only compile-time parameters are bare type
parameters, with no bound, which its Zig function takes first, as
`comptime T: type`, and Zig checks at each instance; such a generic
function cannot fail. `std.hint.keep[T](x: ?T)` is one.
A constant `name: T` inside the block, of type `Bool`, an integer, or a
built-in enum, is the Zig constant of that name, which Zig sets for the
target it compiles for: Rig knows its type and never its value
([The target](#the-target)).
Its signature is trusted where the checker cannot see a body: one that
returns a view and takes no view parameter, as
`std.os.args() -> []?String` does, returns something that lives as long
as the program.

A Zig-backed function may fail, returning `T!` or declared
`sub name(...)!`, when its module declares error sets
([§3](#error-sets)): it fails only with their errors, since its Zig
function's type must name the errors it returns, each one of those
sets' members. Its failures are errors like any other
([§13](#13-errors)), named through their set; `Int.parse`, in the
prelude, calls one:

```rig
sub main()
  n = Int.parse("12x") catch |err|
    print(err, err matches ParseError.invalid)
    0
  print(n + Int.parse("-30")!)
```

```output
ParseError.invalid true
-30
```

Only the standard library may declare a Zig-backed function:

```rig reject
extern zig "fast.zig"
  pub fun twice(n: Int) -> Int

sub main()
  print(twice(2))
```

```error
only the standard library binds declarations to Zig code with `extern zig`
```

---

## 16. Compile-time parameters

A declaration lists its compile-time parameters in brackets after its
name, before any run-time parameters: a bare name is a **type
parameter** and `name: Type` a **compile-time value**
([SYNTAX §8](docs/SYNTAX.md#generics-and-compile-time-parameters)).
Functions, `sub`s, methods, and associated functions take both kinds; generic types take type parameters and
integer values ([generic types](#generic-types)); `main` takes none.
Each lowers to a Zig `comptime` parameter, a type parameter as
`comptime T: type`.

A type parameter needs a name of its own: not a built-in type (`Int`,
`List`, `Self`, ...), a module-level declaration, another parameter, or,
on a generic type, a method of the type; no local or parameter inside
the declaration may reuse it, and the same holds for a generic type's
value parameters. A compile-time value's type is a number, `Bool`,
`?String`, an enum whose variants carry nothing, or an optional of one
of these, and it cannot mention a type parameter; on a generic type it
is an integer. An integer compile-time value sizes arrays
([arrays](#arrays)).

A call gives the compile-time arguments in brackets after the callee,
before its run-time arguments (`check[.strict](5)`, `s.times[5]()`,
`lib.zeros[3]()`), all of them or none; a type argument, and an integer
value that an array length or a generic type's argument in
the signature holds, may be left to inference
([generic functions](#generic-functions)), any other value never. A
value argument must be known at compile time: a literal
(`none` included), an enum value, a module constant, a compile-time
parameter, a local that is a compile-time constant
([§4](#4-bindings-and-assignment)), or a comparison or `and`, `or`,
`not` of them. Arithmetic in a compile-time argument must fold to a
constant (`LIMIT * 2`), which is checked like constant arithmetic;
arithmetic on a compile-time parameter (`n + 1`), directly or through a
local bound to it, is rejected, since each instance would compute it
unchecked. Inside a body, a compile-time value is an ordinary value, and
arithmetic on it is checked when it runs. Whether `x[...]` indexes `x`
or gives it compile-time arguments is decided by what `x` names
([SYNTAX §11](docs/SYNTAX.md#compile-time-arguments)).

The brackets choose an instance and the parentheses call it, so a call
of a function with no run-time parameters is still written `show[3]()`,
and a statement `show[3]` is rejected, as a statement `greet` is. A
function with compile-time parameters can only be called, never used
as a value. A `fun` declared with brackets and no parentheses is a
compile-time function ([below](#compile-time-functions)), whose call
`cap[3]` has none.

```rig
enum Mode
  strict
  loose

LIMIT = 5

fun check[mode: Mode](n: Int) -> Bool
  if mode == .strict
    n > 10
  else
    n > 0

fun either[mode: Mode](a: Int, b: Int) -> Bool
  check[mode](a) or check[mode](b)

sub show[n: Int]()
  print(n * 2)

sub tag[T: Print, loud: Bool](x: T)
  print(x, loud)

sub main()
  print(check[.strict](5), check[.loose](5), either[.strict](3, 12))
  show[4]()
  show[LIMIT * 2]()
  tag[?String, LIMIT > 3]("x")
```

```output
false true true
8
20
x true
```

```rig reject
sub show[n: Int]()
  print(n)

sub outer[n: Int]()
  show[n + 1]()

sub main()
  k = [1, 2, 3].len
  show[k]()
  outer[1]()
```

```error
compile-time argument 1 of `show` must be known at compile time
compile-time argument 1 of `show` does arithmetic on a compile-time parameter
```

### Compile-time functions

A module-level `fun` (or `pub fun`) with compile-time parameters and no
run-time parameter list is a **compile-time function**:
`fun cap[n: Int] -> Int`. Rig runs it when it checks the program, and
the program never does: a call, written with brackets alone (`cap[8]`,
`lib.cap[8]`), is a constant of the declared result type, wherever a
constant may stand. It may be an expression, a module constant
(`X = fib[20]`, `TABLE = squares[16]`), an array length (`[cap[8]]T`,
`[cap[8] * 2]T`), a compile-time argument (`show[cap[2]]()`), a
generic type's value argument (`Ring[Int, cap[4]]`, the same type as
`Ring[Int, 9]`), an enum value, or an operand of constant arithmetic.
Zig receives the value: a scalar as a literal, and an array once per
module, however many calls give it.

Its parameters are integers, `Bool`, and plain enums; its result is one
of these or a fixed array of them. Each argument is a value known where
the call is written, as a compile-time argument is (a literal, an enum
value, a module constant, constant arithmetic, or another compile-time
call), and must fit its parameter. In a compile-time function's own
body its parameters are values Rig knows, so a call there takes any
argument of the parameter's type (`fib[n - 1]`), but one for a
parameter the result's type names (`-> [n]Int`), which follows the rule
of compile-time arguments. Recursion and mutual recursion are allowed.

The body may use locals (`=`, assignment, compound assignment,
and assignment to an element of a local array), integer, `Bool`, and
plain enum literals and operators, conversions between integer types
(`U8(x)`), integer constants (this module's or another's), integer
limits (`Int.max`), `if`, `match`, `while`, `for` over a range or an
array, labels, `break`, `continue`, `return`, array literals and fills,
indexing, `.len`, calls of compile-time functions, and `panic`. It
holds only integers, `Bool`, plain enums, and arrays of them, so text,
floats, objects, Lists, optionals, failures, closures, sigils, method
calls, `defer`, `raw`, and calls of run-time functions are rejected
where they are written. A `sub`, a method, and an `inline` or `called`
function are never compile-time functions.

The body means what it would mean when the program runs: each
operation in the type the checker gives it, a variant converted
(`Int(m)`) and ordered (`m < Mode.b`) by its value, and an array a
value, which a binding, an assignment, an element, and a result each
hold a copy of. It is held to the ownership rules any body is, so a
loop cannot change the array it walks.

Each call written is computed within fixed limits, from no remembered
value, so `rig check` gives the same verdict on every machine and
wherever the call is written: 10,000,000 steps (each expression, loop
iteration, and 8 bytes of an array copied), 256 nested compile-time
calls, 20,000 expressions and statements nested in one another, and
256 MiB of values held at once, as their types store them. An array
the body makes obeys the 8 MiB value rule, which is what limits a
table. A call computed once is not computed again, and the same call
again has the same value or failure. The result must be a value of the
declared result type.
Each failure is a diagnostic at the call, with a note at the line of
the body that failed: an overflow of the operation's type, a division
by zero, an index out of range, a conversion that does not fit, a
limit reached, and a `panic`, whose message is the diagnostic's.

```rig
enum Mode
  loose
  strict

fun cap[n: Int] -> Int
  n * 2 + 1

fun fib[n: Int] -> Int
  if n < 2
    return n
  fib[n - 1] + fib[n - 2]

fun squares[n: Int] -> [n]Int
  t = [n of 0]
  for i in 0..n
    t[i] = i * i
  t

fun width[m: Mode] -> Int
  match m
    .loose => 1
    .strict => 2

obj Ring[T: Copy, n: Int]
  items: [n]T

TABLE = squares[5]

sub main()
  a: [cap[2]]Int = [5 of 0]
  r = Ring[Int, cap[1]](items: [3 of 7])
  print(cap[3], a.len, r.items.len)
  print(fib[40], TABLE, width[.strict])
```

```output
7 5 3
102334155 [0, 1, 4, 9, 16] 2
```

```rig reject
fun cap[n: Int] -> Int
  if n <= 0
    panic("cap needs a positive n")
  n * 2 + 1

fun ask[n: Int] -> Int
  print(n)
  n

sub main()
  print(cap[0], ask[1])
```

```error
compile-time call `cap[0]` panics: cap needs a positive n
a compile-time function cannot call `print`
```

A compile-time call over a generic's own compile-time parameter
(`cap[n]` in `fun make[n: Int]`) would compute a value for each
instance, which Rig does not yet do; it is rejected, as `[n + 1]T` is:

```rig pending
fun cap[n: Int] -> Int
  n * 2 + 1

fun make[n: Int]() -> [cap[n]]Int
  [cap[n] of 0]

sub main()
  print(make[2]().len)
```

---

## 17. Printing and stopping

`print(a, b, ...)` writes its values to stdout, separated by single
spaces, then a newline; `print()` writes an empty line. `warn(a, b, ...)`
writes the same line to stderr, and `panic(a, b, ...)` writes it to
stderr and ends the program ([below](#panic)). They take values by
position only: a keyword argument is rejected. `print` and `warn` are
only special as direct calls; they are not values, and a declaration
may hide either. `panic` is a keyword. A template argument,
`` print(`{a}, {b}`) ``, is written as its pieces, with no spaces but
those it holds and nothing allocated ([Templates](#templates)).

| Value | Printed as |
|---|---|
| integers, `Bool` | `42`, `-3`, `true` |
| `Float`, `F32` | the shortest digits that read back as the same value: `0.1`, `2.5`, `0.30000000000000004`; a whole number keeps its point, `1.0`; from `1e21` up and below `1e-6` in size, an exponent, `1e21`, `2.5e-7`; `inf`, `-inf`, and `nan` on every platform |
| `?String`, `String` | its text; inside other values, quoted and escaped (below) |
| `none` | `none` |
| enum | `.green`, `.circle(r: 2.5)`, `.rect(w: 2, h: 3)`: payload fields by name, however it was built |
| `Symbol` | `:width`, as it is written |
| error | `Disk.timeout`: its set and its name, without the module |
| object | `User(name: "ada", age: 36)`: every field, in order |
| array, slice, `List` | `[1, 2]` |
| `Map`, `Set` | `{"a": 1, "b": 2}`, `{1, 2}`: the entries in the order their keys were first put in, each key and value as an element of a List; `{}` when empty |
| `HashMap`, `HashSet` | as a `Map` and a `Set`, the entries in the table's order, which is unspecified |
| shared handle | the value it holds |
| `^T` | the value it holds |
| `Cell`, `Signal` | `Cell(value: 5)`, `Signal(value: 5)` |
| weak handle | `~(alive)` or `~(gone)` |
| owned closure | `<closure>` |
| channel, actor | `<chan>`, `<actor>` |
| function | `<fun>` |

Text inside another value (an element, a field, a payload, an optional's
value) is written as a Rig string literal that reads back as the same
bytes: `"` and `\` take a backslash; a newline, tab, and carriage
return are `\n`, `\t`, and `\r`; any other control byte, DEL, and each
byte of invalid UTF-8 are `\xHH`; a C1 control and a bidirectional
control (`U+202E` and its kin) are `\u{h}`; every other character is
written as it is. Text printed on its own is written as it is.

A value nested more than 64 levels deep prints its deeper parts as
`...`. A temporary printed, `print(String("n=", n))` or `print(make())`,
is dropped when the statement ends ([§7](#temporaries)). A `[]U8` and a `?String` are the same bytes at run time, so
`print` rejects a value that holds a `[]U8`; print its bytes one by one.
Whether a type prints is a fact of the type, so a generic body that
prints a `T`, or a value that holds `T`s (`[]T`, `List[T]`, `?T`),
rejects an instance whose `T` holds a `[]U8`.

```rig
obj User
  name: ?String
  age: Int

enum Shape
  dot
  circle(r: Float)
  rect(w: Int, h: Int)

sub main()
  u = User(name: "ada", age: 36)
  n: Int? = none
  print(u, n, ["a", "b"], 2.5, 2.0)
  print(Shape.dot, Shape.circle(2.5), Shape.rect(w: 2, h: 3))
  h = *User(name: "bob", age: 1)
  w = ~h
  b = ^User(name: "cy", age: 2)
  print(h, w, b, *Cell(5))
  print("say \"hi\"", ["say \"hi\"\n", "tab\t"])
  print(0.1 + 0.2, 1e20, 1e21, 0.000001, 1e-7, Float.inf)
  m = Map[String, Int]()
  !m.put(String("a"), 1)
  !m.put(String("b"), 2)
  s = Set[Int]()
  _ = !s.add(1)
  _ = !s.add(2)
  print(m, s, Set[Int]())
```

```output
User(name: "ada", age: 36) none ["a", "b"] 2.5 2.0
.dot .circle(r: 2.5) .rect(w: 2, h: 3)
User(name: "bob", age: 1) ~(alive) User(name: "cy", age: 2) Cell(value: 5)
say "hi" ["say \"hi\"\n", "tab\t"]
0.30000000000000004 100000000000000000000.0 1e21 0.000001 1e-7 inf
{"a": 1, "b": 2} {1, 2} {}
```

### Output

stdout is buffered: what `print` writes reaches the file when the
buffer fills, and is written out before anything goes to stderr (a
`warn`, a `panic`, a runtime panic, a failure that leaves `main`) and on
every exit, so the two streams read in the order the program wrote
them. It is also written out when a core of the program goes idle,
waiting on I/O or time with nothing else to run, so a server's first
line shows while it waits for a connection; and after every `print`
when stdout is a terminal.

When stdout is a pipe whose reader has closed it (`prog | head -1`), the
program ends at once with status 0 and writes nothing more: its drops,
`defer`s, and leak check do not run. A program that calls
`os.on_broken_pipe(.die)` ([std.os](docs/STD.md#stdos)) dies by SIGPIPE
there instead, as a C program does, so a shell sees status 141, and one
that calls `os.on_broken_pipe(.inherit)` does so unless it started with
SIGPIPE ignored; a
socket's closed peer is still a `net.Error.closed`. Any other failure to write stdout
(a full disk, a closed file) ends the program the same way, with
`error: stdout: <reason>` on stderr and status 1. A `warn` whose write
to stderr fails writes nothing, and the program goes on.

`io.stdout()` and `io.stderr()` ([std.io](docs/STD.md#stdio)) are the
same streams as `file.File`s. A write to stdout goes into `print`'s
buffer, and one to stderr first writes that buffer out, as `warn` does,
so all four stay in the order written. Their writes add no newline, and
a write or a `flush` that fails fails with a `file.Error`
(`broken_pipe`, `no_space`) instead of ending the program.

```rig
sub main()
  print("one")
  warn("careful:", [1, 2])
  print("two")
```

```output
one
two
```

```stderr
careful: [1, 2]
```

### panic

`panic(a, b, ...)` is for a bug: a state the program cannot go on from.
It writes out what `print` buffered, then on stderr the file, line, and
column it stands at, `panic: `, and the line `print` would write, and
ends the program with status 134 in every build mode. The file is named
from the package's root directory, and the column counts runes (code
points) from 1. Only the first line carries the prefix: a message
of several lines is written as it is after it. The program ends where it
stands: no drop, `defer`, `errdefer`, or leak check runs. A runtime
panic (an index out of range, an overflow) is the same event: it writes
out the buffered output and writes `panic: ` and its message, with no
location, and ends with status 134. In a debug build either is followed
by its trace ("A panic's trace", below).
In a test, a panic ends the run after `FAIL  name: panicked` and the
count so far. Inside `task.isolate(f)`, a panic writes the same report
and stops at that boundary instead, and the program goes on
([§18](#isolating-a-panic)).

A `panic` needs a message. It gives no value, so it stands where a
statement can or where a branch's value is taken: as a statement, as a
branch of `if` or a ternary, as a `match` arm, on the right of `??`, and
as a `catch` handler. A statement after it in the same block is
rejected as unreachable, and it cannot stand in a `defer` or
`errdefer`, which run as a scope ends.

```rig
fun half(n: Int) -> Int
  n / 2 if n % 2 == 0 else panic("odd:", n)

sub main()
  defer print("not reached")
  print(half(4))
  o: Int? = none
  print(o ?? 7)
  print(half(3))
```

```output
2
7
```

```stderr exit=134
main.rig:2:28: panic: odd: 3
  main.rig:2:28 in half
  main.rig:9:9 in main
```

```rig reject
sub main()
  x = panic("a") + 1
  print(x)
```

```error
`panic` ends the program and gives no value, so it stands as a statement or as a branch's value
```

### Functions that never return

A function or method whose result is `Never` never returns: each path of
its body ends in a `panic`, in a call of such a function, or in a `loop`
no `break` leaves. `os.exit` ([std.os](docs/STD.md#stdos)) is one.

```rig
fun fail(what: ?String) -> Never
  panic("no", what)

fun half(n: Int) -> Int
  if n % 2 == 0
    n / 2
  else
    fail("half")

sub main()
  o: Int? = 6
  print(half(o ?? fail("number")))
  print(half(3))
```

```output
3
```

```stderr exit=134
main.rig:2:3: panic: no half
  main.rig:2:3 in fail
  main.rig:8:5 in half
  main.rig:13:9 in main
```

A direct call of one ends its path as a `panic` does, and stands where a
`panic` may: as a statement, as a branch of `if` or a ternary, as a
`match` arm, on the right of `??`, and as a `catch` handler, where it
fits the type the other branches give. Code after it in the same block is
rejected, with a fix that deletes it, and it cannot stand in a `defer` or
`errdefer`. What its path moved or viewed counts for nothing after the
paths meet ([CORE](docs/CORE.md), sentence 3), and an index tested on the
way to it is proved after it.

```rig reject
use std.os

sub main()
  os.exit(1)
  print("after")
```

```error
unreachable code: this statement follows `os.exit(1)`, which never returns
```

The body is checked: it may not `return`, pass a failure or a `none` on,
or reach its end.

```rig reject
fun fail(hard: Bool) -> Never
  if hard
    panic("hard")

sub main()
  fail(true)
```

```error
`fail` is declared `-> Never`, but it returns here; end this path with `panic(...)`, `os.exit(...)`, or a `loop` with no `break`
```

Only a direct call ends its path. As a value the function is a `sub`
(`h: sub(Int) = os.exit`), a task of it is a `Task[Void]` and its caller
goes on, and a method declared `-> Never` gives an API the `sub` it asks
for, and an actor's caller a call that may return. So is a closure whose
body is such a call; nothing infers `Never`.

`Never` is the name of no value's type: it stands only as a function's
whole result, not in a field, a parameter, `Never?`, `List[Never]`, or a
function type, and no program declares a type of its name. A function that
can fail does return, with its error, so `-> Never!` is rejected for
`sub serve()!`, and `-> Int!Never` for `-> Int`. A C function (`extern
fun`) is not declared `-> Never`, since nothing checks that it does not
return: write `extern sub abort()`, and a `panic(...)` after a call of it.
Nor is a [compile-time function](#compile-time-functions), which gives a
value; it may `panic` itself.

### A panic's trace

In a debug build (`rig run`, `rig test`, `rig build` without
`--release`), a panic's report is followed by its trace: a line
`  file.rig:L:C in NAME` for each frame the panic stands in, innermost
first, the function named as in a failure's trace
([§13](#a-failures-trace)). The first is where the panic stands: the
`panic`, or for a runtime panic the call or statement whose check
failed. Each after it is the call of the function before it, out to
`main`, the function a task runs, or the test. A function the compiler
made part of its caller (a small one, or one marked `inline`) shows as
called all the same. A frame of std's code shows under std's file,
`std/text.rig`; the runtime's frames, and Zig's, are left out. A status
outside 0..255 that `fun main() -> Int` gives panics at `main` itself,
where the function starts. A panic in a task shows the task's frames,
out to the function it runs, and on through its waiter's when the task
ran on the waiter's stack; the report `panic: a task this one waited for
panicked`, which may follow, has no trace of its own. A line `  ...`
stands for frames that could not be named. When panics stop at isolates
on several threads at once ([§18](#isolating-a-panic)), each report is
followed by its own trace before the next begins.

The trace is read from the stack and the program's debug information, so
only a debug build has one. A release build (`--release`) and a stripped
one (`--strip`) write the report alone: to see where such a panic
stands, build the program without those flags and run it again. On macOS
the debug information stays in the object file the build left in Rig's
cache, and the executable names it: with that file gone, a panic's trace
is the one line `  (no trace: the program's debug information is gone)`,
and building again brings it back. A build in several units (`--units`)
writes those files where the last one did, so an executable kept from an
earlier build shows, for a panic's trace or a failure's, the one line
`  (no trace: the program was built again, which replaced its debug information)`.
`RIG_ZIG_TRACE=1` adds the stack of
the emitted Zig after the trace, for work on Rig itself.

```rig
fun at(xs: ?List[Int], i: Int) -> Int
  xs[i]

fun total(xs: ?List[Int], n: Int) -> Int
  sum = 0
  for i in 0..n
    sum += at(xs, i)
  sum

sub main()
  xs = List[Int]([1, 2, 3])
  print(total(?xs, 3))
  print(total(?xs, 4))
```

```output
6
```

```stderr exit=134
panic: index out of bounds
  main.rig:2:3 in at
  main.rig:7:12 in total
  main.rig:13:9 in main
```

---

## 18. Tasks

A task is a call that runs concurrently with the code after it. A `&`
touching the `)` of a call, with no operand touching it on the right,
makes the call a task: `sq(4)&`, `total(?xs)&`, `!c.bump(2)&`
([SYNTAX §5](docs/SYNTAX.md#5-prefixes-infixes-and-suffixes)). Spaced, or
with an operand touching it, `&` is bitwise and: `a & b`, `f()&b`. Only
a call of a named function or method is a task; a closure's call or a
constructor is not.

The call's arguments are evaluated where it is written, and it gives at
once a `Task[T]`, where `T` is what the call gives (`Void` for a
`sub`): an owned value that holds the result once the task ends.

`>t` waits for the task to end and takes its result: `&`, the dispatch
sigil, sends the work off, and `>`, the wait sigil, takes what it gives
back. A wait consumes the task, so `t`
is gone after it, and it ends the views the task kept. A fallible result
is passed on with `>t!` or handled with `catch`. `>` takes a name alone,
and a `!` or `?` after it applies to what it gives: `>t!` is `(>t)!`.
Anything else is written on the parenthesized wait, `(>t).len`, so it
never reads as the task's own; a call is made a task and bound first,
`t = f(x)&`, then waited for, `>t`.

```rig
fun total(xs: ?List[Int]) -> Int
  n = 0
  for x in xs
    n += x
  n

fun sq(x: Int) -> Int
  x * x

sub main()
  xs: List[Int] = List()
  !xs.push(3)
  !xs.push(4)
  t = sq(5)&
  u = total(?xs)&
  print(>t, >u)
```

```output
25 7
```

**Taking turns.** Tasks share the cores, and a task that computes for
long without waiting does not keep the others waiting behind it. On
x86-64 Linux and arm64 macOS the runtime stops such a task with a
signal once it has run a slice (10 ms) while other work waits. Elsewhere,
and for local tasks ([What a task may take](#what-a-task-may-take)), the
task yields at checks the compiler puts in its loops and on its cycles of
recursive calls; in the seeded runs of `rig test` and `rig run`, at those
in its loops. A program never chooses which: the code is the same either
way.

**Views.** A task keeps the views of its arguments and its self in
use until it ends: `total(?xs)&` makes a read view of `xs` for the
task's whole life, so the task reads it in place and nothing changes it
meanwhile. After `>u`, `xs` can be given a write view again. A task
given a write view keeps it in use while it runs, and no value holds a
write view ([Write views](#write-views)), so it is bound to a local
where it is made, `t = fill(!xs, 3)&`, and waited for there, `>t`, or
dropped there by a statement `<t`, which ends it as the end of its scope
does; it is not moved, held in a list, or returned. A closure that is
called once and takes it, `|<t|`, may move it, pass it on, or hold it in
a list of its own, but neither gives it back nor stores it outside
itself; a task that gives a write view it does not move either
([below](#tasks-that-give-a-write-view)). A `!x` that leaves `x` only
read-only, a write view of a cell
([Write views of a cell](#write-views-of-a-cell)), counts for its task
as a read view: `(!h).bump()&` of a `*Hits` that holds a Cell. A task
whose views leave their places only read-only goes
where a value holding those views goes: held in a list, a set, or an
object, and returned, `-> Task[Int] from xs`, as any result is
([Core sentence 7](docs/CORE.md#2-the-core-in-ten-sentences)): a
task's type may hold a view of anything, so the caller keeps what it
passed as a view limited until it waits. No task is held in a Cell, a
channel, an actor, or an owned closure. A method's self is viewed as
the method takes it: `?c.get()&` to read, `<c.into()&` to move it in, and
`!c.bump(2)&` to write, short as any write call that gives no `Bool`
([Self sigils](docs/SYNTAX.md#self-sigils)).

```rig
sub fill(xs: !List[Int], n: Int)
  for i in 0..n
    !xs.push(i)

sub main()
  xs: List[Int] = List()
  t = fill(!xs, 3)&
  >t
  print(xs)
```

```output
[0, 1, 2]
```

```rig reject
fun total(xs: ?List[Int]) -> Int
  xs.len

sub main()
  xs: List[Int] = List()
  u = total(?xs)&
  !xs.push(1)
  print(>u)
```

```error
cannot change `xs` while a read view of it is still in use
```

```rig
fun total(xs: ?List[Int]) -> Int
  n = 0
  for x in xs
    n += x
  n

fun start(xs: ?List[Int]) -> Task[Int] from xs
  total(xs)&

sub main()
  xs: List[Int] = List()
  !xs.push(5)
  t = start(?xs)
  print(xs.len, >t)
  !xs.push(6)
  print(xs.len)
```

```output
1 5
2
```

```rig reject
fun total(xs: ?List[Int]) -> Int
  xs.len

fun start(xs: ?List[Int]) -> Task[Int] from xs
  total(xs)&

sub main()
  xs: List[Int] = List()
  t = start(?xs)
  !xs.push(6)
  print(>t)
```

```error
cannot change `xs` while a read view of it is still in use
```

**Drop.** Dropping a task that can fail cancels it and waits for it to
end; dropping one that cannot fail waits for it. Either way its result
is dropped, so no task outlives the scope that holds it, nor its views.
A task alone as a statement, `log(e)&`, is rejected: it would be
dropped at once. A fallible task is waited for, moved on, or dropped
with `<t` on every path that ends its scope, leaves it by a `return`, a
`break`, a `continue`, or an `x?`, or writes a new value over it; one
that some path there still holds is rejected, since its error would be
lost. So is one no name holds, as in `_ = f()&`. A view of it neither
settles it nor owes anything. One inside another value (a List, an
array, a Map, an optional, a field, an enum's payload) is asked about
once it is taken out as a task by itself, by a name, a call, a loop, an
`as`, a `match`, or `??`. Dropped or written over before that, alone or
with what holds it, it loses its error with no message.

An error that leaves the function drops the tasks it still holds, and so
their errors. The text says so: `errdefer <t`, straight after `t` is
declared ([defer and errdefer](#defer-and-errdefer)), gives `t` up at every
`!` after it. A `!` that would drop a task some path still holds, with no
such line, is rejected, and so is one that would drop a set, `Tasks[T!]`.
In a generic body this is asked of each instance whose type is such a
task. A task no name owns yet has no line, so it may not be made or moved
before a `!` of the same statement: in `pair(<t, g()!)` bind `g()!` first.

What is asked, and where:

- `<t`, `_ = <t`, and `<make()` each give a task up.
- **Writing over a task** loses its error too, also through a write view of
  it: `w = f()&` with `w: !Task[Int!]` is rejected. Writing over a part of
  another value, `l[0] = f()&`, `b.t = f()&`, `o = none`, is not asked.
- **A condition of several parts**, `if <o as t and n > 3`, is rejected:
  `t` would be lost where `n > 3` is false. Ask the second inside.
- **A guard** that is false gives the payload back to the subject, so an arm
  `.one(t) if n > 3` is not asked. A guard that fails, `if g()! > 3`, is.
- **What a pattern takes and does not name**, a payload's field that
  `.one(:n)` leaves out, or the `_` of `for _ in <l`, is rejected.
- **A generic body** is judged where it is called with such a task as its
  `T`; a method nothing calls is not asked. Only `eq`, `order`,
  `hash_into`, and `print`, of a type whose header names their API, are
  judged where the type is made, since Rig calls them by itself.

```rig
error Parity
  odd

fun half(x: Int) -> Int!
  return Parity.odd if x % 2 == 1
  x / 2

fun both(a: Int, b: Int) -> Int!
  t = half(a)&
  u = half(b)&
  errdefer <u
  x = >t!
  y = >u!
  x + y

sub main()
  print(both(2, 6) catch -1)
  print(both(4, 3) catch -1)
```

```output
4
-1
```

```rig reject
fun half(x: Int) -> Int!
  x / 2

fun both(a: Int, b: Int) -> Int!
  t = half(a)&
  u = half(b)&
  >t! + >u!

sub main()
  print(both(2, 6) catch -1)
```

```error
the task `u` can fail, and an error passed on by this `!` drops it
```

**Cancellation.** Canceling a task asks it to stop. Only a task that
can fail is canceled: `<t.cancel()` cancels it, waits for it, and gives
what it gave, `task.Error.canceled` from `std.task` when the request
reached it ([std.task](docs/STD.md#stdtask)). A task that cannot fail
runs to its end, and `<t.cancel()` on one is rejected.

The request reaches a task at its next fallible *waiting point*:
`task.check()`, `time.sleep`, a wait on a task or a set that can fail,
a channel's send, receive, or select, a call of an actor's method that
can fail, or a call of `std.net` or `std.file` that waits. There
it fails with `task.Error.canceled`, and its `defer`s and drops run as for any
failure. The request stays: every waiting point the task reaches after
it fails too, so `time.sleep(1) catch print("woken")` does not let the
task carry on. Everything else the task does, its output and its
drops among them, finishes as it would.

A task passes a cancel on to the tasks it owns. A wait passes it to the
task waited for: waiting on a task that can fail is a waiting point,
so the waiter fails with `task.Error.canceled`, and waiting on one that
cannot fail finishes, leaving the request for the waiter's next
waiting point. Dropping a task cancels it when it can fail, or when the
task dropping it is canceled. A cancel passes down, never up: canceling
the tasks a task owns, as a set's first failure, a failed `par.map`, a
deadline, or a drop does, leaves that task's own waits as they were.

```rig
use std.task
use std.time

fun nap() -> Int!
  defer print("nap stops")
  time.sleep(10)!
  1

fun stubborn() -> Int!
  time.sleep(10) catch print("caught once")
  task.check()!
  2

sub main()
  u = nap()&
  v = stubborn()&
  print(<u.cancel() catch -1)
  print(<v.cancel() catch -2)
```

```output
nap stops
-1
caught once
-2
```

```rig reject
fun sq(x: Int) -> Int
  x * x

sub main()
  t = sq(3)&
  print(<t.cancel())
```

```error
`Task[Int]` cannot fail, so it cannot be canceled: it runs to its end; wait for it, `>t`
```

**An interrupt cancels `main`.** An interrupt (Ctrl-C, SIGINT) or a
request to end (SIGTERM) cancels `main` when `main` can fail, as a
cancel reaches any task: `main` fails with `task.Error.canceled` at its next
waiting point, or at the one it waits in (a socket's `accept`, `read`,
and `write`, and a file's `open`, `read`, and `write`, among them, even
one waiting on another process, as a FIFO's open waits for a writer),
its `defer`s and drops run, and the tasks it owns are canceled as they
drop. The program then ends as the signal ends one, with status 130 or
143, and shows no error. A `main` that catches the cancel and returns
keeps its own status. A second signal while the first is unwinding ends
the program at once, so a `main` in a loop that reaches no waiting
point can still be stopped. A `main` that cannot fail is never
canceled, and the signals end it as they end any program; a program
started with a signal ignored (`nohup`) keeps ignoring it. `rig run`
waits for its program to end: one that catches the cancel and runs on
keeps it waiting, until the program ends or a second interrupt ends it.

### Tasks that give a write view

A task may give a write view, `w = >t`, also a `(!X)?` or a `(!X)!`: the
task does not store it. `w` keeps every view that the task was given,
also where the function's `from` names fewer: of `t = pick(!xs, !log)&`,
`log` is free again only after `w`'s last use. Where the wait fails there
is no view, yet what the task was given stays in use in the handler of
its `catch`, which is stricter than it need be.

Such a task is waited for or dropped where it is bound, or given to a
call that waits for it: `task.all` ([Sets of tasks](#sets-of-tasks)), or
a closure called once ([Closures called once](#closures-called-once))
that takes it, `|<t|`. The closure waits for it, drops it, or gives it to
`task.all`, and does not move it on. A closure that is not known to be
called once can't take it. The type, `Task[!X]`, is never written, and
stands for no type parameter. A generic body's `Task[S.Item]` is held to
the same wherever `S.Item` is a write view.

```rig
error Bad
  low

fun pick(xs: !List[Int], log: !List[Int]) -> !Int from xs
  !log.push(xs.len)
  !xs[0]

fun above(x: !Int, low: Int) -> (!Int)!
  return Bad.low if x < low
  x

sub main()
  xs = List([1, 2])
  log: List[Int] = List()
  t = pick(!xs, !log)&
  w = >t
  w += 10
  print(xs, log)
  n = 3
  u = above(!n, 5)&
  v = >u catch |e|
    print(e)
    return
  v += 1
```

```output
[11, 2] [2]
Bad.low
```

```rig reject
fun pick(xs: !List[Int]) -> !Int
  !xs[0]

sub main()
  xs = List([1, 2])
  t = pick(!xs)&
  f = |<t| 1
  print(f())
```

```error
`t` is a task that gives a write view, and only a closure called once, as `time.within` calls its own, may take it: wait for it first, `w = >t`, and capture `!w`
```

### Sets of tasks

`Tasks[T]` holds tasks of one type. `!ts.add(f(x)&)` moves a task in,
and the set keeps its views in use as the task did; `ts.len` counts the tasks
it holds.

- `>ts` waits for every task, as `>t` waits for one, and gives the
  results in the order added: a `List[U]`, or `List[U]!` when the tasks can fail. Then
  the first task to fail, in the order they end, cancels the rest, and
  the wait fails with its error.
- `<ts.wait_first()` gives the first result to succeed and cancels the
  rest; when every task fails, it fails with the last error. It is only
  for tasks that can fail, since the rest must be stopped.
- A wait with a deadline is written in `time.within`
  ([Deadlines](#deadlines)), which takes the set into its closure:
  `time.within(2, |<ts| >ts!)`. When the deadline passes, the tasks
  still running are canceled, and the wait fails with
  `task.Error.timeout`.
- Waiting on tasks that can fail is a waiting point: a canceled waiter
  cancels them all and fails with `task.Error.canceled`.
- Dropping a set cancels the tasks that can fail, all of them first,
  then waits for each.
- A set of tasks that give nothing, `Tasks[Void]`, drops each that ended
  well as the next is added, so a server that adds a task for each
  request holds only those still running, and those that failed.

A set is bound, held in an owned value, or returned, and never put in a
shared home or given to another task.

```rig
use std.time

error Fetch
  missing

fun fetch(n: Int, ms: Int) -> Int!
  time.sleep(ms: ms)!
  return Fetch.missing if n == 3
  n * 10

fun first_two() -> List[Int]!
  ts = Tasks[Int!]()
  !ts.add(fetch(1, 20)&)
  !ts.add(fetch(2, 1)&)
  time.within(5, |<ts| >ts!)!

fun any_one() -> Int!
  ts = Tasks[Int!]()
  !ts.add(fetch(3, 1)&)
  !ts.add(fetch(5, 5)&)
  <ts.wait_first()!

sub main()
  print(first_two() catch List[Int]())
  print(any_one() catch -1)
```

```output
[10, 20]
50
```

`task.all(a, b, ...)` of `std.task`
([std.task](docs/STD.md#stdtask)) waits for two tasks or more, of
different types, and gives each one's value as several results:
`u, o = task.all(user(id)&, orders(id)&)!`. When no task gives a
value, as a `sub`'s gives none, the call gives nothing and stands as a
statement: `task.all(save(?a)&, save(?b)&)!`. One call does not mix
the two; tasks that give no value wait in a `task.all` of their own.
In a generic body, a task whose type is a type parameter's, `Task[T]`,
gives a value, a `T`, even in an instance that binds `T` to `Void`: the
body is checked once, for every instance, so `x, y = task.all(<a, <b)`
binds two `Void`s there, and `task.all(<a, <b)` of a `Task[T]` and a
`Task[U]` waits for a `Void` task and an `Int` task together.
The call takes its tasks, and can fail when any of them can; then the
first to fail cancels the others, those that cannot fail among them.
A task that cannot fail meets that cancel as any task does: each of
its waits that can fail fails with `task.Error.canceled`, which it catches
as its code says, and it runs on to its end. Only a cancel it is
handed by name, `<t.cancel()`, is rejected for it. The views its
tasks keep end where it returns, but for those its values keep. When it
fails, every task has ended before it returns, so what they were given
is free again.

One of its tasks may give a write view
([Tasks that give a write view](#tasks-that-give-a-write-view)),
`w, n = task.all(pick(!xs)&, count(?ys)&)`, made in the call or given by
its name, `<t`. `w` keeps every view that the tasks of the call were
given: `ys` is read-only until `w`'s last use. A call takes one such task
at most. Beside it, a task whose value could view what the write view
writes is rejected: a `?String` beside a `!List[Int]` is taken, beside a
`!List[String]` it is not. A task that is given a write view and gives
none is waited for by its name, `>t`.

```rig
use std.task

fun pick(xs: !List[Int]) -> !Int
  !xs[0]

fun count(ys: ?List[Int]) -> Int
  ys.len

sub main()
  xs = List([1, 2])
  ys = List([3, 4, 5])
  w, n = task.all(pick(!xs)&, count(?ys)&)
  w += n
  !ys.push(6)
  print(xs, ys)
```

```output
[4, 2] [3, 4, 5, 6]
```

```rig reject
use std.task

fun pick(xs: !List[Int]) -> !Int
  !xs[0]

sub main()
  a = List([1])
  b = List([2])
  v, w = task.all(pick(!a)&, pick(!b)&)
  v += w
  print(a, b)
```

```error
`task.all` gives one write view at most, and `pick(!a)&` and `pick(!b)&` each give one: wait for one of them on its own, `t = f(!x)&`, then `w = >t`
```

```rig
use std.task
use std.time

error Bad
  no

sub slow()
  time.sleep(2) catch |e| print("slow saw", e)
  print("slow ends")

sub bad()!
  return Bad.no

sub main()
  task.all(slow()&, bad()&) catch |e| print("all:", e)
```

```output
slow saw task.Error.canceled
slow ends
all: Bad.no
```

```rig
use std.task

error Name
  empty

sub check(name: ?String)!
  return Name.empty if name.len == 0

sub main()
  a = String("ann")
  b = String("")
  task.all(check(?a)&, check(?b)&) catch |e| print(e)
  print(a, b.len)
```

```output
Name.empty
ann 0
```

A wait fails with the set its work declares: `task.all` with the one of
its tasks' sets that holds the others, `par.map` and `par.each` with
their function's, and `task.isolate` and `task.supervise` with theirs.
The set must hold `task.Error`, which every wait may fail with, as a task
of a declared set's does; otherwise, or when no one of the sets holds
the others, the wait fails with any error (`error`).

### What a task may take

A task may run on another core, so each
argument, and a method's self (`@`), must be able to go there as it is
passed. A value *sends* when it can be handed whole to another thread,
and *syncs* when another thread may read it through a view while this
one also reads it:

- given, moved or copied, it must be sendable;
- passed as a read view, `?x` or a `?@` method's self, it must sync;
- passed as a write view, `!x` or a `!@` method's self, what it views must be sendable.

What the task gives goes back to the task that waits for it, so it must
be sendable too, unless the task is local (below) and runs on the waiter's
thread.

| Type | sends | syncs |
|---|---|---|
| plain data, `String`, `List[T]`, `^T`, objects and enums | when every part sends | when every part syncs |
| `?T`, `[]T` | when `T` syncs | when `T` syncs |
| `!T`, `![]T` | when `T` sends | never |
| `Task[T]` | when `T` sends | never |
| `*Cell[T]` of one word: an `Int`, `Bool`, `Float`, or a plain enum with no type parameters and no variant written with parentheses | yes | yes |
| `*T` of a word-Cell object: it holds a Cell, and every field, as declared, is plain data, a Cell of one word, or another word-Cell object ([Cell](#cell)) | yes | yes |
| `*Frozen[T]` ([Frozen values](#frozen-values)) | yes | yes |
| a function value, `fun(A) -> R` or `sub(A)` | yes | yes |
| any other `*T`, `~T`, `Cell`, `Signal`, `Tasks[T]`; a callable view `?fun`; an owned closure `*fun` or `~fun` | never | never |
| an API object `?{A}` | when its braces or API name `Syncs` | when they name `Syncs` |
| an API object `!{A}` | when they name `Sends` | never |
| an API object `^{A}` | when they name `Sends` | when they name `Syncs` |
| a shared API object `*{A}`, or its weak `~{A}` | never | never |
| a frozen value's shared API object, `*{A + Syncs}` | yes | yes |

So a task may be handed to another task, which waits for it, and keeps
its views in use for that task's whole life. Any other `*T` or `~T` handle
never crosses, by value, through a view, or in a field, an element, or
an optional, since its count is not atomic. An API object crosses only
by a bound it names ([API objects](#api-objects)), and without it goes
to no task, a local one included.

**Local tasks.** A task given a value, or a view of one, that does not cross (a
`*T` or `~T` whose count is not atomic, a `Cell` of more than one word,
a `Signal`), anywhere in what it is passed, is
*local*: it runs on the thread of the task that makes it, and that task
stays on that thread from then on, so no count they share changes on two
cores at once. Such tasks take turns on one core, at their waits and
yield checks; the code reads the same as for any task, and the compiler
picks which a task is. So a GUI program's `*T`, `Cell`, and `Signal`
code can use `&`. A method task through such a handle is local the
same way: `(!b).fill()&` of a `*Bag` holding a `Cell[List[Int]]`, and
it keeps `b` read-only until it ends. `rig check --tasks` lists each local
task, with the argument that pins it and the type in that argument that
stays on one thread:

```text
main.rig:8:7: `val(?n)&` is local, pinned to its maker's thread by `?n`: `?*Node` views a `*` handle whose count is not atomic, so two cores could change it at once
```

```rig
obj Node
  v: Int

fun val(n: ?*Node) -> Int
  n.v

sub main()
  n = *Node(v: 1)
  t = val(?n)&
  print(>t)
```

```output
1
```

A local task still takes nothing that no two tasks may hold at once,
even on one thread: a set of tasks, a task or a write view passed as
a read view, a callable view `?fun`, which may hold a write view a
closure captured, an owned closure, or an API object without the bound the task
needs, whose hidden value may hold any of these. Such a value anywhere in what a task is passed,
in a field, an element, an optional, or what a handle leads to, rejects
the task rather than making it local. A closure literal written in the
task's call is passed to it as a view, as `?f` is, and its captures live only until
the statement ends, so it too is rejected: bind the work to a function
the task calls. A function value is a named function's address and holds
nothing, so it goes to any task, alone or in what a task is given or
passed as a view:

```rig
obj Step
  f: fun(Int) -> Int

fun inc(x: Int) -> Int
  x + 1

fun run(s: ?Step, n: Int) -> Int
  s.f(n)

sub main()
  s = Step(f: inc)
  t = run(?s, 41)&
  print(>t)
```

```output
42
```

A channel's elements go to any task that holds a handle of it,
so they cross cores even when a local task holds the channel.

**Generic bodies.** A generic body that gives a task a `T`, or a value
holding one, is checked at each instance by these rules, applied to the
instance's types: an instance that would give a task what it may not
take is rejected at the call that makes it, with a note at the task.
Whether a task in the body is local is decided once, by the body's own
types, for every instance, so an instance gives a task that crosses no
`T` that stays on one thread, such as a `*Node`. A method of a generic
type, or an API's default, is checked at each type that reaches it: by
a call, through a bound, or by erasing a value to an object of its API,
whose table holds every method. A method that nothing reaches is never
compiled, and is not checked. A `T` (every type parameter is checked
by its bounds) that a generic function it calls gives
to a task that may run on another core states `Sends`, or `Syncs` when
passed as a read view: `pub fun outer[U: Syncs](x: ?U)`.

```rig reject
fun one() -> Int
  1

fun peek(t: ?Task[Int]) -> Int
  2

sub main()
  a = one()&
  t = peek(?a)&
  print(>t, >a)
```

```error
`?a` is passed to a task as a read view: `?Task[Int]` views a task, which only the one that holds it may wait for
```

**The value.** A task is not copied, cloned, or compared, and it is not
printed or formatted: what is meant is what it gives, `>t`. A task, or
a set of them, is not boxed: `^f()&` is rejected, since a task is a
handle to work the runtime holds already. `Task[T]` holds a call's result, so its `T` may
be fallible, `Task[Int!]` ([§13](#13-errors)).

**Running.** A program that makes tasks runs them on Rig's scheduler:
each is a fiber on a stack of its own at least as large as `main`'s, run by a
worker thread per logical CPU (`RIG_WORKERS`, or `task.set_worker_count(n)`
before the first task, sets how many, and `task.set_worker_count(n)` after
it can raise them), with a guard
below it at least twice the program's largest frame. A task its waiter
reaches before it has started may run on the waiter's stack instead,
when the room left there is at least what it is promised on a stack of
its own. On Linux, while the workers are no more than the fast cores,
they run on one thread of each fast core, and while no more than the
cores, on one thread of each core, so two workers never share a core
while one is free. `task.cpus()` gives the threads, cores, and fast
cores the program may run on, for a program that sizes its work by
them ([STD, "The CPUs"](docs/STD.md#the-cpus)).
A long loop or
recursion lets other tasks run when they are waiting
([docs/internals/scheduler.md](docs/internals/scheduler.md)).
A call that blocks its thread, as reading a file does, runs on a pool
of threads while its task waits: one fewer than the machine has
performance cores, at least 2, more only while a call has waited a millisecond for
one, up to 64. `RIG_BLOCKING_THREADS` sets how many at most, and a
thread idle 10 seconds ends. With
`RIG_SCHED_STATS=1` set, the program prints what each worker did as it
ends.
Output from several tasks is written a whole `print` at a time. A panic in a task ends the program, as one in
`main` does, unless an isolate ([below](#isolating-a-panic)) or an
actor's own task stops it. If no stack can be had for a task, the program
panics, as it does when memory runs out. A program that makes no task
runs on one thread, with no locks.

### Isolating a panic

`task.isolate(f)` of `std.task` runs `f`, which takes nothing, and gives
what it gives. A panic in `f`, or in a task started under it, stops at
this boundary: its report is written as ever, and `isolate` fails with
`task.Error.panicked`. The program goes on. `f` may propagate with `!`,
so the call fails as `f` fails too; it always can fail.

- The tasks started under the isolate, by `f` or by those tasks, are
  canceled, and the isolate waits for them to end, since they may
  point into `f`'s frames. A task's panic passes to its owner at its
  wait or drop, up to the isolate.
- `f`'s frames stop where they stand: their drops and `defer`s do not
  run, and what they own stays allocated, with what a handle they hold
  leads to. A debug build reports it apart from leaks, as left by a
  panic.
- Nothing outside `f` is passed to it as a write view, so all a panic could have
  half-changed is `f`'s own: `f` is a closure written in the call, or a
  function's name. The closure has no `|!x|` capture, and no capture
  that could write for it: a closure's view or binding, whose type does
  not show what it writes, or a value that holds a write view. A shared
  `*Cell` it changes, or an owned closure it calls, keeps the changes
  made before the panic. A `Signal` it sets ends that round of
  notifying with the panic, so a later `set` reaches its subscribers (a
  value set during the abandoned round is dropped);
  and the task's cancel and deadline are again the ones it had before
  the call.
- A task started in `f` ends in it: `f` gives no value that holds one,
  in a generic body at no instance.
- Inside another isolate, the nearest one stops a panic. With none, a
  panic ends the program as before.

`task.supervise(f, restarts: n, per: s)` runs `f` isolated, and runs
it again each time it fails or panics, at most `n` times within `s`
seconds, a duration given by its name ([Durations](#durations)); past
that, it fails as the last run failed. With no
`restarts:` it starts again always, and with no `per:` the `n` count in
all. A cancel or a deadline is no failure to start again from: the call
fails with it at once. `f` follows `task.isolate`'s rules.

```rig
use std.task

fun pick(xs: [3]Int, i: Int) -> Int
  xs[i]

sub main()
  print(task.isolate(|| pick([1, 2, 3], 1)) catch -1)
  r = task.isolate(|| pick([1, 2, 3], 7)) catch |e|
    print(e)
    -1
  print(r)
```

```output
2
task.Error.panicked
-1
```

### Durations

A length of time is std.time's `Duration`: an exact, signed length, its
whole seconds, an `Int` within ±(2^63 - 1), and the nanoseconds after
them, so about 292 billion years either way, a symmetric range. Wherever
a parameter is typed `Duration`, or `Duration?`, in any module, a call
gives it in one of the **duration forms**: bare, a number of seconds,
an `Int` or a `Float`, `time.sleep(2)`, `time.sleep(0.5)`; units'
keywords and their numbers, `ns:`, `us:`, `ms:`, `seconds:`,
`minutes:`, and `hours:`, `time.sleep(ms: 40)`, which add up,
`time.sleep(hours: 1, minutes: 30)`; or a value that is already a
`Duration`, which passes as it is, `time.sleep(d)`. A `Float` is
rounded to the nearest whole nanosecond, a half away from zero.
`time.duration(form)` makes one as a value: `time.duration(ms: 250)`.

A form never panics. One whose number is a constant is checked as Rig
compiles: one not finite or beyond the range is rejected. One whose
number is known only as the program runs cannot leave the range when it
is an `Int` of `ns:`, `us:`, or `ms:`, and these are taken anywhere.
Any other, a `Float`, an `Int` of seconds (`Int.min` seconds is one past
the range), of minutes, or of hours, or several units summed, can leave
it, and where it is given decides:

- in a call that returns `!`, its conversion joins the call's own
  failure, `i.add(minutes: n)!`: it fails with the member `range` of the
  callee's own error set beyond the range, and `invalid` for a `Float`
  that is not finite. A std function fails so with its module's set; a
  program's function that may fail with any error, with std.time's
  `time.Error`; one whose declared set has members `range` and
  `invalid`, with those; any other call is not one that returns `!`
  here, and nor is a task's (`f(minutes: n)&`), whose arguments are made
  as it starts;
- in a wait, `time.sleep`, `time.within`, `time.after`, or `per:`, an
  `Int` beyond what the scheduler holds waits as long as it can, and a
  `Float` is rejected, with the fix `time.duration(x)!`;
- anywhere else it is rejected, with the fix that makes the conversion
  visible: `time.duration(minutes: n)!`, then the `Duration` passed as
  it is.

`time.duration` of a form that cannot fail gives a `Duration`, and of
one that can, a `Duration!`: `time.duration(ms: n)`,
`time.duration(minutes: n)!`.

- Several units' keywords give each unit at most once, in any order
  and of any sign: `hours: 1, minutes: -30` is 30 minutes. Each part
  becomes its nanoseconds exactly (a `Float` rounded first), and the
  parts are added: a sum of constants past the range is rejected, and a
  sum with a part known only as the program runs is a form that can
  fail, above. The parts are evaluated in the order written, as any
  arguments are.
- A call gives one form for each duration: a unit with a bare number,
  with the parameter's name, or with a `Duration` (`ms: d`) is rejected,
  and so is a unit given twice.
- A duration takes no `days:` or `weeks:`, since a day is not always 24
  hours: the error's fix is `hours: 24`, or `hours: 24 * n`, with the
  call's other units. (A function with a parameter of its own named
  `days` takes it by name.)
- Unit keywords fill a function's one `Duration` parameter. A function
  with two or more takes each by its own name, with a bare number of
  seconds or a `Duration`; and any `Duration` parameter may be given by
  its name so, `time.sleep(d: 5)`. No parameter of a function that
  takes a `Duration` is named for a unit.
- An optional one is declared `d: Duration? = none`, and `none` or an
  optional value passes as it is. A `Duration` is made as the program
  runs, so `none` is the only default one takes. Having a default, it
  is an option ([Functions](#functions)), given by its name or by units'
  keywords, `dt.add(duration: 0.5)` or `dt.add(ms: 500)`, never by
  position.
- A bare number is positional, so it fills the required parameter of
  its place: `time.within(0.5, f)`. After a keyword only a closure
  literal follows by position: `time.within(ms: 500, || f()!)`.
- The forms apply where the call names the function or method, through
  an API too. A function value has no parameter names: its caller
  passes a `Duration`.
- A negative constant given to a wait, `time.sleep`, `time.within`,
  `time.after`, or `per:` of `task.supervise` and `*Actor.supervised`,
  is rejected, a constant being what Rig computes as one, for an `Int`
or a `Float` alike (`x = -0.5` then `time.sleep(x)`), and so is a
negative sum of constant units (`hours: 1, minutes: -90`); a negative
value as the program runs counts as zero.
  `per:` is an option given by its own name, a number of seconds or a
  `Duration`, `per: 0.5`.

What a clock gives back is a `Duration`: `m.elapsed()` and `m.since(u)`
of a `Stopwatch`, a reading of the monotonic clock, and
`time.since_start()`. A `Duration` compares and orders, and its methods
give its totals (`d.seconds()`, an `Int`, and `d.ns()`, an `I128`), its
arithmetic (`d.add(ms: 5)!`, which fails past the range; there are no
operators), its rounding, and its text ([std.time](docs/STD.md#stdtime)).
`round` and `floor` take exactly one unit's keyword and an increment,
not a duration's several, checked where they are called:
`d.round(minutes: 15)!`; neither is taken as a value. A constant
increment is integers, module-level constants, this module's or an
imported one's, and arithmetic on them, and one the method does not take
is a compile error. One that names a local, whatever it is bound to, is
known only as the program runs, and fails with `invalid`; a `Time`, whose
`round` and `floor` cannot fail, takes a constant one only. The same goes
for the types of [std.datetime](docs/STD.md#stddatetime).

```rig
use std.time

sub main()!
  z = time.Stopwatch.at(0)!
  print(z.add(2)!.since(z), z.add(0.5)!.since(z), z.add(ms: 40)!.since(z))
  print(z.add(us: 1.5)!.since(z), z.add(ns: 2.5)!.since(z), time.duration(hours: 1.5))
  print(time.duration(hours: 1, minutes: 30), z.add(minutes: 1, seconds: -30)!.since(z))
  start = time.Stopwatch.start()
  time.sleep(ms: 1, us: 500)!
  print(start.elapsed() >= time.duration(ms: 1.5), start.elapsed().ns() > 0)
```

```output
2s 500ms 40ms
1us 500ns 3ns 1h 30m
1h 30m 30s
true true
```

```rig reject
use std.time

sub main()!
  time.sleep(ms: 1, us: 500, ms: 2)!
  time.sleep(2, ms: 500)!
  time.sleep(days: 1, hours: 2)!
  time.sleep(-1)!
  time.sleep(hours: 1, minutes: -90)!
  time.sleep(5 * time.MS)!
  n = Int(time.since_start().ns())
  print(count(minutes: n))

fun count(d: time.Duration) -> Int
  Int(d.seconds())
```

```error
the unit `ms:` is given twice: a duration's units add up, each given at most once
`time.sleep` takes one duration: `2` or `ms: 500`, not both
a duration takes no `days:`, since a day is not always 24 hours: write `hours: 26`, exactly 24 hours a day
a wait of `-1` is negative: a constant wait is zero or more
a wait of `hours: 1, minutes: -90` is negative, -30m: a constant wait is zero or more
no member `MS` in module `time`; a length of time is a `time.Duration`: `time.duration(ms: 1)`, or `ms: 1` where a duration is taken
`minutes: n` can be beyond a `Duration`'s range as the program runs, and this call cannot fail: make the duration first, `time.duration(minutes: n)!`, and pass that
```

### Deadlines

`time.within(d, f)` of `std.time` runs the closure `f` with a
deadline `d` from now, a duration ([Durations](#durations)), and gives
what `f` gives. `f` may
propagate with `!`, so the call can fail. Every fallible waiting point
`f` reaches after the deadline fails with `task.Error.timeout`:
`time.sleep`, which sleeps only until the deadline, `task.check`, and
a wait on a task, a set, or `task.all`, whose tasks are canceled first.
A call that is waiting as the deadline passes fails then, with or
without tasks: a socket's, and a file's, even one waiting on another
process (the open of a FIFO no one writes, a read of an empty pipe, a
write to a full one).

- `within` calls `f` once (its parameter is written `f: once ?fun() ->
  R!`, [Closures called once](#closures-called-once)), so `f` may move in
  a task started before it and wait for it: `time.within(2, |<t| >t!)`
  gives a deadline to one task, and `|<ts| >ts!` to a set.
- The tasks `f` starts keep the deadline.
- Inside another deadline, the earlier one holds, and the outer one is
  back once `f` returns.
- A computation that reaches no waiting point is not stopped; a long one
  calls `task.check()!` where stopping is safe.

```rig
use std.time

fun slow(ms: Int) -> Int!
  time.sleep(ms: ms)!
  ms

sub main()
  print(time.within(1, || slow(1)!) catch -1)
  print(time.within(ms: 5, || slow(60_000)!) catch -1)
  t = slow(60_000)&
  print(time.within(ms: 5, |<t| >t!) catch -1)
  n = time.within(1, ||
    a = slow(1)!
    b = time.within(ms: 5, || slow(60_000)!) catch 0
    a + b
  ) catch -1
  print(n)
```

```output
1
-1
-1
1
```

### Actors

An actor holds a value that many tasks change, one method at a time.
`*Actor(x)` moves `x` into it and gives a `*Actor[T]`, a shared handle
to it; `*Actor(x, mailbox: n)` sets how many calls made with `&` it
holds at once, 64 by default. `x` is an object or enum, whose fields
move and hold no view: nothing in its declaration changes, and at each
instance of a generic body that makes one, `x` holds none either.
`Actor(x)` stands only as the operand of `*`.

The handle is counted atomically, so it crosses to other tasks: `+a`
makes another, for a holder of its own; a read view `?a` views one; and
`~a` is weak. The actor lives until its last handle goes, and then its
value drops, once.

An actor is reached only through its handle. Its value has no methods
of its own, so it stands only behind `*` or `~`: `Actor[T]`,
`?Actor[T]`, and `!Actor[T]` are written nowhere, not as a parameter,
a result, a local, a field, an element, or a type argument, and the
value is viewed as no API object. A view of an actor is a view of its
handle, `?*Actor[T]` or `!*Actor[T]`, which is what `?a` and `!a`
make, and what a generic `?T` given `?a` stands for. So `add` gives
an actor no API, `Actor[T]`, `Actor[C]`, or its handle: the methods
the handle calls are messages to the actor's value, and an API goes
on that value's own type, `obj Counter: Named`, for its values.

```rig reject
obj Counter
  n: Int

  fun get(?@) -> Int
    @n

fun look(c: ?Actor[Counter]) -> Int
  c.get()

sub main()
  c = *Actor(Counter(n: 1))
  print(look(?c))
```

```error
an actor is reached only through its handle, so a view of one views the handle: write `?*Actor[Counter]`
```

```rig reject
api Named
  fun name(?@) -> Int
    1

obj Counter
  n: Int

add Actor[T]: Named

sub main()
  c = *Actor(Counter(n: 1))
  print(1)
```

```error
an actor is reached only through its handle, whose methods are messages, so `add` gives `Actor[T]` no API
```

A method called through a handle is a message: the actor runs its
methods one at a time, each to its end, and the call waits for the
answer.
- A `?@` method is called bare, `a.count()`, through a handle or a read
  view of one.
- A `!@` method is marked, `!a.add(x)`, or `(!a).add(x)` where its `Bool` value
  is used, and needs a handle you hold: through `?a`, or an element of
  a `[]*Actor[T]`, it is rejected. The `!` marks the call, and leaves
  the handle's place read-only for it, as a Cell's marked call does. The
  actor changes its own value, one method at a time, so
  `(!a).add((!a).add(1))` runs, and `!xs[0].add(grow(!xs))` is
  rejected.
- A `<@` method, or one whose signature has `keeps` or `from`, cannot be
  called through a handle, and an actor's fields are reached only by its
  methods.
- An argument moves, is copied, or is a read view of what shares; a
  write view is rejected. The result moves, and holds no view of the
  actor's state.

With `&`, the call is a task that the actor runs in its turn. As any
task, it keeps the views of its arguments in use, but no view of the handle: the
call gives the actor a count of its own, so the handle may be used,
reassigned, or dropped while the task runs. It takes a slot of
the actor's mailbox while it runs, and waits for one when every slot is
taken.

A call of a method that can fail, which has not started when its caller
is canceled or the caller's deadline passes, is withdrawn, and fails
with `task.Error.canceled` or `task.Error.timeout`. A method that started
runs to its end, and its caller waits for it, through a cancel too.
`time.within` sets a deadline on calls ([Deadlines](#deadlines)).

A call that finds the actor idle, with nothing in its mailbox, takes it
in one atomic step and runs the method at once on the caller's stack,
with no message and no switch, when that stack has at least the room
the method is promised on the actor's own task: what the compiler
proves the method takes, or the 64 MiB every task is promised when it
proves no bound (a method that recurses, or calls through a function
value). A method with no proven bound that needs more than 64 MiB may
run out of stack inline, where its own task, whose stack gives it up to
1 MiB more, would run it. The method
still runs as the actor: it has started, so the caller's cancel and
deadline do not stop it, and the caller meets them at its own next
waiting point. Messages sent meanwhile go to the actor's own task.

A call that can never be answered panics: one that waits on its own
actor, or on a chain of actors and tasks that comes back to it, since an
actor runs one method at a time. The panic names the calls of the cycle,
as `deadlock: these calls wait on each other, and none can go on:
Bank.pay -> Ledger.post -> Bank.balance`, where `Bank.pay` called
`Ledger.post`, which called `Bank.balance`. Waits on tasks and on sets
of tasks count too: a method that waits on a task that calls its own
actor is such a cycle, and so is a wait for a free slot in an actor's
mailbox (a call made with `&`), which only the actor's answer to an
earlier such call frees: `Hub.run -> a slot in Hub's mailbox`. The wait
that closes the cycle finds it, so the program never hangs on one.

A deterministic run, as `rig test` makes, also panics when every task
waits and nothing can wake one, on channels say, with no timer or
socket pending: `every task is waiting on another, and none can run: a
deadlock`. Any other run waits on: an interrupt may still cancel
`main`, so a program may wait on a channel for nothing but that.

A panic in an actor's method ends the actor. Its value is abandoned,
not dropped, since the panic may have left it half-changed; a debug
build reports what it owns apart from leaks, as left by a panic. The
caller waiting on that method panics too: a method run on the actor's
own task stops the panic there, and it passes to the caller, while one
run inline panics in the caller as it stands, ending every actor the
caller runs a method of. On the actor's own task, the tasks the method
started are canceled and waited for before its caller goes on, since
they may view the method's frames or its caller's; a panic in one of
those tasks passes to the method at its wait or drop, as any task's
does, and so ends the actor. The calls queued then, and every later call,
panic, naming the method that ended the actor: `Rooms.count: the actor
died from a panic in Rooms.pick`. An isolate around a call stops its
caller's panic as any other ([Isolating a panic](#isolating-a-panic)),
a deadlock's too. An isolate inside a method stops a panic in it there,
and the actor goes on.

A supervised actor starts again instead. `*Actor.supervised(make)`
takes `make`, an owned closure written in the call that takes nothing
and gives the value, `*|+cfg| Rooms(cfg)`: the actor keeps it, calls it
for its first value, and calls it again for a new value each time a
panic ends the old one, which is abandoned as a dead actor's is. The
call that panicked still panics in its caller; the calls queued, and
those after, run against the new value, which `make` makes just before
the next method runs. Its methods run on its own task, never inline
in a caller that finds it idle, so it starts again only once the tasks
the method started have ended, and a call one of them makes to it until
then panics as a call to a dead actor does. `restarts: n, per: s` allows at most `n` restarts
within `s` seconds ([Durations](#durations)), or `n` in all without `per:`; past that, or at
a panic in `make` itself, the actor dies for good. What `make` captures
moves to the tasks that run the actor. `mailbox:` is as `*Actor(x)`
takes it.

```rig
obj Ledger
  entries: List[Int]

  sub post(!@, n: Int)
    !@entries.push(n)

  fun count(?@) -> Int
    @entries.len

sub work(l: *Actor[Ledger])
  for 0..100
    !l.post(1)

sub main()
  l = *Actor(Ledger(entries: List[Int]()))
  ts = Tasks[Void]()
  for 0..4
    !ts.add(work(+l)&)
  >ts
  t = l.count()&
  print(>t)
```

```output
400
```

### Channels

`*Chan[T](n)` is a bounded channel of `n` slots (at least one), behind
a shared handle counted atomically, as a Cell of one word is: its
handles go to other tasks when `T` moves, and what it carries holds no
view, at each instance of a generic body that makes one too.
`Chan[T](n)` stands only as the operand of `*`.

- `!ch.send(<v)!` waits for room and sends `v`.
- `!ch.recv()!` waits for a value and gives it as `T?`; once the
  channel is closed and empty it gives `none`.
- `!ch.close()` ends sending: tasks waiting to receive get `none`, the values
  sent before still come out, and a later send panics, as does a send
  waiting for room, in its own task.

Where several tasks receive from one channel, which of them gets a value
is not said: it may be any of them.

Values come out in the order they were sent: a value whose send has
returned comes out before one whose send begins after that, whichever
tasks send them. How the values of tasks that send at the same time mix
is not said, nor, where several tasks receive, which of them acts on its
value first. No task is promised a fair share of a channel, to send or to
receive; only a select is fair, among its own arms (below).

Sending and receiving change the channel, so each is marked with `!`
through a handle the task holds, never a read view. The mark leaves
the handle's place read-only, as a Cell's does, so
`!ch.send((!ch.recv()! ?? 0) + 5)!` passes on what it receives. Each
is a fallible waiting point,
as `time.sleep` is: a canceled task fails there with
`task.Error.canceled`, and past its deadline with `task.Error.timeout`.

`task.select(name: arm, ...)` waits until one of its arms can
complete, commits that one alone, and gives a value of its own type,
whose variants are the arms' names, in order. Every arm is named, and
a `match` on the value runs the winner's body:

- `name: !ch.on_recv()` receives; its variant carries the value as
  `T?`, `none` once the channel is closed and empty, in a field named
  `value` (`.got(v?)`, or `.got(value: v?)` by name).
- `name: !ch.on_send(<v)` sends `v`; its variant carries nothing. A
  send arm that loses drops its value.
- `name: time.after(d)` is a deadline, `late: time.after(ms: 50)`: it
  completes once the duration `d` ([Durations](#durations)) has passed
  since the select made it, and carries
  nothing. When it falls with the task's own deadline (`time.within`),
  the task's comes first, and the select fails with
  `task.Error.timeout`.
- `name: ?t.on_end()` waits for the task `t` to end; its variant
  carries nothing. The arm makes a read view of `t`: the select neither waits
  for `t` nor takes its result, and `t` stays its holder's. The
  winner's body takes the result with `>t`, which gives it at once, a
  failure as any wait gives one (`>t!`, or `catch`): a task that fails
  or is canceled has ended as any other, and the select itself fails
  only with its own cancel or deadline. Two task arms are a race: the
  first task to end wins, and the others run on, held as before.
  Tasks that have ended before the select waits are arms ready at once,
  and take turns as those do.
  `!t.on_end()` and `<t.on_end()` are rejected, since the arm changes
  and takes nothing.

A receive or send arm changes its channel, so its `!` needs a handle
the task holds or a write view, as `!ch.recv()` does, and leaves the
handle's place read-only until the select returns: two arms may name one
channel, and a write to that place before the select returns
(`grow(!chs)` in an arm) is rejected. A write view of the channel
itself, a `!Chan[T]`, is an arm as the handle is, so a function that
selects takes one, and a task of it leaves its caller's channel
read-only, not unusable, until the task is waited for. A read view of
one changes nothing, however it is reached (a `?*Chan` parameter, a
`?Chan` one, a field of a `?W`, an element of a `[]*Chan`, a read
binding, a closure's `|?h|`). What a send arm sends goes into the
channel as `send`'s value does.

```rig
use std.task

fun take(ch: !Chan[Int]) -> Int!
  match task.select(got: !ch.on_recv())!
    .got(v?) => v
    .got(none) => -1

sub main()!
  c = *Chan[Int](2)
  t = take(!c)&
  errdefer <t
  !c.send(5)!
  !c.send(6)!
  print(>t!, !c.recv()! ?? -1)
```

```output
5 6
```

```rig reject
use std.task

sub take(ch: ?*Chan[Int])!
  match task.select(got: !ch.on_recv())!
    .got(v?) => print(v)
    .got(none) => print("closed")
```

```error
cannot make a write view through a read view `?*Chan[Int]`; take a write view, or share a handle of your own with `+h`
```

Messages name the type by its arms, `select(got, quit, late)`; a
program never writes it. The value is an ordinary value: it is bound
and matched later, tested with `matches`, or matched at once, and the
`match` checks it as any other: every variant covered, each payload of
its type, a received value moved out with `<`. No arm holds a
function, so nothing is captured: a `match` runs the winner's body in
the enclosing scope, and two bodies may write one value. The select
makes every arm, in order, before it waits, so what an arm views stays
limited, and what it sends stays taken, until the select returns. Of arms
ready at once, the select takes them in an order that turns, so none
starves. It is a fallible waiting point too: a canceled task fails it
with `task.Error.canceled`, and past its deadline with
`task.Error.timeout`. An arm with no name is rejected, as is
`on_recv`, `on_send`, `on_end`, or `time.after` anywhere but in a
select (or, but for `time.after`, a poll, below).

```rig
use std.task
use std.time

sub produce(ch: *Chan[Int], n: Int)!
  defer !ch.close()
  for i in 0..n
    !ch.send(i)!

sub main()!
  ch = *Chan[Int](4)
  p = produce(+ch, 5)&
  errdefer <p
  sum = 0
  loop
    v = !ch.recv()! ?? -1
    if v < 0
      break
    sum += v
  >p!
  print(sum)
  quit = *Chan[Int](1)
  !quit.send(1)!
  open = true
  while open
    match task.select(
      got:  !ch.on_recv(),
      quit: !quit.on_recv(),
      late: time.after(1)
    )!
      .got(v?) => sum += v
      .got(none) => open = false
      .quit => open = false
      .late => print("late")
  print(sum)
```

```output
10
10
```

A race waits on the ends of several tasks, and the first to end wins.
The others are still held: each arm drops those that can fail with `<`,
which cancels them.

```rig
use std.task
use std.time

fun fetch(n: Int, ms: Int) -> Int!
  time.sleep(ms: ms)!
  n * 10

sub main()!
  near = fetch(1, 1)&
  errdefer <near
  far = fetch(2, 5000)&
  errdefer <far
  match task.select(
    near: ?near.on_end(),
    far:  ?far.on_end(),
    late: time.after(1)
  )!
    .near =>
      <far
      print("near", >near!)
    .far =>
      <near
      print("far", >far!)
    .late =>
      <near
      <far
      print("late")
```

```output
near 10
```

`task.poll(name: arm, ...)` takes a select's arms but never waits: it
commits whichever arm can complete now, trying them in the order that
turns, and gives the select's value as an optional, `none` when no arm
can. The value is taken out as any optional's is, `if task.poll(...)
as r`, and `r` matched. An arm that does not complete changes nothing,
and a send arm's value is dropped, as a losing arm's is. A poll parks
no task, so it is no waiting point: it cannot fail, a canceled task's
poll takes what is ready as any other's, and the task stops at its
next waiting point. A deadline arm could never complete in it, and is
rejected. The arms are checked as a select's: each is made before the
poll tries any, and what an arm views stays limited, and what it sends
stays taken, until the poll returns.

```rig
use std.task

sub produce(ch: *Chan[Int], n: Int)!
  defer !ch.close()
  for i in 1..n + 1
    !ch.send(i)!

sub main()!
  ch = *Chan[Int](4)
  print(task.poll(got: !ch.on_recv()) == none)
  p = produce(+ch, 4)&
  errdefer <p
  sum = 0
  open = true
  while open
    if task.poll(got: !ch.on_recv()) as r
      match r
        .got(v?) => sum += v
        .got(none) => open = false
    else
      if !ch.recv()! as n
        sum += n
      else
        open = false
  >p!
  print(sum)
```

```output
true
10
```

Matching the poll's value at once, with `none =>` beside the arms'
variants, waits on `match` taking an optional subject:

```rig pending
use std.task

sub main()!
  ch = *Chan[Int](1)
  match task.poll(got: !ch.on_recv())
    .got(v?) => print(v)
    .got(none) => print("closed")
    none => print("nothing yet")
```

An arm takes no function: `!ch.on_recv(f)` and `!ch.on_send(<v, f)`,
the spelling before 0.7.7, are rejected, and the error names the arm
and the `match` that runs what `f` did. `tools/migrate-select.py`
rewrites one to named arms ([MIGRATING-0.7](docs/MIGRATING-0.7.md)).

```rig reject
use std.task

sub main()!
  a = *Chan[Int](1)
  b = *Chan[Int](1)
  !a.send(7)!
  x = task.select((!a).on_recv(|v| v ?? 0), (!b).on_send(1, || -1))!
  print(x)
```

```error
an arm of `task.select` takes no function: name the arm, `a: !a.on_recv()`, and `match` on the select's value, whose `.a(v) => ...` runs when it wins
```

### Frozen values

`*Frozen(x)` moves `x` behind a shared handle counted atomically, as
an actor's is, and freezes it: nothing changes it again. Many tasks
read one value this way with no copy, where a plain `*T` stays with its
task and a value given to each task is copied for each. What a frozen
value holds never changes, so it holds plain data, owners, `String`s,
`List`s, objects and enums of such, and other frozen values, but no
`Cell`, `Signal`, `*Actor`, `*Chan`, other `*T` or `~T`, task,
closure, or view. `Frozen[T]` is checked where it is written, and a
generic parameter in each instance that freezes it. A frozen value
lives only behind `*`: `Frozen[T]` is never a field, parameter,
element, or type argument by value, written or inferred, so a
generic `*T` is never given a frozen value's handle (a `T` is).

- Fields, read methods, and elements are reached through the handle,
  `f.title`, `f.get()`, `f[0]`, as through any `*T`, and nothing writes
  through it; `?f` makes a read view of the frozen value, a `?T`, and `for x in ?f`
  walks a frozen List or array in place.
- `+f` adds a handle, in one atomic step; the last one dropped, on
  whichever task drops it, drops the value, a long chain through the
  same queue a `*T`'s takes.
- The handles move and share: they go to any task, by value, through a
  view, in a field, or through a channel, and never make a task local.
- They compare, order, and hash as the value they reach, so `*Frozen[String]`
  keys a Map; no other handle has `==`.
- A frozen value has no weak handle, and is never frozen again: `+f`
  shares it.

```rig
obj Page
  title: String
  hits: Int

fun title_len(p: *Frozen[Page]) -> Int
  p.title.len

sub main()
  p = *Frozen(Page(title: String("home"), hits: 3))
  a = title_len(+p)&
  b = title_len(+p)&
  print(>a + >b, p.hits)
  q = *Frozen(Page(title: String("home"), hits: 3))
  print(p == q)
```

```output
8 3
true
```

```rig reject
obj Counter
  hits: *Cell[Int]

sub main()
  c = *Frozen(Counter(hits: *Cell(0)))
```

```error
a frozen value holds only data that never changes, and `Counter` holds `*Cell[Int]`
```

### Each element on several tasks

`par.map(?xs, f)` and `par.each(!xs, f)` of `std.par`
([std.par](docs/STD.md#stdpar)) call `f` on each element of a List, an
array, or a slice, on several tasks at once, and `par.workers` gives
each task a state of its own (below):

- `par.map(?xs, f)` gives a `List` of each call's value, in the order of
  `xs`; `f` takes each element as `?T`.
- `par.each(!xs, f)` gives nothing; `f` takes each element as `!T`, and
  may write it.
- `limit: n` is how many tasks run at once, by default one per worker:
  after `f`, or before a closure written last ([§3](#functions)),
  `par.each(!xs, limit: 4, |x| ...)`. With one, or with few elements,
  the calls run in turn on the calling task.
- The tasks take chunks of the elements in turn, about eight for each
  task, so one that finishes early takes more.
- `cost:` gives each element's cost, an `Int`: a closure, `cost: |x|
  x.len`, or a function's name, called on each element as `?T` before
  the tasks start, or the costs themselves, a List, an array, or a slice
  of `Int`s, one for each element, `cost: ?weights`. A negative cost
  counts as 0, and costs of another length panic. With it, the tasks
  take the costliest elements first, and each takes its share of the
  cost left, so the costliest go one at a time and cheap ones together
  at the end; with one task, the calls run in turn in order. The values,
  and the elements written, are the same: `cost:` changes only which
  task makes each and when. The closure only reads: none of its
  captures is a write view, and it cannot fail.
- When `f` can fail, so can the call: the first failure stops the tasks
  taking more elements and cancels them, and the call fails with its
  error once all have ended. `par.map` drops the values already made.
- A deadline (`time.within`) holds in each task.

`f` is a closure written in the call, which can fail when its body
propagates with `!`, or a function's name. Every task reads what the
closure captures, so each capture must sync, and none is a write
view; a named closure (`?f`) or an owned one (`?cb`) is rejected,
since its type does not show its captures. `par.map`'s elements must
sync, as every task reads them, and its values must be sendable, as they come
from other tasks; `par.each`'s elements must be sendable.

```rig
use std.par

fun square(n: Int) -> Int
  n * n

sub main()
  xs = List([1, 2, 3, 4])
  k = 10
  print(par.map(?xs, |+k, x| x * k))
  print(par.map(?xs, square, limit: 2))
  par.each(!xs, |x| x += 1)
  print(xs)
  words = List(["a", "bbbb", "cc"])
  print(par.map(?words, |w| w.len * 2, cost: |w| w.len))
  costs = List([1, 4, 2])
  print(par.map(?words, |w| w.len, cost: ?costs))
```

```output
[10, 20, 30, 40]
[1, 4, 9, 16]
[2, 3, 4, 5]
[2, 8, 4]
[1, 4, 2]
```

```rig reject
use std.par

sub main()
  xs = List([1, 2, 3])
  total = 0
  par.each(!xs, |!total, x| total += x)
```

```error
`par.each` calls the closure on several tasks at once, and `|!total|` makes a write view of `total`, which no two tasks may hold at once: gather what each call gives with `par.map`, or count with a `*Cell[Int]`, captured `|+total|`
```

`par.workers(!states, ?items, f)` runs one task for each state, the
calling task among them. Each task holds its own state, as `!S`, and
calls `f(!s, x)` on the next item it takes, as `?T`, until none is
left; the items are taken one at a time in their order, so a caller
that puts the heaviest first balances an uneven load. `cost:` is as for
`par.map`, of each item: with it, and more than one state, the tasks
take the costliest items first, in claims of their share of the cost
left, `par.workers(!states, ?items, f, cost: |x| x.len)`.

- It gives a `List` of each call's value in the order of the items,
  whichever task made each, or nothing when `f` gives nothing.
- With more states than items, the tasks that find none left end at
  once; with no states, items left untaken panic.
- Failure and deadlines are as for `par.map`: the first failure stops
  the tasks taking more items and cancels them, the values made are
  dropped, and the states stay the caller's.

`f` is as for `par.map`, and takes the state and the item. Each state
goes to one task to write, so it must be sendable, as `par.each`'s
elements; the items must sync, as `par.map`'s; the values must be
sendable, and none is or holds a write view, which would reach a
task's state after the task: `+s` gives a copy.

```rig
use std.par

obj Tally
  items: Int = 0
  weight: Int = 0

sub main()
  states = List([Tally(), Tally(), Tally()])
  sizes = List([9, 7, 4, 3, 2, 1])
  print(par.workers(!states, ?sizes, |t, n|
    t.items += 1
    t.weight += n
    n * 10
  ))
  total = 0
  for t in states
    total += t.weight
  print(total)
```

```output
[90, 70, 40, 30, 20, 10]
26
```

`par.push(!t, ?sizes, f)` pushes `sizes.sum()` slots onto a
[Table](#table) at once and writes them on several tasks, a run at a
time: run `k` is the next `sizes[k]` slots, in order from the table's
`len` before the call, and `f(!run, k)` takes it as a `![]T`.

- `sizes` is a List, an array, or a slice of `Int`. The call panics
  before any task starts when a size is negative, and with `push`'s
  message, "a table of `n` slots is full", when the slots do not fit.
- Run `k` is the same slots whichever task takes it, so the table ends
  as a loop of `!t.push(x)` in the order of the runs leaves it. Until
  `f` writes a slot, it holds what it held, `T()` unless written by
  slot.
- `limit:`, the chunks the tasks take, `cost:`, and failure are as for
  `par.each`, over the runs: with one task, or one run, the calling
  task writes the runs in order. A cost closure takes the run's index,
  `cost: |k| sizes[k]`, and listed costs hold one for each run. A
  failure leaves the slots pushed.

`t` is unusable for the call, as any `!` argument is, and the
runs are disjoint slices of its slots, each passed to one task, as
`par.each` passes each element. `f` is as for `par.each`, and takes the
run and its index; `T` must be sendable.

```rig
use std.par

obj Rec
  file: U32 = 0
  local: U32 = 0

sub main()
  t: Table[Rec, 1024] = Table()
  !t.push(Rec())
  sizes = List([3, 0, 2])
  par.push(!t, ?sizes, |run, k|
    for l, r in !run
      r = Rec(file: U32(k), local: U32(l))
  )
  print(t.len, t[4].file, t[5].local)
```

```output
6 2 1
```

```rig reject
use std.par

sub main()
  t: Table[Int, 64] = Table()
  sizes = List([2, 2])
  par.push(!t, ?sizes, |?t, run, k| run[0] = t.len)
```

```error
cannot use `t` while a write view of it is still in use
```

---

## 19. Reserved and unsupported forms

These forms are rejected, with a diagnostic that says what to write
instead; each is proven by a `fail` case in `test/rig`. The first group do
not parse; their sigils stay reserved, and their words are reserved or
are names that the form's place rejects ([§1](#1-programs), "Keywords"):

| Form | Diagnostic |
|---|---|
| `&&`, `\|\|`, `**` | `` `&&` is not a Rig operator; use `and` `` |
| `for *x in v` | `` `for *x in` is reserved `` |
| `try` blocks | `` `try` blocks are reserved `` |
| `zig "..."` | `` inline Zig is reserved `` |
| `const x = e`, `new const x = e` | `` Rig has no `const`; bind a name with `x = e`; one at module level is a constant `` |
| `x =! e`, 0.6's fixed binding | `` Rig has no `=!`; a binding is `x = e` `` |
| `x =!y` | `` Rig has no `=!`; write `x = !y` to make a write view of `y` `` |
| any other `=!`, `if x =! y` | `` Rig has no `=!`; a binding is `x = e`, and not equal is `!=` `` |
| `try` or `yield` as a name | `` unexpected keyword `yield` `` |
| `while true` | `` write `loop`: `while` takes a condition that can end it `` |
| an `else` after a loop | `` a loop has no `else`; to act when nothing matched, test first, as in `if not xs.any(f)` or `xs.find(f) ?? d` `` |
| a block after `??` | `` after `??` comes one value or a jump (`?? 0`, `?? return`); for several lines write `if o as x ... else ...` `` |
| `[x * 2 for x in xs]` | `` Rig has no list comprehension; write a chain, `xs.map(\|x\| x * 2).collect()`, or a `for` loop that pushes to a List `` |
| `x => x * 2`, `lambda x: x * 2` | `` a closure is `\|x\| ...`: write `\|x\| x * 2` `` |
| `if let x = o` | `` Rig has no `if let`; write `if o as x` `` |
| `async fun f()`, `await t` | `` Rig has no `async`; any function runs as a task with `&`: `t = f(x)&` starts one, and `>t` waits for its result ``, and `await`'s toward `>t` |
| `trait Shape`, `impl Shape for Square` | `` Rig has no `trait`; write `api`: `api Shape` declares the methods a type provides ``, and `impl`'s toward `add` ([APIs](#apis)) |
| float match patterns | `` a pattern is a name, an integer, a string, `true`, `false`, or an enum variant `` |
| three backticks together, or a template touching another | `` two backticks together are reserved `` |
| a name touching a template's backtick, ``sql`x{a}` `` | `` a name touching a backtick is reserved for tagged templates; put a space or a bracket between them `` |
| a template in a slot | `` a template inside a slot is reserved; build the inner text first `` |
| a `\` ending a template's line or a line of text over several | `` a `\` at the end of a line of text is reserved for joining lines `` |

The rest parse, and the checker rejects them as not supported yet
([roadmap](docs/ROADMAP.md)):

| Form | Diagnostic |
|---|---|
| `drop` on an enum or a generic object | `` `drop` bodies are only for non-generic objects `` |
| a stack closure stored or returned | `` closures cannot escape their defining scope `` |
| `/`, `%`, or a shift of a vector; a vector's lanes summed, converted, or shuffled | `` operator `/` does not take a `Simd` ``, `` type `Simd[U8, 16]` has no method `sum` `` |
| a module constant holding a vector | `` a module-level constant needs a value known at compile time `` |
| two write views among a function's results | `` at most one of a function's results is a write view `` |
| a field or element bound by several results, `i, xs[i] = f()` | `` each result is bound to a name `` |
| named results, `-> (q: Int, r: Int)` | `` results are not named `` |
| `for` over an iterator whose `next` gives several results | `` a `for` binds one value each step `` |
| a compile-time function called with an enclosing generic's parameter, `[cap[n]]T` | `` compile-time argument 1 of `cap` is the compile-time parameter `n`; a compile-time function is called with values known where the call is written `` |
| arithmetic on a compile-time parameter in a type, `[n * 2]T` | `` an array length `n * 2` does arithmetic on a compile-time parameter, which Rig cannot check for overflow or division by zero; use a parameter or a constant `` |
| a compile-time function over text, a float, or an optional | `` compile-time function `h` cannot take a `Static`: its parameters are integers, `Bool`, and plain enums `` |
| a `for` or `while` used as a value | `` a `for` or `while` loop gives no value; use `loop` with `break v`, a chain such as `xs.find(f) ?? d`, or `return` from a function `` |
| `break v` in a `for` or `while` | `` `break` in a `for` or `while` loop carries no value; give the value with `loop` and `break v`, or assign it to a name declared before the loop and `break` `` |
| `o or 0` for an optional `o` | `` `or` joins Bools; an optional's fallback is `o ?? 0` `` |
| `range(3)`, `enumerate(xs)` | `` use of unbound name `range`; Rig writes a range `0..3`, or `a..b` for `range(a, b)` ``, and `enumerate`'s toward `for i, x in xs` |
| an owned closure called as a temporary, `(+h.f)(x)` | `` this `*fun(Int) -> Int` is a temporary that owns a resource, and nothing would drop it; bind it to a name first `` |

```rig reject
sub main()
  zig "return;"
```

```error
unexpected `zig`
inline Zig is reserved
```
